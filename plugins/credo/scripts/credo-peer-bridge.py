#!/usr/bin/env python3
"""credo-peer-bridge.py - the work of hooks/credo-peer-bridge.sh in one process.

Usage: credo-peer-bridge.py <current profile dir> <home dir> <budget seconds>

Mirrors the live session descriptors of every sibling profile (<home>/.claude*/sessions)
into <current profile>/sessions as regular files tagged "credoPeerBridge", and prunes our
own copies whose session died. The safety rules, the markers and the file layout are the
ones described in hooks/credo-peer-bridge.sh.

Why one Python process: the former pure-shell loop forked grep, basename and printf per
descriptor and per marker (about 600 processes per run with ~150 descriptors). On a loaded
machine one fork + exec costs 3-17 ms, so one run took 2-10 s and hit the 10 s hook timeout
on UserPromptSubmit.

Time budget (fail-open): the run stops at the deadline and leaves the remaining work for the
next run. It never waits on a lock (none is used) and never touches the network.
Always exits 0.
"""

import fnmatch
import json
import os
import re
import subprocess
import sys
import time

MARK = "credoPeerBridge"
LAN_MARK = "credoPeerLan"
WIN_MARK = "credoWinBridge"
FOREIGN_MARKS = (MARK, LAN_MARK, WIN_MARK)
TMP_RE = re.compile(r"^\.credo-bridge\..*\.tmp\.([^.]*)$")
PID_RE = re.compile(r"^[0-9]+$")


class Budget(Exception):
    """The time budget is used up: stop, the next run continues."""


def make_alive():
    """Return pid -> True/False/None (None = liveness unknown, touch nothing)."""
    if os.name == "nt":
        # Session pids are Windows pids here; os.kill(pid, 0) would send CTRL_C_EVENT.
        # One tasklist call for all pids instead of one per pid.
        try:
            out = subprocess.run(["tasklist", "/FO", "CSV", "/NH"], capture_output=True,
                                 text=True, timeout=3).stdout
        except Exception:
            return lambda pid: None
        live = set()
        for line in out.splitlines():
            cols = [c.strip('"') for c in line.split('","')]
            if len(cols) > 1 and PID_RE.match(cols[1]):
                live.add(int(cols[1]))
        if not live:
            return lambda pid: None
        return lambda pid: pid in live

    def alive(pid):
        if pid <= 0:
            return False
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except PermissionError:
            return False                    # another user's process (pid reused): as kill -0
        except (OverflowError, ValueError):
            return False                    # larger than any pid: never alive
        except OSError:
            return None
        return True
    return alive


def proc_start(pid):
    """Field 22 (starttime) of /proc/<pid>/stat as a string, None when unknown (no
    /proc, e.g. native Windows or macOS)."""
    try:
        with open("/proc/%d/stat" % int(pid)) as fh:
            data = fh.read()
        return data[data.rfind(")") + 2:].split()[19]
    except Exception:
        return None


def reused(pid, d):
    """True when the live pid is not the process of descriptor d: d records a
    procStart and /proc says the pid started at another time (the pid was reused
    after that session instance ended or restarted). Unknown either way: False."""
    want = d.get("procStart") if isinstance(d, dict) else None
    if want in (None, ""):
        return False
    cur = proc_start(pid)
    return cur is not None and cur != str(want)


def load_dict(path):
    try:
        with open(path, "rb") as fh:
            raw = fh.read(1 << 20)
        d = json.loads(raw.decode("utf-8"))
    except Exception:
        return None
    return d if isinstance(d, dict) else None


def has_key(path, key):
    """The marker must be a real top-level JSON key; the byte check skips the parse."""
    try:
        with open(path, "rb") as fh:
            raw = fh.read(1 << 20)
    except OSError:
        return False
    if ('"%s"' % key).encode() not in raw:
        return False
    try:
        d = json.loads(raw.decode("utf-8"))
    except Exception:
        return False
    return isinstance(d, dict) and key in d


def remove(path):
    try:
        os.remove(path)
    except OSError:
        pass


def pid_of(name):
    stem = name[:-5] if name.endswith(".json") else ""
    return int(stem) if PID_RE.match(stem) else None


def run(cur_cfg, home, deadline):
    alive = make_alive()

    def check():
        if time.monotonic() >= deadline:
            raise Budget()

    cur_sess = os.path.join(cur_cfg, "sessions")
    names = sorted(os.listdir(cur_sess))

    # housekeeping: our temp files from dead runs only
    for name in names:
        m = TMP_RE.match(name)
        if not m:
            continue
        check()
        owner = int(m.group(1)) if PID_RE.match(m.group(1)) else None
        if owner is None or alive(owner) is False:
            remove(os.path.join(cur_sess, name))

    # 1) prune stale entries we own
    v1_pattern = os.path.join(home, ".claude*", "sessions", "*.json")
    for name in names:
        if not name.endswith(".json"):
            continue
        check()
        entry = os.path.join(cur_sess, name)
        if os.path.islink(entry):
            try:
                target = os.readlink(entry)
            except OSError:
                continue
            if fnmatch.fnmatchcase(target, v1_pattern):
                remove(entry)
            continue
        if not os.path.isfile(entry) or not has_key(entry, MARK):
            continue
        pid = pid_of(name)
        if pid is None or alive(pid) is False or reused(pid, load_dict(entry)):
            remove(entry)               # dead, or an ended instance whose pid was reused

    # 2) mirror live sibling descriptors; each sessions/ dir once (a profile whose
    # sessions/ is a symlink to ours or to another sibling's is skipped)
    seen = {os.path.realpath(cur_sess)}
    cur_real = os.path.realpath(cur_cfg)
    try:
        profiles = sorted(n for n in os.listdir(home) if n.startswith(".claude"))
    except OSError:
        return
    for prof in profiles:
        sib_cfg = os.path.join(home, prof)
        if sib_cfg == cur_cfg or os.path.realpath(sib_cfg) == cur_real:
            continue
        sib_sess = os.path.join(sib_cfg, "sessions")
        if not os.path.isdir(sib_cfg) or not os.path.isdir(sib_sess):
            continue
        real = os.path.realpath(sib_sess)
        if real in seen:
            continue
        seen.add(real)
        try:
            sib_names = sorted(os.listdir(sib_sess))
        except OSError:
            continue                        # an unreadable sibling never stops the others
        for name in sib_names:
            pid = pid_of(name)
            if pid is None:
                continue
            check()
            src = os.path.join(sib_sess, name)
            if os.path.islink(src) or not os.path.isfile(src):
                continue
            if alive(pid) is not True:      # cheapest test first: most files are stale
                continue
            d = load_dict(src)
            if d is None or any(k in d for k in FOREIGN_MARKS):
                continue                    # loop-safety, never a LAN / win-bridge copy
            if reused(pid, d):
                continue                    # an ended instance whose pid was reused
            dst = os.path.join(cur_sess, name)
            if os.path.lexists(dst):
                if not has_key(dst, MARK):
                    continue                # a real local session: never touch it
                try:
                    if os.path.getmtime(src) <= os.path.getmtime(dst):
                        continue            # refresh only when the source is newer
                except OSError:
                    continue
            d[MARK] = True
            d[MARK + "From"] = sib_cfg
            tmp = os.path.join(cur_sess, ".credo-bridge.%d.tmp.%d" % (pid, os.getpid()))
            try:
                with open(tmp, "w") as fh:
                    fh.write(json.dumps(d))
                os.replace(tmp, dst)
            except OSError:
                remove(tmp)


def main(argv):
    if len(argv) < 4:
        return 0
    cur_cfg, home = argv[1].rstrip("/\\") or argv[1], argv[2].rstrip("/\\") or argv[2]
    try:
        budget = min(5.0, max(0.0, float(argv[3])))
    except ValueError:
        budget = 2.5
    deadline = time.monotonic() + budget
    try:
        run(cur_cfg, home, deadline)
    except Budget:
        pass
    except Exception:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
