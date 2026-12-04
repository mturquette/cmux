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

# request_json <id> <path>: one request value, with the path JSON-escaped.
request_json() {
  python3 -I -c 'import json, sys; print(json.dumps({"id": sys.argv[1], "verb": "markdown.open", "path": sys.argv[2]}, ensure_ascii=False))' "$1" "$2"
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
# ask <sock> <pane> <id> <path> [seconds]: sends a request and waits for its reply.
# The reply must carry this request's id, so a reply left from an earlier request never counts.
ask() {
  send_request "$1" "$2" "$(request_json "$3" "$4")"
  wait_reply "$1" "$3" "${5:-10}" && [ "$(reply_field "$1" "$2" id)" = "$3" ]
}
no_reply_within() { ! wait_reply "$@"; }

workspace_of() {
  cli rpc debug.tmux.status_line '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for row in d.get("workspaces", []):
    if row.get("session") == sys.argv[1]:
        print(row.get("workspaceId", "")); break
' "$1"
}
# markdown_count <workspace id>: how many Markdown viewers the workspace holds, from the debug
# probe's markdownPanelPaths (the workspace's own panels).
markdown_count() {
  cli rpc debug.tmux.status_line '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for r in d.get("workspaces", []):
    if r.get("workspaceId") == sys.argv[1]:
        print(len(r.get("markdownPanelPaths", []))); break
else:
    print(-1)' "$1"
}
count_is() { [ "$(markdown_count "$1")" = "$2" ]; }

# ---------------------------------------------------------------------------
mkdir -p "$ROOT/docs/dir with space"
printf '# Notes\n' > "$ROOT/docs/notes.md"
SPECIAL="$ROOT/docs/dir with space/it's \"q\" café.md"
printf '# Special\n' > "$SPECIAL"

check M1 "a request opens the file beside the window tabs; a value left before the attach does not"
# A session name unique to this run: the app may still show (or restore) mirrors of earlier
# runs, and the workspace lookup goes by session name.
S="md$$"
sock="$(new_server m1 "$S")"
pane="$(t "$sock" display -p -t "=$S:" '#{pane_id}')"
send_request "$sock" "$pane" "$(request_json stale "$ROOT/docs/notes.md")"
cli tmux-mirror --socket-path "$sock" --no-focus attach "$S" >/dev/null 2>&1
ws=""; i=0; while [ -z "$ws" ] && [ "$i" -lt 50 ]; do ws="$(workspace_of "$S")"; sleep 0.2; i=$((i + 1)); done
info "workspace $ws, pane $pane"
# Someone typing the command is in this workspace, so it is the selected one. (Tabs added to an
# unselected mirror workspace only show in its tab list once it is selected.)
cli rpc workspace.select "{\"workspace_id\":\"$ws\"}" >/dev/null 2>&1
sleep 3
expect "the value left before the attach opened nothing" count_is "$ws" 0
expect "and got no reply" [ -z "$(reply_of "$sock" "$pane")" ]
expect "a new request is answered within 10 seconds" ask "$sock" "$pane" m1 "$ROOT/docs/notes.md"
expect "the reply says ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "the reply names the request" [ "$(reply_field "$sock" "$pane" id)" = m1 ]
expect "one Markdown tab opened in the mirror workspace" wait_until 5 count_is "$ws" 1

check M2 "a path with spaces, quotes and non-ASCII text"
expect "it is answered" ask "$sock" "$pane" m2 "$SPECIAL"
expect "ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "a second tab opened" wait_until 5 count_is "$ws" 2

check M3 "a missing file and a directory"
expect "a missing file is answered" ask "$sock" "$pane" m3 "$ROOT/docs/missing.md"
expect "with ok false" [ "$(reply_field "$sock" "$pane" ok)" = false ]
info "message: $(reply_field "$sock" "$pane" message)"
expect "naming the file" bash -c 'case "$1" in *missing.md*) exit 0 ;; *) exit 1 ;; esac' _ "$(reply_field "$sock" "$pane" message)"
expect "a directory is answered" ask "$sock" "$pane" m3b "$ROOT/docs"
expect "with ok false" [ "$(reply_field "$sock" "$pane" ok)" = false ]
expect "no tab opened for either" count_is "$ws" 2

check M4 "malformed and oversized values are ignored, and the next request works"
send_request "$sock" "$pane" '{not json'
expect "malformed JSON gets no reply" no_reply_within "$sock" bad 2
send_request "$sock" "$pane" "$(python3 -I -c 'print("{\"id\":\"big\",\"verb\":\"markdown.open\",\"path\":\"/" + "a" * 65536 + "\"}")')"
expect "a 64 KB value gets no reply" no_reply_within "$sock" big 2
expect "the next good request is answered" ask "$sock" "$pane" m4 "$ROOT/docs/notes.md"
expect "ok" [ "$(reply_field "$sock" "$pane" ok)" = true ]
expect "a third tab opened" wait_until 5 count_is "$ws" 3

check M5 "a repeated id is not a new request"
send_request "$sock" "$pane" "$(request_json m4 "$ROOT/docs/notes.md")"
sleep 3
expect "no tab opened" count_is "$ws" 3

check M6 "a request from a pane in another window"
t "$sock" new-window -d -t "=$S:" -c "$ROOT"
pane2="$(t "$sock" display -p -t "=$S:1" '#{pane_id}')"
sleep 2
expect "it is answered" ask "$sock" "$pane2" m6 "$ROOT/docs/notes.md"
expect "ok" [ "$(reply_field "$sock" "$pane2" ok)" = true ]
expect "the tab opened in the same mirror workspace" wait_until 5 count_is "$ws" 4

"$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
