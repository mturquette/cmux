#!/usr/bin/env python3
"""Asserts the top-level `cmux --help` lists `tmux-mirror`.

`cmux tmux-mirror --help` works, but a person looking through `cmux --help`
for a way to mirror a tmux server on this Mac found only `local-tmux` and
`ssh-tmux`. The command must appear in the command list beside them.
"""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile

from cli_run_bounded import run_bounded


def main() -> int:
    cli = os.environ.get("CMUX_CLI_BIN")
    if not cli or not os.access(cli, os.X_OK):
        print("FAIL: set CMUX_CLI_BIN to the built cmux binary")
        return 1

    # A controlled environment, as test_cli_command_tree_snapshot.py uses: no
    # running app, no real home.
    with tempfile.TemporaryDirectory() as tmpdir:
        home = os.path.join(tmpdir, "home")
        os.mkdir(home)
        env = {
            key: value
            for key, value in os.environ.items()
            if not key.startswith(("CMUX_", "CMUXD_"))
        }
        env["CMUX_CLI_SENTRY_DISABLED"] = "1"
        env["CMUX_SOCKET_PATH"] = os.path.join(tmpdir, "absent.sock")
        env["HOME"] = home
        env["CFFIXED_USER_HOME"] = home
        try:
            proc = run_bounded([cli, "--help"], 30.0, env=env)
        except subprocess.TimeoutExpired as exc:
            print(f"FAIL: cmux --help timed out after {exc.timeout}s")
            return 1
    if proc.returncode != 0:
        print(f"FAIL: cmux --help exited {proc.returncode}\n{proc.stderr}")
        return 1

    lines = [line.strip() for line in proc.stdout.splitlines()]
    commands = [line.split(" ", 1)[0] for line in lines if line]
    missing = [name for name in ("local-tmux", "ssh-tmux", "tmux-mirror") if name not in commands]
    if missing:
        print("FAIL: cmux --help does not list: " + ", ".join(missing))
        return 1
    usage = next(line for line in lines if line.startswith("tmux-mirror "))
    for option in ("--socket-name", "--socket-path", "list", "attach"):
        if option not in usage:
            print(f"FAIL: the tmux-mirror line does not mention {option}: {usage}")
            return 1
    print("PASS: cmux --help lists tmux-mirror")
    return 0


if __name__ == "__main__":
    sys.exit(main())
