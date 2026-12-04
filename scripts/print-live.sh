#!/usr/bin/env bash
# Live checks for printing from cmux panes (BACKLOG 20, roadmap item 7).
#
# Runs only inside the test VM, against a running tagged Debug app (CMUX_TAG).
#  - T7 and review F119: a PDF opened in each of the six PDF toolbar styles, with a screenshot
#    of each taken with `cmux shot`, saved under $PRINT_SHOTS_DIR (default: a temporary folder that is listed).
#  - T6: the focused PDF prints to a PDF file through the debug socket (`debug.print.to_pdf`).
#  - R3: the answer the File menu's "Print…" item uses (`debug.print.state`) is "can print"
#    while a PDF preview is focused and "cannot" while a terminal is focused.
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAG="${CMUX_TAG:?set CMUX_TAG=<tag> of a running tagged Debug app}"

if [ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]; then
  echo "print-live.sh: refusing to run: this Mac is not a virtual machine" >&2
  exit 2
fi
case "$REPO_ROOT/" in
  "$HOME/vmc/"*) ;;
  *) echo "print-live.sh: refusing to run outside the test VM checkout (\$HOME/vmc/)" >&2; exit 2 ;;
esac

ROOT="$(mktemp -d /tmp/cmuxprint.XXXXXX)"
SHOTS="${PRINT_SHOTS_DIR:-$ROOT/shots}"; mkdir -p "$SHOTS"
SUFFIX="$(printf '%s' "$TAG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/./g; s/^\.+//; s/\.+$//')"
DOMAIN="com.cmuxterm.app.debug.$SUFFIX"
PASSES=0; FAILURES=0; CURRENT_ID=""

pass() { printf '  PASS %s: %s\n' "$CURRENT_ID" "$*"; PASSES=$((PASSES + 1)); }
fail() { printf '  FAIL %s: %s\n' "$CURRENT_ID" "$*"; FAILURES=$((FAILURES + 1)); }
info() { printf '  INFO %s: %s\n' "$CURRENT_ID" "$*"; }
check() { CURRENT_ID="$1"; echo; echo "== $1: $2"; }

cleanup() {
  defaults delete "$DOMAIN" filePreviewPDFChromeStyleVariant >/dev/null 2>&1
  defaults delete "$DOMAIN" markdown.theme >/dev/null 2>&1
  [ -n "${PRINT_SHOTS_DIR:-}" ] || ls -l "$SHOTS"
  rm -rf "$ROOT/pdfs"
}
trap cleanup EXIT

cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }

# "true" or "false": whether the focused pane can print, as the File menu item sees it.
can_print() {
  cli rpc debug.print.state "{}" 2>&1 | tee -a "$ROOT/probe.log" | python3 -I -c 'import json, sys; print(str(json.load(sys.stdin).get("canPrint")).lower())' 2>/dev/null
}

# The real File menu item's state: "true", "false", or empty when the item is missing.
menu_enabled() {
  cli rpc debug.print.state "{}" 2>&1 | tee -a "$ROOT/probe.log" | python3 -I -c 'import json, sys; v = json.load(sys.stdin).get("menuItemEnabled"); print("" if v is None else str(v).lower())' 2>/dev/null
}

# wait_for_menu <true|false> <seconds>: waits for the menu item to reach a state.
wait_for_menu() {
  local want="$1" i=0
  while [ "$i" -lt $(($2 * 4)) ]; do
    [ "$(menu_enabled)" = "$want" ] && return 0
    sleep 0.25; i=$((i + 1))
  done
  [ "$(menu_enabled)" = "$want" ]
}

make_pdf() {
  # A three-page PDF from plain text, through the CUPS filter that ships with macOS.
  local text="$ROOT/pages.txt" i
  : > "$text"
  for i in 1 2 3; do
    printf 'cmux print check, page %s\n' "$i" >> "$text"
    printf '\f' >> "$text"
  done
  /usr/sbin/cupsfilter -m application/pdf "$text" > "$1" 2>/dev/null
  [ -s "$1" ]
}

mkdir -p "$ROOT/pdfs"
check T7 "the PDF toolbar in each of the six styles (screenshots, review F119)"
for style in systemControlGroup liquidGlass materialCapsule borderedCapsule thinOutline plainToolbar; do
  pdf="$ROOT/pdfs/toolbar-$style.pdf"
  if ! make_pdf "$pdf"; then fail "could not make a PDF for $style"; continue; fi
  defaults write "$DOMAIN" filePreviewPDFChromeStyleVariant -string "$style"
  if cli open --focus true "$pdf" >/dev/null 2>&1; then
    sleep 3
    cli shot --out "$SHOTS/pdf-toolbar-$style.png" >/dev/null 2>&1 && pass "screenshot pdf-toolbar-$style.png" \
      || fail "screenshot failed for $style"
  else
    fail "cmux open failed for $style"
  fi
done

check T6 "the focused PDF prints to a file"
out="$ROOT/printed.pdf"
resp="$(cli rpc debug.print.to_pdf "{\"path\":\"$out\"}" 2>&1)"
if printf '%s' "$resp" | grep -q '"printed" *: *true' && [ -s "$out" ]; then
  pass "printed $(wc -c < "$out" | tr -d ' ') bytes"
else
  fail "no printout at $out; the socket said: $(printf '%s' "$resp" | head -c 300)"
fi

check R3 "File > Print… follows the focused pane, in the real menu item (review F120)"
# The menu is used while cmux is the active app, so bring it to the front first.
/usr/bin/open -b "$DOMAIN" >/dev/null 2>&1 && sleep 1 || info "could not bring the app to the front"
state="$(can_print)"
if [ "$state" = true ]; then pass "can print with a PDF preview focused"; else fail "with a PDF preview focused: '${state:-missing}'"; fi
if wait_for_menu true 5; then pass "the menu item is enabled"; else fail "the menu item is not enabled with a PDF focused"; fi
if cli new-surface --type terminal --focus true >/dev/null 2>&1; then
  if wait_for_menu false 5; then pass "the menu item greys out when a terminal takes focus"; else fail "the menu item stayed enabled with a terminal focused"; fi
  state="$(can_print)"
  if [ "$state" = false ]; then pass "cannot print with a terminal focused"; else fail "with a terminal focused: '${state:-missing}'"; fi
else
  fail "could not open a terminal surface"
fi
loaded="$ROOT/pdfs/loaded-later.pdf"
if make_pdf "$loaded" && cli open --focus true "$loaded" >/dev/null 2>&1; then
  if wait_for_menu true 5; then pass "the menu item turns enabled once a newly opened PDF loads"; else fail "the menu item stayed greyed out after a PDF loaded"; fi
else
  fail "could not open $loaded"
fi

check R10 "a PDF whose file is deleted can no longer print (review F121)"
rm -f "$loaded"
if wait_for_menu false 10; then pass "the menu item greys out once the file is gone"; else fail "the menu item stayed enabled after the file was deleted"; fi
state="$(can_print)"
if [ "$state" = false ]; then pass "cannot print a deleted file"; else fail "a deleted file can still print: '${state:-missing}'"; fi

check T4 "a Solarized Dark Markdown viewer prints, and its print copy is released (R5, R7, A9)"
md="$ROOT/print-check.md"
{
  printf '# Print check\n\n```swift\nlet answer = 42\n```\n\n```mermaid\ngraph TD\n  Alpha --> Beta\n```\n\n'
  for i in $(seq 1 120); do printf 'Paragraph %s of the print check.\n\n' "$i"; done
} > "$md"
defaults write "$DOMAIN" markdown.theme -string solarized-dark
if cli open --focus true "$md" >/dev/null 2>&1; then
  sleep 3
  state="$(can_print)"
  if [ "$state" = true ]; then pass "the Markdown viewer can print"; else fail "the Markdown viewer cannot print: '${state:-missing}'"; fi
  out="$ROOT/printed-markdown.pdf"
  resp="$(cli rpc debug.print.to_pdf "{\"path\":\"$out\"}" 2>&1)"
  if printf '%s' "$resp" | grep -q '"printed" *: *true' && [ -s "$out" ]; then
    pass "printed $(wc -c < "$out" | tr -d ' ') bytes"
  else
    fail "no Markdown printout at $out; the socket said: $(printf '%s' "$resp" | head -c 300)"
  fi
  copies="$(cli rpc debug.print.state "{}" 2>/dev/null | python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("openPrintCopies"))' 2>/dev/null)"
  if [ "$copies" = 0 ]; then pass "no print copy left open"; else fail "print copies still open: '${copies:-missing}'"; fi
  # The pane keeps its dark theme after printing (R7); the screenshot is the evidence.
  cli shot --out "$SHOTS/markdown-after-print.png" >/dev/null 2>&1 && pass "screenshot markdown-after-print.png" \
    || fail "screenshot failed after the Markdown print"
else
  fail "cmux open failed for $md"
fi

check R13 "a browser pane prints with the page's own print layout (Q-X1 a)"
page="$ROOT/print-check.html"
printf '<!doctype html><title>Print check</title><h1>Browser print check</h1><p>Printed paragraph.</p>\n' > "$page"
if cli new-surface --type browser --url "file://$page" --focus true >/dev/null 2>&1; then
  sleep 3
  state="$(can_print)"
  if [ "$state" = true ]; then pass "the browser pane can print"; else fail "the browser pane cannot print: '${state:-missing}'"; fi
  out="$ROOT/printed-browser.pdf"
  resp="$(cli rpc debug.print.to_pdf "{\"path\":\"$out\"}" 2>&1)"
  if printf '%s' "$resp" | grep -q '"printed" *: *true' && [ -s "$out" ]; then
    pass "printed $(wc -c < "$out" | tr -d ' ') bytes"
  else
    fail "no browser printout at $out; the socket said: $(printf '%s' "$resp" | head -c 300)"
  fi
else
  fail "could not open a browser pane on $page"
fi

check T8 "the PDF toolbar fits a narrow pane; Refresh, Share and Open fold into a More menu (BACKLOG 34, review F131)"
# toolbar_field <json> <field>
toolbar_field() { printf '%s' "$1" | python3 -I -c 'import json, sys; d = json.load(sys.stdin); d = d.get("result", d); print(d.get(sys.argv[1], ""))' "$2" 2>/dev/null; }
# toolbar_fits <json>: the toolbar starts after the sidebar button, ends inside the content, and
# is at least as wide as its buttons need, so none is squeezed or cut off.
toolbar_fits() {
  printf '%s' "$1" | python3 -I -c '
import json, sys
d = json.load(sys.stdin); d = d.get("result", d)
ok = (d.get("found") and d["toolbarMinX"] >= d["sidebarButtonMaxX"] and d["toolbarMaxX"] <= d["contentWidth"]
      and d["toolbarWidth"] + 0.5 >= d["fittingWidth"])
sys.exit(0 if ok else 1)' 2>/dev/null
}
defaults write "$DOMAIN" filePreviewPDFChromeStyleVariant -string borderedCapsule
narrow="$ROOT/pdfs/narrow.pdf"
# A workspace of its own: earlier checks left the first one split into narrow panes.
cli workspace create --name pdf-toolbar --focus true >/dev/null 2>&1
sleep 1
if make_pdf "$narrow" && cli open --focus true "$narrow" >/dev/null 2>&1; then
  sleep 2
  # Give the PDF's pane a neighbour, then make it 500 points wide (the screenshot in BACKLOG 34).
  cli new-split right --focus false >/dev/null 2>&1
  sleep 1
  cli rpc pane.resize '{"absolute_axis":"horizontal","target_pixels":800}' >/dev/null 2>&1
  sleep 1
  state="$(cli rpc debug.pdf.toolbar '{"sidebar":true}' 2>&1)"
  info "wide pane: $state"
  if toolbar_fits "$state"; then pass "the toolbar fits a wide pane (fit $(toolbar_field "$state" fit))"; else fail "the toolbar is squeezed in a wide pane: $state"; fi
  resize="$(cli rpc pane.resize '{"absolute_axis":"horizontal","target_pixels":500}' 2>&1)"
  sleep 1
  state="$(cli rpc debug.pdf.toolbar '{"sidebar":true}' 2>&1)"
  info "500-point pane (resize said: $(printf '%s' "$resize" | head -c 200)): $state"
  expect_fit="$(toolbar_field "$state" fit)"
  if [ "$expect_fit" != full ] && [ -n "$expect_fit" ]; then pass "the narrow pane folds the toolbar (fit $expect_fit)"; else fail "the narrow pane keeps fit '$expect_fit'"; fi
  if toolbar_fits "$state"; then pass "the toolbar fits the narrow pane with the sidebar open"; else fail "the toolbar overflows the narrow pane: $state"; fi
  cli shot --out "$SHOTS/pdf-toolbar-narrow-sidebar.png" >/dev/null 2>&1 && pass "screenshot pdf-toolbar-narrow-sidebar.png" || fail "screenshot failed"
  state="$(cli rpc debug.pdf.toolbar '{"sidebar":false}' 2>&1)"
  info "narrow pane, no sidebar: $state"
  if toolbar_fits "$state"; then pass "the toolbar fits the narrow pane without the sidebar"; else fail "the toolbar overflows without the sidebar: $state"; fi
  cli shot --out "$SHOTS/pdf-toolbar-narrow.png" >/dev/null 2>&1 && pass "screenshot pdf-toolbar-narrow.png" || fail "screenshot failed"
else
  fail "could not open $narrow"
fi

if [ -s "$ROOT/probe.log" ]; then
  echo "debug.print.state answers:"; head -c 600 "$ROOT/probe.log"; echo
fi
echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
