import fcntl
from pathlib import Path
import runpy
import select
import subprocess
import sys
import tempfile
import time
import unittest


def serve(directory):
    api = runpy.run_path(str(Path(__file__).resolve().parents[1] / "macos/microphone-lease.py"))
    standby = api["standby"]
    standby.__globals__["set_input"] = lambda device: (directory / "input").write_text(device)
    standby.__globals__["request"] = lambda command: None
    standby(lambda: (directory / "busy").exists(), lambda: "mic", directory / "lock")


class StandbyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.child = subprocess.Popen(
            [sys.executable, __file__, "--serve", self.temp.name],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0,
        )
        self.addCleanup(self.finish)
        self.expect(b"standby")

    def send(self, frames):
        self.child.stdin.write(frames)

    def expect(self, line):
        self.assertTrue(select.select([self.child.stdout], [], [], 3)[0], line)
        self.assertEqual(self.child.stdout.readline().rstrip(), line)

    def finish(self):
        self.child.stdin.close()
        try:
            self.assertEqual(self.child.wait(timeout=4), 0)
        finally:
            if self.child.poll() is None:
                self.child.kill()
                self.child.wait()
            self.child.stdout.close()

    def test_quick_release_and_next_press(self):
        self.assertFalse((self.directory / "input").exists())
        self.send(b"1\n0\n")
        self.assertFalse(select.select([self.child.stdout], [], [], 0.1)[0])
        self.send(b"1\n")
        self.assertFalse(select.select([self.child.stdout], [], [], 0.1)[0])
        self.send(b"2\n")
        self.expect(b"ready 2")
        self.send(b"0\n3\n")
        self.expect(b"idle 2")
        self.expect(b"ready 3")
        self.send(b"0\n")
        self.expect(b"idle 3")
        self.assertEqual((self.directory / "input").read_text(), "none")

    def test_expired_press_and_control_loss(self):
        self.send(b"1\n")
        self.expect(b"ready 1")
        self.expect(b"expired 1")
        self.send(b"1\n2\n")
        self.expect(b"ready 2")
        self.child.stdin.close()
        self.assertEqual(self.child.wait(timeout=4), 0)
        self.assertEqual((self.directory / "input").read_text(), "none")

    def test_heartbeats_keep_only_the_current_press_alive(self):
        self.send(b"1\n")
        self.expect(b"ready 1")
        for _ in range(3):
            time.sleep(0.6)
            self.send(b"1\n")
        self.assertEqual((self.directory / "input").read_text(), "mic")
        self.send(b"0\n")
        self.expect(b"idle 1")

    def test_another_lease_owns_the_device(self):
        with (self.directory / "lock").open("a") as other:
            fcntl.flock(other, fcntl.LOCK_EX)
            self.send(b"1\n")
            self.expect(b"busy 1")
        self.send(b"2\n")
        self.expect(b"ready 2")

    def test_local_microphone_priority(self):
        busy = self.directory / "busy"
        busy.touch()
        self.send(b"1\n")
        self.expect(b"busy 1")
        busy.unlink()
        self.send(b"1\n2\n")
        self.expect(b"ready 2")
        busy.touch()
        self.expect(b"busy 2")
        self.assertEqual((self.directory / "input").read_text(), "none")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--serve"]:
        serve(Path(sys.argv[2]))
    else:
        unittest.main()
