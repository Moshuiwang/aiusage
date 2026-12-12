from __future__ import annotations

import os
from pathlib import Path
from typing import Optional

try:
    import fcntl
except ImportError:  # Windows
    fcntl = None


class LockAlreadyHeld(RuntimeError):
    pass


class FileLock:
    """单实例锁：以内核 flock 为准，文件是否存在不代表被占用。

    持锁进程被强杀时内核自动释放锁，残留文件不会挡住下一次任务。
    没有 flock 的平台（Windows）只能以文件是否存在判断。
    """

    def __init__(self, path: str) -> None:
        self.path = Path(path)
        self._fd: Optional[int] = None

    def acquire(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        flags = os.O_CREAT | os.O_RDWR | (os.O_NOFOLLOW if fcntl is not None else os.O_EXCL)
        try:
            fd = os.open(str(self.path), flags, 0o600)
        except FileExistsError as exc:
            raise LockAlreadyHeld(f"lock already held: {self.path}") from exc
        try:
            if fcntl is not None:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            # 打开与加锁之间，上一个持有者可能刚删除该文件；锁住已删除的文件不算持锁。
            if not os.path.samestat(os.fstat(fd), os.stat(self.path)):
                raise FileNotFoundError(self.path)
            os.ftruncate(fd, 0)
            os.write(fd, str(os.getpid()).encode("utf-8"))
        except (BlockingIOError, FileNotFoundError) as exc:
            os.close(fd)
            raise LockAlreadyHeld(f"lock already held: {self.path}") from exc
        except BaseException:
            os.close(fd)
            raise
        self._fd = fd

    def release(self) -> None:
        if self._fd is None:
            return
        fd, self._fd = self._fd, None
        if fcntl is None:  # Windows 不能删除仍打开的文件
            os.close(fd)
            self.path.unlink(missing_ok=True)
            return
        # 先删文件再放锁，避免误删下一个持有者的文件。
        try:
            self.path.unlink(missing_ok=True)
        finally:
            os.close(fd)

    def __enter__(self) -> "FileLock":
        self.acquire()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.release()
