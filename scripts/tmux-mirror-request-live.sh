#!/bin/bash
# ============================================================================
# Live checks for `@cmux_request`, the pane-option request a command in a tmux
# mirror pane leaves for cmux (BACKLOG 9a, MDOPEN-PLAN.md steps 1 to 3). Steps 1
# and 2 play the command with plain tmux commands; step 3 runs the real CLI and the helper.
#
# Talks to a running tagged Debug app only through public surfaces: the tagged
# CLI (`scripts/cmux-debug-cli.sh`), its `rpc` command, and tmux state on private
# servers this script starts itself with an explicit `-S <socket>`. Every server
# it starts is killed on exit. Runs only in the test VM.
#
# Usage: CMUX_TAG=<tag> scripts/tmux-mirror-request-live.sh
# Exit status is the number of failed checks. Written for /bin/bash 3.2.
# ============================================================================
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unset TMUX TMUX_PANE TMUX_TMPDIR
TMUX_BIN="${TMUX_BIN:-$(command -v tmux || echo /opt/homebrew/bin/tmux)}"
TAG="${CMUX_TAG:?set CMUX_TAG=<tag> of a running tagged Debug app}"

if [ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]; then
  echo "tmux-mirror-request-live.sh: refusing to run: this Mac is not a virtual machine" >&2
  exit 2
fi
case "$REPO_ROOT/" in
  "$HOME/vmc/"*) ;;
  *) echo "tmux-mirror-request-live.sh: refusing to run outside the test VM checkout (\$HOME/vmc/)" >&2; exit 2 ;;
esac

ROOT="$(mktemp -d /tmp/cmuxreq.XXXXXX)"
SERVERS="$ROOT/servers"; : > "$SERVERS"
PASSES=0; FAILURES=0; FAILED_IDS=(); CURRENT_ID=""

pass() { printf '  PASS %s: %s\n' "$CURRENT_ID" "$*"; PASSES=$((PASSES + 1)); }
fail() { printf '  FAIL %s: %s\n' "$CURRENT_ID" "$*"; FAILURES=$((FAILURES + 1)); FAILED_IDS+=("$CURRENT_ID"); }
info() { printf '  INFO %s: %s\n' "$CURRENT_ID" "$*"; }
check() { CURRENT_ID="$1"; echo; echo "== $1: $2"; }
expect() { local what="$1"; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }

# wait_until <seconds> <command...>: polls an external system; product code never does this.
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

new_server() {
  local dir="$ROOT/$1"; mkdir -p "$dir"; chmod 700 "$dir"
  printf '%s\n' "$dir/s" >> "$SERVERS"
  "$TMUX_BIN" -S "$dir/s" -f /dev/null new-session -d -s "$2" -x 160 -y 48 -c "$ROOT" || return 1
  printf '%s\n' "$dir/s"
}
t() { local sock="$1"; shift; "$TMUX_BIN" -S "$sock" "$@"; }
cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }


# request_json <id> <pane> <path>: one request value naming its pane, with the path JSON-escaped.
request_json() {
  python3 -I -c 'import json, sys; print(json.dumps({"id": sys.argv[1], "pane": sys.argv[2], "verb": "markdown.open", "path": sys.argv[3]}, ensure_ascii=False))' "$1" "$2" "$3"
}
send_request() { t "$1" set-option -p -t "$2" @cmux_request "$3"; }
reply_of() { t "$1" show-options -pqv -t "$2" @cmux_reply 2>/dev/null; }
reply_field() { # reply_field <sock> <pane> <field>
  reply_of "$1" "$2" | python3 -I -c 'import json, sys
try:
    v = json.load(sys.stdin).get(sys.argv[1])
except Exception:
    v = None
print("true" if v is True else "false" if v is False else ("" if v is None else v))' "$3"
}
# wait_reply <sock> <id> <seconds>: waits on the request's channel, as the command would.
wait_reply() {
  "$TMUX_BIN" -S "$1" wait-for "cmux-req-$2" >/dev/null 2>&1 &
  local waiter=$! i=0
  while kill -0 "$waiter" 2>/dev/null && [ "$i" -lt $(($3 * 10)) ]; do sleep 0.1; i=$((i + 1)); done
  if kill -0 "$waiter" 2>/dev/null; then kill "$waiter" 2>/dev/null; wait "$waiter" 2>/dev/null; return 1; fi
  return 0
}
# ask <sock> <pane> <id> <path> [seconds]: sends a request from <pane> and waits for its reply.
# The reply must carry this request's id, so a reply left from an earlier request never counts.
ask() {
  send_request "$1" "$2" "$(request_json "$3" "$2" "$4")"
  wait_reply "$1" "$3" "${5:-10}" && [ "$(reply_field "$1" "$2" id)" = "$3" ]
}
no_reply_within() { ! wait_reply "$@"; }

# row_field <session> <field>: one field of the debug probe's row for the mirror of <session>;
# lists print one item per line.
row_field() {
  cli rpc debug.tmux.status_line '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for row in d.get("workspaces", []):
    if row.get("session") == sys.argv[1]:
        v = row.get(sys.argv[2], "")
        print("\n".join(v) if isinstance(v, list) else v); break
' "$1" "$2"
}
# tab_count <session>: Markdown viewer tabs beside the mirror's window tabs (R1).
tab_count() { row_field "$1" markdownTabsBesideWindowTabs | grep -c . ; }
count_is() { [ "$(tab_count "$1")" = "$2" ]; }
# listed_count <workspace id>: Markdown viewers `surface.list` reports for the workspace (F111).
listed_count() {
  cli rpc surface.list "{\"workspace_id\":\"$1\"}" 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
print(sum(1 for s in d.get("surfaces", []) if str(s.get("type", "")) == "markdown"))'
}
listed_is() { [ "$(listed_count "$1")" = "$2" ]; }
# wait_workspace <session>: the mirror workspace's id, once the probe lists it.
wait_workspace() {
  local w="" i=0
  while [ -z "$w" ] && [ "$i" -lt 100 ]; do w="$(row_field "$1" workspaceId)"; [ -n "$w" ] || sleep 0.2; i=$((i + 1)); done
  printf '%s\n' "$w"
}

# ---------------------------------------------------------------------------
mkdir -p "$ROOT/docs/dir with space"
printf '# Notes\n' > "$ROOT/docs/notes.md"
# Each request that should open a new tab names its own file: a file already open reuses its tab (Q-V5).
for n in m4 m6 g1 m8; do printf '# %s\n' "$n" > "$ROOT/docs/$n.md"; done
SPECIAL="$ROOT/docs/dir with space/it's \"q\" café.md"
printf '# Special\n' > "$SPECIAL"

# The mirror workspaces stay unselected unless a check selects one: an agent's command often
# runs in a background workspace (review F110).
check M1 "a request opens the file beside the window tabs; a value left before the attach does not"
# A session name unique to this run: the app may still show (or restore) mirrors of earlier
# runs, and the workspace lookup goes by session name.
S="md$$"
sock="$(new_server m1 "$S")"
pane="$(t "$sock" display -p -t "=$S:" '#{pane_id}')"
send_request "$sock" "$pane" "$(request_json stale "$pane" "$ROOT/docs/notes.md")"
cli tmux-mirror --socket-path "$sock" --no-focus attach "$S" >/dev/null 2>&1
ws="$(wait_workspace "$S")"
info "workspace $ws, pane $pane, selected $(row_field "$S" selected)"
sleep 3
expect "the value left before the attach opened nothing" count_is "$S" 0
expect "and got no reply" [ -z "$(reply_of "$sock" "$pane")" ]
expect "a new request is answered within 10 seconds" ask "$sock" "$pane" m1 "$ROOT/docs/notes.md"
expect "the reply says ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "one Markdown tab opened beside the window tabs" wait_until 5 count_is "$S" 1
expect "surface.list lists it (F111)" wait_until 5 listed_is "$ws" 1

check M2 "a path with spaces, quotes and non-ASCII text"
expect "it is answered" ask "$sock" "$pane" m2 "$SPECIAL"
expect "ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "a second tab opened beside the window tabs" wait_until 5 count_is "$S" 2
expect "surface.list lists both (F111)" wait_until 5 listed_is "$ws" 2

check M3 "a missing file and a directory"
expect "a missing file is answered" ask "$sock" "$pane" m3 "$ROOT/docs/missing.md"
expect "with ok false" [ "$(reply_field "$sock" "$pane" ok)" = false ]
info "message: $(reply_field "$sock" "$pane" message)"
expect "naming the file" bash -c 'case "$1" in *missing.md*) exit 0 ;; *) exit 1 ;; esac' _ "$(reply_field "$sock" "$pane" message)"
expect "a directory is answered" ask "$sock" "$pane" m3b "$ROOT/docs"
expect "with ok false" [ "$(reply_field "$sock" "$pane" ok)" = false ]
expect "no tab opened for either" count_is "$S" 2

check M4 "malformed, oversized and over-long values are ignored, and the next request works"
send_request "$sock" "$pane" '{not json'
expect "malformed JSON gets no reply" no_reply_within "$sock" bad 2
send_request "$sock" "$pane" "$(python3 -I -c 'import sys; print("{\"id\":\"big\",\"pane\":\"" + sys.argv[1] + "\",\"verb\":\"markdown.open\",\"path\":\"/" + "a" * 65536 + "\"}")' "$pane")"
expect "a 64 KB value gets no reply" no_reply_within "$sock" big 2
# F107: over the control stream's 1 MiB line limit. The mirror must drop it, not reconnect.
send_request "$sock" "$pane" "$(python3 -I -c 'print("x" * 1100000)')"
expect "a 1.1 MB value gets no reply" no_reply_within "$sock" huge 3
expect "the next good request is answered" ask "$sock" "$pane" m4 "$ROOT/docs/m4.md"
expect "ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "a third tab opened" wait_until 5 count_is "$S" 3

check M5 "a repeated id is not a new request"
send_request "$sock" "$pane" "$(request_json m4 "$pane" "$ROOT/docs/m4.md")"
sleep 3
expect "no tab opened" count_is "$S" 3

check M6 "a request from a pane in another window"
t "$sock" new-window -d -t "=$S:" -c "$ROOT"
pane2="$(t "$sock" display -p -t "=$S:1" '#{pane_id}')"
sleep 2
expect "it is answered" ask "$sock" "$pane2" m6 "$ROOT/docs/m6.md"
expect "ok" [ "$(reply_field "$sock" "$pane2" ok)" = true ]
expect "the tab opened in the same mirror workspace" wait_until 5 count_is "$S" 4

check M7 "a global value is taken once, by the pane it names (F108)"
# A pane's own value hides the global one, and the command clears its own after the reply.
t "$sock" set-option -pu -t "$pane" @cmux_request
t "$sock" set-option -pu -t "$pane2" @cmux_request
sleep 1
t "$sock" set-option -g @cmux_request "$(request_json g1 "$pane2" "$ROOT/docs/g1.md")"
expect "it is answered" wait_reply "$sock" g1 10
expect "by the pane it names" [ "$(reply_field "$sock" "$pane2" id)" = g1 ]
sleep 2
expect "exactly one tab opened" count_is "$S" 5
t "$sock" set-option -gu @cmux_request
send_request "$sock" "$pane" "$(request_json wrong "%999" "$ROOT/docs/notes.md")"
expect "a request naming another pane gets no reply" no_reply_within "$sock" wrong 3
expect "and opens nothing" count_is "$S" 5

check M8 "a request from the selected workspace"
cli rpc workspace.select "{\"workspace_id\":\"$ws\"}" >/dev/null 2>&1
sleep 1
expect "it is answered" ask "$sock" "$pane" m8 "$ROOT/docs/m8.md"
expect "a tab opened beside the window tabs" wait_until 5 count_is "$S" 6


# ---------------------------------------------------------------------------
# Step 3: the command itself (Q-V1, Q-V2). The real CLI runs with the pane's TMUX and
# TMUX_PANE, as it would in the pane; the helper's `cmux` runs in real mirror panes.
SLUG="$(printf '%s' "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
CLI_BIN="${CMUX_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/cmux-$SLUG}/Build/Products/Debug/cmux DEV $SLUG.app/Contents/Resources/bin/cmux"
APP_SOCK="/tmp/cmux-debug-$SLUG.sock"
SERVER_PID="$(t "$sock" display -p '#{pid}')"
for n in c1 c2 c3 c5 shim1 shim2; do printf '# %s\n' "$n" > "$ROOT/docs/$n.md"; done
printf '# C2\n' > "$ROOT/docs/dir with space/c2 café.md"
# other_workspace: a workspace of the app that is not the mirror (A1's "another real workspace").
OTHER="$(cli rpc workspace.list '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for w in d.get("workspaces", []):
    if str(w.get("id")) != sys.argv[1]:
        print(w.get("id")); break' "$ws")"
info "other workspace: $OTHER"
# in_pane <dir> <out-prefix> <args...>: runs the real CLI as a shell in the mirror pane would, with
# the stale ids of another workspace (A1). Writes <prefix>.out, <prefix>.err and <prefix>.rc.
in_pane() {
  local dir="$1" out="$2"; shift 2
  ( cd "$dir" && env TMUX="$sock,$SERVER_PID,0" TMUX_PANE="$pane" CMUX_SOCKET_PATH="$APP_SOCK" \
      CMUX_WORKSPACE_ID="$OTHER" CMUX_SURFACE_ID="00000000-0000-0000-0000-000000000001" \
      "$CLI_BIN" "$@" > "$out.out" 2> "$out.err"; echo $? > "$out.rc" )
}
rc_is() { [ "$(cat "$1.rc" 2>/dev/null)" = "$2" ]; }
starts_with() { case "$(cat "$1")" in "$2"*) return 0 ;; *) return 1 ;; esac; }
contains() { grep -qF -- "$2" "$1"; }
option_unset() { [ -z "$(t "$sock" show-options -pqv -t "$1" "$2" 2>/dev/null)" ]; }
# socket_answered <prefix>: the regular socket path handled the command: its output names a
# surface, or it failed with a socket error code. The pane path prints "OK Opened" instead.
socket_answered() { cat "$1.out" "$1.err" | grep -qE "surface=|_error|not_found"; }

check C1 "the real CLI in a mirror pane opens in the mirror, whatever ids the shell carries (T1, A1)"
expect "another workspace exists" [ -n "$OTHER" ]
other_before="$(listed_count "$OTHER")"
before="$(tab_count "$S")"
in_pane "$ROOT/docs" "$ROOT/c1" markdown open c1.md
info "out: $(cat "$ROOT/c1.out") err: $(cat "$ROOT/c1.err")"
expect "exit 0" rc_is "$ROOT/c1" 0
expect "prints OK" starts_with "$ROOT/c1.out" "OK"
expect "one more tab beside the mirror's window tabs" wait_until 5 count_is "$S" $((before + 1))
expect "the other workspace is unchanged" [ "$(listed_count "$OTHER")" = "$other_before" ]

check C5 "both options are cleared afterwards (T7, R8)"
expect "@cmux_request is unset" option_unset "$pane" @cmux_request
expect "@cmux_reply is unset" option_unset "$pane" @cmux_reply

check C2 "a relative path with spaces and non-ASCII text, and the shorthand (T3, R4)"
before="$(tab_count "$S")"
in_pane "$ROOT/docs/dir with space" "$ROOT/c2" markdown "c2 café.md"
info "out: $(cat "$ROOT/c2.out") err: $(cat "$ROOT/c2.err")"
expect "exit 0" rc_is "$ROOT/c2" 0
expect "one more tab" wait_until 5 count_is "$S" $((before + 1))
expect "the viewer shows that file" bash -c 'printf "%s\n" "$1" | grep -qF "c2 caf"' _ "$(row_field "$S" markdownPanelPaths)"

check C3 "a missing file prints the error and exits 1 (T4)"
before="$(tab_count "$S")"
in_pane "$ROOT/docs" "$ROOT/c3" markdown open missing-c3.md
info "err: $(cat "$ROOT/c3.err")"
expect "exit 1" rc_is "$ROOT/c3" 1
expect "the error names the file" contains "$ROOT/c3.err" "missing-c3.md"
expect "no tab opened" count_is "$S" "$before"

check C4 "a hostile name opens nothing and runs nothing (T9)"
HOSTILE='$(touch pwned-c4); `touch pwned-c4b` ; touch pwned-c4c'
in_pane "$ROOT/docs" "$ROOT/c4" markdown open "$HOSTILE"
expect "exit 1 (no such file)" rc_is "$ROOT/c4" 1
expect "nothing ran" bash -c '! ls "$1"/pwned-c4* >/dev/null 2>&1 && ! ls "$2"/pwned-c4* >/dev/null 2>&1' _ "$ROOT/docs" "$HOME"
expect "no tab opened" count_is "$S" "$before"

check C6 "--surface and --direction are ignored with a notice; --workspace keeps the socket path (T10, R6)"
before="$(tab_count "$S")"
in_pane "$ROOT/docs" "$ROOT/c6" markdown open c5.md --surface surface:1 --direction down
expect "exit 0" rc_is "$ROOT/c6" 0
expect "a notice for --surface" contains "$ROOT/c6.err" "--surface is ignored"
expect "one more tab in the mirror" wait_until 5 count_is "$S" $((before + 1))
in_pane "$ROOT/docs" "$ROOT/c6b" markdown open c5.md --workspace "$OTHER"
info "out: $(cat "$ROOT/c6b.out") err: $(cat "$ROOT/c6b.err")"
expect "--workspace goes to the socket path, which answers itself (OK surface=… or a socket error)" socket_answered "$ROOT/c6b"
expect "and the mirror is unchanged" count_is "$S" $((before + 1))

check C7 "a session no cmux mirrors (T5, R6)"
S7="nomirror$$"
sock7="$(new_server c7 "$S7")"
pane7="$(t "$sock7" display -p -t "=$S7:" '#{pane_id}')"
pid7="$(t "$sock7" display -p '#{pid}')"
# A marker left by a mirror that has since detached: the request is made, nobody answers.
t "$sock7" set-environment -t "=$S7" CMUX_REMOTE_TMUX_MIRROR 1
start=$(date +%s)
( cd "$ROOT/docs" && env TMUX="$sock7,$pid7,0" TMUX_PANE="$pane7" CMUX_SOCKET_PATH="$APP_SOCK" "$CLI_BIN" markdown open c1.md > "$ROOT/c7.out" 2> "$ROOT/c7.err"; echo $? > "$ROOT/c7.rc" )
elapsed=$(( $(date +%s) - start ))
info "err: $(cat "$ROOT/c7.err") after ${elapsed}s"
expect "exit 1" rc_is "$ROOT/c7" 1
expect "within 12 seconds" [ "$elapsed" -le 12 ]
expect "says no cmux app is mirroring the pane" contains "$ROOT/c7.err" "No cmux app is mirroring this pane"
expect "and clears its request" bash -c '[ -z "$("$1" -S "$2" show-options -pqv -t "$3" @cmux_request)" ]' _ "$TMUX_BIN" "$sock7" "$pane7"
# Without the marker the command behaves as before: the socket path and the shell's workspace.
t "$sock7" set-environment -t "=$S7" -u CMUX_REMOTE_TMUX_MIRROR
( cd "$ROOT/docs" && env TMUX="$sock7,$pid7,0" TMUX_PANE="$pane7" CMUX_SOCKET_PATH="$APP_SOCK" CMUX_WORKSPACE_ID="$OTHER" "$CLI_BIN" markdown open c1.md > "$ROOT/c7b.out" 2> "$ROOT/c7b.err"; echo $? > "$ROOT/c7b.rc" )
info "out: $(cat "$ROOT/c7b.out") err: $(cat "$ROOT/c7b.err")"
expect "without a marker the socket path answers, as before" socket_answered "$ROOT/c7b"

check C8 "the helper's cmux in a real mirror pane (T8, Q-V2)"
mkdir -p "$ROOT/fakebin"
printf '#!/bin/sh\necho "next cmux: $*"\n' > "$ROOT/fakebin/cmux"; chmod 755 "$ROOT/fakebin/cmux"
# A window opened after the attach starts through the helper's default-command.
pane8="$(t "$sock" new-window -d -P -F "#{pane_id}" -t "=$S:" -c "$ROOT/docs")"
before="$(tab_count "$S")"
t "$sock" send-keys -t "$pane8" -l "command -v cmux > $ROOT/c8.which; cmux markdown open shim1.md > $ROOT/c8.out 2> $ROOT/c8.err; echo \$? > $ROOT/c8.rc; PATH=\"\$PATH:$ROOT/fakebin\" cmux ping one > $ROOT/c8p.out 2>&1; cmux ping > $ROOT/c8q.out 2>&1; echo \$? > $ROOT/c8q.rc"
t "$sock" send-keys -t "$pane8" Enter
wait_until 20 test -s "$ROOT/c8q.rc"
info "which: $(cat "$ROOT/c8.which" 2>/dev/null) out: $(cat "$ROOT/c8.out" 2>/dev/null) err: $(cat "$ROOT/c8.err" 2>/dev/null)"
expect "cmux in the pane is the helper's" contains "$ROOT/c8.which" "/.local/share/cmux/tmux-agent/"
expect "exit 0" rc_is "$ROOT/c8" 0
expect "prints OK" starts_with "$ROOT/c8.out" "OK"
expect "one more tab beside the window tabs" wait_until 5 count_is "$S" $((before + 1))
expect "other commands go to the next cmux on PATH" contains "$ROOT/c8p.out" "next cmux: ping one"
expect "with no other cmux, other commands exit 127" rc_is "$ROOT/c8q" 127
# A pane of a tmux server no cmux mirrors has no helper cmux.
t "$sock7" send-keys -t "$pane7" -l "command -v cmux > $ROOT/c8n.which; echo done > $ROOT/c8n.rc"
t "$sock7" send-keys -t "$pane7" Enter
wait_until 15 test -s "$ROOT/c8n.rc"
expect "a pane that is not mirrored has no helper cmux" bash -c '! grep -qF "/.local/share/cmux/tmux-agent/" "$1"' _ "$ROOT/c8n.which"

check C9 "a clean detach removes the mirror marker when no other control client remains (F135)"
S9="detach$$"
sock9="$(new_server c9 "$S9")"
pane9="$(t "$sock9" display -p -t "=$S9:" '#{pane_id}')"
pid9="$(t "$sock9" display -p '#{pid}')"
marker9() { t "$sock9" show-environment -t "=$S9" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null; }
cli tmux-mirror --socket-path "$sock9" --no-focus attach "$S9" >/dev/null 2>&1
wait_workspace "$S9" >/dev/null
expect "the attach sets the marker" wait_until 10 bash -c '[ "$("$1" -S "$2" show-environment -t "=$3" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null)" = CMUX_REMOTE_TMUX_MIRROR=1 ]' _ "$TMUX_BIN" "$sock9" "$S9"
# A second control client (another app, say) keeps the marker through this app's detach.
( sleep 600 | "$TMUX_BIN" -S "$sock9" -C attach -t "=$S9" >/dev/null 2>&1 & )
wait_until 10 bash -c '[ "$("$1" -S "$2" list-clients -t "=$3" -F x | wc -l)" -ge 2 ]' _ "$TMUX_BIN" "$sock9" "$S9"
env TMUX="$sock9,$pid9,0" TMUX_PANE="$pane9" CMUX_SOCKET_PATH="$APP_SOCK" "$CLI_BIN" tmux-mirror detach > "$ROOT/c9.out" 2>&1
info "detach: $(cat "$ROOT/c9.out")"
expect "the app's control client leaves" wait_until 15 bash -c '[ "$("$1" -S "$2" list-clients -t "=$3" -F x | wc -l)" -eq 1 ]' _ "$TMUX_BIN" "$sock9" "$S9"
expect "another control client keeps the marker" [ "$(marker9)" = CMUX_REMOTE_TMUX_MIRROR=1 ]
"$TMUX_BIN" -S "$sock9" detach-client -s "=$S9" >/dev/null 2>&1
cli tmux-mirror --socket-path "$sock9" --no-focus attach "$S9" >/dev/null 2>&1
expect "attached again" wait_until 15 bash -c '[ "$("$1" -S "$2" list-clients -t "=$3" -F x | wc -l)" -eq 1 ]' _ "$TMUX_BIN" "$sock9" "$S9"
sleep 2
env TMUX="$sock9,$pid9,0" TMUX_PANE="$pane9" CMUX_SOCKET_PATH="$APP_SOCK" "$CLI_BIN" tmux-mirror detach > "$ROOT/c9b.out" 2>&1
info "detach: $(cat "$ROOT/c9b.out")"
expect "the last control client leaves" wait_until 15 bash -c '[ "$("$1" -S "$2" list-clients -t "=$3" -F x | wc -l)" -eq 0 ]' _ "$TMUX_BIN" "$sock9" "$S9"
expect "and the marker is gone" wait_until 5 bash -c '[ -z "$("$1" -S "$2" show-environment -t "=$3" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null)" ]' _ "$TMUX_BIN" "$sock9" "$S9"
"$TMUX_BIN" -S "$sock9" kill-server >/dev/null 2>&1

check C11 "another app's control client on another session keeps the marker through this app's detach (F142)"
S11="two$$"
sock11="$(new_server c11 "$S11")"
t "$sock11" new-session -d -s "other$$"
pane11="$(t "$sock11" display -p -t "=$S11:" '#{pane_id}')"
pid11="$(t "$sock11" display -p '#{pid}')"
marker11() { t "$sock11" show-environment -t "=$S11" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null; }
cli tmux-mirror --socket-path "$sock11" --no-focus attach "$S11" >/dev/null 2>&1
wait_workspace "$S11" >/dev/null
expect "the attach sets the marker" wait_until 10 bash -c '[ "$("$1" -S "$2" show-environment -t "=$3" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null)" = CMUX_REMOTE_TMUX_MIRROR=1 ]' _ "$TMUX_BIN" "$sock11" "$S11"
# The second app, as the multiplexer has it: a control client on a session of its own.
( sleep 600 | "$TMUX_BIN" -S "$sock11" -C attach -t "=other$$" >/dev/null 2>&1 & )
wait_until 10 bash -c '"$1" -S "$2" list-clients -t "=other$3" -F x | grep -q x' _ "$TMUX_BIN" "$sock11" "$$"
env TMUX="$sock11,$pid11,0" TMUX_PANE="$pane11" CMUX_SOCKET_PATH="$APP_SOCK" "$CLI_BIN" tmux-mirror detach > "$ROOT/c11.out" 2>&1
expect "this app's client leaves the session" wait_until 15 bash -c '[ "$("$1" -S "$2" list-clients -t "=$3" -F x | wc -l)" -eq 0 ]' _ "$TMUX_BIN" "$sock11" "$S11"
sleep 1
expect "the other app keeps the marker" [ "$(marker11)" = CMUX_REMOTE_TMUX_MIRROR=1 ]
"$TMUX_BIN" -S "$sock11" kill-server >/dev/null 2>&1

# ---------------------------------------------------------------------------
# Step 4: focus (Q-V4), reuse (Q-V5) and the app used last (Q-V3).
# ask_focus <sock> <pane> <id> <path>: like ask, with "focus": true.
ask_focus() {
  send_request "$1" "$2" "$(python3 -I -c 'import json, sys; print(json.dumps({"id": sys.argv[1], "pane": sys.argv[2], "verb": "markdown.open", "path": sys.argv[3], "focus": True}, ensure_ascii=False))' "$3" "$2" "$4")"
  wait_reply "$1" "$3" 10 && [ "$(reply_field "$1" "$2" id)" = "$3" ]
}
# focused_markdown <workspace id>: 1 when the workspace's focused surface is a Markdown viewer.
focused_markdown() {
  cli rpc surface.list "{\"workspace_id\":\"$1\"}" 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
print(sum(1 for s in d.get("surfaces", []) if str(s.get("type", "")) == "markdown" and s.get("focused") is True))'
}
focused_is() { [ "$(focused_markdown "$1")" = "$2" ]; }
# A terminal surface of the mirror workspace, for typing through the app.
mirror_terminal() {
  cli rpc surface.list "{\"workspace_id\":\"$1\"}" 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for s in d.get("surfaces", []):
    if str(s.get("type", "")) == "terminal":
        print(s.get("id")); break'
}
printf '# D2\n' > "$ROOT/docs/d2.md"
printf '# D2 focus\n' > "$ROOT/docs/d2f.md"
cli rpc workspace.select "{\"workspace_id\":\"$ws\"}" >/dev/null 2>&1
TERM_SURF="$(mirror_terminal "$ws")"
cli rpc surface.focus "{\"surface_id\":\"$TERM_SURF\"}" >/dev/null 2>&1
# Type once through the app, so this app holds the mark for D2 and D3.
cli send --surface "$TERM_SURF" " " >/dev/null 2>&1
sleep 2

check D2 "a request's tab opens without focus unless --focus true (T6, Q-V4)"
info "terminal surface $TERM_SURF"
before="$(tab_count "$S")"
expect "a request without --focus is answered" ask "$sock" "$pane" d2a "$ROOT/docs/d2.md"
expect "its tab opened" wait_until 5 count_is "$S" $((before + 1))
sleep 1
expect "focus stayed off the viewer" focused_is "$ws" 0
expect "a request with --focus true is answered" ask_focus "$sock" "$pane" d2b "$ROOT/docs/d2f.md"
expect "its tab opened" wait_until 5 count_is "$S" $((before + 2))
expect "and took focus" wait_until 5 focused_is "$ws" 1

check D3 "a file already open reuses its tab (Q-V5)"
cli rpc surface.focus "{\"surface_id\":\"$TERM_SURF\"}" >/dev/null 2>&1
count="$(tab_count "$S")"
printf '# D2 changed\n' > "$ROOT/docs/d2.md"
expect "the repeat request is answered" ask "$sock" "$pane" d3a "$ROOT/docs/d2.md"
sleep 1
expect "no new tab" count_is "$S" "$count"
expect "focus stayed off the viewer" focused_is "$ws" 0
expect "with --focus true the open tab comes forward" ask_focus "$sock" "$pane" d3b "$ROOT/docs/d2.md"
expect "still no new tab" count_is "$S" "$count"
expect "and it has focus" wait_until 5 focused_is "$ws" 1

# mirror_events: the local mirror's recent connection events about the mark and requests.
mirror_events() {
  cli rpc remote.tmux.state "{\"transport\":\"local\",\"socket_path\":\"$sock\",\"session\":\"$S\"}" 2>/dev/null | python3 -I -c '
import json, sys
try:
    d = json.load(sys.stdin); d = d.get("result", d)
    print("\n".join(e for e in d.get("recent_events", []) if "last-client" in e or "pane-request" in e))
except Exception:
    pass'
}
# last_mark_seen: what the app last heard about the mark ("this app", "another app" or "none").
last_mark_seen() { mirror_events | grep '^last-client ' | tail -1 | sed 's/^last-client //'; }
mark_seen_is() { [ "$(last_mark_seen)" = "$1" ]; }
check D1 "the app typed in last opens the file; another app's mark makes this one wait (T10, A2, Q-V3)"
mark() { t "$sock" show-options -gqv @cmux_last_client 2>/dev/null; }
printf '# D1\n' > "$ROOT/docs/d1.md"
info "mark after typing through the app: $(mark)"
expect "typing through the app set a mark" [ -n "$(mark)" ]
expect "and the mark is not another app's" [ "$(mark)" != other ]
# Another app (simulated) is used last: this app waits for it, then answers when nobody has.
t "$sock" set-option -g @cmux_last_client other
t "$sock" set-option -pu -t "$pane" @cmux_reply >/dev/null 2>&1
expect "the app hears that another app was used last" wait_until 10 mark_seen_is "another app"
count="$(tab_count "$S")"
info "mark before the request: $(mark)"
# The waiter starts before the request, so the time to the reply is measured from the request.
d1value="$(request_json d1a "$pane" "$ROOT/docs/d1.md")"
"$TMUX_BIN" -S "$sock" wait-for cmux-req-d1a >/dev/null 2>&1 &
d1waiter=$!
d1start=$(date +%s)
send_request "$sock" "$pane" "$d1value"
i=0
while kill -0 "$d1waiter" 2>/dev/null && [ "$i" -lt 120 ]; do sleep 0.1; i=$((i + 1)); done
d1elapsed=$(( $(date +%s) - d1start ))
if kill -0 "$d1waiter" 2>/dev/null; then kill "$d1waiter" 2>/dev/null; d1answered=no; else d1answered=yes; fi
wait "$d1waiter" 2>/dev/null
info "answered: $d1answered after ${d1elapsed}s"
expect "answered once the grace has passed and nobody answered" [ "$d1answered" = yes ]
expect "and not before the grace (3 seconds)" [ "$d1elapsed" -ge 2 ]
info "mirror events: $(mirror_events | tail -4 | tr '\n' '|')"
expect "one tab opened" wait_until 5 count_is "$S" $((count + 1))
# The other app answers within the grace (simulated by a reply): this app opens nothing.
t "$sock" set-option -pu -t "$pane" @cmux_reply >/dev/null 2>&1
count="$(tab_count "$S")"
send_request "$sock" "$pane" "$(request_json d1b "$pane" "$ROOT/docs/d2f.md")"
sleep 1
t "$sock" set-option -p -t "$pane" @cmux_reply '{"id":"d1b","ok":true,"message":"other app"}'
sleep 5
expect "an answer from the other app keeps this app from opening the file" count_is "$S" "$count"
expect "and this app did not overwrite the reply" [ "$(reply_field "$sock" "$pane" message)" = "other app" ]
t "$sock" set-option -pu -t "$pane" @cmux_request >/dev/null 2>&1
t "$sock" set-option -pu -t "$pane" @cmux_reply >/dev/null 2>&1
# Typing through this app takes the mark back, and a request is answered at once.
cli send --surface "$TERM_SURF" " " >/dev/null 2>&1
expect "typing takes the mark back" wait_until 5 bash -c '[ "$("$1" -S "$2" show-options -gqv @cmux_last_client)" != other ]' _ "$TMUX_BIN" "$sock"
sleep 2
expect "a request is answered well inside the grace" ask "$sock" "$pane" d1c "$ROOT/docs/d1.md" 2

# ---------------------------------------------------------------------------
# Step 5: floods, and nothing left behind (R8; T7, A5).
check F1 "100 requests in one second from one pane (A5)"
printf '# F1\n' > "$ROOT/docs/f1.md"
t "$sock" set-option -pu -t "$pane" @cmux_reply >/dev/null 2>&1
count="$(tab_count "$S")"
i=1
while [ "$i" -le 100 ]; do send_request "$sock" "$pane" "$(request_json "flood$i" "$pane" "$ROOT/docs/f1.md")"; i=$((i + 1)); done
expect "the last request is answered" wait_reply "$sock" flood100 10
expect "the app still answers its socket" bash -c 'CMUX_QUIET=1 CMUX_TAG="$1" "$2/scripts/cmux-debug-cli.sh" ping >/dev/null 2>&1' _ "$TAG" "$REPO_ROOT"
expect "at most one new tab (the requests name one file)" bash -c '[ "$1" -le "$2" ]' _ "$(tab_count "$S")" $((count + 1))
t "$sock" set-option -pu -t "$pane" @cmux_request >/dev/null 2>&1
t "$sock" set-option -pu -t "$pane" @cmux_reply >/dev/null 2>&1

check F2 "ten panes run the command at once (A5)"
count="$(tab_count "$S")"
panes=""
i=1
while [ "$i" -le 10 ]; do
  printf '# F2 %s\n' "$i" > "$ROOT/docs/f2-$i.md"
  panes="$panes $(t "$sock" new-window -d -P -F '#{pane_id}' -t "=$S:" -c "$ROOT/docs")"
  i=$((i + 1))
done
sleep 2
i=1
for p in $panes; do
  ( cd "$ROOT/docs" && env TMUX="$sock,$SERVER_PID,0" TMUX_PANE="$p" CMUX_SOCKET_PATH="$APP_SOCK" \
      "$CLI_BIN" markdown open "f2-$i.md" > "$ROOT/f2-$i.out" 2> "$ROOT/f2-$i.err"; echo $? > "$ROOT/f2-$i.rc" ) &
  i=$((i + 1))
done
wait
ok=0; i=1
while [ "$i" -le 10 ]; do rc_is "$ROOT/f2-$i" 0 && ok=$((ok + 1)); i=$((i + 1)); done
info "commands that printed OK: $ok of 10; first error: $(cat "$ROOT"/f2-*.err 2>/dev/null | head -1)"
expect "every command exits 0" [ "$ok" = 10 ]
expect "ten new tabs" wait_until 10 count_is "$S" $((count + 10))

check T7 "the commands left no request or reply in their panes (R8)"
left=0; for p in $panes; do [ -n "$(t "$sock" display -p -t "$p" '#{@cmux_request}#{@cmux_reply}')" ] && left=$((left + 1)); done
info "panes with a value left: $left"
expect "every pane is clean" [ "$left" = 0 ]
# ---------------------------------------------------------------------------
# ssh: the VM's own sshd on localhost, which the loopback link tests also use. ssh-tmux mirrors
# the default tmux server of the remote user, so the session gets a name unique to this run
# and only that session is removed afterwards.
if ssh -o BatchMode=yes -o ConnectTimeout=5 localhost true >/dev/null 2>&1; then
  check S1 "an ssh mirror fetches a read-only copy, beside the window tabs, while not selected (F109)"
  R="sshmd$$"
  "$TMUX_BIN" -f /dev/null new-session -d -s "$R" -x 160 -y 48 -c "$ROOT"
  trap 'cleanup; "$TMUX_BIN" kill-session -t "=$R" >/dev/null 2>&1' EXIT
  DEFSOCK="$("$TMUX_BIN" display -p -t "=$R:" '#{socket_path}')"
  rpane="$("$TMUX_BIN" display -p -t "=$R:" '#{pane_id}')"
  cli ssh-tmux localhost --no-focus >/dev/null 2>&1 &
  rws="$(wait_workspace "$R")"
  info "ssh workspace $rws, pane $rpane, server $DEFSOCK"
  # Make sure another workspace is the selected one.
  cli rpc workspace.select "{\"workspace_id\":\"$ws\"}" >/dev/null 2>&1
  sleep 3
  expect "the ssh mirror is not selected" [ "$(row_field "$R" selected)" = False ]
  expect "a request is answered" ask "$DEFSOCK" "$rpane" s1 "$ROOT/docs/notes.md" 15
  expect "ok, fetching" bash -c 'case "$1" in Fetching*) exit 0 ;; *) exit 1 ;; esac' _ "$(reply_field "$DEFSOCK" "$rpane" message)"
  expect "a tab opened beside the window tabs, although not selected" wait_until 20 count_is "$R" 1
  copy="$(row_field "$R" markdownPanelPaths | head -1)"
  info "viewer path: $copy"
  expect "it shows a copy, not this Mac's file at the same path (A10)" bash -c '[ -n "$1" ] && [ "$1" != "$2" ]' _ "$copy" "$ROOT/docs/notes.md"
  expect "the copy is read-only" bash -c '[ -f "$1" ] && [ ! -w "$1" ]' _ "$copy"

  check S2 "a remote file over 5 MB is refused"
  python3 -I -c 'import sys; open(sys.argv[1], "w").write("# big\n" + "x" * (5 * 1024 * 1024 + 10))' "$ROOT/docs/big.md"
  expect "the request is answered" ask "$DEFSOCK" "$rpane" s2 "$ROOT/docs/big.md" 15
  sleep 8
  expect "no tab opened" count_is "$R" 1

  check S3 "the helper's cmux in an ssh mirror pane fetches the remote file (T2, Q-V2)"
  before="$(tab_count "$R")"
  spane="$("$TMUX_BIN" new-window -d -P -F '#{pane_id}' -t "=$R:" -c "$ROOT/docs")"
  "$TMUX_BIN" send-keys -t "$spane" -l "cmux markdown open shim2.md > $ROOT/s3.out 2> $ROOT/s3.err; echo \$? > $ROOT/s3.rc"
  "$TMUX_BIN" send-keys -t "$spane" Enter
  wait_until 25 test -s "$ROOT/s3.rc"
  info "out: $(cat "$ROOT/s3.out" 2>/dev/null) err: $(cat "$ROOT/s3.err" 2>/dev/null)"
  expect "exit 0" rc_is "$ROOT/s3" 0
  expect "prints OK, fetching" starts_with "$ROOT/s3.out" "OK Fetching"
  expect "one more tab beside the window tabs" wait_until 20 count_is "$R" $((before + 1))

  check A7 "the ssh stream drops while a request waits: answered at most once (A7)"
  printf '# A7\n' > "$ROOT/docs/a7.md"
  "$TMUX_BIN" set-option -pu -t "$rpane" @cmux_reply >/dev/null 2>&1
  cpid="$("$TMUX_BIN" list-clients -t "=$R" -F '#{client_control_mode} #{client_pid}' | awk '$1 == 1 { print $2; exit }')"
  info "control client pid $cpid"
  kill -9 "$cpid" 2>/dev/null
  send_request "$DEFSOCK" "$rpane" "$(request_json a7 "$rpane" "$ROOT/docs/a7.md")"
  expect "the mirror reconnects" wait_until 30 bash -c '"$1" list-clients -t "=$2" -F "#{client_control_mode}" | grep -q 1' _ "$TMUX_BIN" "$R"
  if wait_reply "$DEFSOCK" a7 12; then info "the request was answered after the reconnect"; else info "the request timed out"; fi
  expect "it is not answered a second time" no_reply_within "$DEFSOCK" a7 5
  "$TMUX_BIN" set-option -pu -t "$rpane" @cmux_request >/dev/null 2>&1
  expect "a request after the reconnect is answered" ask "$DEFSOCK" "$rpane" a7b "$ROOT/docs/a7.md" 15
else
  check S1 "ssh mirror"
  info "ssh localhost does not log in with a key in this VM; ssh checks skipped"
  fail "ssh checks could not run"
fi

"$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1

# Last, because it switches the app to the beta multiplexer.
check C10 "with the multiplexer, another client detaching keeps the marker; cmux's detach removes it (F140)"
TAG_BUNDLE="$(printf '%s' "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/./g; s/^\.+//; s/\.+$//')"
defaults write "com.cmuxterm.app.debug.$TAG_BUNDLE" remoteTmux.multiplexer.beta.enabled -bool true
S10="mux$$"
sock10="$(new_server c10 "$S10")"
pane10="$(t "$sock10" display -p -t "=$S10:" '#{pane_id}')"
pid10="$(t "$sock10" display -p '#{pid}')"
marker10() { t "$sock10" show-environment -t "=$S10" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null; }
cli tmux-mirror --socket-path "$sock10" --no-focus attach "$S10" >/dev/null 2>&1
wait_workspace "$S10" >/dev/null
expect "the attach sets the marker" wait_until 10 bash -c '[ "$("$1" -S "$2" show-environment -t "=$3" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null)" = CMUX_REMOTE_TMUX_MIRROR=1 ]' _ "$TMUX_BIN" "$sock10" "$S10"
info "clients: $(t "$sock10" list-clients -F '#{session_name}/#{client_control_mode}' | tr '\n' ' ')"
# A plain terminal client on the mirrored session comes and goes.
( sleep 20 | script -q /dev/null "$TMUX_BIN" -S "$sock10" attach -t "=$S10" >/dev/null 2>&1 & )
expect "a plain client attached" wait_until 10 bash -c '"$1" -S "$2" list-clients -t "=$3" -F "#{client_control_mode}" | grep -qx 0' _ "$TMUX_BIN" "$sock10" "$S10"
t "$sock10" list-clients -t "=$S10" -F '#{client_name} #{client_control_mode}' | awk '$2 == 0 { print $1 }' | while read -r c; do t "$sock10" detach-client -t "$c"; done
expect "the plain client left" wait_until 10 bash -c '! "$1" -S "$2" list-clients -t "=$3" -F "#{client_control_mode}" | grep -qx 0' _ "$TMUX_BIN" "$sock10" "$S10"
sleep 1
expect "the marker stays while cmux mirrors the session" [ "$(marker10)" = CMUX_REMOTE_TMUX_MIRROR=1 ]
env TMUX="$sock10,$pid10,0" TMUX_PANE="$pane10" CMUX_SOCKET_PATH="$APP_SOCK" "$CLI_BIN" tmux-mirror detach > "$ROOT/c10.out" 2>&1
info "detach: $(cat "$ROOT/c10.out")"
expect "cmux's client leaves the server" wait_until 15 bash -c '! "$1" -S "$2" list-clients -F "#{client_control_mode}" | grep -qx 1' _ "$TMUX_BIN" "$sock10"
expect "and the marker is gone" wait_until 5 bash -c '[ -z "$("$1" -S "$2" show-environment -t "=$3" CMUX_REMOTE_TMUX_MIRROR 2>/dev/null)" ]' _ "$TMUX_BIN" "$sock10" "$S10"
"$TMUX_BIN" -S "$sock10" kill-server >/dev/null 2>&1
defaults write "com.cmuxterm.app.debug.$TAG_BUNDLE" remoteTmux.multiplexer.beta.enabled -bool false

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
