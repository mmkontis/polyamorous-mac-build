"""Offline regression test for publish.sh. Use real process groups and a fake GitHub."""
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest


class ReleaseQueue(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="queue test ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.work = self.root / ".build/work"
        self.work.mkdir(parents=True)
        self.script = self.root / "publish.sh"
        source = (Path(__file__).resolve().parents[2] / "publish.sh").read_text()
        # Exercise the production dispatcher, lock, termination trap, merge and after.
        main = source.index('case "${1:-}" in new)')
        self.script.write_text(source[:main] + """
sent() { run=$N; echo "$4" > request; }
suites() { :; }
rounds() { :; }
away() { :; }
fetched() { while [ ! -f finish ]; do sleep 0.1; done; }
bad() { :; }
gh() { echo "$*" >> "$W/calls"; }
""" + source[main:])
        self.script.chmod(0o700)
        self.env = dict(os.environ, PUBLISH_FROM=str(self.root), AWAY_REPO="fixture/test")
        self.children = []
        self.addCleanup(self.stop)

    def stop(self):
        for p in self.children:
            if p.poll() is None:
                os.killpg(p.pid, signal.SIGTERM)
                p.wait(timeout=5)

    def start(self, n, need, full="", published=True):
        folder = self.work / f"auto{n}"
        folder.mkdir()
        (folder / "tests.env").write_text(
            f"need='{need}' why=fixture full='{full}' dmg={n}.dmg\n")
        (folder / "release.pid").write_text(str(os.getpid()))
        if published:
            (folder / "out").touch()
        child = subprocess.Popen([self.script, "_tests", str(n)], env=self.env,
                                 start_new_session=True, stdout=subprocess.DEVNULL)
        self.children.append(child)
        return folder

    def wait(self, path):
        for _ in range(150):
            if path.exists() and path.stat().st_size:
                return path.read_text().strip()
            time.sleep(0.1)
        self.fail(f"timeout waiting for {path.name}: {[p.poll() for p in self.children]}")

    def test_skip_finished_and_protect_unrelated_process(self):
        finished = self.start(1, "units")
        self.wait(finished / "request")
        (finished / "finish").touch()
        self.assertEqual(self.children[0].wait(timeout=5), 0)
        # A stale pid file points at a different process group, not a release tester.
        other = subprocess.Popen(["sleep", "60"], start_new_session=True)
        self.children.append(other)
        waiting = self.work / "auto2"
        waiting.mkdir()
        (waiting / "tests.pid").write_text(str(other.pid))
        (waiting / "out").touch()
        (waiting / "tests.env").write_text("need=window full=''\n")
        (self.work / "tests.lock").symlink_to(str(other.pid))
        latest = self.start(3, "tag")
        self.assertEqual(self.wait(latest / "request"), "+suites only:window,tag program-dmg:3.dmg")
        self.assertIsNone(other.poll())
        self.assertFalse((self.work / "calls").exists())
        self.assertIn("TESTS of 1 CLEAN", (finished / "tests.done").read_text())
        self.assertEqual(self.wait(waiting / "tests.done"), "TESTS of 2 go on in 3")
        (latest / "finish").touch()
        self.assertEqual(self.children[-1].wait(timeout=5), 0)

    def test_latest_published_inherits_every_generation(self):
        first = self.start(1, "window units", full="1")
        self.wait(first / "request")
        second = self.start(2, "tag units", published=False)
        self.wait(second / "tests.pid")
        time.sleep(1.2)
        self.assertFalse((second / "request").exists())
        self.assertIsNone(self.children[0].poll())
        (second / "out").touch()
        self.assertEqual(self.wait(second / "request"), "+suites only:units,window,tag program-dmg:2.dmg")
        third = self.start(3, "slim tag")
        self.assertEqual(self.wait(third / "request"), "+suites only:units,window,slim,tag program-dmg:3.dmg")
        self.assertIn("full=1", (third / "tests.env").read_text())
        self.assertEqual((self.work / "calls").read_text().splitlines(),
                         ["run cancel 1 -R fixture/test", "run cancel 2 -R fixture/test"])
        (third / "finish").touch()
        self.assertEqual(self.children[-1].wait(timeout=5), 0)
        result = subprocess.check_output([self.script, "after", "1"], env=self.env, text=True, timeout=5)
        self.assertIn("TESTS of 1 go on in 2", result)
        self.assertIn("TESTS of 2 go on in 3", result)
        self.assertIn("TESTS of 3 CLEAN", result)


if __name__ == "__main__":
    unittest.main()
