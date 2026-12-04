#!/bin/bash
# ============================================================================
# Live checks for `@cmux_request`, the pane-option request a command in a tmux
# mirror pane leaves for cmux (BACKLOG 9a, MDOPEN-PLAN.md steps 1 and 2). The
# command's side is played here with plain tmux commands; the CLI comes later.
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
expect "the next good request is answered" ask "$sock" "$pane" m4 "$ROOT/docs/notes.md"
expect "ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "a third tab opened" wait_until 5 count_is "$S" 3

check M5 "a repeated id is not a new request"
send_request "$sock" "$pane" "$(request_json m4 "$pane" "$ROOT/docs/notes.md")"
sleep 3
expect "no tab opened" count_is "$S" 3

check M6 "a request from a pane in another window"
t "$sock" new-window -d -t "=$S:" -c "$ROOT"
pane2="$(t "$sock" display -p -t "=$S:1" '#{pane_id}')"
sleep 2
expect "it is answered" ask "$sock" "$pane2" m6 "$ROOT/docs/notes.md"
expect "ok" [ "$(reply_field "$sock" "$pane2" ok)" = true ]
expect "the tab opened in the same mirror workspace" wait_until 5 count_is "$S" 4

check M7 "a global value is taken once, by the pane it names (F108)"
# A pane's own value hides the global one, and the command clears its own after the reply.
t "$sock" set-option -pu -t "$pane" @cmux_request
t "$sock" set-option -pu -t "$pane2" @cmux_request
sleep 1
t "$sock" set-option -g @cmux_request "$(request_json g1 "$pane2" "$ROOT/docs/notes.md")"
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
expect "it is answered" ask "$sock" "$pane" m8 "$ROOT/docs/notes.md"
expect "a tab opened beside the window tabs" wait_until 5 count_is "$S" 6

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
else
  check S1 "ssh mirror"
  info "ssh localhost does not log in with a key in this VM; ssh checks skipped"
  fail "ssh checks could not run"
fi

"$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
