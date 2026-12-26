#!/usr/bin/env python3
"""credo-ledger.py - the hook side of the provenance ledger (#174).

Modes (hook input JSON on stdin):
  pre             PreToolUse  Bash|Write|Edit|MultiEdit|NotebookEdit
                  - denies tool calls that write the ledger / keep list (only hooks and the
                    cleanup helper write them)
                  - denies writes into a real .credo/ of a linked worktree (.credo belongs to
                    the main checkout; a worktree only has a symlink to it)
                  - sets the time mark of this call (one small file)
                  - Bash, #248: writes a one-time caller ticket (Claude Code's agent_id, none
                    for the main agent) for each credo-cleanup.py own-rm / purge / keep call
                    the command runs (literal path or $CREDO_CLEANUP), and notes literal mv / git mv sources that hold
                    ledger entries, which post moves to the destination
  post            PostToolUse (same matcher)
                  - Write/Edit: records the file when it did not exist before the call, and
                    every directory the call created on the way ("write-parent", with the file
                    it was created for as "via", #248)
                  - Bash: records every entry born during the call at depth <= 2 of the temp
                    roots (/tmp, /dev/shm, the repo's .credo/sandbox-tmp, <main>-worktrees);
                    $HOME (depth 2) is scanned by a detached background job; a literal write
                    target outside those roots (> / tee / cp ... DEST / dd of=, missing before,
                    a regular file born during the call) is recorded as root_kind "target" (#248)
                  - Bash, #252: the topmost path a well-known creating command made (mkdir, git
                    clone, curl/wget downloads, venvs, pip --target, huggingface-cli --local-dir,
                    tar -x -C, unzip -d, 7z x -o, cmake -B; literal words only, missing at pre)
                    is recorded with evidence "created" when it is a dir or regular file of this
                    user born inside the call (drvfs: a regular file with its change time inside);
                    only stat calls, no walk
                  - every ledger write runs a rate-limited boyscout pass over a small batch of
                    entries (credo_cleanup_lib, #248)
                  - hands a queued leftover hint (see stop) to the main agent once, as context
  stop            Stop (#252): one hint line when the session's own leftovers outside the temp
                  dirs reach cleanup.leftover_hint_mb (default 500, 0 = off), once per session and
                  threshold; queued for the agent's next tool call
  session-start   SessionStart: creates the session TMPDIR, exports TMPDIR and CREDO_CLEANUP
                  through $CLAUDE_ENV_FILE (when Claude Code provides it), starts the detached
                  maintenance (sweep, merged worktrees, Playwright prune once a day)
  home-scan <job> the background $HOME scan (started by post)

Evidence of an entry: "write" (Write/Edit tool), "command" (the Bash command text names the
path or its name), "window" (only born during the call). An entry born while another session
had a tool call running is marked "ambiguous" with those session ids; the helper refuses an
ambiguous window-only entry. A "command" entry in a temp root that is a regular file, a literal
write target of the command (> / >> / tee / cp|mv|install ... DEST / dd of=, see
credo_write_targets.py) and missing when pre ran is flagged "write_target" (#212): own-rm accepts
it once the session transcript confirms the successful Bash call.

New-file guard (#212, pre, Bash): a command that would create a NEW file directly in /tmp or
/var/tmp (literal target, parent exactly that dir, not existing yet) is denied with the literal
session TMPDIR and the own-rm line; existing files, /dev/*, deeper paths (session TMPDIR,
scratchpad) and commands that call mktemp pass. Off with CREDO_TMP_GUARD=0 or the local config key
cleanup.tmp_guard: false (also off with the whole ledger); fail open.

Never blocks: every error exits 0 without output (the deny cases are intentional). Off with
CREDO_LEDGER=0 or the local config key cleanup.enabled: false. A library that cannot load: exits
0 at once. Hooks start it through hooks/credo-py.sh, which probes for a working Python 3 first.

Native Windows (a real CPython under Git Bash, Claude Code native): the same modes with the
Windows facts of credo_cleanup_lib.py. The temp root scanned after a Bash call is the per-user
<LocalAppData>\\Temp (from the known-folder API) plus the repo's .credo/sandbox-tmp and
<main>-worktrees; birth time is the NTFS creation time, device+inode the volume serial + file id;
junctions and other reparse points are recorded as such but never entered; the home scan skips
AppData like the dot dirs. TMPDIR and CREDO_CLEANUP are exported with forward slashes (Git Bash
and Windows programs both read that form). Paths in a Bash command in Git Bash form (/c/...,
/tmp/...) count as command evidence like their Windows form.
"""
import os
import sys

try:
    import json
    import ntpath
    import re
    import shlex
    import stat
    import time
    import urllib.parse

    HERE = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, HERE)
    import credo_cleanup_lib as L
    import credo_write_targets as W
except Exception:  # noqa: BLE001 - a hook never fails on its own environment
    sys.exit(0)

WRITE_TOOLS = ("Write", "Edit", "MultiEdit", "NotebookEdit")
MARK_STALE_S = 6 * 3600
WINDOW_KEEP_S = 3600
WINDOW_ORDER_S = 60  # windows.log is appended in close order only roughly (t1 is taken before the lock)
CALL_TARGETS_MAX = 32  # #252: named targets kept per call; more make the call "unknown" (fail-safe)


def deny(reason):
    L.emit({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                   "permissionDecisionReason": "credo cleanup: " + reason}})


def disabled():
    if os.environ.get("CREDO_LEDGER") == "0":
        return True
    return os.path.exists(os.path.join(L.state_dir(), "disabled"))


# --------------------------------------------------------------------------- guards


WRITE_CMD_RE = re.compile(r"(>|\btee\b|\b(cp|mv|rm|rmdir|unlink|truncate|dd|install|ln|shred|"
                          r"rsync|touch|chmod|chown)\b|\bsed\s+(-[a-zA-Z]*i|--in-place)|\bpython3?\b|"
                          r"\bperl\b|\bnode\b|\bruby\b)")


def msys_form(p):
    """C:\\x\\y -> /c/x/y (how Git Bash writes a Windows path), else None."""
    drive, rest = ntpath.splitdrive(p)
    if len(drive) != 2 or drive[1] != ":":
        return None
    return "/" + drive[0].lower() + rest.replace("\\", "/")


def protected_forms():
    """Text forms of the hook-only paths as they may appear in a command: the ledger dir, the
    caller tickets (#248) and the keep list (the cleanup log beside the ledger stays readable)."""
    h = L.home()
    forms = set()
    for p in (os.path.join(L.state_dir(), "ledger"), os.path.join(L.state_dir(), "tickets"),
              L.keep_list_path()):
        forms.add(p)
        if L.is_under(p, h):
            rest = p[len(h):]
            forms.update({"~" + rest, "$HOME" + rest, "${HOME}" + rest})
    if L.NT:  # forward slashes and the Git Bash forms (/c/..., /tmp/...) of every form above
        try:
            tmp = L.nt_temp_dir()
        except OSError:
            tmp = None
        for f in list(forms):
            forms.add(f.replace("\\", "/"))
            m = msys_form(f)
            if m:
                forms.add(m)
            if tmp and L.is_under(f, tmp) and not L.same_path(f, tmp):
                forms.add("/tmp" + f[len(tmp):].replace("\\", "/"))
    return forms


def protected_hit(cmd, forms):
    if not L.NT:
        return [f for f in forms if f in cmd]
    low = cmd.lower()
    return [f for f in forms if f.lower() in low]


def credo_worktree_violation(path):
    """Main-checkout path suggestion when path is under a real .credo/ of a linked worktree."""
    ab = os.path.abspath(path)
    sep = os.sep
    look = L.norm(ab) if L.NT else ab  # Windows: case-insensitive, same length as ab
    idx = look.find(sep + ".credo" + sep)
    if idx < 0:
        if look.endswith(sep + ".credo"):
            idx = len(ab) - len(sep + ".credo")
        else:
            return None
    wt = ab[:idx] or sep
    if not os.path.isfile(os.path.join(wt, ".git")):
        return None  # not a linked worktree
    link = os.path.join(wt, ".credo")
    if L.link_like(link):
        return None  # the setup symlink (Windows: also a junction) into the main checkout
    main = L.main_checkout_of(wt)
    rest = ab[idx + len(sep + ".credo"):]
    return (main + sep + ".credo" + rest) if main else "the main checkout's .credo/"


REDIR_RE = re.compile(r"""(?:>>?|\btee\s+(?:-a\s+)?)\s*["']?([^\s"'|;&<>()]*\.credo(?:/[^\s"'|;&<>()]*)?)""")


def guard(data):
    tool = data.get("tool_name") or ""
    ti = data.get("tool_input") or {}
    cwd = data.get("cwd") or os.getcwd()
    if tool in WRITE_TOOLS:
        fp = ti.get("file_path") or ti.get("notebook_path")
        if not isinstance(fp, str) or not fp:
            return None
        ab = os.path.join(cwd, os.path.expanduser(fp))
        p = L.real_target(ab) or ab
        if L.is_under(p, L.state_dir()) or L.same_path(p, L.keep_list_path()):
            return ("the provenance ledger and the keep list are written by credo hooks and "
                    "credo-cleanup.py only; read them with credo-cleanup.py report")
        sugg = credo_worktree_violation(ab)
        if sugg:
            return (".credo/ never holds real files in a linked worktree; write into the main "
                    "checkout instead: %s" % sugg)
        return None
    if tool == "Bash":
        cmd = ti.get("command")
        if not isinstance(cmd, str):
            return None
        # A guard against mistakes, not against the same user on purpose: string building,
        # python -c or a script written first all get past a text check (documented). Only a
        # command that names the ledger / keep list AND writes or deletes is denied.
        hit = protected_hit(cmd, protected_forms())
        # cd into the state tree plus a relative path (best effort)
        if not hit and ".local/state" in cmd and re.search(r"(^|[\s/'\"])cleanup/(ledger|tickets)", cmd):
            hit = [".local/state ... cleanup/ledger or cleanup/tickets"]
        if not hit and ".local/share" in cmd and "keep-list.json" in cmd:
            hit = [".local/share ... keep-list.json"]
        if hit and not WRITE_CMD_RE.search(cmd):
            hit = []
        for f in hit:
            return ("the command names the provenance ledger, its caller tickets or the keep list (%s), which only "
                    "credo hooks and credo-cleanup.py write; use credo-cleanup.py report to read "
                    "it" % f)
        for m in REDIR_RE.finditer(cmd):
            target = os.path.join(cwd, os.path.expanduser(m.group(1)))
            sugg = credo_worktree_violation(target)
            if sugg:
                return (".credo/ never holds real files in a linked worktree; redirect into the "
                        "main checkout instead: %s" % sugg)
    return None


def shared_tmp_dirs():
    return [os.path.realpath(d) for d in L.ov("shared_tmp", ["/tmp", "/var/tmp"])]


def new_tmp_files(cmd):
    """The literal write targets of cmd that would be NEW files directly in a shared temp dir
    (/tmp, /var/tmp): parent is exactly that dir and the path does not exist yet. /dev/*, deeper
    paths (the session TMPDIR, the scratchpad, any existing subdir) and commands that call mktemp
    (its output is unknown before the call) never count."""
    if W.uses_mktemp(cmd):
        return []
    shared = shared_tmp_dirs()
    out = []
    for p in W.write_targets(cmd):
        if p == "/dev" or p.startswith("/dev/"):
            continue
        parent = os.path.dirname(p)
        if parent not in shared and os.path.realpath(parent) not in shared:
            continue
        if os.path.lexists(p):
            continue
        out.append(p)
    return out


def tmp_guard(data):
    """#212: deny a Bash command that creates a new file directly in /tmp or /var/tmp; the
    reason names the literal session TMPDIR and own-rm. Fail open everywhere: no session dir to
    point at, unreadable config, off switch (env CREDO_TMP_GUARD=0, local config cleanup.tmp_guard:
    false), native Windows."""
    if L.NT or os.environ.get("CREDO_TMP_GUARD") == "0" or data.get("tool_name") != "Bash":
        return None
    cmd = (data.get("tool_input") or {}).get("command")
    if not isinstance(cmd, str) or not cmd:
        return None
    bad = new_tmp_files(cmd)
    if not bad:
        return None
    roots = L.session_bound_roots(data.get("session_id") or "")
    if not roots:
        return None
    cfg = L.local_config(timeout=3)
    if cfg is None or cfg.get("tmp_guard") is False:
        return None
    dest = roots[0]
    helper = os.path.join(HERE, "credo-cleanup.py")
    return ("this command creates new file(s) directly in a shared temp dir (%s), where they mix "
            "with other sessions' and the owner's files. Write them "
            "into this session's TMPDIR instead: %s (exported as $TMPDIR), e.g. %s. Delete them when "
            "no longer needed with: python3 %s own-rm <literal path>. Existing files, /dev/*, "
            "mktemp paths and the session dirs are not affected. Off switch: cleanup.tmp_guard: "
            "false in the local credo config, or CREDO_TMP_GUARD=0"
            % (", ".join(bad[:5]), dest, os.path.join(dest, os.path.basename(bad[0])), helper))


# --------------------------------------------------------------------------- marks


def marks_dir(sid):
    return os.path.join(L.state_dir(), "marks", sid)


def top_missing(path):
    """The topmost ancestor of path (or path) that does not exist yet, else None."""
    p = os.path.abspath(path)
    if os.path.lexists(p):
        return None
    top = p
    while True:
        parent = os.path.dirname(top)
        if parent == top or os.path.lexists(parent):
            return top
        top = parent


def pre(data):
    reason = guard(data) or tmp_guard(data)
    if reason:
        deny(reason)
        return
    sid = data.get("session_id") or ""
    if not L.valid_sid(sid):
        return
    tool = data.get("tool_name") or ""
    tuid = re.sub(r"[^A-Za-z0-9_-]", "", str(data.get("tool_use_id") or "")) or "call"
    info = {}
    if tool in WRITE_TOOLS:
        ti = data.get("tool_input") or {}
        fp = ti.get("file_path") or ti.get("notebook_path")
        if isinstance(fp, str) and fp:
            target = os.path.join(data.get("cwd") or os.getcwd(), os.path.expanduser(fp))
            new = top_missing(target)
            if not new:
                return  # an existing file: nothing to record, no mark needed
            info["new"] = new
            info["file"] = os.path.abspath(target)
            # #252: what this call may create, for other sessions' ambiguity check (call_info)
            info.update({"c": data.get("cwd") or "", "t": [info["file"], new], "k": True})
    elif tool == "Bash":
        st = L.session_tmp(sid)
        if os.path.isdir(L.tmp_base()) and not os.path.isdir(st):
            os.makedirs(st, mode=0o700, exist_ok=True)  # TMPDIR of this session vanished: recreate
        # #212: the literal write targets that do not exist before the call (own-rm evidence;
        # mv destinations never count, a cross-filesystem mv births the only copy of the source)
        command = (data.get("tool_input") or {}).get("command")
        absent = [p for p in W.evidence_targets(command) if not os.path.lexists(p)]
        if absent:
            info["absent"] = absent[:64]
        # #252: the topmost missing path of each well-known creating command (mkdir, git clone,
        # downloads, venvs, pip --target, extracts, cmake -B); only lexists calls, no walk
        created = []
        for p, kind in W.creation_targets(command, data.get("cwd") or ""):
            top = top_missing(p)
            if top:
                created.append([top, kind, p])
        if created:
            info["created"] = created[:64]
        # #252: the literal paths this call may create (creation targets, their topmost missing
        # parts, write and mv targets), for other sessions' ambiguity check. "k" (known): only
        # when every simple command is understood (W.fully_known: a known creating / writing form
        # with literal targets or a utility that creates nothing; a literal log redirect of a
        # script does not count) and there is no cd / pushd; else a creation of another session
        # in this call's cwd tree counts as ambiguous (fail-safe, see could_create)
        named = set(W.write_targets(command)) | {c[0] for c in created} | {c[2] for c in created}
        named |= {p for p, _ in W.creation_targets(command, data.get("cwd") or "")}
        for _, dest, _ in W.literal_moves(command, data.get("cwd") or ""):
            named.add(dest)
        complete = len(named) <= CALL_TARGETS_MAX
        named = sorted(named)[:CALL_TARGETS_MAX]
        cd = W.has_cd(command)
        dirs = W.cd_dirs(command, data.get("cwd") or "") if cd else []
        info.update({"c": data.get("cwd") or "", "t": named, "k": complete and not cd and W.fully_known(command, data.get("cwd") or ""),
                     "cd": dirs is None or len(dirs) > 8, "d": (dirs or [])[:8]})
        # #248, who calls the cleanup helper (Claude Code's agent_id, absent for the main agent)
        for args in W.helper_calls(command):
            L.write_ticket(sid, args, data.get("agent_id") or "")
        moves = own_moves(sid, command, data.get("cwd") or "")
        if moves:
            info["moves"] = moves[:64]
    d = marks_dir(sid)
    L.ensure_dir(d)
    with open(os.path.join(d, "%.6f_%s" % (time.time(), tuid)), "w", encoding="utf-8") as fh:
        json.dump(info, fh)


def own_moves(sid, command, cwd):
    """[[src, new path]] of the literal mv / git mv sources that are (or hold) entries of this
    session's ledger (#248); post lets those entries follow the move. The ledger is read only when
    the command moves something."""
    calls = W.literal_moves(command, cwd)
    if not calls:
        return []
    entries = L.load_ledger(sid)
    if not entries:
        return []
    out = []
    for sources, dest, into in calls:
        dest_real = L.real_target(dest) or dest
        into = into if into is not None else (len(sources) > 1 or os.path.isdir(dest_real))
        for src in sources:
            src_real = L.real_target(src) or src
            if not any(L.is_under(p, src_real) for p in entries):
                continue
            out.append([src_real, os.path.join(dest_real, os.path.basename(src_real)) if into else dest_real])
    return out


def take_mark(sid, tuid):
    d = marks_dir(sid)
    try:
        names = os.listdir(d)
    except OSError:
        return None, None
    best = None
    for n in names:
        t0s, _, mid = n.partition("_")
        if mid == tuid:
            best = n
            break
    if best is None:
        return None, None
    path = os.path.join(d, best)
    try:
        with open(path, encoding="utf-8") as fh:
            info = json.load(fh)
    except (OSError, ValueError):
        info = {}
    try:
        os.unlink(path)
    except OSError:
        pass
    try:
        return float(best.partition("_")[0]), info
    except ValueError:
        return None, None


def open_marks(t_now, skip_sid=None, with_files=False):
    """[(sid, t0)] of the open (not stale) tool-call marks of all sessions except skip_sid
    (with_files: (sid, t0, mark file))."""
    out = []
    base = os.path.join(L.state_dir(), "marks")
    try:
        names = [n for n in os.listdir(base) if n != skip_sid]
    except OSError:
        names = []
    for o in names:
        try:
            for n in os.listdir(os.path.join(base, o)):
                try:
                    t0 = float(n.partition("_")[0])
                except ValueError:
                    continue
                if t_now - t0 < MARK_STALE_S:
                    out.append((o, t0) if not with_files else (o, t0, os.path.join(base, o, n)))
        except OSError:
            continue
    return out


def read_windows(wl, since):
    """The lines of windows.log, read backwards in chunks until a window that closed before
    `since` (minus WINDOW_ORDER_S: lines are appended in close order only roughly) or the file
    start is reached."""
    try:
        with open(wl, "rb") as fh:
            fh.seek(0, 2)
            pos = fh.tell()
            buf = b""
            while pos > 0:
                step = min(65536, pos)
                pos -= step
                fh.seek(pos)
                buf = fh.read(step) + buf
                nl = buf.find(b"\n")
                if pos == 0 or nl < 0:
                    continue
                first = buf[nl + 1:].split(b"\n", 1)[0].split()
                try:
                    # 3 fields: windows.log; 4: windows-info.log (#252, same leading fields)
                    if len(first) in (3, 4) and float(first[2]) < since - WINDOW_ORDER_S:
                        break
                except ValueError:
                    pass
    except OSError:
        return []
    lines = buf.decode("utf-8", "replace").splitlines()
    return lines[1:] if pos > 0 else lines  # the first line of a partial read may be cut


def other_windows(sid, t_now, t0=None):
    """[(sid, t0, t1)] of other sessions' open marks and the closed windows that may overlap
    our call (closed at or after its start t0)."""
    out = [(o, m, t_now + 1) for o, m in open_marks(t_now, sid)]
    since = t_now - WINDOW_KEEP_S if t0 is None else t0 - L.SLACK
    for line in read_windows(os.path.join(L.state_dir(), "windows.log"), since):
        parts = line.split()
        if len(parts) == 3 and parts[0] != sid:
            try:
                out.append((parts[0], float(parts[1]), float(parts[2])))
            except ValueError:
                continue
    return out


def _append_window(wl, line, t1, fields):
    with L.Locked(wl):
        if os.path.exists(wl) and os.path.getsize(wl) > 262144:
            # prune old windows, but never one a still-open call (any session) may need:
            # its post reads every window closed after its own t0
            cut = min([t1 - WINDOW_KEEP_S] + [m - L.SLACK - WINDOW_ORDER_S
                                               for _, m in open_marks(t1)])
            with open(wl, encoding="utf-8") as fh:
                keep = [ln for ln in fh.read().splitlines()
                        if len(ln.split()) == fields and float(ln.split()[2]) > cut]
            with open(wl, "w", encoding="utf-8") as fh:
                fh.write("".join(k + "\n" for k in keep))
        with open(wl, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")


def close_window(sid, t0, t1, info=None):
    """Append the closed call window to windows.log ("sid t0 t1", the format every credo version
    reads) and, #252, what the call may have created to windows-info.log ("sid t0 t1 <json>",
    URL-quoted), which could_create reads."""
    try:
        _append_window(os.path.join(L.state_dir(), "windows.log"), "%s %.6f %.6f" % (sid, t0, t1), t1, 3)
        if isinstance(info, dict) and "c" in info:
            js = json.dumps({"c": info.get("c"), "t": info.get("t") or [], "k": bool(info.get("k")),
                             "cd": bool(info.get("cd")), "d": info.get("d") or []},
                            separators=(",", ":"))
            _append_window(os.path.join(L.state_dir(), "windows-info.log"),
                           "%s %.6f %.6f %s" % (sid, t0, t1, urllib.parse.quote(js, safe="")), t1, 4)
    except (OSError, ValueError):
        pass


def other_calls(sid, t_now, t0=None):
    """[(sid, t0, t1, info)] like other_windows, with what each call may have created (#252):
    the mark file of an open call, the windows-info.log line of a closed one; info None when it
    is unknown (an older credo version, an unreadable mark)."""
    out = []
    for o, m, f in open_marks(t_now, sid, with_files=True):
        try:
            with open(f, encoding="utf-8") as fh:
                info = json.load(fh)
        except (OSError, ValueError):
            info = None
        out.append((o, m, t_now + 1, info if isinstance(info, dict) and "c" in info else None))
    since = t_now - WINDOW_KEEP_S if t0 is None else t0 - L.SLACK
    infos = {}
    for line in read_windows(os.path.join(L.state_dir(), "windows-info.log"), since):
        parts = line.split()
        if len(parts) == 4:
            try:
                infos[(parts[0], parts[1])] = json.loads(urllib.parse.unquote(parts[3]))
            except ValueError:
                continue
    for line in read_windows(os.path.join(L.state_dir(), "windows.log"), since):
        parts = line.split()
        if len(parts) == 3 and parts[0] != sid:
            try:
                out.append((parts[0], float(parts[1]), float(parts[2]), infos.get((parts[0], parts[1]))))
            except ValueError:
                continue
    return out


_TREES = {}


def could_create(info, path):
    """True when another session's call with this info may have created path (#252): its named
    targets hold path, an ancestor or a descendant of it; or, fail-safe, it named no complete set
    of targets and path lies in the tree of its cwd or of a literal cd / pushd dir of the command
    (the git work tree there, else the dir); or it changed into a dir that is not literal; or
    nothing is known about it (info None, an older credo version)."""
    if not isinstance(info, dict):
        return True
    for q in info.get("t") or []:
        if isinstance(q, str) and any(L.is_under(path, r) or L.is_under(r, path) for r in (q, L.real_target(q) or q)):
            return True
    if info.get("cd"):
        return True  # it changed into a directory we cannot name: it may have worked anywhere
    if info.get("k"):
        return False
    cwd = info.get("c")
    if not isinstance(cwd, str) or not os.path.isabs(cwd):
        return True
    for d in [cwd] + [x for x in info.get("d") or [] if isinstance(x, str) and os.path.isabs(x)]:
        if d not in _TREES:
            real = os.path.realpath(d)
            _TREES[d] = L.git_top(real)[0] or real
        if L.is_under(path, _TREES[d]) or L.is_under(path, d):
            return True
    return False


# --------------------------------------------------------------------------- scanning


def excluded(path):
    if os.path.basename(path) == ".git" or L.in_claude_profile(path):
        return True
    scratch = L.scratch_base() if L.NT else "/tmp/claude-%d" % os.getuid()
    for root in (L.state_dir(), L.keep_root(), L.tmp_base(), scratch):
        if L.is_under(path, root):
            return True
    return False


def scan_root(root, t0, t1, home_mode=False):
    """[(path, lstat, btime)] of entries born in [t0, t1] at depth 1..2 below root. A depth-1
    entry born in the window is reported alone (its children are covered by it)."""
    found = []
    uid = None if L.NT else os.getuid()  # Windows: no uids; the scanned roots are per-user

    def born(path, st):
        bt = L.birth_time(path)
        return bt, (bt is not None and t0 <= bt <= t1 + 1)

    try:
        root_dev = os.lstat(root).st_dev
        top = list(os.scandir(root))
    except OSError:
        return found
    mounts = L.mount_points()
    for de in top:
        if excluded(de.path) or (home_mode and de.name.startswith(".claude")):
            continue
        try:
            st = L.lstat_entry(de)
        except OSError:
            continue
        if (uid is not None and st.st_uid != uid) or st.st_dev != root_dev or de.path in mounts:
            continue
        bt, new = born(de.path, st)
        if new:
            found.append((de.path, st, bt))
            continue
        if not de.is_dir(follow_symlinks=False) or st.st_mtime < t0:
            continue  # no new child: creating an entry updates its parent's mtime
        if L.NT and L.is_reparse(st):
            continue  # a junction or other reparse point is never entered
        if home_mode and (de.name.startswith(".") or (L.NT and de.name.lower() == "appdata")):
            continue  # caches and tool state below dot dirs (and AppData) are not scanned
        try:
            kids = list(os.scandir(de.path))
        except OSError:
            continue
        for k in kids:
            if excluded(k.path):
                continue
            try:
                kst = L.lstat_entry(k)
            except OSError:
                continue
            if (uid is not None and kst.st_uid != uid) or kst.st_dev != root_dev or k.path in mounts:
                continue
            kbt, knew = born(k.path, kst)
            if knew:
                found.append((k.path, kst, kbt))
    return found


def temp_scan_roots(cwd):
    if L.ov("roots") is not None:
        return [os.path.realpath(r) for r in L.ov("roots")]
    roots = [L.nt_temp_dir()] if L.NT else ["/tmp", "/dev/shm"]
    top, linked = L.git_top(os.path.realpath(cwd)) if cwd else (None, False)
    if top:
        main = (L.main_checkout_of(top) if linked else top) or top
        sb = os.path.join(main, ".credo", "sandbox-tmp")
        if os.path.isdir(sb):
            roots.append(os.path.realpath(sb))
        wtr = L.strip_sep(main) + "-worktrees"
        if os.path.isdir(wtr):
            roots.append(os.path.realpath(wtr))
    return roots


def command_tokens(cmd):
    try:
        toks = shlex.split(cmd, comments=False, posix=True)
    except ValueError:
        toks = cmd.split()
    out = []
    for t in toks:
        t = t.lstrip("<>&|;(0123456789") if re.match(r"^[0-9]*[<>]", t) else t
        t = t.rstrip(";&|)")
        if t:
            out.append(t)
    return out


def win_token(t):
    """Windows: a Git Bash path token (/c/x, /tmp/x) in its Windows form; others unchanged."""
    m = re.match(r"^/([a-zA-Z])(/.*)?$", t)
    if m:
        return m.group(1).upper() + ":" + (m.group(2) or "/")
    if t == "/tmp" or t.startswith("/tmp/"):
        return L.nt_temp_dir() + t[4:]
    return t


def evidence_for(path, cmd, cwd=""):
    """"command" only when a whole shell token of the command is the full path (absolute, or
    relative to the call's cwd); a name that merely appears inside the text is no evidence."""
    if not cmd:
        return "window"
    if L.NT:
        for t in command_tokens(cmd):
            if "$" in t or "`" in t or "%" in t:
                continue
            cand = os.path.expanduser(win_token(t))
            if not os.path.isabs(cand):
                if not cwd:
                    continue
                cand = os.path.join(cwd, cand)
            if L.same_path(L.strip_sep(os.path.normpath(cand)), L.strip_sep(path)):
                return "command"
        return "window"
    for t in command_tokens(cmd):
        if "$" in t or "`" in t:
            continue
        cand = os.path.expanduser(t)
        if not os.path.isabs(cand):
            if not cwd:
                continue
            cand = os.path.join(cwd, cand)
        if os.path.normpath(cand).rstrip("/") == path.rstrip("/"):
            return "command"
    return "window"


def ambiguous_for(btime, windows):
    if btime is None:
        return []
    return sorted({s for s, a, b in windows if a <= btime <= b})


def target_files(absent, roots, t0, t1):
    """[(path, lstat, btime)] of the literal write targets (#212 parser: > / >> / tee / cp|install
    ... DEST / dd of=; never mv) that pre saw missing and that lie outside the scanned roots (#248):
    each a regular file of this user, born during the call. No directory, no scan: only the exact
    paths the command names, so this stays cheap. Never anything below ~/.claude* or the state dir."""
    found = []
    uid = None if L.NT else os.getuid()
    for literal in sorted(absent):
        if not os.path.isabs(literal):
            continue
        path = L.real_target(literal) or literal  # through a symlinked parent dir the real path is recorded
        if any(L.is_under(path, r) for r in roots) or excluded(path):
            continue
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode) or (uid is not None and st.st_uid != uid):
            continue
        bt = L.birth_time(path)
        if bt is None or not t0 <= bt <= t1 + 1:
            continue
        found.append((path, st, bt))
    return found


def ambiguous_created(path, btime, calls):
    """#252: the other sessions whose call was open at btime AND could have created path
    (could_create); a parallel call of an unrelated session elsewhere does not count."""
    if btime is None:
        return []
    return sorted({s for s, a, b, info in calls if a <= btime <= b and could_create(info, path)})


def created_records(created, t0, t1, agent_id, calls):
    """#252: records for the topmost paths the creating commands of the call made ([top, kind,
    target] from pre, where top was missing). Each must now exist as a directory or regular file
    of this user, with a birth time inside the call window. On a Windows drive (drvfs has no birth
    time) a regular file counts when its change time lies inside the window (per-file fallback);
    a directory there is recorded without a birth time but with the call window ("call", #257),
    which own-rm compares with NTFS creation times read on the Windows side; its ambiguity check
    covers the whole window. Never recorded:
    ~/.claude*, the state and keep dirs, the session dirs, a symlink, a FUSE or network mount. A
    birth while another credo session had a tool call open that could have created the same path
    (could_create: it named the path, an ancestor or a descendant, or named nothing and runs in
    the same cwd tree, or is unknown) marks the record ambiguous.
    The paths are only stat-ed here, never walked."""
    groups = {}
    for item in created or []:
        if not isinstance(item, list) or len(item) != 3 or not all(isinstance(x, str) for x in item):
            continue
        top, kind, target = item
        if not os.path.isabs(top):
            continue
        g = groups.setdefault(top, {"kinds": [], "clones": []})
        g["kinds"].append(kind)
        if kind == "clone":
            g["clones"].append(target)
    recs = []
    uid = None if L.NT else os.getuid()
    for top, g in groups.items():
        path = L.real_target(top) or top
        if excluded(path) or L.remote_mount_of(path):
            continue
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not (stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode)):
            continue
        if uid is not None and st.st_uid != uid:
            continue
        bt = L.birth_time(path)
        if bt is None:
            if not L.win_drive_path(path) or st.st_ctime < t0 - L.SLACK or st.st_ctime > t1 + 1:
                continue
        elif not t0 <= bt <= t1 + 1:
            continue
        if bt is not None:
            amb = ambiguous_created(path, bt, calls)
        else:
            # #257: no birth time (drvfs) - the moment of birth is unknown, so every other call
            # open at any time in this call's window that could have made the path counts
            amb = sorted({s for s, a, b, info in calls if a <= t1 + 1 and b >= t0 and could_create(info, path)})
        rec = L.make_record(path, st, "Bash", "created", "created", agent_id, amb, bt)
        rec["created_by"] = g["kinds"][0]
        if bt is None:
            # #257: the creating call's window (WSL clock); own-rm checks the NTFS creation time
            # of the created path read on the Windows side against it
            rec["call"] = [round(t0, 3), round(t1, 3)]
        clones = sorted({os.path.join(path, os.path.relpath(c, top)) if c != top else path
                         for c in g["clones"] if L.is_under(c, top)})
        if clones:
            rec["clones"] = clones
        recs.append(rec)
    return recs


def build_records(found, sid, tool, cmd, kind, agent_id, windows, cwd="", absent=()):
    recs = []
    for path, st, bt in found:
        ev = "command" if path in absent else evidence_for(path, cmd, cwd)  # absent: dd of=PATH too
        target = ev == "command" and kind in ("temp", "target") and path in absent and stat.S_ISREG(st.st_mode)
        # a write target is checked too: another session may have created the file during the call
        amb = ambiguous_for(bt, windows) if ev == "window" or target else []
        rec = L.make_record(path, st, tool, ev, kind, agent_id, amb, bt)
        if target and not amb:
            # #212: a literal write target of the command (> / tee / cp ... / dd of=) that pre
            # saw missing, that was born during the call and while no other session had a call open
            rec["write_target"] = True
        recs.append(rec)
    return recs


def post(data):
    sid = data.get("session_id") or ""
    if not L.valid_sid(sid):
        return
    tool = data.get("tool_name") or ""
    tuid = re.sub(r"[^A-Za-z0-9_-]", "", str(data.get("tool_use_id") or "")) or "call"
    if not data.get("agent_id"):
        deliver_note(sid, "PostToolUse")  # #252, the main agent gets a queued leftover hint once
    t0, info = take_mark(sid, tuid)
    if t0 is None:
        return
    t1 = time.time()
    agent_id = data.get("agent_id")
    cwd = data.get("cwd") or os.getcwd()
    close_window(sid, t0, t1, info)
    if tool in WRITE_TOOLS:
        # Only the written FILE is evidence (born after t0, a regular file); a directory the
        # Write created on the way is recorded as report-only "write-parent". Nothing born
        # before t0 is ever recorded.
        recs = []
        info = info or {}
        jobs = [(info.get("file"), "write")]
        if info.get("new") and info.get("file") and info.get("new") != info.get("file"):
            # #248: every directory the Write created on the way (from the topmost missing one
            # down to the file's parent), each with the file it was created for ("via")
            d, chain = os.path.dirname(info["file"]), []
            while L.is_under(d, info["new"]):
                chain.append(d)
                if d == info["new"]:
                    break
                d = os.path.dirname(d)
            jobs += [(d, "write-parent") for d in reversed(chain)]
        for path, ev in jobs:
            if not path or not os.path.lexists(path):
                continue
            p = L.real_target(path) or path
            if L.in_claude_profile(p) or L.is_under(p, L.state_dir()):
                continue  # ~/.claude*/** is never recorded (and never deleted by the helper)
            st = os.lstat(p)
            bt = L.birth_time(p)
            if bt is None and ev == "write" and L.win_temp_root_of(p) and stat.S_ISREG(st.st_mode) \
                    and st.st_ctime >= t0 - L.SLACK:
                # drvfs (/mnt/<drive>) has no birth time: pre saw no file, it is new since t0 (#208)
                recs.append(L.make_record(p, st, tool, ev, "write", agent_id, None, None))
                continue
            if bt is None or bt < t0:
                continue
            if ev == "write" and not stat.S_ISREG(st.st_mode):
                continue
            if ev == "write-parent" and not stat.S_ISDIR(st.st_mode):
                continue
            # No cross-session ambiguity mark for a write-parent. Pre saw the directory missing and
            # the Write call lasts milliseconds, while parallel sessions keep tool calls open almost
            # all the time - the mark would refuse nearly every Write-created directory. The tree
            # proof still refuses a directory with anything unproven inside (#248 audit NIT, noted).
            rec = L.make_record(p, st, tool, ev, "write", agent_id, None, bt)
            if ev == "write-parent":
                rec["via"] = L.real_target(info["file"]) or info["file"]
            recs.append(rec)
        L.append_ledger(sid, recs)
        return
    if tool != "Bash":
        return
    cmd = (data.get("tool_input") or {}).get("command") or ""
    windows = other_windows(sid, t1, t0)
    recs = []
    absent = set((info or {}).get("absent") or [])
    absent |= {L.real_target(a) for a in absent if os.path.isabs(a)} - {None}
    for src, dst in (info or {}).get("moves") or []:
        L.move_tree_entries(sid, src, dst)  # #248, own entries follow a literal mv / git mv
    roots = temp_scan_roots(cwd)
    calls = other_calls(sid, t1, t0) if (info or {}).get("created") else []
    recs += created_records((info or {}).get("created"), t0, t1, agent_id, calls)  # #252
    done = {r["path"] for r in recs}
    for root in roots:
        found = [f for f in scan_root(root, t0, t1) if f[0] not in done]
        recs += build_records(found, sid, tool, cmd, "temp", agent_id, windows, cwd, absent)
    found = [f for f in target_files(absent, roots, t0, t1) if f[0] not in done]
    recs += build_records(found, sid, tool, cmd, "target", agent_id, windows, cwd, absent)
    L.append_ledger(sid, recs)
    home_root = L.ov("home_root", L.home())
    if home_root == "none" or not home_root:
        return
    job = {"sid": sid, "t0": t0, "t1": t1, "cmd": cmd[:20000], "agent_id": agent_id, "cwd": cwd,
           "root": home_root, "windows": windows}
    if L.ov("sync"):
        home_scan_job(job)
        return
    jd = os.path.join(L.state_dir(), "jobs")
    L.ensure_dir(jd)
    jp = os.path.join(jd, "%s_%s.json" % (sid, tuid))
    with open(jp, "w", encoding="utf-8") as fh:
        json.dump(job, fh)
    L.detach([sys.executable, "-I", os.path.abspath(__file__), "home-scan", jp])


# --------------------------------------------------------------------------- leftover hint (#252)


HINT_CACHE_S = 600     # the leftover threshold read from the config is reused this long
HINT_MEASURE_S = 120   # sizes are measured at most this often per session


def hint_files(sid):
    d = os.path.join(L.state_dir(), "hints")
    return d, os.path.join(d, sid + ".json"), os.path.join(d, sid + ".note")


def deliver_note(sid, event):
    """Hand a queued leftover hint to the agent once, as context of this hook (a Stop hook cannot
    add context without blocking, so stop queues it for the next tool call)."""
    _, _, note = hint_files(sid)
    if not os.path.exists(note):
        return
    try:
        with open(note, encoding="utf-8") as fh:
            text = fh.read().strip()
        os.unlink(note)
    except OSError:
        return
    if text:
        L.emit({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}})


def hint_threshold_mb():
    """cleanup.leftover_hint_mb of the local config (default 500; 0 or false = off), None when the
    config cannot be read."""
    if L.ov("leftover_hint_mb") is not None:
        return float(L.ov("leftover_hint_mb"))
    cfg = L.local_config(timeout=3)
    if cfg is None:
        return None
    v = cfg.get("leftover_hint_mb", L.LEFTOVER_HINT_MB)
    if v is False or v is None:
        return 0.0
    try:
        return float(v)
    except (TypeError, ValueError):
        return float(L.LEFTOVER_HINT_MB)


def stop(data):
    """Stop hook: when the session's own leftovers outside the temp dirs (credo-cleanup.py report:
    downloads, venvs, clones, extracts, Bash write targets) reach the size threshold, one line for
    the owner (systemMessage) and the same line queued for the agent's next tool call; at most once
    per session and threshold. Cheap when nothing changed: the ledger's mtime is compared first,
    the threshold read is reused for 10 minutes, and sizes are measured at most every 2 minutes,
    within 3 seconds."""
    sid = data.get("session_id") or ""
    if not L.valid_sid(sid):
        return
    try:
        m = os.stat(L.ledger_path(sid)).st_mtime
    except OSError:
        return
    d, stamp, note = hint_files(sid)
    try:
        with open(stamp, encoding="utf-8") as fh:
            state = json.load(fh)
        if not isinstance(state, dict):
            state = {}
    except (OSError, ValueError):
        state = {}
    if state.get("mtime") == m:
        return

    def save():
        L.ensure_dir(d)
        with open(stamp, "w", encoding="utf-8") as fh:
            json.dump(state, fh)
    state["mtime"] = m
    entries = L.load_ledger(sid)
    if not any(e.get("evidence") == "created" or e.get("root_kind") == "target" for e in entries.values()):
        save()
        return
    t = time.time()
    if isinstance(state.get("thr"), (int, float)) and t - float(state.get("thr_ts") or 0) < HINT_CACHE_S \
            and L.ov("leftover_hint_mb") is None:
        thr = float(state["thr"])  # the config read costs a shell start: reuse it for a while
    else:
        thr = hint_threshold_mb()
        if thr is None:
            return  # config unreadable: try again on the next stop
        state["thr"], state["thr_ts"] = thr, t
    hinted = state.get("hinted") if isinstance(state.get("hinted"), list) else []
    if thr <= 0 or thr in hinted:
        save()
        return
    if t - float(state.get("measured") or 0) < float(L.ov("hint_measure_s", HINT_MEASURE_S)):
        save()
        return  # sizes were measured a moment ago: not on every stop
    state["measured"] = t
    items = L.own_leftovers(sid, entries, budget_s=float(L.ov("hint_budget_s", 3.0)))
    total = sum(s for _, _, s in items if s)
    if total < thr * 1024 * 1024:
        save()
        return
    state["hinted"] = hinted + [thr]
    save()
    big = max(items, key=lambda x: x[2] or 0)
    helper = os.path.join(HERE, "credo-cleanup.py")
    py = "python" if L.NT else "python3"
    msg = ("[credo-cleanup] Own leftovers outside the temp dirs: %d path(s), %s (biggest %s %s). "
           "Remove what is surely no longer needed (no open item, no deliverable): %s %s own-rm "
           "<path>; sizes: %s %s report" % (len(items), L.human_size(total), big[0],
                                            L.human_size(big[2]), py, helper, py, helper))
    with open(note, "w", encoding="utf-8") as fh:
        fh.write(msg + "\n")
    L.emit({"systemMessage": msg})


def home_scan_job(job):
    root = os.path.realpath(job["root"])
    found = scan_root(root, job["t0"], job["t1"], home_mode=True)
    # temp roots inside the home are scanned already
    found = [f for f in found if not any(L.is_under(f[0], r) for r in temp_scan_roots(""))]
    recs = build_records(found, job["sid"], "Bash", job.get("cmd") or "", "home",
                         job.get("agent_id"), [tuple(w) for w in job.get("windows") or []],
                         job.get("cwd") or "")
    L.append_ledger(job["sid"], recs)


def home_scan(jp):
    try:
        with open(jp, encoding="utf-8") as fh:
            job = json.load(fh)
    finally:
        try:
            os.unlink(jp)
        except OSError:
            pass
    home_scan_job(job)


# --------------------------------------------------------------------------- session start


def session_start(data):
    sid = data.get("session_id") or ""
    if not L.valid_sid(sid):
        return
    cfg = L.local_config(timeout=3)  # well inside the 10 s hook timeout
    flag = os.path.join(L.state_dir(), "disabled")
    L.ensure_dir(L.state_dir())
    if cfg is None:
        # fail open: no TMPDIR export, no maintenance this time; the hooks keep recording
        L.log("session-start: local config not readable within 3 s, no TMPDIR export")
        return
    if cfg.get("enabled") is False:
        open(flag, "a").close()
        return
    if os.path.exists(flag):
        os.unlink(flag)
    base = L.tmp_base()
    if not os.path.lexists(base):
        os.makedirs(base, mode=0o700, exist_ok=True)
        os.chmod(base, 0o700)
    if not L.private_dir(base):
        L.log("session-start: %s is not a private dir of this user, no session TMPDIR" % base)
        return
    stmp = L.session_tmp(sid)
    os.makedirs(stmp, mode=0o700, exist_ok=True)
    if not L.private_dir(stmp):
        L.log("session-start: %s is not a private dir of this user, no session TMPDIR" % stmp)
        return
    helper = os.path.join(HERE, "credo-cleanup.py")
    py = "python3"
    if L.NT:  # Git Bash and Windows programs both read C:/x/y; python3 may be the Store stub
        helper, stmp_env, py = helper.replace("\\", "/"), stmp.replace("\\", "/"), "python"
    else:
        stmp_env = stmp
    envf = os.environ.get("CLAUDE_ENV_FILE")
    lines = ["export CREDO_CLEANUP=%s" % shell_quote(helper)]
    if cfg.get("session_tmpdir") is not False:
        lines.append("export TMPDIR=%s" % shell_quote(stmp_env))
    wrote = False
    if envf:
        try:
            try:
                with open(envf, encoding="utf-8") as fh:
                    have = fh.read()
            except OSError:
                have = ""
            add = [ln for ln in lines if ln not in have]
            if add:
                with open(envf, "a", encoding="utf-8") as fh:
                    fh.write("".join(ln + "\n" for ln in add))
            wrote = True
        except OSError as exc:
            L.log("session-start: cannot write CLAUDE_ENV_FILE: %s" % exc)
    if not L.ov("no_maintenance"):
        L.detach([sys.executable, "-I", helper, "maintenance", "--cwd", data.get("cwd") or os.getcwd()],
                 os.path.join(L.state_dir(), "maintenance.log"))
    if wrote or envf is None:
        sys.stdout.write(
            "[credo-cleanup] Own temp dir of this session: %s%s. Put throwaway output there. Delete "
            "own leftovers without a prompt only through: %s %s own-rm <path>... (only inside "
            "this TMPDIR or the session scratchpad, files the Write tool or a Bash command (literal "
            "> / tee / cp target, missing before) of this session created - also in another repo - "
            "and directories whose every entry the ledger proves as this session's, what a literal "
            "mkdir, git clone, curl/wget download, venv, pip --target or extract command of this "
            "session created (as a whole), or "
            "build-output dirs such as node_modules of a worktree this session created; everything else "
            "is report-only (other python/shell-created output outside the temp dirs is not provable); only "
            "what is surely no longer needed, never another agent's; never rm -rf "
            "outside the cwd). %sWhat the session left: %s %s report%s\n"
            % (stmp_env, " (exported as $TMPDIR)" if wrote else "", py, helper,
               WSL_NOTE % (py, helper) if L.on_wsl() else "", py, helper, WIN_NOTE if L.NT else ""))


WSL_NOTE = ("Files a Windows program must read: %s %s win-tmp prints an own folder in the Windows temp "
            "folder that own-rm can clean too (no mktemp there). ")
WIN_NOTE = (". On native Windows own-rm, purge and sweep only report (no equivalent of the "
            "open-file and cwd check of other processes); remove what the report lists with the "
            "owner's consent")


def shell_quote(s):
    return "'" + s.replace("'", "'\\''") + "'"


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "home-scan" and len(sys.argv) > 2:
        try:
            home_scan(sys.argv[2])
        except Exception as exc:  # noqa: BLE001 - background job: log, never raise
            L.log("home-scan failed: %r" % exc)
        return
    try:
        data = json.load(sys.stdin)
    except (ValueError, OSError):
        return
    if not isinstance(data, dict):
        return
    try:
        if mode == "session-start":
            session_start(data)
            return
        if disabled():
            return
        if mode == "pre":
            pre(data)
        elif mode == "post":
            post(data)
        elif mode == "stop":
            stop(data)
    except Exception as exc:  # noqa: BLE001 - a hook never blocks on its own error
        L.log("%s failed: %r" % (mode, exc))


if __name__ == "__main__":
    main()
    sys.exit(0)
