#!/bin/bash
# ============================================================================
# Live checks for the tmux status line on the session's sidebar row, and for the
# windows-as-workspaces prototype sidebar (BACKLOG 3 and 10, STATUS-PLAN.md).
#
# Talks to a running tagged Debug app only through public surfaces: the tagged
# CLI (`scripts/cmux-debug-cli.sh`), its `rpc` command with the DEBUG-only
# `debug.tmux.status_line` probe, and tmux state on private servers this script
# starts itself with an explicit `-S <socket>`. Nothing here reads or touches a
# tmux server it did not start, and every server it starts is killed on exit.
# The prototype check installs a sidebar file in the test VM's own
# ~/.config/cmux/sidebars and removes it again, so the script runs only in the VM.
#
# Usage: CMUX_TAG=<tag> scripts/tmux-status-line-live.sh
# Optional: TMUX_BIN. Exit status is the number of failed checks.
# Written for /bin/bash 3.2, which is what macOS ships.
# ============================================================================
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unset TMUX TMUX_PANE TMUX_TMPDIR
TMUX_BIN="${TMUX_BIN:-$(command -v tmux || echo /opt/homebrew/bin/tmux)}"
TAG="${CMUX_TAG:?set CMUX_TAG=<tag> of a running tagged Debug app}"

if [ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]; then
  echo "tmux-status-line-live.sh: refusing to run: this Mac is not a virtual machine" >&2
  exit 2
fi
case "$REPO_ROOT/" in
  "$HOME/vmc/"*) ;;
  *) echo "tmux-status-line-live.sh: refusing to run outside the test VM checkout (\$HOME/vmc/)" >&2; exit 2 ;;
esac

ROOT="$(mktemp -d /tmp/cmuxstl.XXXXXX)"
SERVERS="$ROOT/servers"; : > "$SERVERS"
SIDEBAR_FILE="$HOME/.config/cmux/sidebars/tmux-sessions.swift"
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
  rm -f "$SIDEBAR_FILE"
  rm -rf "$ROOT"
}
trap cleanup EXIT

new_socket() {
  local dir="$ROOT/$1"; mkdir -p "$dir"; chmod 700 "$dir"
  printf '%s\n' "$dir/s" >> "$SERVERS"
  printf '%s\n' "$dir/s"
}
# new_server <name> <session...>: a private server with the named sessions.
new_server() {
  local sock; sock="$(new_socket "$1")"; shift
  local first="$1"; shift
  "$TMUX_BIN" -S "$sock" -f /dev/null new-session -d -s "$first" -x 160 -y 48 || return 1
  local s; for s in "$@"; do "$TMUX_BIN" -S "$sock" new-session -d -s "$s"; done
  printf '%s\n' "$sock"
}
t() { local sock="$1"; shift; "$TMUX_BIN" -S "$sock" "$@"; }

cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }
mirror() { local sock="$1"; shift; cli tmux-mirror --socket-path "$sock" "$@"; }

# status <session> <field>: one field of the probe's row for the mirror of <session>.
# Run fields print as "text|fg|bg" per run, joined by ";".
status() {
  cli rpc debug.tmux.status_line '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for row in d.get("workspaces", []):
    if row.get("session") == sys.argv[1]:
        v = row.get(sys.argv[2])
        if isinstance(v, list):
            print(";".join("%s|%s|%s" % (r.get("text", ""), r.get("fg", ""), r.get("bg", "")) for r in v))
        else:
            print("" if v is None else v)
        break
' "$1" "$2"
}
status_is() { [ "$(status "$1" "$2")" = "$3" ]; }
status_has() { case "$(status "$1" "$2")" in *"$3"*) return 0 ;; *) return 1 ;; esac; }

# window_surface <session> <windowId>: the surface id of the cmux tab mirroring that tmux window.
window_surface() {
  cli rpc debug.tmux.status_line '{}' 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for row in d.get("workspaces", []):
    if row.get("session") == sys.argv[1]:
        print(row.get("windowSurfaces", {}).get(sys.argv[2], ""))
        break
' "$1" "$2"
}
window_surface_known() { [ -n "$(window_surface "$1" "$2")" ]; }
# focus_window <session> <windowId>: selects that window's tab in cmux.
focus_window() {
  local surface; surface="$(window_surface "$1" "$2")"
  [ -n "$surface" ] || { info "no tab for @$2"; return 1; }
  local out; out="$(cli rpc surface.focus "{\"surface_id\":\"$surface\"}" 2>&1)" \
    || info "surface.focus failed for $surface: $(printf '%s' "$out" | head -c 300)"
}

# ---------------------------------------------------------------------------
check T1 "status-left and status-right reach the session's row, in tmux's colours"
sock="$(new_server t1 work)"
t "$sock" set -g status-left '#[fg=red]L-#{session_name}'
t "$sock" set -g status-right 'R'
mirror "$sock" --no-focus attach work >/dev/null 2>&1
expect "left is L-work" wait_until 10 status_is work left "L-work"
expect "left is red (tmux colour 1)" status_is work leftRuns "L-work|#cd0000|"
expect "right is R" status_is work right "R"
expect "the custom-sidebar data carries the session" status_is work customSidebarSession work
expect "the custom-sidebar data carries both sides" bash -c '[ "$1" = "L-work" ] && [ "$2" = "R" ]' _ \
  "$(status work customSidebarStatusLeft)" "$(status work customSidebarStatusRight)"

check T9 "a change in tmux reaches the row"
t "$sock" set -g status-right 'X-changed'
expect "right follows within 5 seconds" wait_until 5 status_is work right "X-changed"

check T1b "the row follows the window of the selected tab"
# cmux never follows tmux's own current window, so the tab is selected in cmux, as a click would.
t "$sock" set -g status-right 'win-#{window_index}'
t "$sock" new-window -t =work: -d
w0="$(t "$sock" display -p -t =work:0 '#{window_id}')"; w0="${w0#@}"
w1="$(t "$sock" display -p -t =work:1 '#{window_id}')"; w1="${w1#@}"
wait_until 10 window_surface_known work "$w1"
info "row window id $(status work windowId), right $(status work right), tab of @$w1 $(window_surface work "$w1")"
expect "the row starts on window 0" wait_until 10 status_is work right "win-0"
focus_window work "$w1"
expect "after its tab is selected in cmux, the row shows win-1" wait_until 10 status_is work right "win-1"
t "$sock" select-window -t =work:1
focus_window work "$w0"
expect "after window 0's tab is selected, the row shows win-0, whatever tmux's own window" \
  wait_until 10 status_is work right "win-0"

check T2 "#() output arrives later and fills the row"
t "$sock" set -g status-interval 1
t "$sock" set -g status-right '#(sleep 2; echo late)'
expect "the row shows late once tmux has it" wait_until 15 status_is work right "late"

check A2 "escape sequences and bad markup never reach the row"
t "$sock" set -g status-left "$(printf 'x\033]0;title\007y\033[31mz')"
t "$sock" set -g status-right '#[fg=bogus,bg=#12]plain#[fg='
expect "escapes are dropped" wait_until 5 status_is work left "xyz"
expect "bad markup keeps its text" status_has work right "plain"

check A5 "a renamed session keeps its row"
t "$sock" set -g status-left 'S-#{session_name}'
t "$sock" rename-session -t =work renamed
expect "the row follows the rename" wait_until 10 status_is renamed left "S-renamed"

check T12 "the prototype sidebar validates"
mkdir -p "$(dirname "$SIDEBAR_FILE")"
cp "$REPO_ROOT/Examples/CustomSidebars/tmux-sessions.swift" "$SIDEBAR_FILE"
out="$(cli sidebar validate tmux-sessions 2>&1)"; rc=$?
info "validate said: $(printf '%s' "$out" | head -c 300)"
expect "cmux sidebar validate accepts tmux-sessions" [ "$rc" -eq 0 ]

"$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
