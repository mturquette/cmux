#!/usr/bin/env python3
"""Behavioral tests for the `cmux` command the tmux agent helper puts in mirror panes
(BACKLOG 9a step 3, Q-V2): `cmux markdown open` goes through the pane's tmux options,
every other command goes to the next cmux on PATH."""

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "Resources/bin/cmux-tmux-agent.py"

# A tmux that logs every call and plays a mirror: show-environment reports the marker unless
# TMUX_NO_MARKER is set, wait-for returns at once unless TMUX_NO_ANSWER is set, and the reply
# answers the last request left in the log.
FAKE_TMUX = """#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
if args[:1] == ["-S"]:
    args = args[2:]
with open(os.environ['TMUX_LOG'], 'a') as f: f.write(json.dumps(args) + '\\n')
if '-pu' in args:
    sys.exit(1)  # tmux refuses to unset an option that is not set
elif 'show-environment' in args:
    if os.environ.get('TMUX_NO_MARKER'):
        sys.stderr.write('unknown variable\\n'); sys.exit(1)
    print('CMUX_REMOTE_TMUX_MIRROR=1')
elif 'wait-for' in args:
    waits = sum(1 for line in open(os.environ['TMUX_LOG']) if 'wait-for' in json.loads(line))
    if os.environ.get('TMUX_NO_ANSWER') or waits < int(os.environ.get('TMUX_ANSWER_FROM', '1')):
        time.sleep(60)
elif 'show-options' in args and '@cmux_reply' in args:
    last = None
    for line in open(os.environ['TMUX_LOG']):
        call = json.loads(line)
        if call[:2] == ['set-option', '-p'] and '@cmux_request' in call:
            last = json.loads(call[-1])
    ok = os.environ.get('TMUX_REPLY_OK', '1') == '1'
    print(json.dumps({'id': last['id'], 'ok': ok, 'message': os.environ.get('TMUX_REPLY_MESSAGE', 'Opened ' + last['path'])}))
"""

NEXT_CMUX = """#!/bin/sh
printf '%s\\n' "$@" > "$NEXT_LOG"
exit 3
"""


class RemoteTmuxCmuxShimTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.bin = self.root / "shims" / "bin"
        self.bin.mkdir(parents=True)
        # The helper finds its own folder through __file__; the shim folder sits beside it.
        self.helper = self.root / "shims" / "agent.py"
        self.helper.write_bytes(HELPER.read_bytes())
        (self.bin / "cmux").write_text("#!/bin/sh\nexec %s %s --cmux \"$@\"\n" % (sys.executable, self.helper))
        (self.bin / "cmux").chmod(0o700)
        self.tools = self.root / "tools"
        self.tools.mkdir()
        self._write_executable(self.tools / "tmux", FAKE_TMUX)
        self.next_dir = self.root / "next"
        self.next_dir.mkdir()
        self.work = self.root / "work dir"
        self.work.mkdir()
        self.tmux_log = self.root / "tmux.jsonl"
        self.next_log = self.root / "next.txt"

    def tearDown(self):
        self.temp.cleanup()

    def _write_executable(self, path, source):
        path.write_text(source)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def _run(self, *args, next_cmux=False, extra_env=None):
        if next_cmux:
            self._write_executable(self.next_dir / "cmux", NEXT_CMUX)
        env = {
            "PATH": os.pathsep.join([str(self.bin), str(self.tools), str(self.next_dir), os.defpath]),
            "HOME": str(self.root),
            "TMUX_LOG": str(self.tmux_log),
            "NEXT_LOG": str(self.next_log),
            "TMUX": f"{self.root}/server,123,0",
            "TMUX_PANE": "%7",
        }
        env.update(extra_env or {})
        return subprocess.run(
            [str(self.bin / "cmux"), *args], env=env, cwd=self.work, capture_output=True, text=True, timeout=30
        )

    def _calls(self):
        if not self.tmux_log.exists():
            return []
        return [json.loads(line) for line in self.tmux_log.read_text().splitlines()]

    def _request(self):
        sets = [c for c in self._calls() if c[:2] == ["set-option", "-p"] and "@cmux_request" in c]
        self.assertEqual(len(sets), 1, self._calls())
        return json.loads(sets[0][-1])

    def test_relative_path_is_sent_absolute_from_this_pane(self):
        result = self._run("markdown", "open", "notes café.md")
        self.assertEqual(result.returncode, 0, result.stderr)
        request = self._request()
        self.assertEqual(request["pane"], "%7")
        self.assertEqual(request["verb"], "markdown.open")
        self.assertEqual(request["path"], os.path.join(os.path.realpath(self.work), "notes café.md"))
        self.assertIs(request["focus"], False)
        self.assertEqual(result.stdout.strip(), "OK Opened " + os.path.join(os.path.realpath(self.work), "notes café.md"))
        waits = [c for c in self._calls() if "wait-for" in c]
        self.assertEqual(waits[0][-1], "cmux-req-" + request["id"])

    def test_shorthand_focus_and_font_size(self):
        result = self._run("markdown", "a.md", "--focus", "true", "--font-size", "15")
        self.assertEqual(result.returncode, 0, result.stderr)
        request = self._request()
        self.assertIs(request["focus"], True)
        self.assertEqual(request["font_size"], 15)

    def test_error_reply_exits_one(self):
        result = self._run("markdown", "open", "x.md", extra_env={"TMUX_REPLY_OK": "0", "TMUX_REPLY_MESSAGE": "No such file: x.md"})
        self.assertEqual(result.returncode, 1)
        self.assertIn("No such file: x.md", result.stderr)

    def test_both_options_are_cleared_after_the_reply(self):
        result = self._run("markdown", "open", "x.md")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self._calls()[-2:], [
            ["set-option", "-pu", "-t", "%7", "@cmux_request"],
            ["set-option", "-pu", "-t", "%7", "@cmux_reply"],
        ])

    def test_no_answer_fails_within_the_limit_and_clears(self):
        start = time.monotonic()
        result = self._run("markdown", "open", "x.md", extra_env={"TMUX_NO_ANSWER": "1"})
        self.assertLess(time.monotonic() - start, 15)
        self.assertEqual(result.returncode, 1)
        self.assertIn("No cmux app is mirroring this pane", result.stderr)
        self.assertEqual([c[-1] for c in self._calls()[-2:]], ["@cmux_request", "@cmux_reply"])

    def test_an_unseen_request_is_sent_again_with_a_new_id(self):
        # The app ignores the first value in a pane it has just started watching, so a command
        # run at once in a new pane goes unseen; the second attempt is answered.
        start = time.monotonic()
        result = self._run("markdown", "open", "x.md", extra_env={"TMUX_ANSWER_FROM": "2"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertLess(time.monotonic() - start, 6)
        sets = [json.loads(c[-1])["id"] for c in self._calls() if c[:2] == ["set-option", "-p"] and "@cmux_request" in c]
        self.assertEqual(len(sets), 2)
        self.assertNotEqual(sets[0], sets[1])

    def test_hostile_path_travels_as_data(self):
        name = "$(touch pwned); `touch pwned2` \"q\".md"
        result = self._run("markdown", "open", name)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self._request()["path"], os.path.join(os.path.realpath(self.work), name))
        self.assertFalse((self.work / "pwned").exists())
        self.assertFalse((self.work / "pwned2").exists())

    def test_other_commands_go_to_the_next_cmux(self):
        result = self._run("list-workspaces", "--json", next_cmux=True)
        self.assertEqual(result.returncode, 3)
        self.assertEqual(self.next_log.read_text().split("\n")[:2], ["list-workspaces", "--json"])
        self.assertEqual(self._calls(), [])

    def test_explicit_workspace_goes_to_the_next_cmux(self):
        result = self._run("markdown", "open", "a.md", "--workspace", "workspace:2", next_cmux=True)
        self.assertEqual(result.returncode, 3)
        self.assertIn("--workspace", self.next_log.read_text())

    def test_session_without_a_mirror_goes_to_the_next_cmux(self):
        result = self._run("markdown", "open", "a.md", next_cmux=True, extra_env={"TMUX_NO_MARKER": "1"})
        self.assertEqual(result.returncode, 3)
        self.assertNotIn("@cmux_request", json.dumps(self._calls()))

    def test_without_another_cmux_other_commands_say_why(self):
        result = self._run("list-workspaces")
        self.assertEqual(result.returncode, 127)
        self.assertIn("markdown open", result.stderr)

    def test_install_writes_the_cmux_shim(self):
        fake = self.tools / "tmux"
        env = {"PATH": os.pathsep.join([str(self.tools), os.defpath]), "HOME": str(self.root / "home"),
               "TMUX_LOG": str(self.tmux_log), "TMUX": f"{self.root}/server,123,0"}
        (self.root / "home").mkdir()
        import base64
        encoded = base64.b64encode(HELPER.read_bytes()).decode()
        result = subprocess.run([sys.executable, str(HELPER), "--install", "$1", encoded], env=env,
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        shims = list((self.root / "home").glob(".local/share/cmux/tmux-agent/*/bin/cmux"))
        self.assertEqual(len(shims), 1)
        self.assertIn("--cmux", shims[0].read_text())
        self.assertTrue(fake.exists())


if __name__ == "__main__":
    unittest.main()
