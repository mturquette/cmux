#!/usr/bin/env bash
# Live checks for printing from cmux panes (BACKLOG 20, roadmap item 7).
#
# Runs only inside the test VM, against a running tagged Debug app (CMUX_TAG).
#  - T7 and review F119: a PDF opened in each of the six PDF toolbar styles, with a screenshot
#    of each, saved under $PRINT_SHOTS_DIR (default: a temporary folder that is listed).
#  - R3: the File menu's "Print…" item is enabled while a PDF preview is focused and greyed
#    out while a terminal is focused.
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
  [ -n "${PRINT_SHOTS_DIR:-}" ] || ls -l "$SHOTS"
  rm -rf "$ROOT/pdfs"
}
trap cleanup EXIT

cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }

# The tagged app's process name, for System Events.
app_process() {
  /usr/bin/osascript -e "tell application \"System Events\" to get name of first process whose bundle identifier is \"$DOMAIN\"" 2>/dev/null
}

# "true" or "false": whether File > Print… is enabled in the tagged app, or empty if missing.
print_item_enabled() {
  local process; process="$(app_process)"
  [ -n "$process" ] || return 1
  /usr/bin/osascript \
    -e "tell application \"System Events\" to tell process \"$process\"" \
    -e 'set frontmost to true' \
    -e 'delay 0.5' \
    -e 'get enabled of menu item "Print…" of menu "File" of menu bar item "File" of menu bar 1' \
    -e 'end tell' 2>/dev/null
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
  if cli open "$pdf" >/dev/null 2>&1; then
    sleep 3
    /usr/sbin/screencapture -x "$SHOTS/pdf-toolbar-$style.png" && pass "screenshot $SHOTS/pdf-toolbar-$style.png" \
      || fail "screenshot failed for $style"
  else
    fail "cmux open failed for $style"
  fi
done

check R3 "File > Print… follows the focused pane"
state="$(print_item_enabled)"
if [ "$state" = true ]; then pass "enabled with a PDF preview focused"; else fail "with a PDF preview focused: '${state:-missing}'"; fi
if cli new-surface --type terminal >/dev/null 2>&1 || cli new-pane --type terminal >/dev/null 2>&1; then
  sleep 2
  state="$(print_item_enabled)"
  if [ "$state" = false ]; then pass "greyed out with a terminal focused"; else fail "with a terminal focused: '${state:-missing}'"; fi
else
  fail "could not open a terminal surface"
fi

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -eq 0 ]
