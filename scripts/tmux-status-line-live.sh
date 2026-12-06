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
        if isinstance(v, list) and all(isinstance(r, str) for r in v):
            print(" ".join(v))
        elif isinstance(v, list):
            print(";".join("%s|%s|%s" % (r.get("text", ""), r.get("fg", ""), r.get("bg", "")) for r in v))
        elif isinstance(v, bool):
            print("true" if v else "false")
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

check T13 "a line too long for the sidebar wraps to two lines, at most (owner decision (b))"
# At the default sidebar width. A short line first, for the one-line row height.
t "$sock" set -g status-left-length 500
t "$sock" set -g status-right-length 500
t "$sock" set -g status-left 'S'
t "$sock" set -g status-right 'R'
wait_until 10 status_is work rowStatusLines 1
short_row="$(status work rowHeight)"
info "short line: $(status work rowStatusLines) line(s), status width $(status work rowStatusWidth), row height $short_row"
expect "a short line is one line" status_is work rowStatusLines 1
# A line like the owner's: powerline segments, the host name and the date.
long_left="#[fg=colour231,bg=colour31] petit #[fg=colour31,bg=colour236]$(printf '\356\202\260')#[fg=colour250] ~/src/cmux $(printf '\356\202\261') tl/dogfood "
long_right="#[fg=colour236]$(printf '\356\202\262')#[fg=colour250,bg=colour236] 17:59 $(printf '\356\202\263') Sat 2026-12-05 "
t "$sock" set -g status-left "$long_left"
t "$sock" set -g status-right "$long_right"
expect "the row has the long line" wait_until 10 status_has work right "2026-12-05"
wait_until 10 status_is work rowStatusLines 2
info "long line: $(status work rowStatusLines) line(s), one line $(status work rowStatusLineHeight), status height $(status work rowStatusHeight), row height $(status work rowHeight), break $(status work rowStatusLineBreak)"
expect "the long line wraps to two lines" status_is work rowStatusLines 2
expect "it is not cut in the middle" status_is work rowStatusLineBreak wrap
expect "the hover text is the whole line" \
  bash -c '[ "$1" = "$2  $3" ]' _ "$(status work rowStatusToolTip)" "$(status work left)" "$(status work right)"
expect "the row grows by one status line" python3 -I -c '
import sys
short, long, line = (float(v) for v in sys.argv[1:4])
sys.exit(0 if abs((long - short) - line) <= 2 else 1)
' "${short_row:-0}" "$(status work rowHeight)" "$(status work rowStatusLineHeight)"
if [ -n "${STATUS_SHOT_DIR:-}" ]; then
  info "screenshot: $(cli shot --out "$STATUS_SHOT_DIR/status-wrap-default-width.png" 2>&1 | head -c 300)"
fi
# A line far too long for two lines stays at two, cut at the end.
t "$sock" set -g status-left "$(printf 'segment %.0s' $(seq 1 50))"
t "$sock" set -g status-right 'Sat 2026-12-05'
expect "the very long line reaches the row" wait_until 10 status_has work left "segment segment"
wait_until 10 status_is work rowStatusLines 2
info "very long line: $(status work rowStatusLines) line(s), status height $(status work rowStatusHeight)"
expect "a very long line stays at two lines" status_is work rowStatusLines 2
expect "and its hover text is still the whole line" status_has work rowStatusToolTip "Sat 2026-12-05"
if [ -n "${STATUS_SHOT_DIR:-}" ]; then
  info "screenshot: $(cli shot --out "$STATUS_SHOT_DIR/status-wrap-very-long.png" 2>&1 | head -c 300)"
fi
t "$sock" set -g status-left '#[fg=red]L-#{session_name}'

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

# ping_ms: how long the app takes to answer one socket call, in milliseconds.
ping_ms() {
  local start end; start=$(python3 -I -c 'import time; print(int(time.time()*1000))')
  cli ping >/dev/null 2>&1
  end=$(python3 -I -c 'import time; print(int(time.time()*1000))')
  echo $((end - start))
}

check A3 "failing, slow and huge #() output"
t "$sock" set -g status-left ''
t "$sock" set -g status-right '#(exit 3)F'
expect "a failing command leaves tmux's text" wait_until 10 status_is renamed right "F"
# Half a megabyte: the control stream refuses lines over 1 MiB (F97). tmux takes only
# complete lines from a #() command, so the output ends with a newline.
printf '#!/bin/sh\nhead -c 524288 /dev/zero | tr "\\\\000" x\necho\n' > "$ROOT/big.sh"; chmod 755 "$ROOT/big.sh"
t "$sock" set -g status-right "#($ROOT/big.sh)"
expect "half a megabyte of output reaches the row, cut" wait_until 15 status_has renamed right "xxxxxxxx"
info "app answers in $(ping_ms) ms with a half-megabyte status line"
expect "the app still answers within a second" [ "$(ping_ms)" -lt 1000 ]

# F97 and F105: a status line over the control stream's 1 MiB line limit, once as plain text
# and once as nothing but style markup. cmux drops that one message: the row keeps its previous
# text, the mirror does not reconnect (a reconnect would clear the row), and the next update
# arrives. tmux takes only complete lines from a #() command, so each output ends with a newline.
printf '#!/bin/sh\nhead -c 1100000 /dev/zero | tr "\\\\000" x\necho\n' > "$ROOT/huge.sh"; chmod 755 "$ROOT/huge.sh"
printf '#!/bin/sh\ni=0\nwhile [ $i -lt 200 ]; do printf "#[fg=red]#[fg=blue]#[bold]#[nobold]#[fg=colour33]#[bg=#002b36]#[none]#[default]%%.0s" 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80; i=$((i+1)); done\necho\n' > "$ROOT/markup.sh"; chmod 755 "$ROOT/markup.sh"
info "huge.sh prints $("$ROOT/huge.sh" | wc -c | tr -d ' ') bytes, markup.sh prints $("$ROOT/markup.sh" | wc -c | tr -d ' ') bytes"
# stays_is <seconds> <session> <field> <value>: the field holds that value the whole time.
stays_is() {
  local limit="$1"; shift
  local i=0
  while [ "$i" -lt $((limit * 5)) ]; do
    status_is "$@" || return 1
    sleep 0.2; i=$((i + 1))
  done
}
for script in huge markup; do
  t "$sock" set -g status-right "before-$script"
  wait_until 10 status_is renamed right "before-$script"
  # Until the command finishes tmux sends "before-..." alone; then the over-long line.
  t "$sock" set -g status-right "before-$script#($ROOT/$script.sh)"
  expect "$script: the row keeps its previous text and the mirror stays connected" stays_is 6 renamed right "before-$script"
  t "$sock" set -g status-right "after-$script"
  expect "$script: the next status update arrives" wait_until 10 status_is renamed right "after-$script"
  t "$sock" set -g status-left "left-$script"
  expect "$script: the other side still updates" wait_until 10 status_is renamed left "left-$script"
done
t "$sock" set -g status-left ''
t "$sock" set -g status-right "#(sleep 30; echo slow)ok"
expect "a 30-second command does not block the rest of the line" wait_until 10 status_is renamed right "ok"

check A4 "a status that changes every second"
t "$sock" set -g status-interval 1
# tmux expands %S itself on every status update; inside #() it would start a new command each second.
t "$sock" set -g status-right "%S"
first="$(status renamed right)"
sleep 4
second="$(status renamed right)"
info "seconds field went from '$first' to '$second'"
expect "the row keeps following a per-second clock" bash -c '[ -n "$2" ] && [ "$2" != "$1" ]' _ "$first" "$second"
expect "the app answers within a second while it does" [ "$(ping_ms)" -lt 1000 ]

check A9 "ten mirrored sessions with five windows each"
sock9="$(new_server a9 s0 s1 s2 s3 s4 s5 s6 s7 s8 s9)"
t "$sock9" set -g status-interval 1
# Sessions on one server share the multiplexer stream, which reads global options only.
t "$sock9" set -g status-right "A9-#{window_index}"
for n in 0 1 2 3 4 5 6 7 8 9; do
  for w in 1 2 3 4; do t "$sock9" new-window -t "=s$n:" -d; done
  mirror "$sock9" --no-focus attach "s$n" >/dev/null 2>&1
done
expect "every session's row shows its status" wait_until 30 status_has s9 right "A9-"
expect "and the first one's too" status_has s0 right "A9-"
info "s0 '$(status s0 right)', s9 '$(status s9 right)', mirrors seen: $(cli rpc debug.tmux.status_line '{}' 2>/dev/null | grep -o '"session":"[^"]*"' | tr '\n' ' ')"
expect "the app answers within a second" [ "$(ping_ms)" -lt 1000 ]
"$TMUX_BIN" -S "$sock9" kill-server >/dev/null 2>&1


check T12 "the prototype sidebar validates"
mkdir -p "$(dirname "$SIDEBAR_FILE")"
cp "$REPO_ROOT/Examples/CustomSidebars/tmux-sessions.swift" "$SIDEBAR_FILE"
out="$(cli sidebar validate tmux-sessions 2>&1)"; rc=$?
info "validate said: $(printf '%s' "$out" | head -c 300)"
expect "cmux sidebar validate accepts tmux-sessions" [ "$rc" -eq 0 ]
# The prototype lists only workspaces whose data has a `tmux` field (A5 renamed the session).
expect "the prototype's data marks the mirror as a tmux session" status_is renamed customSidebarSession renamed

check T6 "one click on a prototype window row of an unselected session selects it and that window"
sock2="$(new_server t6 other)"
t "$sock2" set -g status-right 'other-#{window_index}'
t "$sock2" new-window -t =other: -d
mirror "$sock2" --no-focus attach other >/dev/null 2>&1
o1="$(t "$sock2" display -p -t =other:1 '#{window_id}')"; o1="${o1#@}"
wait_until 10 window_surface_known other "$o1"
cli rpc workspace.select "{\"workspace_id\":\"$(status renamed workspaceId)\"}" >/dev/null 2>&1
expect "the other session starts unselected" wait_until 5 status_is other selected false
# The id the prototype's row passes: workspaces[i].tabs[k].surfaceId from the sidebar data.
tab="$(window_surface other "$o1")"
expect "window 1 has a tab" [ -n "$tab" ]
expect "the prototype's tab ids include window 1's tab" status_has other customSidebarTabSurfaces "${tab:-none}"
cli rpc surface.focus "{\"surface_id\":\"$tab\",\"workspace_id\":\"$(status other workspaceId)\"}" >/dev/null 2>&1
expect "the click selects the other session" wait_until 5 status_is other selected true
expect "and shows its window 1" wait_until 10 status_is other right "other-1"
check T6c "the prototype's window-row click, as the file sends it: workspace.select, then surface.focus (review F147)"
o0="$(t "$sock2" display -p -t =other:0 '#{window_id}')"; o0="${o0#@}"
wait_until 10 window_surface_known other "$o0"
tab0="$(window_surface other "$o0")"
expect "window 0 has a tab" [ -n "$tab0" ]
cli rpc workspace.select "{\"workspace_id\":\"$(status renamed workspaceId)\"}" >/dev/null 2>&1
expect "the other session starts unselected again" wait_until 5 status_is other selected false
# The two commands the window row's button runs, back to back, as the sidebar dispatches them.
other_ws="$(status other workspaceId)"
cli rpc workspace.select "{\"workspace_id\":\"$other_ws\"}" >/dev/null 2>&1
cli rpc surface.focus "{\"surface_id\":\"$tab0\",\"workspace_id\":\"$other_ws\"}" >/dev/null 2>&1
expect "the click selects the other session" wait_until 5 status_is other selected true
expect "and shows window 0, not the tab it last had (window 1)" wait_until 10 status_is other right "other-0"
# Focus restoration after workspace.select would land later; look again after it would have.
sleep 2
expect "two seconds later it still shows window 0" status_is other right "other-0"
# A row whose tab has no id yet: the file's surface.focus then gets an unresolved id and fails;
# workspace.select alone must still bring the session forward.
cli rpc workspace.select "{\"workspace_id\":\"$(status renamed workspaceId)\"}" >/dev/null 2>&1
wait_until 5 status_is other selected false
cli rpc workspace.select "{\"workspace_id\":\"$other_ws\"}" >/dev/null 2>&1
out="$(cli rpc surface.focus "{\"surface_id\":\"t.surfaceId\",\"workspace_id\":\"$other_ws\"}" 2>&1)"
info "surface.focus with an unresolved id said: $(printf '%s' "$out" | head -c 200)"
expect "with no tab id, the click still selects the session" wait_until 5 status_is other selected true
if [ -n "${STATUS_SHOT_DIR:-}" ]; then
  check T6b "a picture of the prototype sidebar, for the reviewer"
  t "$sock2" rename-window -t =other:0 "editor"
  t "$sock2" rename-window -t =other:1 "build"
  info "select said: $(cli sidebar select tmux-sessions 2>&1 | head -c 200)"
  sleep 2
  info "screenshot: $(cli shot --out "$STATUS_SHOT_DIR/tmux-sessions-sidebar.png" 2>&1 | head -c 300)"
fi
"$TMUX_BIN" -S "$sock2" kill-server >/dev/null 2>&1

"$TMUX_BIN" -S "$sock" kill-server >/dev/null 2>&1

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
