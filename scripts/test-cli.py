#!/usr/bin/env python3
"""Exercise the CLI through a real terminal, local IPC and macOS assertions.
Use an isolated socket, and never write the real lid policy.
"""
import json
import os
from pathlib import Path
import pty
import signal
import subprocess
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
ENV = dict(os.environ, NEVERSLEEP_TEST_LID="simulated")


class CLITests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cmd = ["swift", "build", "--product", "NeverSleepCLI"]
        subprocess.run(cmd, cwd=ROOT, check=True)
        directory = subprocess.check_output(cmd + ["--show-bin-path"], cwd=ROOT, text=True)
        cls.exe = str(Path(directory.strip()) / "NeverSleepCLI")
        binary = Path(cls.exe).read_bytes()
        if b"--simulated-lid" not in binary or b"NEVERSLEEP_TEST_LID" not in binary:
            raise RuntimeError("This test requires the debug-only simulated helper.")

    def cli(self, *args, check=True):
        return subprocess.run([self.exe, *args], env=ENV, capture_output=True,
                              text=True, timeout=12, check=check)

    def status(self):
        return json.loads(self.cli("status", "--json").stdout)

    def setUp(self):
        self.assertFalse(self.status()["running"])
        self.addCleanup(self.cli, "stop")

    def assertions(self, pid):
        data = subprocess.check_output(["pmset", "-g", "assertions"], text=True)
        return [line for line in data.splitlines() if f"pid {pid}(" in line and "NeverSleep CLI" in line]

    def test_daemon_survives_terminal(self):
        pid, master = pty.fork()
        if pid == 0:
            os.execve(self.exe, [self.exe, "start", "1m", "--disk", "--display"], ENV)
        try:
            self.assertEqual(os.waitpid(pid, 0)[1], 0)
        finally:
            os.close(master)
        time.sleep(0.4)
        state = self.status()
        self.assertTrue(state["running"] and state["disk"] and state["display"])
        self.assertFalse(state["lid"])
        self.assertEqual(len(self.assertions(state["pid"])), 3)
        self.assertNotEqual(self.cli("start", "5s", check=False).returncode, 0)
        self.assertEqual(self.status()["pid"], state["pid"])
        self.cli("stop")
        self.assertFalse(self.status()["running"])
        self.assertFalse(self.assertions(state["pid"]))
        self.cli("stop")

    def test_expiration(self):
        self.cli("start", "2s")
        state = self.status()
        self.assertEqual(len(self.assertions(state["pid"])), 1)
        self.assertEqual(state["minimumBattery"], 20)
        time.sleep(2.2)
        self.assertFalse(self.status()["running"])
        self.assertFalse(self.assertions(state["pid"]))

    def test_foreground_interrupt(self):
        with subprocess.Popen([self.exe, "start", "10s", "--foreground"], env=ENV,
                              stdout=subprocess.DEVNULL) as worker:
            for _ in range(30):
                if self.status()["running"]:
                    break
                time.sleep(0.05)
            self.assertEqual(self.status()["pid"], worker.pid)
            worker.send_signal(signal.SIGINT)
            self.assertEqual(worker.wait(timeout=3), 0)
            self.assertFalse(self.status()["running"])

    def test_simulated_helper(self):
        self.cli("start", "--lid", "20s")
        time.sleep(2.3)
        state = self.status()
        self.assertTrue(state["lid"])
        self.assertGreaterEqual(state["renewals"], 2)
        self.cli("stop")
        self.assertFalse(self.status()["running"])

    def test_crash_does_not_leave_a_live_session(self):
        self.cli("start", "30s")
        pid = self.status()["pid"]
        self.assertTrue(self.assertions(pid))
        os.kill(pid, signal.SIGKILL)
        time.sleep(0.3)
        self.assertFalse(self.status()["running"])
        self.assertFalse(self.assertions(pid))
        self.cli("start", "10s")
        self.assertNotEqual(pid, self.status()["pid"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
