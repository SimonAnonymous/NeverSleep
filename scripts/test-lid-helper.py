#!/usr/bin/env python3
"""Exercise LidGuard's real pipe and timeout loop with its debug-only fake device."""

from pathlib import Path
import select
import subprocess
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
BUILD = ["swift", "build", "--scratch-path", str(ROOT / ".build/lid-helper-tests")]
STOP, AUTOMATIC, TAKEOVER, RENEW = range(4)
OFF, REQUESTED, FOLLOWING, SNAPSHOT_PENDING = 0, 1, 5, 8


class LidGuardTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run(BUILD + ["--product", "LidGuard"], cwd=ROOT, check=True)
        folder = subprocess.check_output(BUILD + ["--show-bin-path"], cwd=ROOT, text=True)
        cls.binary = Path(folder.strip()) / "LidGuard"

    def launch(self, *args):
        self.child = subprocess.Popen(
            [self.binary, "--simulated-lid", "--trace-lid", *args],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        self.addCleanup(self.close)

    def close(self):
        with self.child as child:
            child.stdin.close()
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.kill()
                raise

    def command(self, command, status):
        self.child.stdin.write(bytes([command]))
        self.child.stdin.flush()
        self.assertTrue(select.select([self.child.stdout], [], [], 2)[0], "missing receipt")
        receipt = self.child.stdout.read(6)
        self.assertEqual(len(receipt), 6)
        self.assertEqual(receipt[0], status)
        if status == REQUESTED:
            self.assertEqual(receipt[1:], b"\x01\x00\x00\x00\x00")

    def finish(self, expected, *, exit_code=0, timeout=1):
        if exit_code == 0:
            self.child.stdin.close()
        self.assertEqual(self.child.wait(timeout=timeout), exit_code)
        self.assertEqual(self.child.stdout.read(), b"", "unsolicited reply")
        events = self.child.stderr.read().decode().splitlines()
        self.assertEqual([event.split()[1] for event in events], expected, events)
        return [float(event.split()[0]) for event in events]

    def test_pause_then_resume_and_stop(self):
        self.launch()
        self.command(TAKEOVER, REQUESTED)
        time.sleep(3.6)
        self.command(RENEW, REQUESTED)
        self.command(STOP, OFF)
        time.sleep(1.4)
        times = self.finish(["enable", "renew", "renew", "renew", "renew", "clear"])
        # First three renewals belong to the helper. The final one is the parent's.
        gaps = [end - start for start, end in zip(times[:3], times[1:4])]
        self.assertTrue(all(0.95 <= gap < 1.6 for gap in gaps), gaps)

    def test_regular_commands_take_priority(self):
        self.launch()
        self.command(TAKEOVER, REQUESTED)
        for _ in range(3):
            time.sleep(1)
            self.command(RENEW, REQUESTED)
        self.command(STOP, OFF)
        self.finish(["enable", "renew", "renew", "renew", "clear"])

    def test_switch_to_following(self):
        self.launch()
        self.command(TAKEOVER, REQUESTED)
        self.command(AUTOMATIC, FOLLOWING)
        time.sleep(1.4)
        self.command(RENEW, FOLLOWING)
        self.finish(["enable", "clear"])

    def test_automatic_ownership_does_not_enable_fallback(self):
        self.launch("--stale-policy")
        self.command(AUTOMATIC, SNAPSHOT_PENDING)
        time.sleep(1.4)
        self.command(STOP, OFF)
        self.finish(["enable", "clear"])

    def test_parent_eof(self):
        self.launch()
        self.command(TAKEOVER, REQUESTED)
        self.finish(["enable", "clear"])

    def test_failed_fallback_clears_and_disconnects(self):
        self.launch("--fail-renewal")
        self.command(TAKEOVER, REQUESTED)
        self.finish(["enable", "renew", "clear"], exit_code=4, timeout=3)

    def test_unresponsive_parent_is_bounded(self):
        self.launch()
        self.command(TAKEOVER, REQUESTED)
        times = self.finish(["enable"] + ["renew"] * 4 + ["clear"], exit_code=4, timeout=7)
        self.assertTrue(4.9 <= times[-1] - times[0] < 6.0, times)


if __name__ == "__main__":
    unittest.main(verbosity=2)
