#!/bin/bash
# ============================================================================
# Live checks for `markdown.theme` (BACKLOG 19, THEME-PLAN.md T6, T7, T9, T10).
#
# Talks to a running tagged Debug app only through public surfaces: the tagged
# CLI (`scripts/cmux-debug-cli.sh`), its `rpc` command with the DEBUG-only
# `debug.markdown.style` probe, and cmux.json in the test VM.
# The probe reads the page's computed styles, so each check asserts the colour
# actually drawn. Every fixture lives in a temporary folder removed on exit.
#
# Usage: CMUX_TAG=<tag> scripts/markdown-theme-live.sh
# Exit status is the number of failed checks.
# Written for /bin/bash 3.2, which is what macOS ships.
# ============================================================================
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAG="${CMUX_TAG:?set CMUX_TAG=<tag> of a running tagged Debug app}"
TAG_BUNDLE="$(printf '%s' "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/./g; s/^\.+//; s/\.+$//')"
DOMAIN="com.cmuxterm.app.debug.$TAG_BUNDLE"
ROOT="$(mktemp -d /tmp/cmuxtheme.XXXXXX)"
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

# The theme is set the way a user sets it, in cmux.json, which the app watches. This is
# the test VM's own file; the original is put back on exit.
SETTINGS="$HOME/.config/cmux/cmux.json"
mkdir -p "$(dirname "$SETTINGS")"
[ -e "$SETTINGS" ] && cp -p "$SETTINGS" "$ROOT/cmux.json.orig"

cleanup() {
  if [ -e "$ROOT/cmux.json.orig" ]; then cp -p "$ROOT/cmux.json.orig" "$SETTINGS"; else rm -f "$SETTINGS"; fi
  defaults delete "$DOMAIN" markdown.theme >/dev/null 2>&1
  rm -rf "$ROOT"
}
trap cleanup EXIT

cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }
set_theme() { printf '{ "markdown": { "theme": "%s" } }\n' "$1" > "$SETTINGS"; }
defaults delete "$DOMAIN" markdown.theme >/dev/null 2>&1

# style <path> <field>: one field of the probe's answer for the viewer of <path>.
# Lists print as their items joined by commas.
style() {
  cli rpc debug.markdown.style "{\"path\":\"$1\"}" 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
v = d.get(sys.argv[1])
print(",".join(v) if isinstance(v, list) else ("" if v is None else str(v).lower() if isinstance(v, bool) else v))
' "$2"
}
style_is() { [ "$(style "$1" "$2")" = "$3" ]; }
has_text() { [ -n "$(style "$1" text)" ]; }

fixture() {
  local f="$ROOT/$1.md"
  cat > "$f" <<'EOF'
# Heading

Body text with a [link](https://example.com) and `inline code`.

| a | b |
|---|---|
| 1 | 2 |

> A block quote.

```swift
let answer = 42
```
EOF
  printf '%s\n' "$f"
}

# open_viewer <path>: opens the viewer beside the terminal of a fresh workspace, so the
# split never starts from a pane restored by an earlier run, and waits for its page.
open_viewer() {
  local out ws
  ws="$(cli --json new-workspace --name theme-check --focus true 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
for k in ("workspace_id", "workspace_ref", "id", "ref"):
    if isinstance(d.get(k), str):
        print(d[k]); break
')"
  info "fresh workspace: ${ws:-none}"
  if [ -n "$ws" ]; then
    out="$(cli markdown open "$1" --workspace "$ws" --focus false 2>&1)"
  else
    out="$(cli markdown open "$1" --focus false 2>&1)"
  fi
  if wait_until 15 style_is "$1" found true && wait_until 10 has_text "$1"; then return 0; fi
  info "markdown open said: $(printf '%s' "$out" | head -c 300)"
  info "probe said: $(cli rpc debug.markdown.style "{\"path\":\"$1\"}" 2>&1 | head -c 400)"
  return 1
}

SOLARIZED_LIGHT_BG="rgb(253, 246, 227)"
SOLARIZED_LIGHT_TEXT="rgb(101, 123, 131)"
SOLARIZED_BLUE="rgb(38, 139, 210)"
SOLARIZED_LIGHT_MUTED="rgb(238, 232, 213)"
SOLARIZED_DARK_BG="rgb(0, 43, 54)"

# ---------------------------------------------------------------------------
check T6 "solarized-light draws its own palette over a dark terminal"
set_theme solarized-light
f="$(fixture t6)"
expect "the viewer opens" open_viewer "$f"
info "probe: background $(style "$f" page_background), text $(style "$f" text), link $(style "$f" link), code $(style "$f" code_background), sheets $(style "$f" highlight_sheets), dark $(style "$f" dark)"
expect "the page background is base3" wait_until 5 style_is "$f" page_background "$SOLARIZED_LIGHT_BG"
expect "body text is base00" style_is "$f" text "$SOLARIZED_LIGHT_TEXT"
expect "links are Solarized blue" style_is "$f" link "$SOLARIZED_BLUE"
expect "code blocks sit on base2" style_is "$f" code_background "$SOLARIZED_LIGHT_MUTED"
expect "only the Solarized Light highlight sheet is on" style_is "$f" highlight_sheets hljs-solarized-light
expect "the page is in its light colour scheme" style_is "$f" dark false

check T7 "switching to app while the viewer is open follows the terminal again"
set_theme app
expect "the page turns transparent" wait_until 10 style_is "$f" page_background transparent
dark="$(style "$f" dark)"
info "with app, the page is dark=$dark; sheets $(style "$f" highlight_sheets)"
if [ "$dark" = true ]; then want=hljs-dark; else want=hljs-light; fi
expect "the GitHub highlight sheet for that side is the only one on" style_is "$f" highlight_sheets "$want"

check T9 "an invalid value is reported and leaves the previous theme in place"
# The settings store's rule for every cmux.json key: a malformed value is reported
# and the previous value stays (KeyboardShortcutSettingsFileStore). The same viewer
# is reused throughout.
set_theme solarized-dark
expect "a valid value applies first" wait_until 10 style_is "$f" page_background "$SOLARIZED_DARK_BG"
set_theme solarised
sleep 2
expect "the invalid value leaves Solarized Dark in place" style_is "$f" page_background "$SOLARIZED_DARK_BG"
expect "the page is not left half-themed" style_is "$f" highlight_sheets hljs-solarized-dark

check T10 "ten quick switches end on the last value"
for t in solarized-light dark light solarized-dark app solarized-light dark light app solarized-dark; do
  set_theme "$t"
done
expect "the page ends on Solarized Dark" wait_until 10 style_is "$f" page_background "$SOLARIZED_DARK_BG"
expect "only the Solarized Dark highlight sheet is on" style_is "$f" highlight_sheets hljs-solarized-dark
expect "the page is in its dark colour scheme" style_is "$f" dark true

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
