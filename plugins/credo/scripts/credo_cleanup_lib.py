"""credo_cleanup_lib.py - shared code of the provenance ledger (credo-ledger.py, the hooks)
and the cleanup helper (credo-cleanup.py).

Idea: in doubt, report, never delete. Hooks record per session what each tool call created (a
PreToolUse time mark, then every entry born after it in the watched roots via statx birth time,
and a file or topmost new directory a Write/Edit call created). Subagents share the session id.
The ledger is a report: the helper deletes without a prompt only inside the session TMPDIR and
scratchpad (named by a session id bound to the caller's process tree), single files a successful
Write/Edit call of the session created in a temp dir (exact transcript match), and known
build-output dirs of a hydra worktree the session created. An explicit own-rm (#248) also takes
such own files and literal Bash write targets anywhere else, and a directory the Write tool
created when every inode in it is ledger-proven; a moved or renamed entry is found again by its
identity (dev+inode+birth). The ledger cleans itself: removed entries are dropped by a rewrite,
a boyscout pass prunes dead entries in small batches. Every delete re-checks
the whole tree (birth times, modification times, mounts, repositories, processes, idle time) and
refuses a hard denylist. No path or switch of this code comes from the environment (the home is
read from the password database); tests set OVERRIDES through their own shim.

Layout (all local, never versioned):
  state dir   ~/.local/state/credo/cleanup
    ledger/<session_id>.jsonl   append-only records and events (removed, moved)
    marks/<session_id>/<t0>_<tool_use_id>   time marks of running tool calls
    windows.log                 closed tool-call windows of all sessions (ambiguity check)
    windows-info.log            #252: what each closed call may have created ("sid t0 t1 <json>")
    jobs/                       background scan jobs
    hints/<session_id>.json|.note   #252: leftover-hint state and the queued hint line
    win-tmp/<session_id>        #308 (WSL): path of the session's folder in the Windows temp folder
    cleanup.log                 every removal, refusal and failure
    stamps/                     once-per-day / once-per-hour markers
  keep dir    ~/.local/share/credo/keep  (keep-list.json inside)
  session tmp /tmp/credo-tmp-<uid> (private, 0700); one dir per session id (a UUID)
  Windows tmp %TEMP%\\credo-wsl-tmp\\<session_id> (WSL, on request only, #308)

Everything here fails soft: callers catch exceptions; a hook never blocks on an error.

Native Windows (NT, a real CPython under Git Bash; stdlib + ctypes only). Same rules, Windows
facts: the home and the temp dirs come from the known-folder API (never from the environment);
the session tmp base is <LocalAppData>\\Temp\\credo-tmp, the scratchpads live in
<LocalAppData>\\Temp\\claude; birth time is the NTFS creation time (st_birthtime), device+inode
the volume serial + file id (os.lstat, never a cached DirEntry, whose ids are 0 there); "owned by
this user" is the owner SID of the object, "private" additionally a location inside the user's
LocalAppData (per-user ACL). Paths compare case-insensitively (normcase). Only local fixed
NTFS/ReFS volumes count; anything else (network share, UNC, removable, FAT) is report-only. A
junction, symlink or any other reparse point is never followed, never recursed into and never
deleted: a tree that holds one is report-only. There is no equally strong Windows equivalent of
the open-file and cwd check of other processes (/proc), so every delete that needs it (own-rm,
purge, sweep) is report-only on Windows; the delete itself works on handles opened without
following reparse points, pins every directory on the way (no FILE_SHARE_DELETE, so nothing can
be renamed or swapped meanwhile) and re-checks volume serial + file id before it marks an object
for deletion.
"""
import ctypes
import ctypes.util
import filecmp
import glob
import hashlib
import json
import ntpath
import os
import re
import socket
import stat
import subprocess
import sys
import time

# pwd is POSIX only; importing this file must never crash on a native Windows Python.
try:
    import pwd
except ImportError:
    pwd = None

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import credo_lock  # noqa: E402
import credo_platform  # noqa: E402

# Windows code paths; the nt-simulation tests flip this (with the ctypes helpers patched)
NT = credo_platform.IS_NT

# Claude Code session ids are UUIDs; nothing else is accepted, so an id can never name or escape
# a directory (no "..", no "/", no ordinary folder names)
SID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

# Test-only configuration. Runtime code never reads paths or switches of the cleanup from the
# environment (an env prefix on a helper call must not widen what it may delete). The test suite
# fills this dict through a shim it generates in its own fixture dir; nothing else sets it.
OVERRIDES = {}


def ov(key, default=None):
    return OVERRIDES.get(key, default)


# --------------------------------------------------------------------------- paths


def home():
    """The user's home from the password database (not $HOME, which a command can prefix);
    on Windows from the known-folder API (not %USERPROFILE%)."""
    h = ov("home")
    if not h and NT:
        h = nt_known_folder("profile")
    if not h:
        try:
            h = pwd.getpwuid(os.getuid()).pw_dir
        except (KeyError, AttributeError):
            h = os.path.expanduser("~")
    return os.path.realpath(h)


def state_dir():
    return os.path.realpath(ov("state") or os.path.join(home(), ".local", "state", "credo", "cleanup"))


def keep_root():
    return os.path.realpath(ov("keep_root") or os.path.join(home(), ".local", "share", "credo", "keep"))


def keep_list_path():
    return os.path.join(keep_root(), "keep-list.json")


def tmp_base():
    """The session tmp base (absolute, NOT resolved: private_dir checks it is no symlink)."""
    if ov("tmp_base"):
        return os.path.abspath(ov("tmp_base"))
    if NT:
        return os.path.join(nt_temp_dir(), "credo-tmp")
    return os.path.abspath("/tmp/credo-tmp-%d" % os.getuid())


def scratch_base():
    if ov("scratch_base"):
        return os.path.abspath(ov("scratch_base"))
    if NT:
        return os.path.join(nt_temp_dir(), "claude")
    return os.path.abspath("/tmp/claude-%d" % os.getuid())


def session_tmp(sid):
    return os.path.join(tmp_base(), sid)


def valid_sid(sid):
    return bool(sid) and bool(SID_RE.match(sid))


def private_dir(path, mode_0700=True):
    """True when path (not resolved) is a real directory of this user, no symlink, and (with
    mode_0700) not accessible to anybody else. Windows: no reparse point, owner SID is this
    user, and with mode_0700 inside the user's LocalAppData (per-user ACL)."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    if NT:
        if not stat.S_ISDIR(st.st_mode) or is_reparse(st) or stat.S_ISLNK(st.st_mode):
            return False
        if mode_0700 and not nt_private_location(path):
            return False
        if not nt_owner_is_me(path):
            return False
        return norm(os.path.realpath(path)) == norm(path)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        return False
    if mode_0700 and stat.S_IMODE(st.st_mode) & 0o077:
        return False
    return os.path.realpath(path) == path


def ledger_path(sid):
    return os.path.join(state_dir(), "ledger", sid + ".jsonl")


def log_path():
    return os.path.join(state_dir(), "cleanup.log")


def ensure_dir(path, mode=0o700):
    os.makedirs(path, mode=mode, exist_ok=True)


def now():
    return time.time()


def iso(ts=None):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(ts if ts is not None else now()))


def log(msg):
    try:
        ensure_dir(state_dir())
        with open(log_path(), "a", encoding="utf-8") as fh:
            fh.write("%s %s\n" % (iso(), msg.replace("\n", " ")))
    except OSError:
        pass


# --------------------------------------------------------------------------- Windows facts

FA_SYSTEM = 0x4
FA_REPARSE_POINT = 0x400
FA_OFFLINE = 0x1000
FA_RECALL_ON_OPEN = 0x40000
FA_RECALL_ON_DATA_ACCESS = 0x400000
_NT_SPECIAL = FA_SYSTEM | FA_OFFLINE | FA_RECALL_ON_OPEN | FA_RECALL_ON_DATA_ACCESS
_SEPS = "\\/"

_KNOWN_FOLDERS = {  # FOLDERID_* GUIDs (KnownFolders.h)
    "profile": "5E6C858F-0E22-4760-9AFE-EA3317B67173",
    "local_appdata": "F1B32785-6FBA-4FCF-9D55-7B8E7F157091",
    "roaming_appdata": "3EB685DB-65F9-4CF6-A03A-E3EF65729F3D",
    "windows": "F38BF404-1D43-42F2-9305-67DE0B28FC23",
    "program_files": "905E63B6-C1BF-494E-B29C-65B732D3D21A",
    "program_files_x86": "7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E",
    "program_data": "62AB5D82-FDC1-4DC3-A9DD-070D1D495D97",
    "user_profiles": "0762D272-C50A-4BB0-A382-697DCD729B80",
}
_KF_CACHE = {}


def norm(p):
    """Comparison form of a path: Windows case-insensitive (normcase), POSIX unchanged."""
    if NT:
        return os.path.normcase(os.path.normpath(p))
    return p


def strip_sep(p):
    """p without trailing separators (a root keeps its own form)."""
    q = p.rstrip(_SEPS if NT else "/")
    return q or p


def same_path(a, b):
    return norm(a) == norm(b) if NT else a == b


def attrs(st):
    return getattr(st, "st_file_attributes", 0) or 0


def is_reparse(st):
    """A junction, symlink, mount point, cloud placeholder, AF_UNIX socket or any other
    reparse point (Windows attribute; a POSIX symlink is S_ISLNK, not this)."""
    return bool(attrs(st) & FA_REPARSE_POINT)


def link_like(path):
    """A symlink, or on Windows any reparse point (a junction is no symlink to islink)."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return stat.S_ISLNK(st.st_mode) or (NT and is_reparse(st))


def lstat_entry(de):
    """lstat of a scandir entry. Windows: a fresh os.lstat, since a DirEntry's cached stat
    has st_dev = st_ino = 0 there."""
    if NT:
        return os.lstat(de.path)
    return de.stat(follow_symlinks=False)


def owned_by_me(path, st):
    if NT:
        return nt_owner_is_me(path)
    return st.st_uid == os.getuid()


def nt_known_folder(name):
    """Path of a Windows known folder (SHGetKnownFolderPath), independent of the environment.
    Raises OSError when unknown (callers fail closed)."""
    if ov("nt_folders") and name in ov("nt_folders"):
        return ov("nt_folders")[name]
    if name in _KF_CACHE:
        return _KF_CACHE[name]
    import uuid
    from ctypes import wintypes
    guid = (ctypes.c_ubyte * 16).from_buffer_copy(uuid.UUID(_KNOWN_FOLDERS[name]).bytes_le)
    shell32 = ctypes.WinDLL("shell32")
    ole32 = ctypes.WinDLL("ole32")
    shell32.SHGetKnownFolderPath.argtypes = (ctypes.c_void_p, wintypes.DWORD, wintypes.HANDLE,
                                             ctypes.POINTER(ctypes.c_wchar_p))
    shell32.SHGetKnownFolderPath.restype = ctypes.c_long
    ole32.CoTaskMemFree.argtypes = (ctypes.c_void_p,)
    out = ctypes.c_wchar_p()
    hr = shell32.SHGetKnownFolderPath(ctypes.byref(guid), 0, None, ctypes.byref(out))
    try:
        if hr != 0 or not out.value:
            raise OSError("known folder %s unavailable (0x%x)" % (name, hr & 0xFFFFFFFF))
        _KF_CACHE[name] = out.value
    finally:
        if out:
            ole32.CoTaskMemFree(out)
    return _KF_CACHE[name]


def nt_temp_dir():
    """<LocalAppData>\\Temp, the per-user temp dir (not %TEMP%, which a command can prefix)."""
    return os.path.join(nt_known_folder("local_appdata"), "Temp")


def nt_private_location(path):
    """Windows stand-in for mode 0700: below the user's LocalAppData, whose default ACL grants
    only this user, SYSTEM and administrators access."""
    try:
        la = nt_known_folder("local_appdata")
    except OSError:
        return False
    return is_under(path, la) and not same_path(path, la)


def nt_owner_is_me(path):
    """True when the owner SID of path (not followed) is this process's user SID, or the
    default owner SID of its access token (what this process itself would own). Any error ->
    False."""
    if ov("nt_owner_is_me") is not None:
        return bool(ov("nt_owner_is_me"))
    try:
        from ctypes import wintypes
        advapi = ctypes.WinDLL("advapi32", use_last_error=True)
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        advapi.GetNamedSecurityInfoW.argtypes = (
            wintypes.LPCWSTR, ctypes.c_int, wintypes.DWORD, ctypes.POINTER(ctypes.c_void_p),
            ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(ctypes.c_void_p),
            ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(ctypes.c_void_p))
        advapi.GetNamedSecurityInfoW.restype = wintypes.DWORD
        advapi.OpenProcessToken.argtypes = (wintypes.HANDLE, wintypes.DWORD,
                                            ctypes.POINTER(wintypes.HANDLE))
        advapi.GetTokenInformation.argtypes = (wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                               wintypes.DWORD, ctypes.POINTER(wintypes.DWORD))
        advapi.EqualSid.argtypes = (ctypes.c_void_p, ctypes.c_void_p)
        advapi.IsValidSid.argtypes = (ctypes.c_void_p,)
        k32.GetCurrentProcess.restype = wintypes.HANDLE
        k32.CloseHandle.argtypes = (wintypes.HANDLE,)
        k32.LocalFree.argtypes = (ctypes.c_void_p,)
        owner, sd = ctypes.c_void_p(), ctypes.c_void_p()
        # SE_FILE_OBJECT = 1, OWNER_SECURITY_INFORMATION = 1; a reparse point is not followed
        # only when opened as such, so callers have already refused reparse points
        if advapi.GetNamedSecurityInfoW(path, 1, 1, ctypes.byref(owner), None, None, None,
                                        ctypes.byref(sd)) != 0:
            return False
        try:
            tok = wintypes.HANDLE()
            if not advapi.OpenProcessToken(k32.GetCurrentProcess(), 0x0008, ctypes.byref(tok)):
                return False
            try:
                if not owner.value or not advapi.IsValidSid(owner):
                    return False
                # TokenUser (1): this user; TokenOwner (4): the default owner of what this
                # process creates (an elevated admin process creates objects owned by the
                # Administrators group, as root on Linux owns what it creates)
                for cls in (1, 4):
                    need = wintypes.DWORD(0)
                    advapi.GetTokenInformation(tok, cls, None, 0, ctypes.byref(need))
                    buf = ctypes.create_string_buffer(max(need.value, 64))
                    if not advapi.GetTokenInformation(tok, cls, buf, len(buf), ctypes.byref(need)):
                        continue
                    sid = ctypes.c_void_p.from_buffer(buf).value  # first field: the PSID
                    if sid and advapi.EqualSid(owner, ctypes.c_void_p(sid)):
                        return True
                return False
            finally:
                k32.CloseHandle(tok)
        finally:
            k32.LocalFree(sd)
    except (OSError, AttributeError, ValueError):
        return False


def nt_volume_refusal(p):
    """Reason when p is not on a local fixed NTFS/ReFS volume (drive letter path), else None.
    Network shares, UNC and device paths, removable media and file systems without stable file
    ids (FAT, exFAT) are report-only on Windows."""
    if ov("nt_volume_ok") is not None:
        return None if ov("nt_volume_ok") else "not a local fixed NTFS/ReFS volume (test)"
    drive, _ = ntpath.splitdrive(os.path.abspath(p))
    if len(drive) != 2 or drive[1] != ":":
        return "not on a local drive letter (UNC, network or device path): report only on Windows"
    root = drive + "\\"
    try:
        from ctypes import wintypes
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.GetDriveTypeW.argtypes = (wintypes.LPCWSTR,)
        k32.GetVolumeInformationW.argtypes = (
            wintypes.LPCWSTR, wintypes.LPWSTR, wintypes.DWORD, ctypes.POINTER(wintypes.DWORD),
            ctypes.POINTER(wintypes.DWORD), ctypes.POINTER(wintypes.DWORD), wintypes.LPWSTR,
            wintypes.DWORD)
        if k32.GetDriveTypeW(root) != 3:  # DRIVE_FIXED
            return "%s is no local fixed drive (network, removable or absent): report only" % drive
        fs = ctypes.create_unicode_buffer(64)
        if not k32.GetVolumeInformationW(root, None, 0, None, None, None, fs, 64):
            return "%s: volume information unreadable: report only" % drive
        if fs.value not in ("NTFS", "ReFS"):
            return "%s is %s, not NTFS/ReFS (no stable file ids): report only" % (drive, fs.value)
    except (OSError, AttributeError, ValueError):
        return "volume of %s unknown: report only" % drive
    return None


def nt_system_refusal(p):
    """Windows counterpart of SYSTEM_DENY: drive roots and their first level, the Windows,
    Program Files and ProgramData trees, and the per-user AppData / temp roots themselves."""
    drive, rest = ntpath.splitdrive(os.path.abspath(p))
    if len([c for c in rest.split(os.sep) if c]) <= 1:
        return "system or root-level path"
    for name in ("windows", "program_files", "program_files_x86", "program_data"):
        try:
            root = nt_known_folder(name)
        except (OSError, KeyError):
            continue
        if is_under(p, root) or is_under(root, p):
            return "system path (%s)" % root
    try:
        la = nt_known_folder("local_appdata")
        roots = [la, os.path.dirname(la), nt_known_folder("roaming_appdata"), nt_temp_dir()]
    except OSError:
        return "known folders unavailable: report only"
    for root in roots:
        if is_under(root, p):
            return "a per-user AppData or temp root, or one of its parents"
    return None


# --------------------------------------------------------------------------- statx

_STATX_BTIME = 0x800
_AT_FDCWD = -100
_AT_SYMLINK_NOFOLLOW = 0x100
_libc = None
_statx_ok = None


def _statx_fn():
    global _libc, _statx_ok
    if _statx_ok is None:
        _statx_ok = False
        if ov("no_btime"):
            return None
        try:
            _libc = ctypes.CDLL(ctypes.util.find_library("c") or "libc.so.6", use_errno=True)
            _libc.statx  # noqa: B018 - attribute lookup raises when glibc has no statx
            _statx_ok = True
        except (OSError, AttributeError):
            _statx_ok = False
    return _libc.statx if _statx_ok else None


def birth_of(st):
    """Birth time from a Windows stat result: st_birthtime (Python 3.12+), else st_ctime, which
    is the creation time on Windows before 3.12. None when unknown."""
    bt = getattr(st, "st_birthtime", None)
    if bt is None and NT:
        bt = st.st_ctime
    return bt if bt and bt > 0 else None


def birth_time(path, dir_fd=None):
    """Birth time of path (relative to dir_fd when given; no symlink follow) in seconds, or None
    when unknown. Windows: the NTFS creation time of the object itself (os.lstat)."""
    if NT:
        if ov("no_btime"):
            return None
        try:
            return birth_of(os.lstat(path))
        except OSError:
            return None
    fn = _statx_fn()
    if fn is None:
        return None
    buf = ctypes.create_string_buffer(256)
    rc = fn(_AT_FDCWD if dir_fd is None else dir_fd, os.fsencode(path), _AT_SYMLINK_NOFOLLOW,
            _STATX_BTIME, buf)
    if rc != 0:
        return None
    mask = int.from_bytes(buf.raw[0:4], "little")
    if not mask & _STATX_BTIME:
        return None
    sec = int.from_bytes(buf.raw[80:88], "little", signed=True)
    nsec = int.from_bytes(buf.raw[88:92], "little")
    if sec <= 0:
        return None
    return sec + nsec / 1e9


def kind_of(st):
    if NT and is_reparse(st) and not stat.S_ISLNK(st.st_mode):
        return "reparse"
    if stat.S_ISLNK(st.st_mode):
        return "link"
    if stat.S_ISDIR(st.st_mode):
        return "dir"
    if stat.S_ISREG(st.st_mode):
        return "file"
    return "other"


# --------------------------------------------------------------------------- ledger


class Locked:
    """Exclusive lock (credo_lock: flock / msvcrt) on <file>.lock for a with block."""

    def __init__(self, path):
        self.path = path + ".lock"
        self.fh = None

    def __enter__(self):
        ensure_dir(os.path.dirname(self.path))
        self.fh = open(self.path, "a")
        credo_lock.lock(self.fh)
        return self

    def __exit__(self, *exc):
        try:
            credo_lock.unlock(self.fh)
        finally:
            self.fh.close()


BOYSCOUT_BATCH = 32          # ledger entries checked per boyscout pass (#248)
BOYSCOUT_INTERVAL_S = 30.0   # a hook's ledger write runs a pass at most this often per session
STALE_GRACE_S = 86400.0      # a dead entry is dropped one day after it was first seen dead


def append_ledger(sid, records):
    if not records:
        return
    path = ledger_path(sid)
    ensure_dir(os.path.dirname(path))
    with Locked(path):
        with open(path, "a", encoding="utf-8") as fh:
            for r in records:
                fh.write(json.dumps(r, sort_keys=True) + "\n")
        _boyscout_locked(sid, ov("boyscout_interval_s", BOYSCOUT_INTERVAL_S))
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def _replay(lines):
    """{path: entry} from ledger lines (insertion order = file order of the first record)."""
    entries = {}
    for line in lines:
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if not isinstance(r, dict):
            continue
        ev = r.get("event", "record")
        p = r.get("path")
        if not isinstance(p, str):
            continue
        if ev == "record":
            old = entries.get(p)
            # keep the first record of a path while its inode is unchanged (evidence may grow)
            if old and old.get("ino") == r.get("ino") and old.get("dev") == r.get("dev"):
                if old.get("evidence") == "window" and r.get("evidence") != "window":
                    old["evidence"] = r.get("evidence")
                continue
            entries[p] = r
        elif ev == "removed":
            entries.pop(p, None)
        elif ev == "moved":
            old = entries.pop(p, None)
            to = r.get("to")
            if old is not None and isinstance(to, str):
                new = dict(old)
                new.update({"path": to, "dev": r.get("dev"), "ino": r.get("ino"), "kept": True})
                entries[to] = new
    return entries


def load_ledger(sid):
    """Replay the ledger: {path: entry} of the entries that are still owned (not removed)."""
    try:
        fh = open(ledger_path(sid), encoding="utf-8")
    except OSError:
        return {}
    with fh:
        return _replay(fh)


# --------------------------------------------------------------------------- ledger upkeep (#248)
# The ledger cleans itself: what own-rm removed is dropped (the file is rewritten, not only a
# "removed" line appended), and a boyscout pass checks a small batch of entries on each ledger
# write (rate-limited) or own-rm and drops those whose path is gone or holds another inode for
# longer than STALE_GRACE_S (the grace keeps a moved entry findable by its identity for a while).
# Every rewrite happens under the ledger lock that every writer takes, through a temp file and an
# atomic rename, so an append is never lost. Errors leave the ledger as it is (fail soft).


def _write_entries_locked(sid, entries):
    """Rewrite the ledger with one record per entry (caller holds the lock). False on error."""
    path = ledger_path(sid)
    tmp = path + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            for e in entries.values():
                r = dict(e)
                r["event"] = "record"
                fh.write(json.dumps(r, sort_keys=True) + "\n")
        try:
            os.chmod(tmp, 0o600)
        except OSError:
            pass
        os.replace(tmp, path)
        return True
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return False


def _read_locked(sid):
    try:
        with open(ledger_path(sid), encoding="utf-8") as fh:
            return _replay(fh)
    except OSError:
        return None


def rewrite_ledger(sid, change):
    """Apply change(entries) -> bool (True = rewrite) to the replayed ledger under its lock."""
    path = ledger_path(sid)
    if not os.path.exists(path):
        return False
    try:
        with Locked(path):
            entries = _read_locked(sid)
            if entries is None or not change(entries):
                return False
            return _write_entries_locked(sid, entries)
    except OSError:
        return False


def drop_from_ledger(sid, paths=(), idents=()):
    """Drop the entries of the given paths, and the entries of the given (dev, ino) identities whose
    recorded path no longer holds them (a removed tree's children, a moved entry). A hard-linked twin
    whose own path is still alive keeps its entry."""
    paths, idents = set(paths), set(idents)

    def change(entries):
        gone = [p for p, e in entries.items() if p in paths or
                ((e.get("dev"), e.get("ino")) in idents and not entry_alive(p, e))]
        for p in gone:
            entries.pop(p, None)
        return bool(gone)
    return rewrite_ledger(sid, change)


# --------------------------------------------------------------------------- caller tickets (#248)
# Which agent of the session calls the helper matters. The main agent may remove the material of the
# whole session (its own and its subagents'), a subagent only what it created itself. The agent id comes
# from Claude Code's hook input (agent_id, present only for a subagent's tool calls), never from the
# environment: the PreToolUse(Bash) hook writes a one-time ticket {agent} for every credo-cleanup.py
# own-rm / purge / keep call the command runs (literal helper path or $CREDO_CLEANUP; a ticket
# lives TICKET_TTL_S), keyed by the session and the exact argument
# list; the helper consumes the ticket that matches its own arguments. No ticket (helper path from a
# variable, a call inside a script, the hook off) means the caller is unknown, and then only the
# session-bound dirs (TMPDIR, scratchpad) are open, never ledger entries. Two different agents with
# the same pending argument list make the ticket ambiguous (unknown caller). Like the ledger itself,
# the ticket dir is guarded against tool calls that name it (mistakes), not against the same user
# writing it on purpose.

TICKET_TTL_S = 10.0  # the helper runs right after the PreToolUse hook; a stale ticket must not linger


def ticket_ttl():
    return float(ov("ticket_ttl_s", TICKET_TTL_S))


def _ticket_path(sid, args):
    key = hashlib.sha256(json.dumps(list(args), separators=(",", ":")).encode("utf-8")).hexdigest()
    return os.path.join(state_dir(), "tickets", sid, key + ".json")


def write_ticket(sid, args, agent):
    """Record that agent ("" = the main agent) is about to call the helper with args."""
    path = _ticket_path(sid, args)
    ensure_dir(os.path.dirname(path))
    t = now()
    with Locked(path):
        try:
            with open(path, encoding="utf-8") as fh:
                items = [i for i in json.load(fh) if isinstance(i, dict) and t - float(i.get("t", 0)) < ticket_ttl()]
        except (OSError, ValueError, TypeError):
            items = []
        items.append({"agent": agent or "", "t": round(t, 3)})
        with open(path, "w", encoding="utf-8") as fh:
            json.dump(items, fh)
    try:
        for name in os.listdir(os.path.dirname(path)):
            f = os.path.join(os.path.dirname(path), name)
            if t - os.lstat(f).st_mtime > 3600:
                os.unlink(f)  # tickets nobody consumed (the call failed before the helper ran)
    except OSError:
        pass


def take_ticket(sid, args):
    """The calling agent for args: "" (main agent), an agent id, or None (no fresh ticket, or tickets
    of different agents pending for the same arguments). The ticket is consumed."""
    if "caller" in OVERRIDES and OVERRIDES["caller"] is not None:
        return OVERRIDES["caller"]  # test suites only
    path = _ticket_path(sid, args)
    if not os.path.exists(path):
        return None
    t = now()
    try:
        with Locked(path):
            with open(path, encoding="utf-8") as fh:
                items = json.load(fh)
            os.unlink(path)
    except (OSError, ValueError):
        return None
    agents = {str(i.get("agent") or "") for i in items if isinstance(i, dict)
              and t - float(i.get("t", 0) or 0) < ticket_ttl()}
    return agents.pop() if len(agents) == 1 else None


def agent_refusal(e, caller):
    """Reason when the calling agent may not remove the ledger entry e, else None."""
    if caller is None:
        return ("report only: the calling agent is unknown (no hook ticket - call credo-cleanup.py by its "
                "literal path or $CREDO_CLEANUP with literal arguments in a Bash command), so no ledger entry goes")
    if caller == "":
        return None  # the main agent: its own material and that of its subagents
    if (e.get("agent_id") or "") != caller:
        return ("report only: created by another agent of this session (%s); a subagent removes only "
                "what it created itself, the main agent may remove it" % (e.get("agent_id") or "the main agent"))
    return None


def move_tree_entries(sid, src, dst):
    """A literal mv / git mv of the session moved src to dst (#248). Every entry at src or below it
    whose identity now lives at the matching path below dst follows it (one rewrite under the lock).
    A cross-file-system move gives new inodes, so nothing matches and nothing follows."""
    def change(entries):
        moved = False
        for p in [q for q in entries if is_under(q, src)]:
            new = dst + p[len(src):]
            e = entries[p]
            if not entry_alive(new, e):
                continue  # not this identity there (cross-file-system move, or moved on again)
            e = dict(entries.pop(p))
            e.setdefault("origin", p)
            e["path"] = new
            e.pop("stale_since", None)
            entries[new] = e
            moved = True
        return moved
    return rewrite_ledger(sid, change)


def entry_alive(p, e):
    """True when the path still holds the recorded dev+inode (and birth when recorded)."""
    try:
        st = os.lstat(p)
    except OSError:
        return False
    return st.st_dev == e.get("dev") and st.st_ino == e.get("ino") and same_birth(e, p)


def _cursor_path(sid):
    return ledger_path(sid)[:-len(".jsonl")] + ".cursor"


def _boyscout_locked(sid, min_interval):
    """One boyscout pass (caller holds the ledger lock): check BOYSCOUT_BATCH entries from the
    stored cursor on (wrapping), mark dead ones stale, drop those stale longer than the grace,
    clear the mark of revived ones. Rate-limited through the cursor file's mtime."""
    cur = _cursor_path(sid)
    t = now()
    try:
        if min_interval and t - os.stat(cur).st_mtime < min_interval:
            return
    except OSError:
        pass
    entries = _read_locked(sid)
    if not entries:
        return
    try:
        with open(cur, encoding="utf-8") as fh:
            pos = int(fh.read().strip() or 0)
    except (OSError, ValueError):
        pos = 0
    keys = list(entries)
    n = len(keys)
    batch = int(ov("boyscout_batch", BOYSCOUT_BATCH))
    pos = pos % n if n else 0
    picked = [keys[(pos + i) % n] for i in range(min(batch, n))]
    grace = float(ov("stale_grace_s", STALE_GRACE_S))
    changed = False
    for k in picked:
        e = entries[k]
        if entry_alive(k, e):
            if "stale_since" in e:
                e.pop("stale_since", None)
                changed = True
            continue
        since = e.get("stale_since")
        if not isinstance(since, (int, float)):
            e["stale_since"] = round(t, 3)
            changed = True
        elif t - since >= grace:
            entries.pop(k, None)
            changed = True
    if changed and not _write_entries_locked(sid, entries):
        return
    # the next pass starts at the first surviving entry after this batch
    nxt = 0
    for i in range(n):
        k = keys[(pos + len(picked) + i) % n]
        if k in entries:
            nxt = list(entries).index(k)
            break
    try:
        with open(cur, "w", encoding="utf-8") as fh:
            fh.write("%d\n" % nxt)
    except OSError:
        pass


def boyscout(sid, min_interval=0.0):
    """A boyscout pass under the ledger lock (own-rm, purge: min_interval 0)."""
    path = ledger_path(sid)
    if not os.path.exists(path):
        return
    try:
        with Locked(path):
            _boyscout_locked(sid, min_interval)
    except OSError:
        pass


def make_record(path, st, tool, evidence, kind, agent_id=None, ambiguous=None, btime=None):
    r = {
        "event": "record",
        "path": path,
        "dev": st.st_dev,
        "ino": st.st_ino,
        "type": kind_of(st),
        "btime": round(btime, 3) if btime else None,
        "ctime": round(st.st_ctime, 3),
        "tool": tool,
        "evidence": evidence,
        "root_kind": kind,
        "ts": iso(),
    }
    if r["type"] == "file":
        r["size"] = st.st_size
    if agent_id:
        r["agent_id"] = agent_id
    if ambiguous:
        r["ambiguous"] = sorted(ambiguous)
    return r


# --------------------------------------------------------------------------- sessions


def trusted_config_dir():
    """$CLAUDE_CONFIG_DIR only when it is a real directory of this user directly in the
    password-database home, named .claude*, and no symlink; else None (ignored)."""
    cfg = os.environ.get("CLAUDE_CONFIG_DIR")
    if not cfg:
        return None
    p = os.path.abspath(os.path.expanduser(cfg))
    if os.path.dirname(p) != home() or not os.path.basename(p).startswith(".claude"):
        return None
    return p if private_dir(p, mode_0700=False) else None


def profile_dirs():
    """Profile dirs used to bind a session id and to find its transcripts: ~/.claude* of the
    password-database home (plus a trusted $CLAUDE_CONFIG_DIR, see trusted_config_dir)."""
    dirs = set()
    cfg = trusted_config_dir()
    if cfg:
        dirs.add(cfg)
    for d in glob.glob(os.path.join(glob.escape(home()), ".claude*")):
        if private_dir(d, mode_0700=False):  # a real dir, no symlink to somewhere else
            dirs.add(d)
    if ov("profiles") is not None:  # tests: only these
        dirs = {os.path.realpath(p) for p in ov("profiles")}
    return sorted(dirs)


def pid_alive(pid):
    if os.name == "nt":  # os.kill(pid, 0) would send CTRL_C_EVENT there
        return credo_platform.pid_alive(pid)
    try:
        os.kill(int(pid), 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except (ValueError, TypeError, OSError):
        return False


def ancestor_pids():
    if NT:
        return set(credo_platform.ancestors(os.getpid()))
    pids, pid = [], os.getpid()
    for _ in range(64):
        pids.append(pid)
        try:
            with open("/proc/%d/stat" % pid, encoding="utf-8", errors="replace") as fh:
                pid = int(fh.read().rsplit(")", 1)[1].split()[1])
        except (OSError, ValueError, IndexError):
            break
        if pid <= 1:
            break
    return set(pids)


def sid_bound(sid):
    """(bound, reason): the session id belongs to the process tree of the caller - a live session
    descriptor (<profile>/sessions/<pid>.json) names it with a pid among the caller's ancestors.
    A live descriptor of that id with another pid (someone else's session) or no descriptor at
    all means not bound: the caller only gets reports."""
    mine = ancestor_pids()
    found_other = None
    for prof in profile_dirs():
        for f in glob.glob(os.path.join(glob.escape(prof), "sessions", "*.json")):
            try:
                with open(f, encoding="utf-8") as fh:
                    d = json.load(fh)
                pid = int(d.get("pid") or os.path.basename(f)[:-5])
            except (OSError, ValueError, TypeError):
                continue
            if d.get("sessionId") != sid:
                continue
            if NT and pid in mine and str(d.get("procStart") or "") != credo_platform.proc_start(pid):
                continue  # Windows reuses pids: the descriptor must carry this process's start
            if pid in mine:
                return True, None
            if pid_alive(pid):
                found_other = pid
    if found_other:
        return False, "session %s is alive in another process tree (pid %d)" % (sid, found_other)
    return False, "session id cannot be bound to the calling process tree"


def running_sessions():
    """Session ids with a live process descriptor (<profile>/sessions/<pid>.json)."""
    live = set()
    for prof in profile_dirs():
        for f in glob.glob(os.path.join(prof, "sessions", "*.json")):
            try:
                with open(f, encoding="utf-8") as fh:
                    d = json.load(fh)
            except (OSError, ValueError):
                continue
            sid = d.get("sessionId")
            pid = d.get("pid") or os.path.basename(f)[:-5]
            if sid and pid_alive(pid):
                live.add(sid)
    return live


# --------------------------------------------------------------------------- config


def local_config(timeout=3):
    """The cleanup block of the LOCAL config only (global + profile layer, never the project
    layer, which may be versioned). None when it cannot be read within timeout seconds: callers
    then skip what needs it (no TMPDIR export; own-rm refuses, since the keep list is unknown)."""
    script = os.path.join(HERE, "credo-config.sh")
    env = dict(os.environ)
    env["CREDO_PROJECT"] = os.path.join(state_dir(), "no-project-layer")
    env["CREDO_SKIP_ENSURE"] = "1"
    env.setdefault("CLAUDE_PLUGIN_ROOT", os.path.dirname(HERE))
    try:
        out = subprocess.run([credo_platform.bash_exe(), script, "get", "cleanup"], env=env, capture_output=True,
                             text=True, timeout=timeout)
        if out.returncode == 0:
            val = json.loads(out.stdout or "{}")
            return val if isinstance(val, dict) else {}
        if out.returncode == 3:  # key absent: defaults
            return {}
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return None


# --------------------------------------------------------------------------- path rules


def is_under(path, root):
    if NT:
        a, b = strip_sep(norm(path)), strip_sep(norm(root))
        return a == b or a.startswith(b.rstrip(_SEPS) + os.sep)
    return path == root or path.startswith(root.rstrip("/") + "/")


def real_target(path):
    """Absolute path with the parent resolved and the last component kept (never follows a
    symlink at the target itself)."""
    ab = os.path.abspath(os.path.expanduser(path))
    parent, name = os.path.split(ab)
    if name in ("", ".", ".."):
        return None
    return os.path.join(os.path.realpath(parent), name)


def git_top(path):
    """(top, is_linked_worktree) of the nearest git work tree containing path, or (None, False)."""
    d = path if os.path.isdir(path) and not os.path.islink(path) else os.path.dirname(path)
    while True:
        g = os.path.join(d, ".git")
        if os.path.lexists(g):
            return d, os.path.isfile(g)
        nd = os.path.dirname(d)
        if nd == d:
            return None, False
        d = nd


def main_checkout_of(worktree):
    """Main checkout of a linked worktree (its .git is a file), else None."""
    try:
        with open(os.path.join(worktree, ".git"), encoding="utf-8") as fh:
            line = fh.readline().strip()
    except OSError:
        return None
    if not line.startswith("gitdir:"):
        return None
    gd = line[7:].strip()
    if not os.path.isabs(gd):
        gd = os.path.join(worktree, gd)
    gd = os.path.realpath(gd)
    # <common>/worktrees/<id>
    common = os.path.dirname(os.path.dirname(gd))
    if os.path.basename(common) == ".git":
        return os.path.dirname(common)
    return None


def claude_profile_roots():
    """Every Claude profile dir: ~/.claude* (also when it is a symlink, both forms) and
    $CLAUDE_CONFIG_DIR. Nothing below them is ever recorded or deleted by the cleanup."""
    roots = set()
    for base in {home(), os.path.expanduser("~")}:
        for prof in glob.glob(os.path.join(base, ".claude*")):
            roots.add(prof)
            roots.add(os.path.realpath(prof))
    cfg = os.environ.get("CLAUDE_CONFIG_DIR")
    if cfg:
        roots.add(os.path.abspath(os.path.expanduser(cfg)))
        roots.add(os.path.realpath(os.path.expanduser(cfg)))
    return roots


def in_claude_profile(p):
    h = home()
    if NT:
        if is_under(p, h) and not same_path(p, h) and \
                norm(os.path.relpath(p, h)).split(os.sep)[0].startswith(".claude"):
            return True
        return any(is_under(p, r) for r in claude_profile_roots())
    if is_under(p, h) and p != h and os.path.relpath(p, h).split("/")[0].startswith(".claude"):
        return True
    return any(is_under(p, r) for r in claude_profile_roots())


_MOUNTS = None


def mount_points():
    """All mount points from /proc/self/mountinfo (same-device bind mounts included). Windows:
    none listed; volume mount points are reparse points, refused wherever they are met."""
    global _MOUNTS
    if NT:
        return set()
    if _MOUNTS is None:
        mounts = set()
        try:
            src = ov("mountinfo") or "/proc/self/mountinfo"
            with open(src, encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    parts = line.split()
                    if len(parts) > 4:
                        mp = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), parts[4])
                        mounts.add(mp)
        except OSError:
            pass
        _MOUNTS = mounts
    return _MOUNTS


def fstab_mounts():
    """Mount points configured in /etc/fstab (field 2)."""
    out = set()
    if NT:
        return out
    try:
        with open(ov("fstab") or "/etc/fstab", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                parts = line.split()
                if len(parts) >= 2 and not parts[0].startswith("#") and parts[1].startswith("/"):
                    out.add(re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), parts[1]))
    except OSError:
        pass
    return out


def on_unavailable_mount(p):
    """True when p lies under /mnt or /media, or under an fstab mount point that is not mounted
    right now: a missing path there may only be unreachable, not gone. Windows: a path that is
    not on a local fixed NTFS/ReFS drive (UNC, network, removable, absent drive)."""
    if NT:
        return nt_volume_refusal(p) is not None
    if is_under(p, "/mnt") or is_under(p, "/media"):
        return True
    mounted = mount_points()
    return any(m != "/" and is_under(p, m) and m not in mounted for m in fstab_mounts())


def mount_at_or_below(p):
    """A mount point at or below p, else None. Windows: p itself when it is a reparse point
    or a volume root (deeper reparse points are refused by the tree walks)."""
    if NT:
        try:
            if is_reparse(os.lstat(p)) or os.path.ismount(p):
                return p
        except OSError:
            pass
        return None
    for m in mount_points():
        if m != "/" and is_under(m, p):
            return m
    if os.path.isdir(p) and not os.path.islink(p) and os.path.ismount(p):
        return p
    return None


REMOTE_FS = ("nfs", "nfs4", "cifs", "smb3", "smbfs", "sshfs", "davfs", "ceph", "glusterfs")
_MOUNT_TYPES = None


def remote_mount_of(p):
    """The FUSE or network mount p lies on (cloud drives, NFS, SMB), else None (#252: a Bash
    creation there is never recorded). drvfs (9p) is no remote mount here: its own rules apply."""
    global _MOUNT_TYPES
    if NT:
        return None
    if _MOUNT_TYPES is None:
        types = {}
        try:
            with open(ov("mountinfo") or "/proc/self/mountinfo", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    left, sep, right = line.partition(" - ")
                    parts = left.split()
                    if sep and len(parts) > 4 and right.split():
                        mp = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), parts[4])
                        types[mp] = right.split()[0]
        except OSError:
            pass
        _MOUNT_TYPES = types
    best = None
    for m, fstype in _MOUNT_TYPES.items():
        if m != "/" and is_under(p, m) and (best is None or len(m) > len(best[0])):
            best = (m, fstype)
    if best and (best[1].startswith("fuse") or best[1] in REMOTE_FS):
        return best[0]
    return None


SYSTEM_DENY = ["/", "/bin", "/boot", "/dev", "/etc", "/home", "/lib", "/lib64", "/mnt", "/media",
               "/opt", "/proc", "/root", "/run", "/sbin", "/srv", "/sys", "/usr", "/var", "/tmp",
               "/var/tmp", "/dev/shm", "/snap"]


def hard_refusal(p, cfg_keep_paths=()):
    """Reason string when p is on the hard denylist (whatever the ledger says), else None."""
    h = home()
    if NT:
        why = nt_volume_refusal(p) or nt_system_refusal(p)
        if why:
            return why
    elif p in SYSTEM_DENY:
        return "system or root-level path"
    if is_under(h, p):
        return "the home directory or one of its parents"
    if in_claude_profile(p):
        return "Claude profile data (~/.claude*/** and $CLAUDE_CONFIG_DIR, never deleted by the helper)"
    if is_under(p, state_dir()) or is_under(state_dir(), p):
        return "the provenance ledger itself"
    if p == keep_root() or p == keep_list_path() or is_under(keep_root(), p):
        return "the keep store or its parents"
    try:
        st = os.lstat(p)
    except OSError:
        st = None
    # a single file directly in a Windows temp dir (/mnt/c/tmp/<f>) is no mounted storage (#208)
    win_file = win_temp_root_of(p) is not None and (st is None or not stat.S_ISDIR(st.st_mode))
    for top in ("/mnt", "/media") if not NT else ():
        if is_under(p, top) and p.count("/") <= 4 and not win_file:
            return "mounted storage (depth <= 4)"
    if NT and st is not None and is_reparse(st):
        return "a junction, symlink or other reparse point (never followed or deleted on Windows)"
    if st is not None and stat.S_ISDIR(st.st_mode):
        m = mount_at_or_below(p)
        if m:
            return "a mount point at or below it (%s)" % m
    for k in cfg_keep_paths or ():
        if not isinstance(k, str) or not k.strip():
            continue
        kp = os.path.realpath(os.path.expanduser(k.strip()))
        if is_under(p, kp) or is_under(kp, p):
            return "on the owner's keep list (cleanup.keep_paths in the local config)"
    return None


def temp_roots():
    if NT:
        roots = [nt_temp_dir(), tmp_base()]
        return roots + [os.path.realpath(r) for r in ov("temp_roots", [])]
    roots = ["/tmp", "/var/tmp", "/dev/shm", tmp_base()]
    roots += [os.path.realpath(r) for r in ov("temp_roots", [])]
    return roots


def in_temp_root(p):
    """Below a temp root and not inside the home (a home under /tmp never counts as temp).
    Windows: the per-user temp dir lies inside the home by design; only the known-folder temp
    roots count there (never %TEMP%)."""
    if NT:
        return any(not same_path(p, r) and is_under(p, r) for r in temp_roots())
    if is_under(p, home()):
        return False
    return any(p != r and is_under(p, r) for r in temp_roots())


_WIN_TEMP_RE = re.compile(r"^/[A-Za-z]/(?:users/[^/]+/appdata/local/temp|users/public|tmp)(?=/)",
                          re.IGNORECASE)


def win_temp_root_of(p):
    """WSL only: the Windows temp-ish dir a /mnt/<drive>/... path lies strictly below, else None.
    Windows temp-ish = a user's %TEMP% (C:\\Users\\<name>\\AppData\\Local\\Temp), C:\\Users\\Public
    or C:\\tmp, on any drive letter (drvfs). Only a single Write-created file there may go (#208):
    drvfs has no birth time, so it is never a temp root for scans or directories. A native Linux
    host never qualifies (see on_wsl), whatever is mounted below /mnt."""
    if NT or not on_wsl():
        return None
    root = strip_sep(ov("drvfs_root") or "/mnt")
    if not is_under(p, root) or same_path(p, root):
        return None
    m = _WIN_TEMP_RE.match(p[len(root):])
    if not m:
        return None
    top = root + m.group(0)
    return top if not same_path(p, top) else None


def win_drive_path(p):
    """WSL only: True for a path on a Windows drive (/mnt/<letter>/...), from kernel facts."""
    if NT or not on_wsl():
        return False
    root = strip_sep(ov("drvfs_root") or "/mnt")
    return is_under(p, root) and re.match(r"^/[A-Za-z](/|$)", p[len(root):]) is not None


def win_public(p):
    """True below a drive's Users\\Public (people leave results for the owner there, Public\\Desktop
    and Public\\Documents included): only an explicit own-rm of the path removes such a file, the
    done-gate purge only lists it."""
    top = win_temp_root_of(p)
    return bool(top) and top.lower().endswith("/users/public")


_WSL = None


def on_wsl():
    """True on WSL, from kernel facts only (no environment variable, which a command could
    prefix): the WSLInterop binfmt entry or a Microsoft kernel release string."""
    global _WSL
    if ov("wsl") is not None:
        return bool(ov("wsl"))
    if _WSL is None:
        _WSL = os.path.exists("/proc/sys/fs/binfmt_misc/WSLInterop")
        if not _WSL:
            try:
                with open("/proc/sys/kernel/osrelease", encoding="utf-8") as fh:
                    _WSL = "microsoft" in fh.read().lower()
            except OSError:
                _WSL = False
    return _WSL


def _git_refusal(d, git_entry):
    """Reason when the repository marker git_entry (d/.git) forbids deleting d."""
    if not os.path.isdir(git_entry) or os.path.islink(git_entry):
        return "%s is a linked git worktree (use credo-worktree-cleanup.sh, never a plain delete)" % d
    if not in_temp_root(d):
        return "%s is a repository outside the temp roots (a likely result, never a plain delete)" % d
    wts = os.path.join(git_entry, "worktrees")
    if os.path.isdir(wts) and os.listdir(wts):
        return "%s is a repository with linked worktrees" % d
    return None


class TreeInfo:
    def __init__(self):
        self.newest = 0.0      # newest mtime/ctime of any inode
        self.special = None    # first socket / fifo / device found
        self.specials = []     # all of them (#306)
        self.count = 0
        self.idents = set()    # (dev, ino) of every inode seen by inspect_tree
        self.old = []          # regular files whose modification time is older than their birth

    def note_special(self, path):
        self.special = self.special or path
        self.specials.append(path)


SLACK = 2.0  # seconds of clock/rounding slack between a parent's and a child's birth
CREATED_SLACK = 0.01  # #252: only the 3-decimal rounding of a recorded birth time


def foreign_inode(st, bt, since, mtime_check=True):
    """Reason when an inode cannot be this session's work: no birth time, born before the
    provenance start (pre-existing data moved in on the same file system), or a modification
    time older than its own birth (moved across file systems, extracted, copied with preserved
    times). None when it may be own. mtime_check False (#252, a Bash-created tree): no
    modification-time rule, and the birth slack shrinks to CREATED_SLACK - since is the recorded
    birth of the created path on the same clock, so a file born up to SLACK before it and moved
    in would otherwise pass."""
    if bt is None:
        return "birth time unknown"
    if since is None:
        return "no recorded provenance start"
    if bt < since - (SLACK if mtime_check else CREATED_SLACK):
        return "older than the session's entry (pre-existing data moved in)"
    if mtime_check and st.st_mtime < bt - SLACK and not stat.S_ISLNK(st.st_mode):
        return OLD_MTIME
    return None


OLD_MTIME = "modification time older than its birth (moved across file systems or extracted)"


def inspect_tree(p, st, since, limit_s=30.0, collect_old=False):
    """Walk p (no symlink follow) and return (reason, TreeInfo). reason is set when p or anything
    below it is foreign (see foreign_inode; on POSIX also when owned by another uid), a mount point, a
    linked worktree, a repository outside
    the temp roots or with linked worktrees, or when the walk did not finish in time (an
    incomplete walk proves nothing: refuse). collect_old: files that fail only the
    modification-time rule go into info.old instead of refusing (the caller must prove them,
    see copies_proven); a directory holds no content of its own and passes."""
    info = TreeInfo()
    t_end = now() + limit_s
    m = mount_at_or_below(p) if stat.S_ISDIR(st.st_mode) else None
    if m:
        return "a mount point at or below it (%s)" % m, info
    stack = [(p, st)]
    while stack:
        if now() > t_end:
            return "tree too large to check in %.0fs (refused, nothing deleted)" % limit_s, info
        path, pst = stack.pop()
        info.count += 1
        info.newest = max(info.newest, pst.st_mtime, pst.st_ctime)
        if NT:
            why = nt_node_refusal(path, pst)
            if why:
                return why, info
            if attrs(pst) & _NT_SPECIAL:
                info.note_special(path)
        if not (stat.S_ISDIR(pst.st_mode) or stat.S_ISREG(pst.st_mode) or stat.S_ISLNK(pst.st_mode)):
            info.note_special(path)
        if not NT and pst.st_uid != os.getuid():
            return "%s is owned by another user (uid %d)" % (path, pst.st_uid), info
        info.idents.add((pst.st_dev, pst.st_ino))
        why = foreign_inode(pst, birth_time(path), since)
        if why == OLD_MTIME and collect_old:
            why = None
            if not stat.S_ISDIR(pst.st_mode):
                info.old.append((path, pst.st_size, pst.st_ctime_ns))
        if why:
            return "%s: %s" % (path, why), info
        if not stat.S_ISDIR(pst.st_mode):
            continue
        if pst.st_dev != st.st_dev:
            return "%s is another file system" % path, info
        g = os.path.join(path, ".git")
        if os.path.lexists(g):
            reason = _git_refusal(path, g)
            if reason:
                return reason, info
        try:
            it = list(os.scandir(path))
        except OSError as exc:
            return "%s cannot be read (%s)" % (path, exc.strerror or exc), info
        for de in it:
            try:
                cst = lstat_entry(de)
            except OSError as exc:
                return "%s cannot be read (%s)" % (de.path, exc.strerror or exc), info
            stack.append((de.path, cst))
    return None, info


def inspect_tree_structure(p, st, limit_s=30.0):
    """inspect_tree without the provenance (birth) checks: mounts, worktrees, repositories."""
    info = TreeInfo()
    if not stat.S_ISDIR(st.st_mode):
        return None, info
    m = mount_at_or_below(p)
    if m:
        return "a mount point at or below it (%s)" % m, info
    t_end = now() + limit_s
    stack = [p]
    while stack:
        if now() > t_end:
            return "tree too large to check in %.0fs (refused, nothing deleted)" % limit_s, info
        d = stack.pop()
        g = os.path.join(d, ".git")
        if os.path.lexists(g):
            reason = _git_refusal(d, g)
            if reason:
                return reason, info
        try:
            it = list(os.scandir(d))
        except OSError as exc:
            return "%s cannot be read (%s)" % (d, exc.strerror or exc), info
        for de in it:
            try:
                cst = lstat_entry(de)
            except OSError:
                return "%s cannot be read" % de.path, info
            if NT:
                why = nt_node_refusal(de.path, cst)
                if why:
                    return why, info
                if attrs(cst) & _NT_SPECIAL:
                    info.note_special(de.path)
            info.newest = max(info.newest, cst.st_mtime, cst.st_ctime)
            if stat.S_ISDIR(cst.st_mode):
                if cst.st_dev != st.st_dev:
                    return "%s is another file system" % de.path, info
                if de.name != ".git":
                    stack.append(de.path)
            elif not (stat.S_ISREG(cst.st_mode) or stat.S_ISLNK(cst.st_mode)):
                info.note_special(de.path)
    return None, info


def in_session_area(p, sid):
    """True for a path below the session tmp base (any session's own TMPDIR; the callers have
    proven whose it is), below this session's scratchpad, or in a session folder in the Windows
    temp folder (#308)."""
    return win_session_root_of(p)[0] is not None or any(p != r and is_under(p, r) for r in [tmp_base()] + session_bound_roots(sid))


def live_special(info):
    """The first socket, fifo or device in the tree that may still be in use, None when every one
    is a dead unix socket (#306). Dead means that no process of this network namespace has it
    bound (/proc/net/unix, by full path, or by name when the bind was relative) and a connect
    is refused, which also finds a listener that was bound under another path. Anything
    unclear counts as live."""
    if NT:
        return info.special
    bound = None
    for path in info.specials:
        try:
            if not stat.S_ISSOCK(os.lstat(path).st_mode):
                return path
            if bound is None:
                with open("/proc/net/unix", encoding="utf-8", errors="surrogateescape") as fh:
                    rows = [ln.rstrip("\n").split(None, 7) for ln in fh][1:]
                bound = [r[7] for r in rows if len(r) == 8]
        except OSError:
            return path
        name = os.path.basename(path)
        if any(os.path.basename(b) == name and (not b.startswith("/") or os.path.realpath(b)
                                                == os.path.realpath(path)) for b in bound):
            return path
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        fd = -1
        try:
            s.settimeout(1)
            # through the open directory: a deep path would exceed the 108-byte limit
            fd = os.open(os.path.dirname(path), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            s.connect("/proc/self/fd/%d/%s" % (fd, name))
            return path
        except ConnectionRefusedError:
            continue
        except OSError:
            return path
        finally:
            s.close()
            if fd >= 0:
                os.close(fd)
    return None


def copies_proven(old, roots, sid, limit_s=20.0):
    """#306: files in a session's own temp dir whose modification time is older than their birth are
    either copies with preserved times or data moved in from another file system. Only a copy
    may go: every file with content must have a byte-identical file of the same name below one of
    roots, outside every temp and session dir. Returns the first path without one, None when all
    are proven, and the first one that changed since it was listed. Over the time limit nothing
    is proven."""
    want = {}
    for path, size, _ in old:
        if size:
            want.setdefault((os.path.basename(path), size), []).append(path)
    names = set(n for n, _ in want)
    t_end = now() + limit_s
    for root in roots:
        if not want:
            return None
        root = os.path.realpath(root)
        if in_temp_root(root) or in_session_area(root, sid):
            continue
        for d, dirs, files in os.walk(root):
            if now() > t_end or not want:
                break
            dirs[:] = [x for x in dirs if not in_temp_root(os.path.join(d, x))
                       and not in_session_area(os.path.join(d, x), sid)]
            for n in names.intersection(files):
                q = os.path.join(d, n)
                try:
                    qst = os.lstat(q)
                    left = want.get((n, qst.st_size))
                    if not left or not stat.S_ISREG(qst.st_mode):
                        continue
                    left[:] = [p for p in left if os.path.samestat(os.lstat(p), qst)
                               or not filecmp.cmp(p, q, shallow=False)]  # never its own original
                except OSError:
                    continue
                if not left:
                    del want[(n, qst.st_size)]
    if want:
        return next(iter(want.values()))[0]
    for path, _, ctime in old:   # the compare takes a while: what changed meanwhile is new content
        try:
            if os.lstat(path).st_ctime_ns != ctime:
                return path
        except OSError:
            return path
    return None


def held_open(p, limit_s=5.0):
    """A pid whose cwd or an open file lies at or below p (from /proc; only readable processes),
    'unknown' when the scan did not finish, 'unsupported' on Windows (no /proc; no equally
    strong way to see other processes' cwd and open files there), else None."""
    if NT:
        return "unsupported"
    t_end = now() + limit_s
    try:
        pids = [n for n in os.listdir("/proc") if n.isdigit()]
    except OSError:
        return None
    me = str(os.getpid())
    for pid in pids:
        if pid == me:
            continue
        if now() > t_end:
            return "unknown"
        base = "/proc/" + pid
        links = [base + "/cwd"]
        try:
            links += [base + "/fd/" + f for f in os.listdir(base + "/fd")]
        except OSError:
            pass
        for ln in links:
            try:
                target = os.readlink(ln)
            except OSError:
                continue
            if target.endswith(" (deleted)"):
                target = target[:-10]
            if is_under(target, p):
                return pid
    return None


def git_tracked(p):
    """True when p (or anything below it) is tracked by git. False outside a work tree."""
    top, _ = git_top(p)
    if not top or p == top:
        return False
    rel = os.path.relpath(p, top)
    if NT:
        rel = rel.replace(os.sep, "/")
    try:
        out = subprocess.run(["git", "-C", top, "ls-files", "-z", "--", rel], capture_output=True,
                             timeout=20)
    except (OSError, subprocess.SubprocessError):
        return True  # unsure: treat as tracked (refuse)
    if out.returncode != 0:
        # only "not a git repository" proves nothing is tracked; any other error refuses
        return b"not a git repository" not in out.stderr.lower()
    return bool(out.stdout.strip(b"\0"))


def scratchpad_id(sid):
    """Claude Code's short scratchpad dir name for a session id (#247). It is the first 8 bytes of
    sha256(lowercased id) as a big-endian integer, modulo 10**12, zero-padded to 12 digits. The
    scratchpad then is <scratch base>/s/<id>/scratchpad. Derived from the id alone (never from the
    environment); a different session maps to that dir only by a 1 in 10**12 hash collision."""
    d = hashlib.sha256(sid.lower().encode("ascii")).digest()
    return "%012d" % (int.from_bytes(d[:8], "big") % 10 ** 12)


def session_bound_roots(sid):
    """Directories bound to the session by their name: the session TMPDIR and the Claude Code
    scratchpad of this session id, in the older layout <base>/<project>/<sid>/scratchpad and the
    current one <base>/s/<scratchpad_id(sid)>/scratchpad. Their children are owned; the roots
    themselves are not deleted by own-rm. A pad counts only as a real directory of this user with
    no symlink anywhere on the way (private_dir: realpath == path)."""
    if not valid_sid(sid):
        return []
    roots = []
    if private_dir(tmp_base()) and private_dir(session_tmp(sid)):
        roots.append(session_tmp(sid))
    sb = scratch_base()
    if private_dir(sb, mode_0700=False):
        pads = glob.glob(os.path.join(glob.escape(sb), "*", sid, "scratchpad"))
        pads.append(os.path.join(sb, "s", scratchpad_id(sid), "scratchpad"))
        for pad in pads:
            if pad not in roots and private_dir(pad, mode_0700=False):
                roots.append(pad)
    return roots


def same_birth(e, path):
    """False when the entry recorded a birth time and the path now has a different one (inode
    reuse: the path was deleted and something new got the same inode number)."""
    rec = e.get("btime")
    if rec is None:
        return True
    cur = birth_time(path)
    return cur is not None and abs(cur - rec) < 0.01


_TRANSCRIPTS = {}
WRITE_TOOL_NAMES = {"Write", "Edit", "MultiEdit", "NotebookEdit"}


def transcript_files(sid):
    files = []
    for prof in profile_dirs():
        base = os.path.join(glob.escape(prof), "projects", "*")
        files += glob.glob(os.path.join(base, sid + ".jsonl"))
        files += glob.glob(os.path.join(base, sid, "subagents", "*.jsonl"))
    return files


def _bash_targets(command):
    """Literal write targets of a Bash command that count as own-rm evidence (credo_write_targets,
    no mv destinations); none when it cannot load."""
    try:
        import credo_write_targets
        return credo_write_targets.evidence_targets(command)
    except Exception:  # noqa: BLE001 - no parser: no command evidence
        return []


def _bash_creations(command, cwd):
    """Paths the well-known creating commands of a Bash command make (#252, credo_write_targets)."""
    try:
        import credo_write_targets
        return [p for p, _ in credo_write_targets.creation_targets(command, cwd)]
    except Exception:  # noqa: BLE001 - no parser: no creation evidence
        return []


def _written_paths(f):
    """{"write": paths, "bash": paths, "created": paths} of successful calls in one transcript.
    "write": the file of a Write/Edit/MultiEdit/NotebookEdit call; "bash" (#212): the literal write
    targets of a Bash command (> / >> / tee / cp|install ... DEST / dd of=; never mv); "created"
    (#252): what its creating commands make (mkdir, git clone, downloads, venvs, ...; relative paths
    against the cwd of the transcript line). A call counts with its tool_result that is no error
    (is_error not true and no error text as toolUseResult). Read calls, rejected and failed calls
    do not count."""
    uses, ok = {}, set()
    found = {"write": set(), "bash": set(), "created": set()}
    try:
        fh = open(f, encoding="utf-8", errors="replace")
    except OSError:
        return found
    with fh:
        for line in fh:
            if '"tool_use' not in line and '"tool_result' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            content = (d.get("message") or {}).get("content") if isinstance(d, dict) else None
            if not isinstance(content, list):
                continue
            for c in content:
                if not isinstance(c, dict):
                    continue
                if c.get("type") == "tool_use" and c.get("name") in WRITE_TOOL_NAMES:
                    inp = c.get("input") or {}
                    fp = inp.get("file_path") or inp.get("notebook_path")
                    if isinstance(fp, str) and os.path.isabs(fp) and c.get("id"):
                        uses[c["id"]] = ("write", [os.path.normpath(fp)])
                elif c.get("type") == "tool_use" and c.get("name") == "Bash" and c.get("id"):
                    command = (c.get("input") or {}).get("command")
                    targets = _bash_targets(command)
                    if targets:
                        uses[c["id"]] = ("bash", targets)
                    made = _bash_creations(command, d.get("cwd") if isinstance(d.get("cwd"), str) else None)
                    if made:
                        uses[c["id"] + "\0created"] = ("created", made)
                elif c.get("type") == "tool_result" and c.get("tool_use_id"):
                    if c.get("is_error") is True or isinstance(d.get("toolUseResult"), str):
                        continue
                    ok.add(c["tool_use_id"])
    for i, (kind, paths) in uses.items():
        if i.split("\0", 1)[0] in ok:
            found[kind].update(paths)
    return found


def transcript_wrote(sid, path, kind="write"):
    """True when a transcript of this session (main agent or subagent) holds a successful call
    that wrote exactly this file path (no prefix match: a write to X/f says nothing about X).
    kind "write": a Write/Edit call; kind "bash": a Bash command naming it as a write target."""
    for f in transcript_files(sid):
        if f not in _TRANSCRIPTS:
            _TRANSCRIPTS[f] = _written_paths(f)
        paths = _TRANSCRIPTS[f][kind]
        if NT:
            if any(same_path(q, path) or same_path(real_target(q) or q, path) for q in paths):
                return True
            continue
        if path in paths or any((real_target(q) or q) == path for q in paths):
            return True
    return False


def transcript_created(sid, path):
    """True when a transcript of this session holds a successful Bash call whose creating commands
    (#252) make exactly path or something below it (the ledger records the topmost path that was
    missing before the call: mkdir -p a/b with a missing records a)."""
    for f in transcript_files(sid):
        if f not in _TRANSCRIPTS:
            _TRANSCRIPTS[f] = _written_paths(f)
        for q in _TRANSCRIPTS[f]["created"]:
            if is_under(q, path) or is_under(real_target(q) or q, path):
                return True
    return False


def not_deletable_entry(p, e, sid=None, anywhere=False):
    """Report-only reason for a ledger entry that may never be deleted without a prompt. Deletable
    are, inside a temp root (not in the home, not in a worktrees dir): a file the Write/Edit tool
    created, and (#212) a file a Bash command of this session provably wrote - the scan found it
    born during the call, it is a literal write target of that command that pre saw missing
    ("write_target"), no other credo session had a tool call open at its birth (not
    "ambiguous"), and a transcript of this session holds a successful Bash call naming exactly
    this path as a write target. Anything else the birth-time scan of a Bash call found may have
    been created by the owner or another program during the call, so it is only reported.

    With anywhere=True (an explicit own-rm, #248) the location rule is lifted: such an entry may go
    wherever it lies (the caller applies the hard denylist, the repository rules and the tree
    proof), and a directory the Write tool created on the way ("write-parent", recorded with the
    file it was created for) counts as own as well. The done-gate purge keeps anywhere=False:
    it never removes anything outside the temp roots on its own. A moved entry is checked against
    the path it was recorded at ("origin").

    #252: an entry with "created" evidence (the topmost new path of a well-known creating command:
    mkdir, git clone, curl/wget downloads, venvs, pip --target, extracts, cmake -B) goes only by an
    explicit own-rm, never by the done-gate purge; a directory needs a recorded birth time (on a
    Windows drive, drvfs, the recorded call window instead: the caller then proves the tree with
    NTFS creation times, #257), and the transcript must hold the successful Bash call that names
    it."""
    origin = e.get("origin") or e.get("path") or p
    if e.get("evidence") == "created":
        return created_refusal(p, e, origin, sid, anywhere)
    bash_target = (e.get("evidence") == "command" and e.get("write_target") is True
                   and e.get("tool") == "Bash" and e.get("root_kind") in ("temp", "target")
                   and e.get("btime") is not None and not e.get("ambiguous"))
    parent = anywhere and e.get("evidence") == "write-parent"
    if e.get("evidence") != "write" and not bash_target and not parent:
        return ("report only: not a file the Write/Edit tool created nor a literal write target "
                "of a Bash command that was missing before the call (%s evidence); another "
                "process may have created it - the owner decides" % e.get("evidence"))
    if parent:
        if e.get("type") != "dir":
            return "report only: a write-parent entry that is no directory"
        if win_drive_path(p):
            return "report only: on a Windows drive only single Write-created files go (#208)"
        via = e.get("via")
        if not isinstance(via, str) or not via:
            return ("report only: a directory created as a side effect of a Write, recorded without "
                    "the file it was created for (recorded before #248)")
        if e.get("btime") is None:
            return "report only: a Write-created directory without a recorded birth time"
        if not is_under(via, origin) or same_path(via, origin):
            return "report only: the recorded file of this Write-created directory does not lie inside it"
        if sid is not None and not transcript_wrote(sid, via):
            return ("report only: no successful Write/Edit call for the file this directory was "
                    "created for in this session's transcript")
        return None
    if e.get("type") != "file":
        return "report only: a directory created as a side effect of a Write"
    if not anywhere and not in_temp_root(p) and not win_temp_root_of(p):
        return ("report only: outside the temp roots (home, worktrees dir or elsewhere; on the "
                "Windows side only %TEMP%, C:\\Users\\Public and C:\\tmp)")
    if sid is not None and bash_target and not transcript_wrote(sid, origin, "bash"):
        return ("report only: no successful Bash call naming exactly this file as a write target "
                "in this session's transcript")
    if sid is not None and not bash_target and not transcript_wrote(sid, origin):
        return "report only: no successful Write/Edit call for exactly this file in this session's transcript"
    return None


def created_refusal(p, e, origin, sid=None, anywhere=False):
    """Report-only reason for a "created" entry (#252, see not_deletable_entry), else None."""
    if e.get("tool") != "Bash":
        return "report only: a created entry that no Bash call recorded"
    if e.get("ambiguous"):
        return ("report only: created while another credo session had a tool call open (%s), so "
                "it may be that session's" % ", ".join(e.get("ambiguous")))
    if not anywhere:
        return ("report only: created by a Bash command (%s); only an explicit own-rm of the path "
                "removes it, never the done-gate purge" % (e.get("created_by") or "created"))
    if e.get("type") not in ("dir", "file"):
        return "report only: a created entry that is no directory and no regular file"
    if e.get("btime") is None:
        if e.get("type") == "dir":
            if not win_drive_path(p):
                return ("report only: a directory on a file system without birth times: what is "
                        "inside cannot be proven as this session's; the owner decides")
            if not valid_call_window(e.get("call")):
                return ("report only: a directory on a Windows drive recorded without the creating "
                        "call's window (recorded before #257): what is inside cannot be proven as "
                        "this session's; own-rm single downloaded files, the owner decides on the "
                        "directory")
            # #257: the caller proves the tree with NTFS creation times (win_created_tree_refusal)
        elif not win_drive_path(p):
            return "report only: a created file without a recorded birth time"
    if sid is not None and not transcript_created(sid, origin):
        return ("report only: no successful Bash call creating exactly this path in this session's "
                "transcript")
    return None


def created_ancestor(p, entries):
    """(entry, path) of the nearest alive "created" directory entry strictly above p (#252), else
    (None, None): a path inside a directory this session created may go on its own as well."""
    best = None
    for q, e in entries.items():
        if e.get("evidence") != "created" or e.get("type") != "dir" or same_path(q, p) or not is_under(p, q):
            continue
        if best is None or len(q) > len(best[1]):
            best = (e, q)
    if best is None or not entry_alive(best[1], best[0]):
        return None, None
    return best


def clone_roots(entries):
    """Paths of the alive git clones this session recorded (#252): a .git below them is the clone's."""
    roots = []
    for q, e in entries.items():
        for c in e.get("clones") or ():
            if isinstance(c, str) and is_under(c, q) and entry_alive(q, e):
                roots.append(c)
    return roots


def _is_submodule(git_file):
    """True when a .git FILE points into a superproject's .git/modules/ (a submodule checkout), not
    into .git/worktrees/ (only the wording of the refusal depends on it)."""
    try:
        if os.path.islink(git_file) or not os.path.isfile(git_file):
            return False
        with open(git_file, encoding="utf-8", errors="replace") as fh:
            line = fh.readline(4096).strip()
    except OSError:
        return False
    return line.startswith("gitdir:") and "/modules/" in line.replace("\\", "/")


def _git_out(repo, args, timeout):
    """stdout of a read-only git call in repo (no optional locks: the index is not rewritten), or
    None on an error or timeout."""
    try:
        out = subprocess.run(["git", "--no-optional-locks", "-C", repo] + args, capture_output=True,
                             timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None
    return out.stdout if out.returncode == 0 else None


def clone_local_work(repo, timeout=20):
    """Reason when a repository inside a clone this session made holds local work (#252): changed,
    staged or untracked (not ignored) files, or commits on a local branch that no remote has. Such
    a clone is no longer only what the session downloaded (the owner or another agent may have
    worked in it): a local branch, a detached HEAD, a stash or a local tag. None when it is clean; a
    failed or slow git call refuses (unsure)."""
    status = _git_out(repo, ["status", "--porcelain"], timeout)
    if status is None:
        return "%s: its git status could not be read (refused, unsure about local work)" % repo
    if status.strip():
        return ("%s is a clone with local changes (git status lists %d path(s)); commit, push or "
                "discard them first" % (repo, len(status.strip().splitlines())))
    # --all: local branches, a detached HEAD, the stash and local tags; an empty clone lists nothing
    ahead = _git_out(repo, ["log", "--all", "--not", "--remotes", "--format=%h", "-n", "50"], timeout)
    if ahead is None:
        return "%s: its git log could not be read (refused, unsure about local commits)" % repo
    if ahead.strip():
        return ("%s is a clone with %d local commit(s) that no remote has; push them or remove the "
                "clone yourself" % (repo, len(ahead.strip().splitlines())))
    return None


def created_tree_refusal(p, st, since, entries, limit_s=30.0, births=None, idents=None, links=None):
    """(reason, TreeInfo) for a directory or file of a "created" entry (#252): the whole tree (p
    included) must be born at or after since (the recorded birth of the created path), owned by
    this user, on one file system with no mount at or below p, hold no linked worktree, no
    repository with linked worktrees and no .git that is not part of a git clone this session
    recorded. Unlike inspect_tree the modification time is not checked: archives, wget and curl -R
    keep the server's or the archive's times. Anything older (data moved in on the same file
    system) refuses the whole tree.

    #257, a tree on a Windows drive: births maps every path to its NTFS creation time read on the
    Windows side (since is then the created path's NTFS creation time, same clock); a path the
    Windows side did not list refuses, and a symbolic link only goes when it is in links (the
    reparse points the Windows side listed as symlinks WSL made, see win_link_refusal) and the
    other way round. idents (a dict) collects {path: (dev, ino)} of every walked entry."""
    info = TreeInfo()
    if since is None:
        return "no recorded birth time of the created path", info
    m = mount_at_or_below(p) if stat.S_ISDIR(st.st_mode) else None
    if m:
        return "a mount point at or below it (%s)" % m, info
    clones = clone_roots(entries)
    t_end = now() + limit_s
    stack = [(p, st)]
    while stack:
        if now() > t_end:
            return "tree too large to check in %.0fs (refused, nothing deleted)" % limit_s, info
        path, pst = stack.pop()
        info.count += 1
        info.newest = max(info.newest, pst.st_mtime, pst.st_ctime)
        if not (stat.S_ISDIR(pst.st_mode) or stat.S_ISREG(pst.st_mode) or stat.S_ISLNK(pst.st_mode)):
            info.note_special(path)
        if not NT and pst.st_uid != os.getuid():
            return "%s is owned by another user (uid %d)" % (path, pst.st_uid), info
        if idents is not None:
            idents[path] = (pst.st_dev, pst.st_ino)
        if births is not None:
            if stat.S_ISLNK(pst.st_mode) and path not in (links or ()):
                return "%s is a symbolic link the Windows side does not list as one" % path, info
            if not stat.S_ISLNK(pst.st_mode) and path in (links or ()):
                return ("%s is a reparse point WSL does not show as a symbolic link (a cloud "
                        "placeholder, an app alias or similar)" % path), info
            if path not in births:
                return "%s was not listed by the Windows side (changed during the check)" % path, info
        why = foreign_inode(pst, births.get(path) if births is not None else birth_time(path), since,
                            mtime_check=False)
        if why:
            return "%s: %s" % (path, why.replace("the session's entry", "the created directory")), info
        if not stat.S_ISDIR(pst.st_mode):
            continue
        if pst.st_dev != st.st_dev:
            return "%s is another file system" % path, info
        g = os.path.join(path, ".git")
        if os.path.lexists(g):
            if not os.path.isdir(g) or os.path.islink(g):
                if _is_submodule(g):
                    return ("%s is a git submodule (a recursive clone or a clone with submodules is "
                            "not removed as a whole; remove it yourself)" % path), info
                return "%s is a linked git worktree (use credo-worktree-cleanup.sh, never a plain delete)" % path, info
            wts = os.path.join(g, "worktrees")
            if os.path.isdir(wts) and os.listdir(wts):
                return "%s is a repository with linked worktrees" % path, info
            if not any(is_under(path, c) for c in clones):
                return ("%s is a repository this session did not clone (a likely result, never a "
                        "plain delete)" % path), info
            why = clone_local_work(path, timeout=max(1.0, min(20.0, t_end - now())))
            if why:
                return why, info
        try:
            it = list(os.scandir(path))
        except OSError as exc:
            return "%s cannot be read (%s)" % (path, exc.strerror or exc), info
        for de in it:
            try:
                stack.append((de.path, lstat_entry(de)))
            except OSError as exc:
                return "%s cannot be read (%s)" % (de.path, exc.strerror or exc), info
    return None, info


# --------------------------------------------------------------------------- Windows drive trees (#257)
#
# On WSL a Windows drive (drvfs) reports no birth time, so a directory a Bash command created there
# cannot be proven with statx. One bounded, read-only PowerShell call (credo-win-ctimes.ps1) lists
# the NTFS creation time and attributes of every entry instead; the delete still goes through drvfs.

WIN_CALL_TIMEOUT = 60.0  # seconds for the one PowerShell call per own-rm of a tree
WIN_ENTRY_MAX = 200000  # more entries than this: refused (too large to prove in one call)
WIN_SLACK = 10.0  # seconds the created path's NTFS creation time may lie outside the recorded call
_FT_EPOCH = 116444736000000000  # FILETIME ticks (100 ns since 1601) at 1970-01-01 UTC
_WIN_REPARSE = 0x400
_WIN_DIRECTORY = 0x10
# attributes a symlink WSL made may carry: read-only, hidden, system, directory, archive, normal,
# reparse point, not content indexed. Anything else (offline, sparse, pinned, unpinned, recall on
# open / data access: cloud placeholders and other unusual entries) refuses.
_WIN_LINK_ATTRS = 0x1 | 0x2 | 0x4 | 0x10 | 0x20 | 0x80 | 0x400 | 0x2000
_WIN_KINDS = ("-", "S", "J", "R")  # credo-win-ctimes.ps1: none, NT symlink, junction/mount point, other
_WIN_BAD_CHARS = re.compile(r'[\\:*?"<>|\x00-\x1f]')
WIN_CTIMES_PS1 = os.path.join(os.path.dirname(os.path.abspath(__file__)), "credo-win-ctimes.ps1")


def win_path_of(p):
    """C:\\x\\y for <drvfs root>/c/x/y, else None. None as well for a name drvfs would store
    escaped on NTFS (\\ : * ? " < > | or a control character): its Windows name differs, so it
    could never be matched (refused). A name ending in a dot or a space is refused too: Windows
    PowerShell (.NET Framework) strips those from every path it opens, so it would read another
    entry's creation time."""
    if not win_drive_path(p):
        return None
    root = strip_sep(ov("drvfs_root") or "/mnt")
    m = re.match(r"^/([A-Za-z])(/.*)?$", p[len(root):])
    if not m:
        return None
    tail = m.group(2) or "/"
    if _WIN_BAD_CHARS.search(tail) or any(_win_trailing(c) for c in tail.split("/")):
        return None
    return m.group(1).upper() + ":" + tail.replace("/", "\\")


def _win_trailing(name):
    """True for a name Win32 path normalization changes (a trailing dot or space, "." and ".."
    included): .NET Framework would open another entry than the one listed."""
    return bool(name) and name[-1] in ". "


def valid_call_window(call):
    """True for a recorded call window [t0, t1] (WSL clock) of a "created" entry (#257)."""
    return (isinstance(call, list) and len(call) == 2
            and all(isinstance(x, (int, float)) and not isinstance(x, bool) for x in call)
            and 0 < call[0] <= call[1])


def win_interop_refusal():
    """Reason when Windows programs cannot be started from this WSL (kernel facts only)."""
    try:
        with open("/proc/sys/fs/binfmt_misc/WSLInterop", encoding="utf-8") as fh:
            first = fh.readline().strip()
    except OSError:
        return "Windows interop is not available (no WSLInterop entry)"
    if first != "enabled":
        return "Windows interop is disabled"
    return None


def win_powershell():
    """Windows PowerShell on the C: drive (the system drive; never from PATH, which a command
    prefix could point at a fake), or None."""
    c = strip_sep(ov("drvfs_root") or "/mnt") + "/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
    try:
        return c if stat.S_ISREG(os.lstat(c).st_mode) else None
    except OSError:
        return None


def _ft_epoch(ft):
    return (ft - _FT_EPOCH) / 1e7


def _win_times_stub(p, anchor, stub):
    """Test-only stand-in for the PowerShell call (OVERRIDES["win_times"]): the real statx birth
    times of the fixture tree as "creation times". stub keys: mode (ok | down | timeout |
    garbage | toomany), older / reparse / hide (absolute paths: 1 day older, a junction, not
    listed), attrs_or ({path: attribute bits added}), kinds ({path: link kind}), skew (seconds the
    Windows clock runs ahead), anchor_shift (seconds added to the anchor's creation time). A real
    symlink of the fixture is listed as WSL stores it on NTFS (see entry)."""
    mode = stub.get("mode", "ok")
    if mode == "down":
        return None, "Windows side not reachable (powershell.exe failed: stub)"
    if mode == "timeout":
        return None, "Windows side did not answer within %.0fs" % WIN_CALL_TIMEOUT
    if mode == "garbage":
        return None, "Windows side gave an unreadable listing"
    if mode == "toomany":
        return None, "more than %d entries (too large to prove in one call)" % WIN_ENTRY_MAX
    skew = float(stub.get("skew", 0.0))

    def entry(q):
        bt = _statx_birth(q)
        if bt is None:
            return None
        if q in (stub.get("older") or ()):
            bt -= 86400
        st = os.lstat(q)
        a, kind = (_WIN_DIRECTORY if stat.S_ISDIR(st.st_mode) else 0x20), "-"
        if stat.S_ISLNK(st.st_mode):
            # as WSL makes them: a relative link to an existing directory is an NT directory
            # symlink (S + directory flag), any other one here an LX symlink (R, no directory flag)
            a, kind = ((_WIN_DIRECTORY | _WIN_REPARSE, "S") if os.path.isdir(q) else (0x20 | _WIN_REPARSE, "R"))
        if q in (stub.get("reparse") or ()):
            a, kind = a | _WIN_DIRECTORY | _WIN_REPARSE, "J"
        a |= int((stub.get("attrs_or") or {}).get(q, 0))
        kind = (stub.get("kinds") or {}).get(q, kind)
        return bt + skew, a, kind

    t_a = now()
    out = {"t_a": t_a, "now": t_a + skew + 0.05, "entries": {}}
    an = entry(anchor)
    if an is None:
        return None, "Windows side gave an unreadable listing"
    out["anchor"] = (an[0] + float(stub.get("anchor_shift", 0.0)), an[1] if an[2] == "-" else an[1] | _WIN_REPARSE)
    stack = [p]
    while stack:
        q = stack.pop()
        if q in (stub.get("hide") or ()):
            continue
        e = entry(q)
        if e is None:
            return None, "Windows side gave an unreadable listing"
        out["entries"][q] = e
        if e[1] & _WIN_DIRECTORY and not e[1] & _WIN_REPARSE:
            stack.extend(de.path for de in os.scandir(q))
    out["t_b"] = now()
    return out, None


def _statx_birth(path):
    """statx birth time ignoring the no_btime test switch (only for the test stub above)."""
    global _statx_ok
    saved, saved_ok = OVERRIDES.pop("no_btime", None), _statx_ok
    _statx_ok = None
    try:
        return birth_time(path)
    finally:
        _statx_ok = saved_ok
        if saved is not None:
            OVERRIDES["no_btime"] = saved


def win_tree_times(p, anchor):
    """(listing, reason) of one read-only PowerShell call: listing = {"t_a", "t_b": WSL clock
    before and after the call, "now": the Windows clock during it, "anchor": (creation, attrs) of
    the created path, "entries": {WSL path: (creation, attrs, kind)} of p and everything below it}
    (creation times in epoch seconds on the Windows clock). reason (report only) when the
    Windows side is unreachable, slow, or its answer is incomplete or unreadable: never a guess."""
    stub = ov("win_times")
    if stub is not None:
        return _win_times_stub(p, anchor, stub)
    if ov("drvfs_root") is not None:
        return None, "Windows side not reachable (test fixture without a stub)"
    why = win_interop_refusal()
    if why:
        return None, why
    wp, wa = win_path_of(p), win_path_of(anchor)
    if not wp or not wa:
        return None, "a name the Windows side stores differently (characters drvfs escapes)"
    ps = win_powershell()
    if not ps:
        return None, "powershell.exe not found on C:"
    try:
        script = subprocess.run(["/usr/bin/wslpath", "-w", WIN_CTIMES_PS1], capture_output=True,
                                text=True, timeout=10).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        script = ""
    if not script:
        return None, "the PowerShell script path could not be converted (wslpath)"
    env = dict(os.environ, WSLENV="")
    t_a = now()
    try:
        r = subprocess.run([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                            "-File", script, "-Path", wp, "-Anchor", wa, "-Max", str(WIN_ENTRY_MAX)],
                           capture_output=True, timeout=WIN_CALL_TIMEOUT, env=env, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return None, "Windows side did not answer within %.0fs" % WIN_CALL_TIMEOUT
    except OSError as exc:
        return None, "Windows side not reachable (powershell.exe: %s)" % (exc.strerror or exc)
    t_b = now()
    if r.returncode == 2:
        return None, "more than %d entries (too large to prove in one call)" % WIN_ENTRY_MAX
    return parse_win_times(r.stdout, r.returncode, p, wp, t_a, t_b)


def parse_win_times(raw, rc, p, wp, t_a, t_b):
    """(listing, reason) from the output of credo-win-ctimes.ps1 (see win_tree_times). Every line
    must parse, the count in END must match, and a Windows name must map back onto p."""
    bad = (None, "Windows side gave an unreadable listing")
    try:
        text = raw.decode("utf-8")
    except (UnicodeDecodeError, AttributeError):
        return bad
    lines = [ln.rstrip("\r") for ln in text.split("\n") if ln.rstrip("\r")]
    if rc != 0 or not lines:
        err = next((ln[4:] for ln in lines if ln.startswith("ERR\t")), "")
        return None, "Windows side failed (exit %s)%s" % (rc, (": " + err[:200]) if err else "")
    out = {"t_a": t_a, "t_b": t_b, "entries": {}}
    count = None
    try:
        for ln in lines:
            f = ln.split("\t")
            if f[0] == "NOW" and len(f) == 2:
                out["now"] = _ft_epoch(int(f[1]))
            elif f[0] == "ANCHOR" and len(f) == 3:
                out["anchor"] = (_ft_epoch(int(f[1])), int(f[2]))
            elif f[0] == "E" and len(f) == 5:
                rel = f[4]
                if f[3] not in _WIN_KINDS:
                    return bad
                if rel and (rel.startswith("\\") or "/" in rel or any(c == "" or _win_trailing(c) for c in rel.split("\\"))):
                    return bad
                q = p if not rel else p + "/" + rel.replace("\\", "/")
                if q in out["entries"]:
                    return bad
                out["entries"][q] = (_ft_epoch(int(f[1])), int(f[2]), f[3])
            elif f[0] == "END" and len(f) == 2:
                count = int(f[1])
            else:
                return bad
    except ValueError:
        return bad
    if "now" not in out or "anchor" not in out or count != len(out["entries"]) or p not in out["entries"]:
        return bad
    return out, None


def win_link_refusal(attrs, kind):
    """Reason (or None) for a reparse point the Windows side listed inside a created tree (#257).
    Allowed are only the two ways WSL stores a symbolic link on NTFS: an LX symlink (kind R, no
    directory flag) and an NT symlink (kind S; with the directory flag when it points at a
    directory, as `python -m venv` makes lib64 -> lib). The caller also demands that WSL sees the
    entry as a symbolic link; the delete unlinks it and never follows it. A junction or mount
    point, a directory reparse point that is no symlink (cloud folder), and any unusual attribute
    (offline, recall on open or data access, pinned, sparse: cloud placeholders) refuse."""
    if not attrs & _WIN_REPARSE or kind not in ("S", "R", "J"):
        return "is listed inconsistently by the Windows side (attributes 0x%x, kind %s)" % (attrs, kind)
    if attrs & ~_WIN_LINK_ATTRS:
        return ("is a reparse point with unusual attributes (0x%x: a cloud placeholder or similar)"
                % attrs)
    if kind == "J":
        return "is a junction or mount point on the Windows side"
    if attrs & _WIN_DIRECTORY and kind != "S":
        return "is a directory reparse point that is no symbolic link (a cloud folder or similar)"
    return None


def _tree_idents(p, st, limit_s):
    """({path: (dev, ino)} of p and everything below it (no symlink follow), reason)."""
    ids = {}
    t_end = now() + limit_s
    stack = [(p, st)]
    while stack:
        if now() > t_end:
            return None, "tree too large to check in %.0fs (refused, nothing deleted)" % limit_s
        path, pst = stack.pop()
        ids[path] = (pst.st_dev, pst.st_ino)
        if not stat.S_ISDIR(pst.st_mode):
            continue
        try:
            for de in os.scandir(path):
                stack.append((de.path, lstat_entry(de)))
        except OSError as exc:
            return None, "%s cannot be read (%s)" % (path, exc.strerror or exc)
    return ids, None


WIN_TMP_NAME = "credo-wsl-tmp"  # not "credo-tmp": that is the session tmp base of native Windows


def win_session_root_of(p):
    """(root, session id) when p is, or lies below, a session folder in a Windows temp folder
    (#308: <drive>/Users/<name>/AppData/Local/Temp/credo-wsl-tmp/<session id>), else (None, None)."""
    top = win_temp_root_of(p)
    if not top or not top.lower().endswith("/appdata/local/temp"):
        return None, None
    parts = p[len(top):].strip("/").split("/")
    if len(parts) < 2 or parts[0] != WIN_TMP_NAME or not valid_sid(parts[1]):
        return None, None
    return os.path.join(top, parts[0], parts[1]), parts[1]


def _win_tmp_record(sid):
    return os.path.join(state_dir(), "win-tmp", sid)


def win_session_dir(sid):
    """The session folder in the Windows temp folder that make_win_session_dir recorded, None when
    there is none. Without a record no Windows drive is touched."""
    if NT or not valid_sid(sid):
        return None
    try:
        with open(_win_tmp_record(sid), encoding="utf-8") as fh:
            d = fh.read().strip()
    except (OSError, UnicodeError):
        return None
    return d if win_session_root_of(d) == (d, sid) and private_dir(d, mode_0700=False) else None


def win_temp_dir():
    """(WSL path of the Windows user's temp folder, reason), asked from Windows (known folder)."""
    if ov("win_temp_dir"):
        return ov("win_temp_dir"), None
    why = win_interop_refusal()
    ps = win_powershell()
    if why or not ps:
        return None, why or "powershell.exe not found on C:"
    cmd = ("[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false; "
           "[Environment]::GetFolderPath('LocalApplicationData')")
    try:
        r = subprocess.run([ps, "-NoProfile", "-NonInteractive", "-Command", cmd], capture_output=True,
                           timeout=30, env=dict(os.environ, WSLENV=""), stdin=subprocess.DEVNULL)
        local = r.stdout.decode("utf-8").strip()
        if r.returncode or not local:
            return None, "Windows did not name its temp folder"
        w = subprocess.run(["/usr/bin/wslpath", "-u", local + "\\Temp"], capture_output=True, timeout=10)
        d = w.stdout.decode("utf-8").strip()
    except (OSError, UnicodeError, subprocess.SubprocessError) as exc:
        return None, "Windows side not reachable (%s)" % exc
    return (d, None) if d else (None, "the Windows temp path could not be converted (wslpath)")


def make_win_session_dir(sid):
    """(path, reason): the session's own folder in the Windows temp folder (#308), created on
    request. Like the session TMPDIR it is bound to the session by its name; what lies in it is
    proven with the NTFS creation times (win_created_tree_refusal without a call window)."""
    if NT or not on_wsl():
        return None, "only on WSL; elsewhere the session TMPDIR is enough"
    d = win_session_dir(sid)
    if d:
        return d, None
    top, why = win_temp_dir()
    if why:
        return None, why
    d = os.path.join(top, WIN_TMP_NAME, sid)
    if win_session_root_of(d) != (d, sid):
        return None, "%s is not a Windows user's temp folder" % top
    ensure_dir(os.path.dirname(_win_tmp_record(sid)))
    os.makedirs(d, exist_ok=True)
    if not private_dir(d, mode_0700=False):
        return None, "%s is not a real folder of this user" % d
    with open(_win_tmp_record(sid), "w", encoding="utf-8") as fh:
        fh.write(d + "\n")
    return d, None


def win_created_tree_refusal(p, st, e, anchor, entries, limit_s=30.0):
    """(reason, TreeInfo, allowed) for p on a Windows drive (WSL, drvfs) that is, or lies inside,
    the directory anchor of the "created" entry e (#257). drvfs has no birth time, so the NTFS
    creation times are read on the Windows side in one call. All must hold:
    - e carries the creating call's window ("call", WSL clock), and the anchor's NTFS creation
      time, mapped onto the WSL clock with the clocks compared during the call (conservatively:
      the whole call duration counts against it), lies inside that window (+-WIN_SLACK): a
      directory that existed before (or got an old creation time back by NTFS name tunneling)
      refuses;
    - no reparse point other than a symbolic link WSL made (win_link_refusal; WSL must see it as a
      symlink too, the delete unlinks it): no junction, mount point or cloud placeholder, and the
      anchor itself is no reparse point;
    - every entry of the tree has an NTFS creation time at or after the anchor's (same clock, no
      skew); anything older (moved in, copied with its times, extracted by a Windows tool that
      sets creation times) refuses the whole tree;
    - the WSL walk (created_tree_refusal: mounts, repositories, clones with local work, other
      users) sees exactly the entries the Windows side listed, with the same dev+inode before and
      after the Windows call.
    allowed: the proven (dev, ino) set the delete re-checks every inode against (drvfs has no
    birth time for the usual re-check). e None (#308): anchor is a session folder in the Windows
    temp folder, bound by its name, so there is no call window to compare; files with a modification
    time older than their creation (a copy with preserved times, or data moved in from another file
    system) go into info.old and the caller must prove them (copies_proven) or refuse. Reasons are report-only; nothing is guessed."""
    info = TreeInfo()
    call = e.get("call") if e is not None else None
    if e is not None and not valid_call_window(call):
        return ("report only: a directory on a Windows drive recorded without the creating call's "
                "window (recorded before #257): the owner decides"), info, None
    before, why = _tree_idents(p, st, limit_s)
    if why:
        return why, info, None
    lst, why = win_tree_times(p, anchor)
    if why:
        return ("report only: the NTFS creation times could not be read (%s); nothing is deleted "
                "without them" % why), info, None
    act, aattr = lst["anchor"]
    if aattr & _WIN_REPARSE:
        return "%s is a reparse point on the Windows side" % anchor, info, None
    skew_lo, skew_hi = lst["now"] - lst["t_b"], lst["now"] - lst["t_a"]
    if call and act - skew_hi < call[0] - WIN_SLACK:
        return ("%s: its NTFS creation time lies before the call that created it (it existed "
                "before, or the Windows and WSL clocks drifted apart): the owner decides" % anchor), info, None
    if call and act - skew_lo > call[1] + WIN_SLACK:
        return ("%s: its NTFS creation time lies after the call that created it (not the recorded "
                "directory)" % anchor), info, None
    births, links = {}, set()
    for q, (ct, attrs_, kind) in lst["entries"].items():
        if attrs_ & _WIN_REPARSE or kind != "-":
            why = win_link_refusal(attrs_, kind)
            if why:
                return "%s %s" % (q, why), info, None
            links.add(q)
        births[q] = ct
    idents = {}
    reason, info = created_tree_refusal(p, st, act, entries, limit_s, births=births, idents=idents,
                                        links=links)
    if reason:
        return reason, info, None
    if set(idents) != set(births):
        return "the Windows side listed entries the WSL walk did not see (changed during the check)", info, None
    if idents != before:
        return "the tree changed during the check (dev/inode differ)", info, None
    for q in births if e is None else ():
        try:
            qst = os.lstat(q)
        except OSError as exc:
            return "%s cannot be read (%s)" % (q, exc.strerror or exc), info, None
        if stat.S_ISREG(qst.st_mode) and qst.st_mtime < births[q] - SLACK:
            info.old.append((q, qst.st_size, qst.st_ctime_ns))
    return None, info, set(idents.values())


def lookup_entry(p, st, entries):
    """(entry, moved_from) for the real path p with lstat st. By path first; else by identity
    (#248): an entry with the same dev+inode and a recorded birth time equal to p's whose recorded
    path no longer holds that identity - the entry was moved or renamed on the same file system
    (a rename keeps dev, inode and birth). Without a recorded birth time there is no identity
    lookup (inode numbers are reused). (None, None) when nothing matches."""
    e = entries.get(p)
    if e is not None:
        return e, None
    bt = None
    for q, cand in entries.items():
        if cand.get("dev") != st.st_dev or cand.get("ino") != st.st_ino or cand.get("btime") is None:
            continue
        if bt is None:
            bt = birth_time(p)
            if bt is None:
                return None, None
        if abs(bt - cand["btime"]) >= 0.01:
            continue
        if entry_alive(q, cand):
            continue  # the recorded path still holds it (a hard link): p is no move of it
        return cand, q
    return None, None


# #267: why an own-made path can be missing from the ledger, and that this is no reason for rm
NOT_FOLLOWED = ("; if this session made it, it was by a command credo cannot follow (a variable or "
                "conditional cd, a script, python, a subshell): not provable, so list it for the "
                "owner, not rm/rmdir")


def owned_entry(p, st, entries, sid, anywhere=False):
    """(ok, entry_or_None, reason, since, moved_from). p is a real target path, st its lstat. Own
    is only: something inside the session TMPDIR or scratchpad (since = the root's birth), exactly
    one regular FILE the Write/Edit tool or a proven Bash write target created (since = its own
    recorded birth), and with anywhere=True (explicit own-rm, #248) also a directory the Write tool
    created on the way - whose whole tree the caller must then prove (ledger_tree_refusal).
    moved_from: the recorded path when the entry was found by its identity (moved or renamed)."""
    for root in session_bound_roots(sid):
        if p != root and is_under(p, root):
            return True, None, "session-bound (%s)" % root, birth_time(root), None
    e, moved_from = lookup_entry(p, st, entries) if anywhere else (entries.get(p), None)
    if e is None:
        return False, None, "not created by this session (not in its ledger)" + NOT_FOLLOWED, None, None
    if e.get("dev") != st.st_dev or e.get("ino") != st.st_ino or not same_birth(e, p):
        return False, e, "replaced since it was recorded (dev/inode/birth differ)", None, None
    if not stat.S_ISREG(st.st_mode) and not (anywhere and stat.S_ISDIR(st.st_mode)):
        return False, e, ("report only: outside the session TMPDIR and scratchpad only a single "
                          "regular file is deletable (Write/Edit-created or a proven Bash write "
                          "target)"), None, None
    why = not_deletable_entry(p, e, sid, anywhere)
    if why:
        return False, e, why, None, None
    return True, e, "ledger entry", e.get("btime"), moved_from


def strong_entry_index(entries):
    """{(dev, ino): entry} of the entries that carry a recorded birth time (identity proof)."""
    return {(e.get("dev"), e.get("ino")): e for e in entries.values() if e.get("btime") is not None}


def ledger_tree_refusal(p, st, entries, sid, caller="", limit_s=30.0):
    """(reason, idents) for a directory outside the session-bound roots (#248): every inode in the
    tree (p included) must be an entry of this session's ledger by identity (dev+inode+birth) that
    passes not_deletable_entry(anywhere=True) - a Write-created file, a proven Bash write target or
    a directory the Write tool created. Anything else inside (a file the owner or another agent
    put there, a python-created file the ledger never saw, a symlink) refuses the whole tree:
    nothing of it is deleted. idents: the (dev, ino) set the delete re-checks every inode against."""
    index = strong_entry_index(entries)
    idents = set()
    t_end = now() + limit_s
    stack = [(p, st)]
    while stack:
        if now() > t_end:
            return "tree too large to check in %.0fs (refused, nothing deleted)" % limit_s, idents
        path, pst = stack.pop()
        e = index.get((pst.st_dev, pst.st_ino))
        if e is None or not same_birth(e, path):
            return ("report only: %s is not provably this session's (not in its ledger; only "
                    "Write/Edit-created files and directories and proven Bash write targets are)"
                    % path + NOT_FOLLOWED), idents
        why = not_deletable_entry(path, e, sid, anywhere=True) or agent_refusal(e, caller)
        if why:
            return "%s: %s" % (path, why), idents
        idents.add((pst.st_dev, pst.st_ino))
        if not stat.S_ISDIR(pst.st_mode):
            continue
        try:
            kids = list(os.scandir(path))
        except OSError as exc:
            return "%s cannot be read (%s)" % (path, exc.strerror or exc), idents
        for de in kids:
            try:
                stack.append((de.path, lstat_entry(de)))
            except OSError as exc:
                return "%s cannot be read (%s)" % (de.path, exc.strerror or exc), idents
    return None, idents


def outside_refusal(p, cwd=None, entry=None):
    """Extra refusals for a target outside the session-bound roots and the temp roots (#248): a
    path inside a .git directory, a repository or worktree root, the caller's working directory or
    one of its parents, and any absolute path of depth <= 3 (/a/b/c). #252: the root of a git clone
    this session recorded (entry: its "created" entry, a real .git dir) is no refusal, nor a
    "created" entry on a Windows drive (a single downloaded file, or #257 a directory the caller
    proves with NTFS creation times)."""
    parts = [c for c in re.split(r"[\\/]", p) if c]
    if ".git" in parts:
        return "inside a .git directory (never deleted by the helper)"
    created = entry is not None and entry.get("evidence") == "created"
    top, linked = git_top(p)
    if top and same_path(top, p) and not (created and not linked and any(
            same_path(c, p) for c in entry.get("clones") or ())):
        return "a repository or worktree root (never deleted by the helper)"
    cwd = cwd or os.getcwd()
    if is_under(os.path.realpath(cwd), p):
        return "the working directory or one of its parents"
    if win_drive_path(p) and not win_temp_root_of(p) and not created:
        return ("on a Windows drive outside %TEMP%, C:\\Users\\Public and C:\\tmp (drvfs has no birth "
                "time, so ownership cannot be proven there)")
    if not in_temp_root(p) and not win_temp_root_of(p) and len(parts) - (1 if NT else 0) <= 3:
        return "a top-level path (depth <= 3 outside the temp roots)"
    return None


# --------------------------------------------------------------------------- delete


# getattr: O_DIRECTORY / O_NOFOLLOW do not exist on Windows; the module must still import there
_DIR_FLAGS = (os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
              | getattr(os, "O_CLOEXEC", 0))


def open_dir_nofollow(path):
    """fd of directory path, opened component by component without following any symlink."""
    fd = os.open("/", _DIR_FLAGS)
    try:
        for comp in [c for c in path.split("/") if c]:
            nfd = os.open(comp, _DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = nfd
    except OSError:
        os.close(fd)
        raise
    return fd


def _rm_contents(fd, path, top_dev, since, errors, allowed=None, mtime_check=True):
    """Delete everything inside the open directory fd (path is only for messages and the mount
    check). Every inode is checked again right before its removal; a foreign one stays. allowed:
    when set, only inodes whose (dev, ino) is in it go (the ledger-proven tree, #248)."""
    try:
        names = [de.name for de in os.scandir(fd)]
    except OSError as exc:
        errors.append("%s: %s" % (path, exc.strerror or exc))
        return
    for name in names:
        cpath = os.path.join(path, name)
        try:
            st = os.stat(name, dir_fd=fd, follow_symlinks=False)
        except OSError as exc:
            errors.append("%s: %s" % (cpath, exc.strerror or exc))
            continue
        if st.st_uid != os.getuid():
            errors.append("%s: owned by another user (uid %d), left alone" % (cpath, st.st_uid))
            continue
        if since is not False:
            why = foreign_inode(st, birth_time(name, dir_fd=fd), since, mtime_check)
            if why:
                errors.append("%s: %s, left alone" % (cpath, why))
                continue
        if allowed is not None and (st.st_dev, st.st_ino) not in allowed:
            errors.append("%s: not provably this session's (appeared after the check), left alone" % cpath)
            continue
        if stat.S_ISDIR(st.st_mode):
            if st.st_dev != top_dev or cpath in mount_points():
                errors.append("%s: other file system inside, left alone" % cpath)
                continue
            try:
                cfd = os.open(name, _DIR_FLAGS, dir_fd=fd)
            except OSError as exc:
                errors.append("%s: %s" % (cpath, exc.strerror or exc))
                continue
            try:
                cst = os.fstat(cfd)
                if (cst.st_dev, cst.st_ino) != (st.st_dev, st.st_ino):
                    errors.append("%s: changed during the delete, left alone" % cpath)
                    continue
                _rm_contents(cfd, cpath, top_dev, since, errors, allowed, mtime_check)
            finally:
                os.close(cfd)
            try:
                os.rmdir(name, dir_fd=fd)
            except OSError as exc:
                errors.append("%s: %s" % (cpath, exc.strerror or exc))
        else:
            try:
                os.unlink(name, dir_fd=fd)
            except OSError as exc:
                errors.append("%s: %s" % (cpath, exc.strerror or exc))


def delete_path(p, st, since=False, allowed=None, mtime_check=True):
    """Remove p, which must still be the inode st (dev+ino) that was checked. Works on file
    descriptors opened without following symlinks, so a path component swapped for a symlink
    after the check fails instead of redirecting the delete. since: the provenance start that
    every inode is checked against again right before its removal (False = no birth check,
    for owner-approved keep entries). allowed: see _rm_contents (the top inode p itself was
    checked by the caller). mtime_check False (#252, a Bash-created tree): the re-check skips the
    modification-time rule, archives and downloads keep old times. Returns error strings (empty = removed). Windows: see
    delete_path_nt (handles, no reparse point is ever followed or deleted)."""
    if NT:
        return delete_path_nt(p, st, since)
    errors = []
    parent, name = os.path.split(p)
    try:
        pfd = open_dir_nofollow(parent)
    except OSError as exc:
        return ["%s: parent cannot be opened without following links (%s)" % (p, exc.strerror or exc)]
    try:
        try:
            cur = os.stat(name, dir_fd=pfd, follow_symlinks=False)
        except OSError as exc:
            return ["%s: %s" % (p, exc.strerror or exc)]
        if (cur.st_dev, cur.st_ino) != (st.st_dev, st.st_ino):
            return ["%s: replaced since the check, left alone" % p]
        if stat.S_ISDIR(cur.st_mode):
            try:
                fd = os.open(name, _DIR_FLAGS, dir_fd=pfd)
            except OSError as exc:
                return ["%s: %s" % (p, exc.strerror or exc)]
            try:
                fst = os.fstat(fd)
                if (fst.st_dev, fst.st_ino) != (st.st_dev, st.st_ino):
                    return ["%s: replaced since the check, left alone" % p]
                _rm_contents(fd, p, st.st_dev, since, errors, allowed, mtime_check)
            finally:
                os.close(fd)
            if not errors:
                try:
                    os.rmdir(name, dir_fd=pfd)
                except OSError as exc:
                    errors.append("%s: %s" % (p, exc.strerror or exc))
        else:
            try:
                os.unlink(name, dir_fd=pfd)
            except OSError as exc:
                errors.append("%s: %s" % (p, exc.strerror or exc))
    finally:
        os.close(pfd)
    return errors


# --------------------------------------------------------------------------- Windows delete


def nt_node_refusal(path, st):
    """Windows: reason when one node of a tree forbids touching the tree, else None."""
    if is_reparse(st) or stat.S_ISLNK(st.st_mode):
        return ("%s is a junction, symlink or other reparse point (report only on Windows, never "
                "followed or deleted)" % path)
    if not st.st_ino:
        return "%s has no stable file id (report only on Windows)" % path
    return None


_NT_DELETE = 0x00010000
_NT_READ_ATTRIBUTES = 0x80
_NT_LIST_DIRECTORY = 0x1          # FILE_READ_DATA: makes the share mode count (pins the object)
_NT_SYNCHRONIZE = 0x00100000
_NT_SHARE_READ_WRITE = 0x1 | 0x2  # never FILE_SHARE_DELETE: nobody may rename or delete it
_NT_OPEN_EXISTING = 3
_NT_FLAGS = 0x02000000 | 0x00200000  # BACKUP_SEMANTICS (dirs) | OPEN_REPARSE_POINT (no follow)
_NT_DISPOSITION_EX = 21           # FileDispositionInfoEx
_NT_DISPOSITION = 4               # FileDispositionInfo
_NT_DISP_FLAGS = 0x1 | 0x2 | 0x10  # DELETE | POSIX_SEMANTICS | IGNORE_READONLY_ATTRIBUTE


def _nt_k32():
    from ctypes import wintypes
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateFileW.restype = wintypes.HANDLE
    k32.CreateFileW.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p,
                                wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE)
    k32.CloseHandle.argtypes = (wintypes.HANDLE,)
    k32.SetFileInformationByHandle.argtypes = (wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                               wintypes.DWORD)
    return k32


def _nt_open(path, access):
    """CRT fd of a handle on path itself (a reparse point is opened, never followed), share mode
    read+write only. Raises OSError."""
    import msvcrt
    ab = os.path.abspath(path)
    drive, _ = ntpath.splitdrive(ab)
    if len(drive) != 2 or drive[1] != ":":
        raise OSError("not a drive letter path: %s" % path)
    k32 = _nt_k32()
    h = k32.CreateFileW("\\\\?\\" + ab, access, _NT_SHARE_READ_WRITE, None, _NT_OPEN_EXISTING,
                        _NT_FLAGS, None)
    if not h or h == ctypes.c_void_p(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        return msvcrt.open_osfhandle(h, os.O_RDONLY)
    except OSError:
        k32.CloseHandle(h)
        raise


def _nt_mark_delete(fd):
    """Delete the object behind fd (POSIX semantics: the name goes at once; a read-only
    attribute does not stop it). Falls back to the classic disposition. Raises OSError."""
    import msvcrt
    k32 = _nt_k32()
    h = msvcrt.get_osfhandle(fd)
    flags = ctypes.c_ulong(_NT_DISP_FLAGS)
    if k32.SetFileInformationByHandle(h, _NT_DISPOSITION_EX, ctypes.byref(flags), 4):
        return
    err = ctypes.get_last_error()
    if err in (1, 50, 87):  # not supported by this Windows / file system: classic disposition
        flag = ctypes.c_ubyte(1)
        if k32.SetFileInformationByHandle(h, _NT_DISPOSITION, ctypes.byref(flag), 1):
            return
        err = ctypes.get_last_error()
    raise ctypes.WinError(err)


def _nt_pin_dirs(parent):
    """fds that pin every directory from the drive root down to parent (no share delete, so
    none of them can be renamed, deleted or swapped for a junction while they are held). Each
    must be a real directory, no reparse point. Raises OSError."""
    ab = os.path.abspath(parent)
    drive, rest = ntpath.splitdrive(ab)
    cur = drive + os.sep
    fds = []
    try:
        for comp in [""] + [c for c in rest.split(os.sep) if c]:
            cur = os.path.join(cur, comp) if comp else cur
            fd = _nt_open(cur, _NT_LIST_DIRECTORY | _NT_READ_ATTRIBUTES | _NT_SYNCHRONIZE)
            fds.append(fd)
            fst = os.fstat(fd)
            if not stat.S_ISDIR(fst.st_mode) or (comp and is_reparse(fst)):
                raise OSError("%s is no plain directory (reparse point or file)" % cur)
    except OSError:
        for fd in fds:
            os.close(fd)
        raise
    return fds


def _nt_remove(path, expect, top_dev, since, errors):
    """Remove path, which must still be the object expect (volume serial + file id). Directories
    are emptied first while their handle pins them. Errors are appended; True when removed."""
    is_dir = stat.S_ISDIR(expect.st_mode)
    access = _NT_DELETE | _NT_READ_ATTRIBUTES | _NT_SYNCHRONIZE | (_NT_LIST_DIRECTORY if is_dir else 0)
    try:
        fd = _nt_open(path, access)
    except OSError as exc:
        errors.append("%s: %s" % (path, exc.strerror or exc))
        return False
    try:
        fst = os.fstat(fd)
        if (fst.st_dev, fst.st_ino) != (expect.st_dev, expect.st_ino) or not fst.st_ino:
            errors.append("%s: replaced since the check, left alone" % path)
            return False
        why = nt_node_refusal(path, fst)
        if why:
            errors.append(why + ", left alone")
            return False
        if since is not False:
            why = foreign_inode(fst, birth_of(fst), since)
            if why:
                errors.append("%s: %s, left alone" % (path, why))
                return False
        if is_dir:
            _nt_rm_contents(path, top_dev, since, errors)
        try:
            _nt_mark_delete(fd)
        except OSError as exc:
            errors.append("%s: %s" % (path, exc.strerror or exc))
            return False
        return True
    finally:
        os.close(fd)


def _nt_rm_contents(path, top_dev, since, errors):
    try:
        names = [de.name for de in os.scandir(path)]
    except OSError as exc:
        errors.append("%s: %s" % (path, exc.strerror or exc))
        return
    for name in names:
        cpath = os.path.join(path, name)
        try:
            cst = os.lstat(cpath)
        except OSError as exc:
            errors.append("%s: %s" % (cpath, exc.strerror or exc))
            continue
        why = nt_node_refusal(cpath, cst)
        if why:
            errors.append(why + ", left alone")
            continue
        if since is not False:
            why = foreign_inode(cst, birth_of(cst), since)
            if why:
                errors.append("%s: %s, left alone" % (cpath, why))
                continue
        if stat.S_ISDIR(cst.st_mode) and cst.st_dev != top_dev:
            errors.append("%s: other volume inside, left alone" % cpath)
            continue
        _nt_remove(cpath, cst, top_dev, since, errors)


def delete_path_nt(p, st, since=False):
    """Windows delete_path: pins every parent directory, opens p itself (never following a
    reparse point), checks it is still the inode st, empties a directory child by child with
    the same checks (each child re-checked on its own handle right before removal), then marks
    p for deletion. A reparse point anywhere is left alone. Returns error strings."""
    errors = []
    why = nt_node_refusal(p, st)
    if why:
        return [why]
    try:
        pins = _nt_pin_dirs(os.path.dirname(os.path.abspath(p)))
    except OSError as exc:
        return ["%s: parent cannot be pinned without following links (%s)" % (p, exc.strerror or exc)]
    try:
        sub = []
        removed = _nt_remove(p, st, st.st_dev, since, sub)
        errors += sub
        if not removed and not sub:
            errors.append("%s: not removed" % p)
    finally:
        for fd in pins:
            os.close(fd)
    return errors


def dir_size(path, limit_s=10.0):
    """Bytes below path (no symlink follow, same device), best effort within limit_s."""
    total = 0
    t_end = now() + limit_s
    stack = [path]
    try:
        top_dev = os.lstat(path).st_dev
    except OSError:
        return None
    while stack:
        if now() > t_end:
            return None
        d = stack.pop()
        try:
            for de in os.scandir(d):
                try:
                    st = lstat_entry(de)
                except OSError:
                    continue
                if NT and is_reparse(st):
                    continue  # never followed
                if stat.S_ISDIR(st.st_mode):
                    if st.st_dev == top_dev:
                        stack.append(de.path)
                else:
                    total += st.st_blocks * 512 if hasattr(st, "st_blocks") else st.st_size
        except OSError:
            continue
    return total


LEFTOVER_HINT_MB = 500  # default of cleanup.leftover_hint_mb (#252)


def human_size(n):
    if n is None:
        return "?"
    for unit in ("B", "K", "M", "G"):
        if n < 1024 or unit == "G":
            return ("%d%s" % (n, unit)) if unit == "B" else ("%.1f%s" % (n, unit))
        n /= 1024.0
    return "?"


def own_leftovers(sid, entries=None, budget_s=3.0):
    """[(path, entry, size or None)] of this session's own leftovers outside the temp dirs (#252):
    alive entries with "created" evidence (downloads, venvs, clones, extracts, mkdir) and Bash write
    targets recorded outside the temp roots, none marked ambiguous, an entry inside another listed
    one skipped. Sizes are measured within budget_s seconds overall (None = not measured)."""
    entries = load_ledger(sid) if entries is None else entries
    sroots = session_bound_roots(sid)
    picked = []
    for q, e in entries.items():
        if e.get("ambiguous"):
            continue
        if e.get("evidence") != "created" and not (e.get("write_target") and e.get("root_kind") == "target"):
            continue
        if in_temp_root(q) or win_temp_root_of(q) or any(is_under(q, r) for r in sroots):
            continue
        if entry_alive(q, e):
            picked.append((q, e))
    picked.sort(key=lambda x: len(x[0]))
    tops = []
    for q, e in picked:
        if not any(is_under(q, t) for t, _ in tops):
            tops.append((q, e))
    t_end = now() + budget_s
    out = []
    for q, e in tops:
        size = None
        if e.get("type") == "file":
            try:
                size = os.lstat(q).st_size
            except OSError:
                pass
        elif t_end - now() > 0:
            size = dir_size(q, t_end - now())
        out.append((q, e, size))
    return out


def detach(argv, logfile=None):
    """Start argv detached (own session, no stdin, output to logfile or /dev/null)."""
    out = open(logfile, "a") if logfile else subprocess.DEVNULL
    try:
        if NT:  # no setsid: a detached process without a console in its own group
            flags = 0x00000008 | 0x00000200 | 0x08000000  # DETACHED | NEW_GROUP | NO_WINDOW
            subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=out, stderr=out,
                             creationflags=flags, close_fds=True)
            return
        subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=out, stderr=out,
                         start_new_session=True, close_fds=True)
    finally:
        if logfile:
            out.close()


def emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
