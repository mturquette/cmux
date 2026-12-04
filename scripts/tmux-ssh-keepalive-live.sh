#!/bin/bash
# ============================================================================
# Live check for BACKLOG 6 (TRANSPORT-PLAN T5): ssh-tmux respects the user's
# ssh_config keepalives. Runs only in the test VM, against the VM's own sshd on
# localhost.
#
# Two hosts reach the same sshd: `localhost`, with no keepalive in the ssh
# configuration, and an alias `cmuxka` that sets `ServerAliveInterval 7`. The
# alias is appended to the VM user's ~/.ssh/config for the run and the file is
# restored on exit. Each host is mirrored with `cmux ssh-tmux`, and the argv of
# the ssh processes cmux started for it is read with `ps`.
#
# Usage: CMUX_TAG=<tag> scripts/tmux-ssh-keepalive-live.sh
# Exit status is the number of failed checks. Written for /bin/bash 3.2.
# ============================================================================
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unset TMUX TMUX_PANE TMUX_TMPDIR
TMUX_BIN="${TMUX_BIN:-$(command -v tmux || echo /opt/homebrew/bin/tmux)}"
TAG="${CMUX_TAG:?set CMUX_TAG=<tag> of a running tagged Debug app}"

if [ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" != 1 ]; then
  echo "tmux-ssh-keepalive-live.sh: refusing to run: this Mac is not a virtual machine" >&2
  exit 2
fi
case "$REPO_ROOT/" in
  "$HOME/vmc/"*) ;;
  *) echo "tmux-ssh-keepalive-live.sh: refusing to run outside the test VM checkout (\$HOME/vmc/)" >&2; exit 2 ;;
esac

PASSES=0; FAILURES=0; FAILED_IDS=(); CURRENT_ID=""
pass() { printf '  PASS %s: %s\n' "$CURRENT_ID" "$*"; PASSES=$((PASSES + 1)); }
fail() { printf '  FAIL %s: %s\n' "$CURRENT_ID" "$*"; FAILURES=$((FAILURES + 1)); FAILED_IDS+=("$CURRENT_ID"); }
info() { printf '  INFO %s: %s\n' "$CURRENT_ID" "$*"; }
check() { CURRENT_ID="$1"; echo; echo "== $1: $2"; }
expect() { local what="$1"; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }
wait_until() {
  local limit="$1"; shift
  local i=0
  while [ "$i" -lt $((limit * 10)) ]; do
    "$@" >/dev/null 2>&1 && return 0
    sleep 0.1; i=$((i + 1))
  done
  "$@" >/dev/null 2>&1
}
cli() { CMUX_QUIET=1 CMUX_TAG="$TAG" "$REPO_ROOT/scripts/cmux-debug-cli.sh" "$@"; }

CONFIG="$HOME/.ssh/config"
BACKUP="$(mktemp /tmp/cmux-ka-config.XXXXXX)"
HAD_CONFIG=0
[ -f "$CONFIG" ] && { cp "$CONFIG" "$BACKUP"; HAD_CONFIG=1; }
S="ka$$"
cleanup() {
  if [ "$HAD_CONFIG" = 1 ]; then cp "$BACKUP" "$CONFIG"; else rm -f "$CONFIG"; fi
  rm -f "$BACKUP" "$HOME/cmux-ka-cli.log"
  "$TMUX_BIN" kill-session -t "=$S" >/dev/null 2>&1
}
trap cleanup EXIT

# The ssh argv cmux started for <destination>, one process per line.
ssh_argv_for() { ps -axww -o args= | grep '^/usr/bin/ssh \|^ssh ' | grep -- "ControlPath=" | grep -E -- " $1( |\$)"; }
has_ssh_for() { [ -n "$(ssh_argv_for "$1")" ]; }

check T5 "ssh-tmux passes its keepalives only when the ssh configuration sets none (BACKLOG 6)"
if ! ssh -o BatchMode=yes -o ConnectTimeout=5 localhost true >/dev/null 2>&1; then
  fail "ssh localhost does not log in with a key in this VM"
else
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
  # The alias logs in as localhost does: same host key name and the same identity settings.
  {
    printf '\nHost cmuxka\n  HostName localhost\n  HostKeyAlias localhost\n  ServerAliveInterval 7\n'
    ssh -G localhost | grep -E '^(user|identityfile|identityagent|identitiesonly|certificatefile|pubkeyacceptedalgorithms) ' | sed 's/^/  /'
  } >> "$CONFIG"
  chmod 600 "$CONFIG"
  expect "ssh -G shows the alias's interval" bash -c 'ssh -G cmuxka | grep -qx "serveraliveinterval 7"'
  expect "the alias logs in without a prompt" ssh -o BatchMode=yes -o ConnectTimeout=5 cmuxka true
  "$TMUX_BIN" -f /dev/null new-session -d -s "$S" -x 120 -y 40


  # The alias first and on its own: both names reach the same tmux server, and cmux may
  # decline to mirror the same sessions twice.
  cli ssh-tmux cmuxka --no-focus > "$HOME/cmux-ka-cli.log" 2>&1 &
  expect "an ssh process runs for cmuxka" wait_until 30 has_ssh_for cmuxka
  info "cmuxka: $(ssh_argv_for cmuxka | head -2 | tr '\n' '|' | cut -c1-600)"
  expect "cmuxka (ServerAliveInterval 7 configured) gets no keepalive options from cmux" \
    bash -c '[ -n "$1" ] && ! printf "%s\n" "$1" | grep -q "ServerAlive"' _ "$(ssh_argv_for cmuxka)"
  info "cmuxka CLI said: $(head -c 300 "$HOME/cmux-ka-cli.log" 2>/dev/null | tr '\n' ' ')"
  cli ssh-tmux localhost --no-focus >/dev/null 2>&1 &
  expect "an ssh process runs for localhost" wait_until 30 has_ssh_for localhost
  info "localhost: $(ssh_argv_for localhost | head -2 | tr '\n' '|' | cut -c1-600)"
  expect "localhost (no keepalive configured) gets ServerAliveInterval=20" \
    bash -c '[ -n "$1" ] && ! printf "%s\n" "$1" | grep -qv "ServerAliveInterval=20"' _ "$(ssh_argv_for localhost)"
fi

echo
echo "passed: $PASSES  failed: $FAILURES"
[ "$FAILURES" -gt 0 ] && echo "failed checks: ${FAILED_IDS[*]}"
exit "$FAILURES"
