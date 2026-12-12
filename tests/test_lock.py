from __future__ import annotations

import os
import tempfile
import sys
import subprocess
import signal
import unittest
from unittest.mock import patch
from pathlib import Path

from ai_usage_widget import lock
from ai_usage_widget.lock import FileLock, LockAlreadyHeld


class TestFileLock(unittest.TestCase):
    def test_file_lock_rejects_second_owner_until_released(self) -> None:
        fd, path = tempfile.mkstemp(suffix=".lock")
        os.close(fd)
        os.remove(path)
        try:
            first = FileLock(path)
            first.acquire()
            second = FileLock(path)
            with self.assertRaises(LockAlreadyHeld):
                second.acquire()
            first.release()

            second.acquire()
            second.release()
        finally:
            if os.path.exists(path):
                os.remove(path)

    def test_lock_file_left_by_a_killed_process_does_not_block_forever(self) -> None:
        # Mac mini 2026-11-22 起断报 20 天：任务被强杀后残留锁文件，之后每次上报都被拒绝。
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "usage.lock")
            script = (
                "import os, signal, sys\n"
                "from ai_usage_widget.lock import FileLock\n"
                "FileLock(sys.argv[1]).acquire()\n"
                "os.kill(os.getpid(), signal.SIGKILL)\n"
            )
            env = dict(os.environ, PYTHONPATH=str(Path(__file__).resolve().parents[1] / "src"))
            killed = subprocess.run([sys.executable, "-c", script, path], env=env, timeout=30)
            self.assertEqual(killed.returncode, -signal.SIGKILL)
            self.assertTrue(Path(path).exists())

            with FileLock(path):
                with self.assertRaises(LockAlreadyHeld):
                    FileLock(path).acquire()
            self.assertFalse(Path(path).exists())

    def test_failed_acquire_does_not_release_the_holder(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "usage.lock")
            with FileLock(path):
                loser = FileLock(path)
                with self.assertRaises(LockAlreadyHeld):
                    loser.acquire()
                loser.release()
                self.assertTrue(Path(path).exists())
                with self.assertRaises(LockAlreadyHeld):
                    FileLock(path).acquire()

    def test_lock_does_not_follow_a_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "keep.txt"
            target.write_text("keep", encoding="utf-8")
            link = Path(tmp) / "usage.lock"
            link.symlink_to(target)
            with self.assertRaises(OSError):
                FileLock(str(link)).acquire()
            self.assertEqual(target.read_text(encoding="utf-8"), "keep")

    def test_platform_without_fcntl_still_excludes_a_second_run(self) -> None:
        with tempfile.TemporaryDirectory() as tmp, patch.object(lock, "fcntl", None):
            path = str(Path(tmp) / "usage.lock")
            with FileLock(path):
                with self.assertRaises(LockAlreadyHeld):
                    FileLock(path).acquire()
            self.assertFalse(Path(path).exists())


if __name__ == "__main__":
    unittest.main()
