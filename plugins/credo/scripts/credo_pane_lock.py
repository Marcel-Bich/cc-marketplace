"""credo_pane_lock.py - the one typing lock per tmux pane, shared by every credo tool that
types into a Claude Code session pane: credo-reminder.py, credo-self-compact.py,
credo-self-reload.py, credo-self-restart.py (all through credo_pane_wake or directly) and
credo_owner_type.py.

Why: each writer checks that the input field is empty and then types. Without a lock two
writers can pass their check at the same moment and both type into the same field; the
field then holds both texts and neither is submitted. The lock is held from the writer's
last empty-input check through typing and Enter, so the check and the typing form one step.

How: an exclusive fcntl.flock on a lock file keyed by the tmux server socket and the pane id.
The kernel drops the lock when the holding process exits, so a crashed writer never leaves a
stale lock. The lock is reentrant inside one process (a writer that holds it may call a helper
that takes it again).

Where: CREDO_PANE_LOCK_DIR when set (tests), else the directory of the tmux socket (tmux keeps
it private to the user, and every writer that targets that server derives the same path from
the same socket, whatever profile or environment it runs in), else a private per-user
directory under /tmp. A directory that is not a real directory owned by this user is never
used. Without fcntl (no POSIX platform) or without a usable directory the lock is skipped and
the writers behave as before (their own empty-input checks still apply).

Python 3 stdlib only.
"""

import hashlib
import os
import re
import stat
import time

try:
    import fcntl
except ImportError:  # pragma: no cover - not a POSIX platform, tmux is not there either
    fcntl = None

POLL = 0.2
PANE_RE = re.compile(r"%[0-9]+")

# lock path -> [fd, depth] of the locks this process holds (reentrancy)
_HELD = {}


class Busy(Exception):
    """The lock could not be taken in time (another writer types into the pane)."""


def default_socket():
    """The socket path tmux uses without -S (TMUX_TMPDIR or /tmp, then tmux-<uid>/default)."""
    base = os.environ.get("TMUX_TMPDIR") or "/tmp"
    return os.path.join(base, "tmux-%d" % os.getuid(), "default")


def _private_dir(path):
    """True when `path` is a real directory (no symlink) owned by this user that no other
    user can write to."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return (stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and
            not st.st_mode & (stat.S_IWGRP | stat.S_IWOTH))


def lock_dir(socket=None):
    """The directory for the lock files of panes on `socket`, or None when none is usable."""
    explicit = os.environ.get("CREDO_PANE_LOCK_DIR")
    if explicit:
        try:
            os.makedirs(explicit, mode=0o700, exist_ok=True)
        except OSError:
            return None
        return explicit if _private_dir(explicit) else None
    sock_dir = os.path.dirname(os.path.realpath(socket or default_socket()))
    if _private_dir(sock_dir):
        return sock_dir
    fallback = "/tmp/credo-pane-locks-%d" % os.getuid()
    try:
        os.makedirs(fallback, mode=0o700, exist_ok=True)
    except OSError:
        return None
    return fallback if _private_dir(fallback) else None


def lock_name(pane, socket=None):
    """File name of the lock of `pane` on `socket`: the same for every writer of that pane."""
    sock = os.path.realpath(socket or default_socket())
    digest = hashlib.sha256(sock.encode("utf-8", "replace")).hexdigest()[:16]
    return "credo-pane-%s-%s.lock" % (digest, (pane or "").lstrip("%"))


class PaneLock(object):
    """The typing lock of one pane. acquire()/release(), or `with lock.held(wait):`."""

    def __init__(self, pane, socket=None):
        self.pane, self.socket = pane, socket
        self.path = None
        if fcntl is not None and PANE_RE.fullmatch(pane or ""):
            d = lock_dir(socket)
            if d:
                self.path = os.path.join(d, lock_name(pane, socket))
        self.owned = 0  # acquisitions of this object not yet released

    @property
    def enabled(self):
        return self.path is not None

    def _open(self):
        flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
        return os.open(self.path, flags, 0o600)

    def acquire(self, wait=0.0, should_stop=None, poll=POLL):
        """Take the lock, waiting up to `wait` seconds (float("inf") waits for good) while
        another process holds it. should_stop() is polled meanwhile; when it turns true the
        wait ends. True when the lock is held now (or the lock is disabled), False otherwise."""
        if not self.enabled:
            self.owned += 1
            return True
        held = _HELD.get(self.path)
        if held:
            held[1] += 1
            self.owned += 1
            return True
        try:
            fd = self._open()
        except OSError:
            self.path = None  # unusable lock file: behave as without a lock
            self.owned += 1
            return True
        end = time.monotonic() + max(0.0, float(wait))
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                pass
            except OSError:
                os.close(fd)
                self.path = None
                self.owned += 1
                return True
            if (should_stop and should_stop()) or time.monotonic() >= end:
                os.close(fd)
                return False
            time.sleep(min(poll, max(0.0, end - time.monotonic())))
        _HELD[self.path] = [fd, 1]
        self.owned += 1
        return True

    def release(self):
        """Give back one acquisition of this object; the file lock goes with the last one."""
        if self.owned <= 0:
            return
        self.owned -= 1
        if not self.enabled:
            return
        held = _HELD.get(self.path)
        if not held:
            return
        held[1] -= 1
        if held[1] <= 0:
            del _HELD[self.path]
            try:
                fcntl.flock(held[0], fcntl.LOCK_UN)
            finally:
                os.close(held[0])

    def held(self, wait=0.0, should_stop=None):
        """Context manager: the lock for the block. Raises Busy when it is not taken."""
        return _Held(self, wait, should_stop)


class _Held(object):
    def __init__(self, lock, wait, should_stop):
        self.lock, self.wait, self.should_stop = lock, wait, should_stop

    def __enter__(self):
        if not self.lock.acquire(self.wait, self.should_stop):
            raise Busy("another credo writer is typing into pane %s" % self.lock.pane)
        return self.lock

    def __exit__(self, *exc):
        self.lock.release()
        return False


def for_plan(plan):
    """The lock of the pane a credo plan targets (plan["pane"], plan.get("socket"))."""
    return PaneLock(plan.get("pane"), plan.get("socket"))


def held_by_me(pane, socket=None):
    """True when this process holds the lock of `pane` (tests and assertions)."""
    lock = PaneLock(pane, socket)
    return bool(lock.path and lock.path in _HELD)
