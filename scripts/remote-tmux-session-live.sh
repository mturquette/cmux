#!/bin/bash
# ============================================================================
# Live checks for `cmux tmux-mirror new|start|detach` and for what a mirror does
# when its tmux session ends (BACKLOG 17 and 18).
#
# Talks to a running tagged Debug app only through public surfaces: the tagged
# CLI (`scripts/cmux-debug-cli.sh`), its `rpc` command, and tmux state on
# private servers this script starts itself with an explicit `-S <socket>`.
# Nothing here reads or touches a tmux server it did not start, and every
# server it starts is killed on exit.
#
# Usage: CMUX_TAG=<tag> scripts/remote-tmux-session-live.sh
# Optional: TMUX_BIN. Exit status is the number of failed checks.
# Written for /bin/bash 3.2, which is what macOS ships.
# ============================================================================
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unset TMUX TMUX_PANE TMUX_TMPDIR
TMUX_BIN="${TMUX_BIN:-$(command -v tmux || echo /opt/homebrew/bin/tmux)}"
TAG="${CMUX_TAG:?set CMUX_TAG=<tag> of a running tagged Debug app}"
TAG_SLUG="$(printf '%s' "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
APP_SOCKET="/tmp/cmux-debug-${TAG_SLUG}.sock"
APP_DERIVED="${CMUX_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/cmux-${TAG_SLUG}}"
APP_CLI="${APP_DERIVED}/Build/Products/Debug/cmux DEV ${TAG_SLUG}.app/Contents/Resources/bin/cmux"

# Socket paths must fit in 104 bytes, so private servers live under /tmp.
ROOT="$(mktemp -d /tmp/cmuxsess.XXXXXX)"
SERVERS="$ROOT/servers"; : > "$SERVERS"
PASSES=0; FAILURES=0; FAILED_IDS=(); CURRENT_ID=""

pass() { printf '  PASS %s: %s\n' "$CURRENT_ID" "$*"; PASSES=$((PASSES + 1)); }
fail() { printf '  FAIL %s: %s\n' "$CURRENT_ID" "$*"; FAILURES=$((FAILURES + 1)); FAILED_IDS+=("$CURRENT_ID"); }
info() { printf '  INFO %s: %s\n' "$CURRENT_ID" "$*"; }
check() { CURRENT_ID="$1"; echo; echo "== $1: $2"; }
expect() { local what="$1"; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }
# observe: records a known limit without failing the run.
observe() { local what="$1"; shift; if "$@"; then info "holds: $what"; else info "does not hold (known limit): $what"; fi; }
# cmux_detach_refusal <text>: the refusal carries the command's own prefix and no internal code.
cmux_detach_refusal() { printf '%s' "$1" | grep -q 'tmux-mirror detach:' && ! printf '%s' "$1" | grep -q not_mirrored; }

# wait_until <seconds> <command...>: this script observes an external system,
# so polling is the only option here; product code never does this.
wait_until() {
  local limit="$1"; shift
  local i=0
  while [ "$i" -lt $((limit * 10)) ]; do
    "$@" >/dev/null 2>&1 && return 0
    sleep 0.1; i=$((i + 1))
  done
  "$@" >/dev/null 2>&1
}

cleanup() {
  local sock
  while IFS= read -r sock; do
    [ -n "$sock" ] && "$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1
  done < "$SERVERS"
  rm -rf "$ROOT"
}
trap cleanup EXIT

# new_socket <name>: a socket path for a private server, recorded for cleanup.
new_socket() {
  local dir="$ROOT/$1"; mkdir -p "$dir"; chmod 700 "$dir"
  printf '%s\n' "$dir/s" >> "$SERVERS"
  printf '%s\n' "$dir/s"
}
# new_server <name> <option-value> <session...>: a private server whose
# detach-on-destroy is <option-value>, with the named sessions.
new_server() {
  local sock; sock="$(new_socket "$1")"; local option="$2"; shift 2
  local first="$1"; shift
  "$TMUX_BIN" -S "$sock" -f /dev/null new-session -d -s "$first" -x 160 -y 48 || return 1
  "$TMUX_BIN" -S "$sock" set-option -g detach-on-destroy "$option"
  local s; for s in "$@"; do "$TMUX_BIN" -S "$sock" new-session -d -s "$s"; done
  printf '%s\n' "$sock"
}
t() { local sock="$1"; shift; "$TMUX_BIN" -S "$sock" "$@"; }
has_session() { "$TMUX_BIN" -S "$1" has-session -t "=$2" 2>/dev/null; }
no_session() { ! has_session "$@"; }
session_count() { "$TMUX_BIN" -S "$1" list-sessions -F x 2>/dev/null | grep -c .; }
# end_server <socket> <session...>: ends a scenario. Killing the server ends its
# mirrors, so the next scenario starts with none of these titles.
end_server() {
  local sock="$1"; shift
  "$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1
  local n; for n in "$@"; do wait_until 10 no_title "$n"; done
}

cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }
mirror() { local sock="$1"; shift; cli tmux-mirror --socket-path "$sock" "$@"; }

# mirror_titles: every workspace title in every window, one per line, sorted.
mirror_titles() {
  local windows w
  windows="$(cli rpc window.list '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for w in d.get("windows", []):
    print(w.get("id") or w.get("ref") or "")
')"
  for w in $windows; do
    cli rpc workspace.list "{\"window_id\":\"$w\"}" 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for ws in d.get("workspaces", []):
    print(ws.get("title", ""))
'
  done | sort
}
title_count() { mirror_titles | grep -cxF -- "$1"; }
has_title() { [ "$(title_count "$1")" -ge 1 ]; }
no_title() { [ "$(title_count "$1")" -eq 0 ]; }
one_title() { [ "$(title_count "$1")" -eq 1 ]; }
workspace_id_for() {
  local windows w
  windows="$(cli rpc window.list '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for w in d.get("windows", []):
    print(w.get("id") or w.get("ref") or "")
')"
  for w in $windows; do
    cli rpc workspace.list "{\"window_id\":\"$w\"}" 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for ws in d.get("workspaces", []):
    if ws.get("title") == sys.argv[1]:
        print(ws.get("id") or ws.get("ref"))
' "$1"
  done | head -1
}
close_titled() {
  local id; id="$(workspace_id_for "$1")"
  [ -n "$id" ] && cli workspace close --workspace "$id" >/dev/null 2>&1
}
notification_bodies() {
  cli --json list-notifications 2>/dev/null | python3 -I -c '
import json, sys
try:
    items = json.load(sys.stdin)
except Exception:
    items = []
for n in items:
    print(n.get("body", ""))
'
}
has_notice() { notification_bodies | grep -qF -- "$1"; }
clear_notices() { cli clear-notifications >/dev/null 2>&1; }
pane_path() { t "$1" display-message -p -t "=$2:" '#{pane_current_path}'; }
real() { (cd "$1" && pwd -P); }

# No mirror workspace shows a session the server no longer has, and no title
# shows twice (one session, one workspace).
titles_match_sessions() {
  local sock="$1"; shift
  local name
  for name in "$@"; do
    [ "$(title_count "$name")" -le 1 ] || return 1
    if [ "$(title_count "$name")" -eq 1 ]; then has_session "$sock" "$name" || return 1; fi
  done
}

cli ping >/dev/null 2>&1 || { echo "the tagged app $TAG is not answering"; exit 1; }
echo "tmux: $("$TMUX_BIN" -V)"

# ---------------------------------------------------------------------------
check T2 "new creates the session once, also on a fresh server, and mirrors it"
sock="$(new_socket t2)"
mirror "$sock" --no-focus new dnd >/dev/null 2>&1; status=$?
expect "new exits 0 on a server that is not running" [ "$status" -eq 0 ]
expect "the server holds exactly the dnd session" [ "$(session_count "$sock")" -eq 1 ]
expect "dnd exists" has_session "$sock" dnd
expect "one workspace is titled dnd" wait_until 10 one_title dnd
mirror "$sock" --no-focus start dnd >/dev/null 2>&1; status=$?
expect "start on an existing session exits 0" [ "$status" -eq 0 ]
expect "still one dnd session" [ "$(session_count "$sock")" -eq 1 ]
expect "still one dnd workspace" wait_until 5 one_title dnd
end_server "$sock" dnd

check A9 "ten concurrent new commands create one session and one workspace"
sock="$(new_socket a9)"
pids=""
for i in 1 2 3 4 5 6 7 8 9 10; do
  ( mirror "$sock" --no-focus new race >"$ROOT/a9.out.$i" 2>&1; echo $? > "$ROOT/a9.$i" ) & pids="$pids $!"
done
for p in $pids; do wait "$p"; done
# The app attaches one mirror per server at a time. A new that arrives during another's
# attach of the same session ends in the state it asked for, so it succeeds (review F51).
ok=0; for i in 1 2 3 4 5 6 7 8 9 10; do
  if [ "$(cat "$ROOT/a9.$i")" = 0 ]; then ok=$((ok + 1)); else info "run $i: $(head -c 300 "$ROOT/a9.out.$i")"; fi
done
expect "all ten exit 0 ($ok did)" [ "$ok" -eq 10 ]
expect "one race session" [ "$(session_count "$sock")" -eq 1 ]
expect "one race workspace" wait_until 10 one_title race
end_server "$sock" race

check F55 "new for one session while another session's attach is under way"
# Success may only be reported when the session asked for ends up mirrored.
bad=0
for round in 1 2 3 4 5; do
  sock="$(new_server "f55r$round" on "busy$round")"
  ( mirror "$sock" --no-focus attach "busy$round" >/dev/null 2>&1 ) &
  bp=$!
  out="$(mirror "$sock" --no-focus new "other$round" 2>&1)"; status=$?
  wait "$bp"
  if [ "$status" -eq 0 ]; then
    if wait_until 10 one_title "other$round"; then :; else
      bad=$((bad + 1)); info "round $round: new exited 0 but nothing mirrors other$round: $(printf '%s' "$out" | head -c 160)"
    fi
  else
    info "round $round: new was refused: $(printf '%s' "$out" | head -c 160)"
  fi
  end_server "$sock" "busy$round" "other$round"
done
expect "new never reports success for a session nothing mirrors ($bad rounds did)" [ "$bad" -eq 0 ]

check T3 "the new session starts in the shell's folder, or in --cwd"
sock="$(new_socket t3)"
mkdir -p "$ROOT/work/sub" "$ROOT/other dir"
( cd "$ROOT/work" && mirror "$sock" --no-focus new here >/dev/null 2>&1 )
expect "without --cwd, the shell's folder" [ "$(pane_path "$sock" here)" = "$(real "$ROOT/work")" ]
( cd "$ROOT/work" && mirror "$sock" --no-focus new rel --cwd sub >/dev/null 2>&1 )
expect "a relative --cwd from the shell's folder" [ "$(pane_path "$sock" rel)" = "$(real "$ROOT/work/sub")" ]
mirror "$sock" --no-focus new spaced --cwd "$ROOT/other dir" >/dev/null 2>&1
expect "a --cwd with a space" [ "$(pane_path "$sock" spaced)" = "$(real "$ROOT/other dir")" ]
end_server "$sock" here rel spaced

check A10 "a --cwd that cannot be used is refused before anything is created"
sock="$(new_socket a10)"
touch "$ROOT/a-file"
mirror "$sock" --no-focus new missing --cwd "$ROOT/nope" >/dev/null 2>&1; s1=$?
mirror "$sock" --no-focus new filed --cwd "$ROOT/a-file" >/dev/null 2>&1; s2=$?
expect "a missing folder is refused" [ "$s1" -ne 0 ]
expect "a file is refused" [ "$s2" -ne 0 ]
expect "no server was started" [ "$(session_count "$sock")" -eq 0 ]

check A7 "names are kept exactly as typed, and names tmux would change are refused"
sock="$(new_server a7 on keep)"
for name in "my session" "it's" 'a$HOME' "a-b"; do
  out="$(mirror "$sock" --no-focus new "$name" 2>&1)"; status=$?
  if has_session "$sock" "$name" && wait_until 10 one_title "$name"; then pass "created and mirrored exactly: $name"; else
    fail "created and mirrored exactly: $name"
    info "exit $status: $out"
    info "sessions: $(t "$sock" list-sessions -F '#{session_name}' 2>&1 | tr '\n' '|')"
  fi
done
before="$(session_count "$sock")"
# Names outside printable ASCII are refused for now (review F50): tmux prints their bytes as
# `_` to a client that is not flagged UTF-8, and the mirror then cannot find the session.
for name in "dnd.x" "a:b" '$HOME' "émoji🙂" "café" "$(printf 'bell\a')"; do
  LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 mirror "$sock" --no-focus new "$name" >/dev/null 2>&1; status=$?
  expect "refused: $(printf '%s' "$name" | tr -d '\a')" [ "$status" -ne 0 ]
done
expect "no session was created for a refused name" [ "$(session_count "$sock")" -eq "$before" ]
expect "no rewritten name appeared" no_session "$sock" "dnd_x"
end_server "$sock" keep "my session" "it's" 'a$HOME' "a-b"

check A8 "new does not match an existing session by prefix"
sock="$(new_server a8 on dnd)"
mirror "$sock" --no-focus new dn >/dev/null 2>&1
expect "dn is its own session" has_session "$sock" dn
expect "two sessions" [ "$(session_count "$sock")" -eq 2 ]
end_server "$sock" dnd dn

# ---------------------------------------------------------------------------
check F50-attach "attach of a session named outside ASCII (recorded; a known limit for maintainers)"
# Recorded, not judged: the app's tmux clients have no UTF-8 locale, and names reach tmux in
# decomposed form (NFD) through Foundation's Process, so these do not attach today. `new`
# refuses such names until the maintainers settle the fix (see the PR text).
sock="$(new_socket f50)"
for name in "café" "émoji🙂"; do
  LC_ALL=en_US.UTF-8 "$TMUX_BIN" -u -S "$sock" -f /dev/null new-session -d -s "$name" -x 80 -y 24 2>/dev/null
done
printf '%s\n' "$sock" >> "$SERVERS"
for name in "café" "émoji🙂"; do
  out="$(LC_ALL=en_US.UTF-8 mirror "$sock" --no-focus attach "$name" 2>&1)"; status=$?
  info "attach $name exited $status: $(printf '%s' "$out" | head -c 160)"
done
end_server "$sock" "café" "émoji🙂"

check A1 "the owner's case: detach-on-destroy off, both sessions mirrored, dnd ends"
clear_notices
sock="$(new_server a1 off dnd Scout)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
mirror "$sock" --no-focus attach Scout >/dev/null 2>&1
wait_until 10 one_title dnd; wait_until 10 one_title Scout
t "$sock" kill-session -t =dnd
expect "no workspace is titled dnd" wait_until 10 no_title dnd
expect "Scout shows once" wait_until 5 one_title Scout
expect "Scout is alive" has_session "$sock" Scout
expect "the notification names both sessions and the option" \
  wait_until 10 has_notice "Session dnd ended. tmux switched to Scout (detach-on-destroy is off)."
close_titled dnd
expect "closing whatever is titled dnd leaves Scout alive" has_session "$sock" Scout
end_server "$sock" Scout

check A2 "the session tmux moves to has no workspace: the mirror follows it"
clear_notices
sock="$(new_server a2 off dnd Scout Other)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
wait_until 10 one_title dnd
t "$sock" kill-session -t =dnd
wait_until 10 no_title dnd
target=""
for s in Scout Other; do has_title "$s" && target="$s"; done
expect "a workspace follows tmux to Scout or Other ($target)" [ -n "$target" ]
expect "the notification says where tmux went" wait_until 10 has_notice "Session dnd ended. tmux switched to $target"
other="Scout"; [ "$target" = Scout ] && other="Other"
# Closing one mirror workspace detaches it and keeps its session (the existing design);
# only a window close kills. Either way, no session other than its title's may die.
close_titled "$target"
wait_until 10 no_title "$target"
if has_session "$sock" "$target"; then info "$target kept running after the close (a detach)"; else info "$target was killed by the close"; fi
expect "the session tmux did not move to survives" has_session "$sock" "$other"
end_server "$sock" "$target" "$other"

for option in previous next; do
  check "T4-$option" "detach-on-destroy $option follows tmux without a duplicate"
  sock="$(new_server "t4$option" "$option" a b c)"
  mirror "$sock" --no-focus attach b >/dev/null 2>&1
  mirror "$sock" --no-focus attach c >/dev/null 2>&1
  wait_until 10 one_title b; wait_until 10 one_title c
  t "$sock" kill-session -t =b
  expect "no workspace is titled b" wait_until 10 no_title b
  expect "titles match live sessions, each once" titles_match_sessions "$sock" a b c
  info "titles now: $(mirror_titles | tr '\n' '|')"
  end_server "$sock" a b c
done

check T4-on "detach-on-destroy on closes the workspace and says so"
clear_notices
sock="$(new_server t4on on dnd keep)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
wait_until 10 one_title dnd
t "$sock" kill-session -t =dnd
expect "the dnd workspace closes" wait_until 10 no_title dnd
expect "a notification says the session ended" wait_until 10 has_notice "Session dnd ended."
expect "the other session is untouched" has_session "$sock" keep
end_server "$sock" keep

check A3 "a chain of session ends with detach-on-destroy next"
sock="$(new_server a3 next s1 s2 s3 s4 s5)"
for s in s1 s3 s5; do mirror "$sock" --no-focus attach "$s" >/dev/null 2>&1; wait_until 10 one_title "$s"; done
for s in s1 s3 s2; do
  t "$sock" kill-session -t "=$s"
  wait_until 10 no_title "$s"
  expect "after ending $s, titles match live sessions, each once" titles_match_sessions "$sock" s1 s2 s3 s4 s5
done
end_server "$sock" s1 s2 s3 s4 s5

check A5 "a rename races a session end: the mirror follows the session id"
sock="$(new_server a5 off dnd Scout)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
wait_until 10 one_title dnd
t "$sock" rename-session -t =Scout Scout2
t "$sock" kill-session -t =dnd
expect "no workspace is titled dnd" wait_until 10 no_title dnd
expect "the mirror shows the renamed session once" wait_until 10 one_title Scout2
expect "no workspace shows the old name" no_title Scout
expect "Scout2 is alive" has_session "$sock" Scout2
end_server "$sock" Scout2 Scout dnd

check A6 "the control client dies after a switch: the mirror comes back on the new session"
sock="$(new_server a6 off dnd Scout)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
wait_until 10 one_title dnd
t "$sock" kill-session -t =dnd
wait_until 10 one_title Scout
control_on() { t "$1" list-clients -F '#{client_control_mode} #{client_session}' 2>/dev/null | grep -q "^1 $2\$"; }
control_pid() { t "$1" list-clients -F '#{client_control_mode} #{client_pid}' 2>/dev/null | awk '$1 == 1 {print $2; exit}'; }
expect "a control client is on Scout before the kill" wait_until 10 control_on "$sock" Scout
pid="$(control_pid "$sock")"
info "killing control client pid $pid"
[ -n "$pid" ] && kill -9 "$pid"
if wait_until 30 control_on "$sock" Scout; then pass "a control client is back on Scout"; else
  fail "a control client is back on Scout"
  info "clients: $(t "$sock" list-clients -F '#{client_control_mode} #{client_session}' 2>&1 | tr '\n' '|')"
  info "titles: $(mirror_titles | tr '\n' '|')"
fi
expect "the workspace is still titled Scout, once" one_title Scout
expect "no workspace is titled dnd" no_title dnd
end_server "$sock" Scout dnd

check A11 "two detaches of the same mirror at once"
sock="$(new_server a11 on dnd)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
wait_until 10 one_title dnd
( mirror "$sock" detach dnd >"$ROOT/a11.1" 2>&1; echo $? >> "$ROOT/a11.1" ) &
p1=$!
( mirror "$sock" detach dnd >"$ROOT/a11.2" 2>&1; echo $? >> "$ROOT/a11.2" ) &
p2=$!
wait "$p1"; wait "$p2"
info "first: $(tr '\n' ' ' < "$ROOT/a11.1" | head -c 150)"
info "second: $(tr '\n' ' ' < "$ROOT/a11.2" | head -c 150)"
ok=0; for f in "$ROOT/a11.1" "$ROOT/a11.2"; do [ "$(tail -1 "$f")" = 0 ] && ok=$((ok + 1)); done
expect "at least one detach succeeds" [ "$ok" -ge 1 ]
for f in "$ROOT/a11.1" "$ROOT/a11.2"; do
  [ "$(tail -1 "$f")" = 0 ] || expect "a refused second detach uses the command's own prefix" cmux_detach_refusal "$(cat "$f")"
done
expect "the workspace closes" wait_until 10 no_title dnd
expect "dnd is still running" has_session "$sock" dnd
expect "the app still answers" cli ping
end_server "$sock" dnd

check A4 "the last session ends with detach-on-destroy off"
clear_notices
sock="$(new_server a4 off only)"
mirror "$sock" --no-focus attach only >/dev/null 2>&1
wait_until 10 one_title only
t "$sock" kill-session -t =only
expect "the workspace closes" wait_until 10 no_title only

# ---------------------------------------------------------------------------
check T6 "detach keeps the session running"
sock="$(new_server t6 on dnd Scout Idle)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
mirror "$sock" --no-focus attach Scout >/dev/null 2>&1
wait_until 10 one_title dnd; wait_until 10 one_title Scout
mirror "$sock" detach dnd >/dev/null 2>&1; status=$?
expect "detach dnd exits 0" [ "$status" -eq 0 ]
expect "the dnd workspace closes" wait_until 10 no_title dnd
expect "dnd is still running" has_session "$sock" dnd
expect "Scout's workspace stays" one_title Scout

check F52 "detach refuses a session no workspace mirrors"
out="$(mirror "$sock" detach Idle 2>&1)"; status=$?
expect "detach Idle exits non-zero" [ "$status" -ne 0 ]
info "it said: $(printf '%s' "$out" | head -c 200)"
expect "it names the session and the reason" bash -c "printf '%s' \"\$1\" | grep -q 'no workspace mirrors the tmux session Idle'" _ "$out"
expect "it reads as cmux's refusal, not a tmux failure" bash -c "! printf '%s' \"\$1\" | grep -qi 'tmux failed'" _ "$out"
expect "it uses the detach command's own prefix, without an internal code" cmux_detach_refusal "$out"
expect "Idle is still running" has_session "$sock" Idle

check A12 "detach with no session, outside a mirror, refuses and lists only mirrored sessions"
out="$(mirror "$sock" detach 2>&1)"; status=$?
info "it said: $(printf '%s' "$out" | head -c 200)"
expect "it exits non-zero" [ "$status" -ne 0 ]
expect "it lists the mirrored session" bash -c "printf '%s' \"\$1\" | grep -q 'Scout'" _ "$out"
expect "it leaves out sessions no workspace mirrors" bash -c "! printf '%s' \"\$1\" | grep -qE 'Idle|dnd'" _ "$out"
expect "it reads as cmux's refusal, not a tmux failure" bash -c "! printf '%s' \"\$1\" | grep -qi 'tmux failed'" _ "$out"
expect "it uses the detach command's own prefix, without an internal code" cmux_detach_refusal "$out"
expect "every session survives" bash -c "'$TMUX_BIN' -S '$sock' has-session -t =dnd && '$TMUX_BIN' -S '$sock' has-session -t =Scout && '$TMUX_BIN' -S '$sock' has-session -t =Idle"

check T6-pane "detach typed inside a mirrored pane detaches that pane's mirror"
t "$sock" send-keys -t =Scout: "CMUX_SOCKET_PATH='$APP_SOCKET' '$APP_CLI' tmux-mirror detach; echo detach-exit=\$?" Enter
if wait_until 15 no_title Scout; then pass "the Scout workspace closes"; else
  fail "the Scout workspace closes"
  info "pane says: $(t "$sock" capture-pane -p -t =Scout: 2>&1 | grep -v '^$' | tail -4 | tr '\n' '|')"
fi
expect "Scout is still running" has_session "$sock" Scout
end_server "$sock" dnd Scout Idle

# Last, because a failure here can leave workspaces open that would confuse later checks.
check A13 "with the beta multiplexer on: the owner's case and the last session"
TAG_BUNDLE="$(printf '%s' "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/./g; s/^\.+//; s/\.+$//')"
defaults write "com.cmuxterm.app.debug.$TAG_BUNDLE" remoteTmux.multiplexer.beta.enabled -bool true
sock="$(new_server a13 off dnd Scout)"
mirror "$sock" --no-focus attach dnd >/dev/null 2>&1
mirror "$sock" --no-focus attach Scout >/dev/null 2>&1
wait_until 10 one_title dnd; wait_until 10 one_title Scout
info "before: titles $(mirror_titles | tr '\n' '|')"
t "$sock" kill-session -t =dnd
observe "no workspace is titled dnd" wait_until 15 no_title dnd
observe "Scout shows once" wait_until 5 one_title Scout
info "after dnd ended: titles $(mirror_titles | tr '\n' '|') sessions $(t "$sock" list-sessions -F '#{session_name}' 2>&1 | tr '\n' '|')"
observe "Scout is alive" has_session "$sock" Scout
t "$sock" kill-session -t =Scout
observe "the last session ending closes its workspace" wait_until 15 no_title Scout
info "at the end: titles $(mirror_titles | tr '\n' '|')"
end_server "$sock" Scout dnd
defaults write "com.cmuxterm.app.debug.$TAG_BUNDLE" remoteTmux.multiplexer.beta.enabled -bool false

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
