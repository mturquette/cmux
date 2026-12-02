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

# The theme is set the way a user sets it, in cmux.json, which the app watches. Every cmux
# build on a machine reads the same ~/.config/cmux/cmux.json, so this script runs only in the
# test VM, where vm-check keeps its checkouts under ~/vmc/ (review F63). The machine itself
# must also report that it is a virtual machine (review F83): a path can be recreated on any
# Mac, but kern.hv_vmm_present is 1 only inside a guest such as the Tart VM. Nothing above
# this line touches a file outside $ROOT.
if [ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]; then
  echo "markdown-theme-live.sh: refusing to run: this Mac is not a virtual machine (kern.hv_vmm_present is not 1); it rewrites ~/.config/cmux/cmux.json" >&2
  rm -rf "$ROOT"; exit 2
fi
case "$REPO_ROOT/" in
  "$HOME/vmc/"*) ;;
  *) echo "markdown-theme-live.sh: refusing to run outside the test VM (checkout not under \$HOME/vmc/); it rewrites ~/.config/cmux/cmux.json" >&2
     rm -rf "$ROOT"; exit 2 ;;
esac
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
# set_theme_json <json value>: writes markdown.theme into a copy of the VM's original
# cmux.json, keeping every other key. The value is raw JSON, so a number can be tried as well
# as a string. set_theme <name> writes a string.
set_theme() { set_theme_json "\"$1\""; }
set_theme_json() {
  # Written in place, not renamed over: the app watches the file itself, and a rename
  # replaces the file it is watching.
  python3 -I -c "$MERGE_THEME_PY" "$ROOT/cmux.json.orig" "$SETTINGS" "$1" 2>"$ROOT/set_theme.err" \
    || info "could not write cmux.json: $(tail -c 300 "$ROOT/set_theme.err")"
}
MERGE_THEME_PY='
import json, os, re, sys
orig, out, value = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])

def strip_jsonc(text):
    # cmux.json may hold comments and trailing commas (the app reads it as JSONC).
    result, i, n, in_string = [], 0, len(text), False
    while i < n:
        c = text[i]
        if in_string:
            result.append(c)
            if c == "\\" and i + 1 < n:
                result.append(text[i + 1]); i += 2; continue
            if c == "\"":
                in_string = False
            i += 1
        elif c == "\"":
            in_string = True; result.append(c); i += 1
        elif text.startswith("//", i):
            j = text.find("\n", i); i = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2); i = n if j < 0 else j + 2
        else:
            result.append(c); i += 1
    return re.sub(r",(\s*[}\]])", r"\1", "".join(result))

data = {}
if os.path.exists(orig):
    with open(orig) as f:
        data = json.loads(strip_jsonc(f.read()))
data.setdefault("markdown", {})["theme"] = value
# "w" truncates the same file first, then writes. Writing over the old text and
# truncating last could let the app read a longer old tail behind a shorter new value.
with open(out, "w") as f:
    f.write(json.dumps(data, indent=2) + "\n")
'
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

```mermaid
graph LR
  A[Start] --> B[End]
```
EOF
  printf '%s\n' "$f"
}

# open_viewer <path>: opens the viewer beside the terminal of a fresh workspace, so the
# split never starts from a pane restored by an earlier run, and waits for its page.
open_viewer() {
  local out ws raw
  # `new-workspace` prints "OK <workspace ref>" and ignores --json (review F71).
  raw="$(cli new-workspace --name theme-check --focus true 2>&1)"
  ws="$(printf '%s\n' "$raw" | sed -n 's/^OK \([^ ]*\).*$/\1/p' | head -1)"
  info "fresh workspace: ${ws:-none (new-workspace said: $(printf '%s' "$raw" | head -c 200))}"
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

SOLARIZED_DARK_HEX="#002b36"
SOLARIZED_LIGHT_HEX="#fdf6e3"

# mermaid_is <path> light|dark: Mermaid's first node is light (brightness above 128) or dark.
mermaid_is() {
  local b; b="$(style "$1" mermaid_brightness)"
  [ -n "$b" ] || return 1
  if [ "$2" = light ]; then [ "$b" -gt 128 ]; else [ "$b" -le 128 ]; fi
}

# ---------------------------------------------------------------------------
# check-theme.sh gives the VM's terminals a Solarized Dark background (background =
# 002b36 in the VM's own ~/.config/ghostty/config) before the app starts, so these checks
# run the owner's case: a dark terminal beside a light Markdown page (review F62).
check T5 "with app, the viewer follows the dark terminal"
set_theme app
f="$(fixture t6)"
expect "the viewer opens" open_viewer "$f"
info "probe: background $(style "$f" page_background), under-page $(style "$f" under_page_background), dark $(style "$f" dark), mermaid $(style "$f" mermaid_fill)"
expect "the page is in its dark colour scheme, so the terminal is dark" style_is "$f" dark true
expect "the page itself is transparent" style_is "$f" page_background transparent
expect "Mermaid uses its dark theme" wait_until 15 mermaid_is "$f" dark

check T6 "solarized-light draws its own palette over a dark terminal"
set_theme solarized-light
expect "the page background is base3" wait_until 10 style_is "$f" page_background "$SOLARIZED_LIGHT_BG"
info "probe: background $(style "$f" page_background), under-page $(style "$f" under_page_background), layer $(style "$f" layer_background), text $(style "$f" text), link $(style "$f" link), code $(style "$f" code_background), sheets $(style "$f" highlight_sheets), dark $(style "$f" dark), mermaid $(style "$f" mermaid_fill)"
expect "body text is base00" style_is "$f" text "$SOLARIZED_LIGHT_TEXT"
expect "links are Solarized blue" style_is "$f" link "$SOLARIZED_BLUE"
expect "code blocks sit on base2" style_is "$f" code_background "$SOLARIZED_LIGHT_MUTED"
expect "only the Solarized Light highlight sheet is on" style_is "$f" highlight_sheets hljs-solarized-light
expect "the page is in its light colour scheme" style_is "$f" dark false
expect "Mermaid uses its light theme" wait_until 15 mermaid_is "$f" light
# Review F60: overscroll and the moment before the shell loads show the palette, not the terminal.
expect "the area past the page edges is base3" wait_until 5 style_is "$f" under_page_background "$SOLARIZED_LIGHT_HEX"
# The renderer sets the layer to the same colour as the under-page area, but WebKit may
# clear the layer once the page has drawn, so after load it is recorded, not checked.
info "the web view's layer reads $(style "$f" layer_background) after load"

check T7 "switching to app while the viewer is open follows the dark terminal again"
set_theme app
expect "the page turns transparent" wait_until 10 style_is "$f" page_background transparent
expect "the page is dark again" wait_until 10 style_is "$f" dark true
expect "only the GitHub dark highlight sheet is on" style_is "$f" highlight_sheets hljs-dark
expect "Mermaid is dark again" wait_until 15 mermaid_is "$f" dark
expect "the area past the page edges is no longer base3" bash -c '[ "$1" != "$2" ]' _ "$(style "$f" under_page_background)" "$SOLARIZED_LIGHT_HEX"

check T9 "an invalid value is reported and leaves the previous theme in place"
# The settings store's rule for every cmux.json key: a malformed value is reported and
# the previous value stays (KeyboardShortcutSettingsFileStore). The unit test
# testSettingsFileParsesMarkdownTheme checks the report itself (review F65).
set_theme solarized-dark
expect "a valid value applies first" wait_until 10 style_is "$f" page_background "$SOLARIZED_DARK_BG"
set_theme solarised
sleep 2
expect "a misspelled name leaves Solarized Dark in place" style_is "$f" page_background "$SOLARIZED_DARK_BG"
set_theme_json 3
sleep 2
expect "a number leaves Solarized Dark in place" style_is "$f" page_background "$SOLARIZED_DARK_BG"
expect "the page is not left half-themed" style_is "$f" highlight_sheets hljs-solarized-dark

check T10 "ten quick switches end on the last value"
# The page is Solarized Dark here, and the loop ends on Solarized Light, so a dropped
# write cannot pass by leaving the page as it was (review F64).
for t in solarized-dark dark light app solarized-light dark solarized-dark light app solarized-light; do
  set_theme "$t"
done
expect "the page ends on Solarized Light" wait_until 10 style_is "$f" page_background "$SOLARIZED_LIGHT_BG"
expect "only the Solarized Light highlight sheet is on" style_is "$f" highlight_sheets hljs-solarized-light
expect "the page is in its light colour scheme" style_is "$f" dark false

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
