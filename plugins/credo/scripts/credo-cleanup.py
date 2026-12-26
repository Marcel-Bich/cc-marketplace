#!/usr/bin/env python3
"""credo-cleanup.py - the sanctioned way for an agent to remove what its own session created (#174).

Why this exists: agents must clean up their temp output (the WSL disk image never gives freed
space back), but the delete protections (dogma delete guard, a third-party rm guard that blocks
`rm -rf` outside the cwd, the owner's "never delete without confirmation" rule) stay in force for
everything else. This helper is NOT a bypass: it removes a path only when the session's
provenance ledger proves the session (or one of its subagents, same session id) created it,
with the same device+inode as recorded. The ledger is written by credo hooks only; tool calls
that try to write it are denied. A hard denylist wins over the ledger. It deletes in Python
(no shell rm), never follows a symlink (a link is unlinked, its target stays), never crosses
into another file system, and never removes a linked worktree or a repository outside the
temp roots. Every removal, refusal and failure is logged; nothing ever asks or blocks: a
refused path is reported and the agent carries on.

Own material outside the temp roots (#248). An explicit own-rm also removes, wherever it lies (another
repository included), a file the Write/Edit tool or a literal Bash write target of the session
created, and a directory the Write tool created when every inode in it is ledger-proven (by
dev+inode+birth). Never a repository root, anything inside .git, the working directory or its parents,
a path of depth <= 3, a git-tracked file or a Windows-drive path outside the Windows temp dirs. The
main agent removes its own and its subagents' entries, a subagent only entries with its own agent id;
the caller comes from a one-time ticket the PreToolUse(Bash) hook writes from Claude Code's agent_id
(no ticket = unknown caller = no ledger entry). A literal mv / git mv of the session moves the entry
at once; another same-file-system move is found by its identity until the boyscout prunes the old
path; a cross-file-system move is not own any more. What a well-known creating command of a Bash
call made (#252: mkdir, git clone, curl/wget downloads, venvs, pip --target, extracts, cmake -B) is
own as a whole: own-rm removes it, or a path inside it, when nothing inside is older than its
recorded birth, belongs to another user, is a mount, or is a repository the session did not clone
(modification times are not compared there); on a Windows drive (drvfs, no birth time) a single
downloaded file, and a directory when one read-only PowerShell call proves every entry by its NTFS
creation time (#257, credo-win-ctimes.ps1; unreachable Windows side = report only). What
other python or shell code created outside the temp roots is not in the ledger and stays for the
owner. report shows sizes and a leftovers line. The done-gate purge still only takes
temp-root files. Removed entries leave the ledger (rewritten under its lock); a boyscout pass drops
entries whose path is gone or holds another inode for a day.

Usage (the session id comes from $CLAUDE_CODE_SESSION_ID):
  credo-cleanup.py own-rm <path>... [--dry-run]
  credo-cleanup.py keep <path> <name> --reason "<owner quote>" [--item N] [--licence "<note>"]
                   [--project NAME]
  credo-cleanup.py report [--all] [--json]
  credo-cleanup.py purge [--dry-run] [--now] [--except <path>]...  done-gate: own temp entries
  credo-cleanup.py item-close                                  list $TMPDIR and scratchpad entries
                                                               and print the own-rm command (deletes nothing)
  credo-cleanup.py win-tmp                                     WSL: create and print this session's own
                                                               folder in the Windows temp folder (#308)
  credo-cleanup.py sweep                                       sessions that no longer run
  credo-cleanup.py worktrees [dir]                             merged removed, unmerged reported
  credo-cleanup.py caches                                      size caps from the local config
  credo-cleanup.py playwright-prune [--dry-run] [--cache DIR] [--search DIR]... [--time-limit S]
  credo-cleanup.py rescue-credo <worktree> [--dry-run]         stray .credo files -> main checkout
  credo-cleanup.py maintenance --cwd DIR                       SessionStart job (detached)

Windows temp folder under WSL (#308). Files a Windows program must read cannot live in the session
TMPDIR. win-tmp creates %TEMP%\\credo-wsl-tmp\\<session id> and prints it as a WSL path ("win_tmp") and as
a Windows path ("win_tmp_windows"). It is bound to the session by its name like the TMPDIR: own-rm
takes everything in it, however it was made, when the NTFS creation times show nothing older than
the folder. A file with a modification time older than its creation may be the only copy of data moved
in: as in the TMPDIR it needs a byte-identical original, else it stays. The sweep removes the folder
a day after its last change, once the session has ended.

Output: one line per path ("removed <p>", "refused <p>: <reason>", "failed <p>: <error>",
"gone <p>"). Exit 0 also when something was refused (refusals are reports, never blockers);
exit 2 on a usage error.

Native Windows (a real CPython under Git Bash): every command runs with the Windows facts of
credo_cleanup_lib.py. own-rm, purge and sweep run every check and report, but delete nothing:
Windows has no equally strong equivalent of the open-file and cwd check of other processes.
The merged-worktree cleanup only reports there (its in-use check needs /proc). keep and
playwright-prune work, with reparse points never followed or deleted.
"""
import argparse
import glob
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import credo_cleanup_lib as L  # noqa: E402
import credo_platform  # noqa: E402

IDLE_MINUTES_DEFAULT = 30
WIN_SWEEP_IDLE_S = 86400       # sweep of a Windows temp folder: open Windows files are not visible to it
EXPLICIT_IDLE_S = 120          # explicit own-rm: nothing changed in the tree for 2 minutes
ITEM_CLOSE_SHOW = 12           # item-close: entries listed per group, largest first
ITEM_CLOSE_BUDGET_S = 60       # item-close: overall time budget, then skip and log
DAY = 86400


def session_id():
    sid = os.environ.get("CLAUDE_CODE_SESSION_ID") or ""
    return sid if L.valid_sid(sid) else ""  # a UUID only: it can never name or escape a dir


def out(line):
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


# --------------------------------------------------------------------------- keep list


def load_keep():
    try:
        with open(L.keep_list_path(), encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def save_keep(items):
    L.ensure_dir(L.keep_root())
    tmp = L.keep_list_path() + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(items, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(tmp, L.keep_list_path())


def keep_entry_for(p, items):
    for it in items:
        kp = it.get("path")
        if isinstance(kp, str) and L.is_under(p, kp):
            return it
    return None


def item_archived(it):
    item, main = it.get("item"), it.get("repo")
    if not item or not main:
        return False
    return bool(glob.glob(os.path.join(main, ".credo", "items", "4_archived", "%s-*.md" % item)))


# --------------------------------------------------------------------------- own-rm


class Target:
    """Result of check_target: the real path, its lstat (None = gone), the refusal reason (None =
    may go), the provenance start for the delete-time re-check, and the tree facts."""

    def __init__(self, p, st=None, reason=None, since=False, info=None):
        self.p, self.st, self.reason, self.since = p, st, reason, since
        self.info = info or L.TreeInfo()
        self.moved_from = None  # the recorded path of an entry found by its identity (#248)
        self.allowed = None  # (dev, ino) set of a ledger-proven target (#248): delete re-check, ledger drop
        self.mtime_check = True  # False for a Bash-created tree (#252): archives and downloads keep old mtimes


BUILD_DIR_NAMES = {"node_modules", "dist", "build", "out", "coverage", ".next", ".nuxt", ".turbo",
                   ".cache", "target", "__pycache__", ".pytest_cache", ".mypy_cache",
                   "playwright-report", "test-results", ".venv"}


def _hydra_worktree(top):
    """Main checkout of top when top is a linked git worktree (not a submodule) below
    <main>-worktrees/, else None."""
    try:
        with open(os.path.join(top, ".git"), encoding="utf-8") as fh:
            line = fh.readline().strip()
    except OSError:
        return None
    if not line.startswith("gitdir:"):
        return None
    gd = line[7:].strip()
    gd = os.path.realpath(gd if os.path.isabs(gd) else os.path.join(top, gd))
    if os.path.basename(os.path.dirname(gd)) != "worktrees":
        return None  # a submodule (.git/modules/...) or anything else
    main = L.main_checkout_of(top)
    if not main or not L.is_under(top, L.strip_sep(main) + "-worktrees") or \
            L.same_path(top, L.strip_sep(main) + "-worktrees"):
        return None
    return main


def _created_by_session(top, main, entries, caller=""):
    """True when this session's ledger recorded the creation of the worktree dir (or of its
    parent dir inside <main>-worktrees) with the same dev+inode+birth and no ambiguity, by the
    calling agent (for a subagent caller only its own record, #248)."""
    root = L.strip_sep(main) + "-worktrees"
    d = top
    while L.is_under(d, root) and not L.same_path(d, root):
        e = entries.get(d)
        if e is not None and not e.get("ambiguous") and L.agent_refusal(e, caller) is None:
            try:
                st = os.lstat(d)
            except OSError:
                return False
            if st.st_dev == e.get("dev") and st.st_ino == e.get("ino") and L.same_birth(e, d):
                return True
        d = os.path.dirname(d)
    return False


def own_worktree_output(p, st, entries, caller=""):
    """(ok, since, reason) for regenerable build output inside the hydra worktree the helper runs
    in. All must hold: the cwd's git top is a linked worktree (no submodule) below
    <main>-worktrees/ whose creation THIS session's ledger recorded; p is a directory (no single
    file, no symlink) with a known build-output name (BUILD_DIR_NAMES); no repository or submodule
    lies between the worktree and p; git ignores p through a TRACKED .gitignore (never only through
    .git/info/exclude or a global excludes file). since = the worktree's birth."""
    top, linked = L.git_top(os.path.realpath(os.getcwd()))
    if not top or not linked or p == top or not L.is_under(p, top):
        return False, None, None
    if not stat.S_ISDIR(st.st_mode) or os.path.basename(p) not in BUILD_DIR_NAMES:
        return False, None, ("report only: inside a worktree only known build-output directories "
                             "go (%s)" % ", ".join(sorted(BUILD_DIR_NAMES)))
    main = _hydra_worktree(top)
    if not main:
        return False, None, "report only: not a hydra worktree below <repo>-worktrees/"
    if not _created_by_session(top, main, entries, caller):
        return False, None, "report only: this session's ledger does not show it created this worktree"
    d = os.path.dirname(p)
    while d != top:
        if os.path.lexists(os.path.join(d, ".git")):
            return False, None, "report only: a repository or submodule lies in between"
        d = os.path.dirname(d)
    rel = os.path.relpath(p, top)
    if L.NT:
        rel = rel.replace(os.sep, "/")
    try:
        q = subprocess.run(["git", "-C", top, "check-ignore", "-q", "--", rel], capture_output=True,
                           timeout=20)
        r = subprocess.run(["git", "-C", top, "check-ignore", "-v", "-z", "--stdin"],
                           input=os.fsencode(rel) + b"\0", capture_output=True, timeout=20)
    except (OSError, subprocess.SubprocessError):
        return False, None, "report only: git check-ignore failed"
    fields = r.stdout.decode("utf-8", "surrogateescape").split("\0")
    # both must hold: -q says ignored, and the deciding rule (-v) is no negation ("!pattern")
    if q.returncode != 0 or r.returncode != 0 or len(fields) < 4 or not fields[0]:
        return False, None, "report only: not ignored by git"
    source, pattern = fields[0], fields[2]
    if pattern.startswith("!"):
        return False, None, "report only: the deciding rule %s:%s re-includes it (%s)" % (source, fields[1], pattern)
    src_abs = os.path.normpath(os.path.join(top, source))
    if os.path.basename(source) != ".gitignore" or not L.is_under(src_abs, top):
        return False, None, "report only: ignored only by %s, not by a tracked .gitignore" % source
    try:
        t = subprocess.run(["git", "-C", top, "ls-files", "--error-unmatch", "--", os.path.relpath(src_abs, top)],
                           capture_output=True, timeout=20)
    except (OSError, subprocess.SubprocessError):
        return False, None, "report only: git ls-files failed"
    if t.returncode != 0:
        return False, None, "report only: the ignoring .gitignore is not tracked"
    return True, L.birth_time(top), None


def copy_roots():
    """Where the originals of copied files are looked for: the repository of the working
    directory (its main checkout and the linked one) and the plugins of the active profile."""
    roots = []
    top, _ = L.git_top(os.path.realpath(os.getcwd()))
    if top:
        roots.append(top)
        try:
            r = subprocess.run(["git", "-C", top, "worktree", "list", "--porcelain"],
                               capture_output=True, text=True, errors="surrogateescape", timeout=10)
            first = r.stdout.split("\n", 1)[0]
        except (OSError, subprocess.SubprocessError):
            first = ""     # one place less to find an original in
        if first.startswith("worktree ") and first[9:] != top:
            roots.append(first[9:])
    return roots + [os.path.join(d, "plugins") for d in L.profile_dirs()]


def check_target(raw, sid, entries, cfg, keep_items, caller=""):
    """Every check that decides whether raw may be removed without a prompt. The caller is the
    calling agent ("" = the main agent, an agent id = a subagent, None = unknown; see L.take_ticket)."""
    p = L.real_target(raw)
    if p is None:
        return Target(raw, None, "not a removable path")
    try:
        st = os.lstat(p)
    except OSError:
        return Target(p)
    t = Target(p, st)
    if cfg is None:
        t.reason = "the local config could not be read in time: keep list unknown, nothing deleted"
        return t
    reason = L.hard_refusal(p, cfg.get("keep_paths") or [])
    if reason:
        t.reason = reason
        return t
    kept = keep_entry_for(p, keep_items)
    if kept is not None:
        # the keep list only ever protects: a kept result is never deleted by an agent
        t.reason = ("kept on owner request (%s, item %s): report only - the owner may release it "
                    "(delete it by hand and drop the keep-list entry)" % (kept.get("reason"), kept.get("item")))
        return t
    if not sid:
        t.reason = "no session id ($CLAUDE_CODE_SESSION_ID) - cannot check the ledger"
        return t
    bound, why_unbound = L.sid_bound(sid)
    if not bound:
        t.reason = "report only: " + why_unbound
        return t
    win_root, win_sid = L.win_session_root_of(p)
    if win_root:
        # #308: the session's folder in the Windows temp folder, bound by its name like the TMPDIR
        if win_sid != sid:
            t.reason = "report only: in the Windows temp folder of another session (%s)" % win_sid
        elif L.same_path(p, win_root):
            t.reason = ("report only: the session's Windows temp folder itself stays, own-rm its content; "
                        "the sweep removes it after the session ended")
        elif not L.private_dir(win_root, mode_0700=False):
            t.reason = "report only: %s is not a real folder of this user" % win_root
        else:
            t.since, t.mtime_check = False, False
            t.reason, t.info, t.allowed = L.win_created_tree_refusal(p, st, None, win_root, entries)
            orphan = L.copies_proven(t.info.old, copy_roots(), sid) if not t.reason and t.info.old else None
            if orphan:
                t.reason = "%s: %s, and no identical original was found" % (orphan, L.OLD_MTIME)
            if not t.reason and L.git_tracked(p):
                t.reason = "tracked by git (use git rm, not the cleanup helper)"
        return t
    ok, entry, why, since, moved_from = L.owned_entry(p, st, entries, sid, anywhere=True)
    session_bound = ok and entry is None
    anchor = p  # #257: the created directory whose NTFS creation time a Windows-drive tree is proven against
    if not ok:
        wt_ok, wt_since, wt_why = own_worktree_output(p, st, entries, caller)
        if wt_ok:
            since = wt_since
        else:
            # #252: a path inside a directory a Bash command of this session created goes on its own too
            # (#257: on a Windows drive without a birth time, proven with NTFS creation times below)
            anc, anc_path = L.created_ancestor(p, entries)
            if anc is None or (anc.get("btime") is None and not L.win_drive_path(anc_path)) or \
                    L.not_deletable_entry(anc_path, anc, sid, anywhere=True):
                t.reason = wt_why or why
                if L.win_temp_root_of(p):
                    t.reason += ("; for files on the Windows side use the folder `credo-cleanup.py win-tmp` "
                                 "prints, own-rm can clean that one")
                return t
            entry, since, anchor = anc, anc.get("btime"), anc_path
    elif entry is not None and entry.get("evidence") == "window" and entry.get("ambiguous"):
        t.reason = "report only: born while other sessions ran tool calls"
        return t
    if not session_bound:
        # #248: own material may lie anywhere, but never a repository root, inside .git, the
        # working directory or its parents, or a top-level path
        reason = L.outside_refusal(p, entry=entry)
        if reason:
            t.reason = reason
            return t
    if entry is not None:
        # #248 - a subagent removes only what it created itself, an unknown caller no ledger entry
        reason = L.agent_refusal(entry, caller)
        if reason:
            t.reason = reason
            return t
    if moved_from:
        # Moved or renamed on the same file system (same dev+inode+birth). The entry follows it in
        # memory only; the ledger is not written here (dry run, keep), a removal drops the old entry
        t.moved_from = moved_from
        moved = dict(entries.pop(moved_from))
        moved.setdefault("origin", moved_from)
        moved["path"] = p
        entries[p] = moved
        entry = moved
    created = entry is not None and entry.get("evidence") == "created"
    if since is None and entry is not None and anchor == p and entry.get("type") == "file" \
            and (L.win_temp_root_of(p) or (created and L.win_drive_path(p))) \
            and stat.S_ISREG(st.st_mode) and entry.get("btime") is None and L.birth_time(p) is None:
        # a Write-created file in a Windows temp dir (#208), or a downloaded file on a Windows
        # drive (#252): drvfs has no birth time; the identity is the NTFS file id (dev+ino,
        # sequence number included) recorded right after the call
        t.since = False
        t.info.count, t.info.newest = 1, max(st.st_mtime, st.st_ctime)
        if L.git_tracked(p):
            t.reason = "tracked by git (use git rm, not the cleanup helper)"
        return t
    if created and since is None and L.win_drive_path(p):
        # #257: a directory a Bash command created on a Windows drive (or a path inside it); drvfs
        # has no birth time, so one read-only Windows call proves every entry by its NTFS creation
        # time; the delete goes through drvfs and re-checks every inode against the proven set
        t.since, t.mtime_check = False, False
        reason, t.info, t.allowed = L.win_created_tree_refusal(p, st, entry, anchor, entries)
        if reason:
            t.reason = reason
        elif L.git_tracked(p):
            t.reason = "tracked by git (use git rm, not the cleanup helper)"
        return t
    if created:
        # #252: a path a Bash command of this session created (or one inside it) goes as a whole
        # when nothing in it is older than the created path's birth, nothing belongs to another
        # user, no mount and no repository it did not clone lies inside
        t.since, t.mtime_check = since, False
        reason, t.info = L.created_tree_refusal(p, st, since, entries)
        if reason:
            t.reason = reason
        elif L.git_tracked(p):
            t.reason = "tracked by git (use git rm, not the cleanup helper)"
        return t
    t.since = since
    # the whole tree must be this session's work: born after the entry, never older content
    reason, t.info = L.inspect_tree(p, st, since, collect_old=session_bound and not L.NT)
    if not reason and t.info.old:
        # #306: copies with preserved times in the own temp dir go when each one has its original
        orphan = L.copies_proven(t.info.old, copy_roots(), sid)
        if orphan:
            reason = "%s: %s, and no identical original was found" % (orphan, L.OLD_MTIME)
        t.allowed, t.mtime_check = t.info.idents, False
    if reason:
        t.reason = reason
        return t
    if entry is not None:
        t.allowed = {(st.st_dev, st.st_ino)}
        if stat.S_ISDIR(st.st_mode):
            # a directory outside the session roots goes only when every inode in it is ledger-proven
            reason, t.allowed = L.ledger_tree_refusal(p, st, entries, sid, caller)
            if reason:
                t.reason = reason
                return t
    if L.git_tracked(p):
        t.reason = "tracked by git (use git rm, not the cleanup helper)"
    return t


def auto_refusal(t, idle_s):
    """Checks against deleting something still in use, for every delete (explicit own-rm with a
    2-minute idle time, purge and sweep with 30 minutes): no socket/fifo/device in the tree
    (dead sockets in a session's own temp dir are fine, #306), no
    change anywhere in the tree within idle_s, no process with its cwd or an open file inside."""
    if t.info.special:
        live = L.live_special(t.info) if L.in_session_area(t.p, session_id()) else t.info.special
        if live:
            return "holds a socket, fifo or device (%s): may belong to a running process" % live
    if time.time() - t.info.newest < idle_s:
        return "changed in the last %ds (deepest change counts): may be in use" % idle_s
    pid = L.held_open(t.p)
    if pid == "unsupported":
        return ("Windows has no equally strong check for other processes' open files and working "
                "directories (no /proc), so nothing is deleted there")
    if pid == "unknown":
        return "open-file check did not finish: may be in use"
    if pid:
        return "in use by process %s (cwd or open file inside)" % pid
    return None


def own_rm(paths, dry=False, quiet_refusals=False, idle_s=EXPLICIT_IDLE_S, caller=False):
    """Remove the paths that pass check_target and auto_refusal (socket/fifo, open files, idle).
    With caller False the hook ticket for this call's own arguments names the caller."""
    sid = session_id()
    if caller is False:
        caller = L.take_ticket(sid, sys.argv[1:]) if sid else None
    entries = L.load_ledger(sid) if sid else {}
    cfg = L.local_config()
    keep_items = load_keep()
    removed, refused, failed = [], [], []
    if idle_s == EXPLICIT_IDLE_S:
        idle_s = L.ov("explicit_idle_s", idle_s)
    for raw in paths:
        t = check_target(raw, sid, entries, cfg, keep_items, caller)
        p = t.p
        if t.st is None and t.reason is None:
            out("gone %s" % p)
            continue
        reason = t.reason
        if not reason:
            reason = auto_refusal(t, idle_s)
            if reason:
                reason = "report only: " + reason
        if reason:
            refused.append(p)
            L.log("refused %s (session %s): %s" % (p, sid or "-", reason))
            if not quiet_refusals:
                out("refused %s: %s" % (p, reason))
            continue
        if dry:
            out("would-remove %s" % p)
            continue
        errs = L.delete_path(p, t.st, t.since, t.allowed, t.mtime_check)
        if errs:
            failed.append(p)
            L.log("failed %s (session %s): %s" % (p, sid or "-", "; ".join(errs[:5])))
            out("failed %s: %s" % (p, "; ".join(errs[:3])))
            continue
        removed.append(p)
        L.log("removed %s (session %s)" % (p, sid or "-"))
        out("removed %s" % p)
        if sid:
            # #248: the removed entries leave the ledger (rewritten, it never grows forever)
            L.drop_from_ledger(sid, [p], t.allowed or ())
    if sid:
        L.boyscout(sid)
    return removed, refused, failed


# --------------------------------------------------------------------------- keep


def project_of(path):
    top, linked = L.git_top(os.path.realpath(path))
    if top and linked:
        top = L.main_checkout_of(top) or top
    return top


def keep(args):
    sid = session_id()
    name = re.sub(r"[^A-Za-z0-9._-]", "-", args.name).strip(".-") or "kept"
    entries = L.load_ledger(sid) if sid else {}
    cfg = L.local_config()
    caller = L.take_ticket(sid, sys.argv[1:]) if sid else None
    t = check_target(args.path, sid, entries, cfg, load_keep(), caller)
    p, st, reason = t.p, t.st, t.reason
    if st is None:
        out("refused %s: does not exist" % p)
        return
    if reason:
        out("refused %s: %s" % (p, reason))
        return
    repo = project_of(os.getcwd())
    project = re.sub(r"[^A-Za-z0-9._-]", "-", args.project or (os.path.basename(repo) if repo else "misc"))
    dest_dir = os.path.join(L.keep_root(), project, name)
    if os.path.lexists(dest_dir):
        out("refused %s: keep name %s/%s exists already" % (p, project, name))
        return
    L.ensure_dir(os.path.dirname(dest_dir))
    dest = dest_dir if stat.S_ISDIR(st.st_mode) else os.path.join(dest_dir, os.path.basename(p))
    if not stat.S_ISDIR(st.st_mode):
        L.ensure_dir(dest_dir)
    try:
        os.rename(p, dest)
    except OSError:
        try:
            if stat.S_ISDIR(st.st_mode):
                shutil.copytree(p, dest, symlinks=True)
            else:
                shutil.copy2(p, dest, follow_symlinks=False)
        except OSError as exc:
            out("failed %s: %s" % (p, exc))
            return
        errs = L.delete_path(p, st, t.since, t.allowed, t.mtime_check)
        if errs:
            out("copied %s -> %s, source not removed: %s" % (p, dest, "; ".join(errs[:3])))
    nst = os.lstat(dest_dir)
    if sid:
        # an entry found by its identity (moved before) is still recorded at its old path
        L.append_ledger(sid, [{"event": "moved", "path": t.moved_from or p, "to": dest_dir, "dev": nst.st_dev,
                               "ino": nst.st_ino, "ts": L.iso()}])
    items = load_keep()
    items.append({"path": dest_dir, "origin": p, "project": project, "repo": repo, "item": args.item,
                  "reason": args.reason, "licence": args.licence, "created": L.iso(), "session": sid})
    save_keep(items)
    L.log("kept %s -> %s (%s)" % (p, dest_dir, args.reason))
    out("kept %s -> %s" % (p, dest_dir))


# --------------------------------------------------------------------------- report / purge


def entry_status(p, e):
    try:
        st = os.lstat(p)
    except OSError:
        return "gone"
    if st.st_dev != e.get("dev") or st.st_ino != e.get("ino"):
        return "replaced"
    return "present"


def report(args):
    sids = [session_id()] if not args.all else [os.path.basename(f)[:-6] for f in
                                                glob.glob(os.path.join(L.state_dir(), "ledger", "*.jsonl"))]
    rows = []
    t_end = time.time() + float(L.ov("report_budget_s", 20.0))  # #252: sizes within an overall budget
    for sid in sids:
        if not sid:
            continue
        for p, e in sorted(L.load_ledger(sid).items()):
            status = entry_status(p, e)
            if status == "gone":
                continue
            size = None
            if status == "present" and e.get("type") == "file":
                try:
                    size = os.lstat(p).st_size
                except OSError:
                    pass
            elif status == "present" and e.get("type") == "dir" and time.time() < t_end:
                size = L.dir_size(p, max(0.1, t_end - time.time()))
            rows.append({"session": sid, "path": p, "status": status, "type": e.get("type"),
                         "evidence": e.get("evidence"), "kind": e.get("root_kind"),
                         "ambiguous": e.get("ambiguous") or [], "agent_id": e.get("agent_id"),
                         "created_by": e.get("created_by"), "size": size})
    sid = session_id()
    stmp = L.session_tmp(sid) if sid else None
    kept = load_keep()
    left = L.own_leftovers(sid, budget_s=max(0.0, t_end - time.time())) if sid and not args.all else []
    left_total = sum(s for _, _, s in left if s)
    if args.json:
        out(json.dumps({"entries": rows, "session_tmp": stmp, "win_tmp": L.win_session_dir(sid), "kept": kept,
                        "leftovers": [{"path": q, "size": s} for q, _, s in left],
                        "leftovers_size": left_total}))
        return
    if stmp:
        out("session_tmp %s" % stmp)
    for r in rows:
        extra = " ambiguous=%s" % ",".join(r["ambiguous"]) if r["ambiguous"] else ""
        extra += " created_by=%s" % r["created_by"] if r["created_by"] else ""
        out("%s %s type=%s evidence=%s kind=%s size=%s%s%s" % (
            r["status"], r["path"], r["type"], r["evidence"], r["kind"], L.human_size(r["size"]), extra,
            " session=" + r["session"] if args.all else ""))
    for k in kept:
        out("kept %s item=%s reason=%s" % (k.get("path"), k.get("item"), k.get("reason")))
    if left:
        out("leftovers %d own path(s) outside the temp dirs, %s: own-rm what is surely no longer needed "
            "(no open item, no deliverable)" % (len(left), L.human_size(left_total)))
    wtmp = L.win_session_dir(sid)  # last: a Windows drive may hang
    if wtmp:
        out("win_tmp %s (%s)" % (wtmp, L.human_size(L.dir_size(wtmp, 5.0))))


def idle_seconds():
    return float(L.ov("idle_minutes", IDLE_MINUTES_DEFAULT)) * 60


def excepted(p, excepts):
    return any(L.is_under(p, x) or L.is_under(x, p) for x in excepts)


def purge(args):
    """Done-gate. Removes only files the Write/Edit tool or a Bash write target (#212) created in
    a temp root, each with every check of own-rm and an idle time of 30 minutes (--now: the 2
    minutes of own-rm). Everything else is listed: other Bash-recorded entries (report only),
    entries outside the temp roots, and the children of the session TMPDIR (shared with parallel subagents; own-rm them by name, or the
    sweep removes them once the session has ended)."""
    sid = session_id()
    if not sid:
        out("refused purge: no session id ($CLAUDE_CODE_SESSION_ID)")
        return
    caller = L.take_ticket(sid, sys.argv[1:])  # #248, a subagent purges only its own entries
    excepts = [L.real_target(e) or e for e in args.excepts or []]
    targets, listed = [], []
    for p, e in sorted(L.load_ledger(sid).items()):
        if entry_status(p, e) != "present" or e.get("kept"):
            continue
        if excepted(p, excepts):
            listed.append((p, "excepted (result)"))
            continue
        why = L.not_deletable_entry(p, e, sid) or L.agent_refusal(e, caller)
        if why:
            listed.append((p, why))
            continue
        if L.win_public(p):
            listed.append((p, "Windows Users\\Public (results for the owner may live there): only an "
                              "explicit own-rm of this path removes it"))
            continue
        targets.append(p)
    def list_dir(d, what):
        for n in sorted(os.listdir(d)):
            q = os.path.join(d, n)
            listed.append((q, "excepted (result)" if excepted(q, excepts) else
                           "%s, shared with parallel subagents: own-rm it by name if it is "
                           "yours, else the sweep removes it after the session ended" % what))

    stmp = L.session_tmp(sid)
    if L.private_dir(stmp):
        list_dir(stmp, "session TMPDIR")
    own_rm(targets, dry=args.dry_run, idle_s=EXPLICIT_IDLE_S if args.now else idle_seconds(), caller=caller)
    for p, why in listed:
        out("listed %s: %s" % (p, why))
    # last: a Windows drive may be slow or gone, that must not stop the rest
    del listed[:]
    wtmp = L.win_session_dir(sid)
    if wtmp:
        list_dir(wtmp, "session folder in the Windows temp folder")
    for p, why in listed:
        out("listed %s: %s" % (p, why))


def item_close(args):
    """Deletes nothing: parallel subagents of the session share its TMPDIR and scratchpad, so only
    the agent knows what is still needed. Lists the largest of their children with sizes, sums up
    the rest, and prints one ready own-rm command for all that own-rm would take now (#306). One
    overall time budget; over it the rest is skipped and logged."""
    sid = session_id()
    if not sid:
        return
    t_end = time.time() + L.ov("item_close_budget_s", ITEM_CLOSE_BUDGET_S)
    paths = []
    wtmp = L.win_session_dir(sid)
    for root in L.session_bound_roots(sid) + ([wtmp] if wtmp else []):
        try:
            paths += [os.path.join(root, n) for n in sorted(os.listdir(root))]
        except OSError:
            continue
    entries, cfg, keep_items = L.load_ledger(sid), L.local_config(), load_keep()
    ready, refused = [], []     # (size, path, line)
    for i, q in enumerate(paths):
        if time.time() > t_end:
            L.log("item-close: time budget used up, %d entries not checked" % (len(paths) - i))
            out("skipped %d entries: time budget used up" % (len(paths) - i))
            break
        t = check_target(q, sid, entries, cfg, keep_items)
        if t.st is None:
            continue
        reason = t.reason or auto_refusal(t, L.ov("explicit_idle_s", EXPLICIT_IDLE_S))
        size = L.dir_size(q, 5.0) if stat.S_ISDIR(t.st.st_mode) else t.st.st_size
        if reason:
            refused.append((size or 0, q, "listed %s (%s): not removable now: %s"
                            % (q, L.human_size(size), reason)))
        else:
            ready.append((size or 0, q, "listed %s (%s)" % (q, L.human_size(size))))
    show = L.ov("item_close_show", ITEM_CLOSE_SHOW)
    for rows, what in ((ready, "smaller ones"), (refused, "not removable now")):
        rows = sorted(rows, key=lambda r: (-r[0], r[1]))
        for r in rows[:show]:
            out(r[2])
        if rows[show:]:
            out("listed %d more, %s (%s)" % (len(rows) - show, what,
                                             L.human_size(sum(r[0] for r in rows[show:]))))
    if ready:
        total, ready = sum(r[0] for r in ready), [r[1] for r in ready]
        out("own temp dirs: %d entries, %s. Run this for what is no longer needed (drop the paths a "
            "running subagent or an open item still uses):" % (len(ready), L.human_size(total)))
        out("%s %s own-rm %s" % ("python" if L.NT else "python3", shlex.quote(os.path.abspath(__file__)),
                                 " ".join(shlex.quote(q) for q in ready)))


# --------------------------------------------------------------------------- sweep


UUID_RE = L.SID_RE


def private_base():
    """The session tmp base when it is safe to sweep: not a symlink (checked unresolved), a
    directory owned by this user with mode 0700. Else None (reported)."""
    raw = L.tmp_base()
    if not os.path.lexists(raw):
        return None
    if not L.private_dir(raw):
        out("refused sweep: %s is not a private dir of this user (symlink, owner or mode)" % raw)
        L.log("sweep refused: %s is not a private dir of this user" % raw)
        return None
    if L.hard_refusal(raw):
        out("refused sweep: %s: %s" % (raw, L.hard_refusal(raw)))
        return None
    return raw


def sweep_session_dir(d, idle_s, keep_paths):
    """Remove the children of a dead session's tmp dir that are provably its own (born after the
    dir, no older content, no repository/worktree/mount, nothing in use, idle), then the dir
    itself when it is empty. Anything else stays and is reported."""
    since = L.birth_time(d)
    for n in sorted(os.listdir(d)):
        c = os.path.join(d, n)
        try:
            st = os.lstat(c)
        except OSError:
            continue
        reason = L.hard_refusal(c, keep_paths)
        info = L.TreeInfo()
        if not reason:
            reason, info = L.inspect_tree(c, st, since)
        if not reason and L.git_tracked(c):
            reason = "tracked by git"
        if not reason:
            reason = auto_refusal(Target(c, st, None, since, info), idle_s)
        if reason:
            out("kept %s: %s" % (c, reason))
            L.log("sweep kept %s: %s" % (c, reason))
            continue
        errs = L.delete_path(c, st, since)
        out(("removed %s" % c) if not errs else ("failed %s: %s" % (c, "; ".join(errs[:3]))))
        L.log(("swept %s" % c) if not errs else ("sweep failed %s: %s" % (c, "; ".join(errs[:3]))))
    try:
        if not os.listdir(d):
            os.rmdir(d)
            out("removed %s" % d)
            L.log("swept session tmp %s" % d)
    except OSError:
        pass


def win_tmp(args):
    """#308: create (or find) the session's own folder in the Windows temp folder and print it."""
    sid = session_id()
    bound, why = L.sid_bound(sid) if sid else (False, "no session id ($CLAUDE_CODE_SESSION_ID)")
    d = None
    if bound:
        d, why = L.make_win_session_dir(sid)
    if not d:
        out("refused win-tmp: %s" % why)
        return
    out("win_tmp %s" % d)
    out("win_tmp_windows %s" % L.win_path_of(d))


def sweep_win_dir(d, sid, keep_paths):
    """Remove what is provably own in the Windows temp folder d of the ended session sid; True when
    nothing is left in it."""
    left = False
    for n in sorted(os.listdir(d)):
        c = os.path.join(d, n)
        info, allowed = L.TreeInfo(), None
        try:
            st = os.lstat(c)
        except OSError:
            left = True
            continue
        reason = L.hard_refusal(c, keep_paths)
        if not reason and keep_entry_for(c, load_keep()):
            reason = "kept on owner request"
        if not reason:
            reason, info, allowed = L.win_created_tree_refusal(c, st, None, d, {})
        if not reason and info.old:
            reason = "%s: %s" % (info.old[0][0], L.OLD_MTIME)
        if not reason and L.git_tracked(c):
            reason = "tracked by git"
        if not reason:
            reason = auto_refusal(Target(c, st, None, False, info), L.ov("win_sweep_idle_s", WIN_SWEEP_IDLE_S))
        if not reason and sid in L.running_sessions():
            reason = "the session runs again"
        if reason:
            left = True
            out("kept %s: %s" % (c, reason))
            L.log("sweep kept %s: %s" % (c, reason))
            continue
        errs = L.delete_path(c, st, False, allowed, False)
        left = left or bool(errs)
        out(("removed %s" % c) if not errs else ("failed %s: %s" % (c, "; ".join(errs[:3]))))
        L.log(("swept %s" % c) if not errs else ("sweep failed %s: %s" % (c, "; ".join(errs[:3]))))
    return not left


def sweep_win():
    """#308: the Windows temp folders of sessions that no longer run. Only folders this machine's
    state dir recorded are looked at (another WSL distribution or native Windows keeps its own);
    without a record no Windows drive is touched. Stricter than own-rm: any file with a modification
    time older than its creation stays, and nothing may have changed for a day (which Windows
    program has a file open is not visible from here)."""
    live, cfg = L.running_sessions(), L.local_config()
    if cfg is None:
        return
    for rec in glob.glob(os.path.join(L.state_dir(), "win-tmp", "*")):
        sid = os.path.basename(rec)
        if not UUID_RE.match(sid) or sid in live:
            continue
        try:
            d = L.win_session_dir(sid)
            if d is None:
                with open(rec, encoding="utf-8") as fh:
                    gone = fh.read().strip()
                # the record goes only when the parent is there: a missing drive proves nothing
                if L.win_session_root_of(gone) == (gone, sid) and os.path.isdir(os.path.dirname(gone)) \
                        and not os.path.lexists(gone):
                    os.unlink(rec)
            elif sweep_win_dir(d, sid, cfg.get("keep_paths") or []):
                os.rmdir(d)
                os.unlink(rec)
                out("removed %s" % d)
                L.log("swept Windows session tmp %s" % d)
        except (OSError, UnicodeError) as exc:
            out("kept the Windows temp folder of session %s: %s" % (sid, exc))
            L.log("sweep of the Windows session tmp %s failed: %s" % (sid, exc))


def sweep(args):
    live = L.running_sessions()
    now = time.time()
    cfg = L.local_config()
    base = private_base() if cfg is not None else None
    if cfg is None:
        out("refused sweep: the local config could not be read in time (keep list unknown)")
    names = []
    if base:
        try:
            names = os.listdir(base)
        except OSError:
            names = []
    for n in names:
        p = os.path.join(base, n)
        if not UUID_RE.match(n) or n in live:
            continue  # only session-id-shaped names of sessions that no longer run
        try:
            st = os.lstat(p)
        except OSError:
            continue
        if L.NT and L.is_reparse(st):
            continue  # a junction or other reparse point is never entered
        if not stat.S_ISDIR(st.st_mode) or not L.owned_by_me(p, st) or now - st.st_mtime < 600:
            continue
        if L.hard_refusal(p):
            continue
        try:
            sweep_session_dir(p, idle_seconds(), cfg.get("keep_paths") or [])
        except OSError as exc:
            L.log("sweep failed %s: %s" % (p, exc))
    # stale marks and jobs of sessions that no longer run
    for d in glob.glob(os.path.join(L.state_dir(), "marks", "*")):
        sid = os.path.basename(d)
        if sid in live:
            continue
        for f in glob.glob(os.path.join(d, "*")):
            try:
                if now - os.lstat(f).st_mtime > DAY:
                    os.unlink(f)
            except OSError:
                pass
        try:
            os.rmdir(d)
        except OSError:
            pass
    for f in glob.glob(os.path.join(L.state_dir(), "jobs", "*.json")):
        try:
            if now - os.lstat(f).st_mtime > DAY:
                os.unlink(f)
        except OSError:
            pass
    # leftover-hint state of sessions that no longer run (#252)
    for f in glob.glob(os.path.join(L.state_dir(), "hints", "*")):
        name = os.path.basename(f)
        if name.rsplit(".", 1)[0] in live:
            continue
        try:
            if now - os.lstat(f).st_mtime > DAY:
                os.unlink(f)
        except OSError:
            pass
    # ledgers of dead sessions: dropped after 30 days when nothing they name is left
    for f in glob.glob(os.path.join(L.state_dir(), "ledger", "*.jsonl")):
        sid = os.path.basename(f)[:-6]
        try:
            if sid in live or now - os.lstat(f).st_mtime < 30 * DAY:
                continue
        except OSError:
            continue
        if all(entry_status(p, e) == "gone" for p, e in L.load_ledger(sid).items()):
            for g in (f, f + ".lock", f[:-len(".jsonl")] + ".cursor"):
                try:
                    os.unlink(g)
                except OSError:
                    pass


# --------------------------------------------------------------------------- worktrees


def worktrees(args):
    d = args.dir or os.getcwd()
    script = os.path.join(HERE, "credo-worktree-cleanup.sh")
    sh = [credo_platform.bash_exe()] if L.NT else []  # a .sh is not executable for Windows
    mode = "deny"
    try:
        r = subprocess.run(sh + [os.path.join(HERE, "credo-dogma-mode.sh"), "--id", "36ch", "Hydra",
                            "clean up merged worktrees automatically", d], capture_output=True, text=True,
                           timeout=30)
        mode = (r.stdout or "").strip() or "deny"
    except (OSError, subprocess.SubprocessError):
        pass
    argv = sh + [script, "--details", "--background"]
    if mode != "auto" or L.NT:
        # only the owner setting [x] removes; otherwise report. Windows: always report, the
        # script's in-use check (a process with its cwd or an open file inside) needs /proc
        argv.append("--dry-run")
    try:
        r = subprocess.run(argv + [d], capture_output=True, text=True, timeout=600)
        sys.stdout.write(r.stdout)
        if r.returncode != 0 and r.stderr:
            out("failed worktrees: %s" % r.stderr.strip().splitlines()[-1])
    except (OSError, subprocess.SubprocessError) as exc:
        out("failed worktrees: %s" % exc)


def worktree_busy(args):
    """Exit 0 and print why when the worktree may be in use (the unattended worktree cleanup then
    skips it): a file changed in the last 2 hours, a live session whose cwd lies inside, or a live
    session's ledger naming a path inside. Exit 1 when none holds. Errors count as busy."""
    wt = os.path.realpath(args.worktree)
    t_end = time.time() + 30
    cutoff = time.time() - 2 * 3600
    try:
        for dirpath, dirnames, filenames in os.walk(wt):
            dirnames[:] = [d for d in dirnames if d != ".git"]
            if time.time() > t_end:
                out("check did not finish in 30s")
                return 0
            for n in filenames + dirnames:
                try:
                    st = os.lstat(os.path.join(dirpath, n))
                except OSError:
                    continue
                if max(st.st_mtime, st.st_ctime) > cutoff:
                    out("changed in the last 2h: %s" % os.path.join(dirpath, n))
                    return 0
    except OSError as exc:
        out("walk failed: %s" % exc)
        return 0
    live = L.running_sessions()
    for prof in L.profile_dirs():
        for f in glob.glob(os.path.join(glob.escape(prof), "sessions", "*.json")):
            try:
                with open(f, encoding="utf-8") as fh:
                    d = json.load(fh)
            except (OSError, ValueError):
                continue
            cwd = d.get("cwd")
            if d.get("sessionId") in live and isinstance(cwd, str) and L.is_under(os.path.realpath(cwd), wt):
                out("live session %s works inside" % d.get("sessionId"))
                return 0
    needle = json.dumps(wt)[1:-1]
    for sid in live:
        try:
            with open(L.ledger_path(sid), encoding="utf-8", errors="replace") as fh:
                if any(needle in line for line in fh):
                    out("named in the ledger of live session %s" % sid)
                    return 0
        except OSError:
            continue
    return 1


def rescue_credo(args):
    """Copy stray real .credo files of a linked worktree into the main checkout (never
    overwrite). Exit 3 when a conflict (or no main .credo) remains: the worktree must be kept."""
    wt = os.path.realpath(args.worktree)
    wc = os.path.join(wt, ".credo")
    if L.link_like(wc) or not os.path.isdir(wc):
        return 0
    main = L.main_checkout_of(wt)
    if not main or not os.path.isdir(os.path.join(main, ".credo")) or os.path.realpath(main) == wt:
        out("conflict %s: no main checkout .credo to rescue into" % wc)
        return 3
    try:
        r = subprocess.run(["git", "-C", wt, "ls-files", "--others", "-z", "--", ".credo"],
                           capture_output=True, timeout=60)
        rels = [x.decode("utf-8", "surrogateescape") for x in r.stdout.split(b"\0") if x]
    except (OSError, subprocess.SubprocessError) as exc:
        out("conflict %s: git failed: %s" % (wc, exc))
        return 3
    conflicts = 0
    main_items = {}
    for f in glob.glob(os.path.join(main, ".credo", "items", "**", "*.md"), recursive=True):
        main_items.setdefault(os.path.basename(f), []).append(os.path.relpath(f, main))
    for rel in rels:
        src = os.path.join(wt, rel)
        dst = os.path.join(main, rel)
        if rel.startswith(".credo/items/") and not os.path.lexists(dst):
            elsewhere = [m for m in main_items.get(os.path.basename(rel), []) if m != rel]
            if elsewhere:
                out("conflict %s: the item lives under another status folder in main (%s), not copied"
                    % (rel, ", ".join(elsewhere)))
                conflicts += 1
                continue
        if os.path.islink(src) or not os.path.isfile(src):
            out("conflict %s: not a regular file" % rel)
            conflicts += 1
            continue
        if os.path.lexists(dst):
            same = False
            try:
                with open(src, "rb") as a, open(dst, "rb") as b:
                    same = a.read() == b.read()
            except OSError:
                pass
            if same:
                out("same %s" % rel)
            else:
                out("conflict %s: differs from the main checkout" % rel)
                conflicts += 1
            continue
        if args.dry_run:
            out("would-rescue %s" % rel)
            continue
        try:
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy2(src, dst)
            out("rescued %s" % rel)
        except OSError as exc:
            out("conflict %s: copy failed: %s" % (rel, exc))
            conflicts += 1
    return 3 if conflicts else 0


# --------------------------------------------------------------------------- caches


def caches(args):
    caps = ((L.local_config() or {}).get("cache_caps") or {})
    if not isinstance(caps, dict):
        return
    for path, cap_mb in sorted(caps.items()):
        p = os.path.realpath(os.path.expanduser(str(path)))
        try:
            cap = float(cap_mb)
        except (TypeError, ValueError):
            continue
        if not os.path.isdir(p):
            continue
        size = L.dir_size(p, limit_s=60)
        if size is None:
            out("cache %s size=unknown cap=%dMB" % (p, cap))
            continue
        mb = size / 1048576.0
        status = "over-cap" if mb > cap else "ok"
        out("cache %s size=%dMB cap=%dMB %s" % (p, mb, cap, status))
        if status == "over-cap":
            L.log("cache over cap: %s %dMB > %dMB (report only, caches are shared)" % (p, mb, cap))


# --------------------------------------------------------------------------- playwright

PW_DIR_RE = re.compile(r"^(chromium|chromium_headless_shell|chromium_tip_of_tree|"
                       r"chromium_tip_of_tree_headless_shell|firefox|firefox_beta|webkit|ffmpeg|"
                       r"winldd|android)-\d+$")
SKIP_NAMES = {".git", "_cacache", "proc"}


def pw_cache_dir(args):
    """The browser cache: --cache, else PLAYWRIGHT_BROWSERS_PATH only when it looks like a
    Playwright cache (has the .links marker dir), else ~/.cache/ms-playwright. None = unclear."""
    if args.cache:
        return os.path.realpath(args.cache)
    env = os.environ.get("PLAYWRIGHT_BROWSERS_PATH")
    if env and env != "0":
        d = os.path.realpath(os.path.expanduser(env))
        return d if os.path.isdir(os.path.join(d, ".links")) else None
    if L.NT:
        return os.path.join(L.nt_known_folder("local_appdata"), "ms-playwright")
    return os.path.join(L.home(), ".cache", "ms-playwright")


def default_search_roots():
    roots = [L.home()]
    if L.NT:
        try:
            roots.append(os.path.join(L.nt_known_folder("program_files"), "nodejs", "node_modules"))
        except OSError:
            pass
        return [r for r in roots if os.path.isdir(r)]
    for pat in ("/usr/lib/node_modules", "/usr/local/lib/node_modules", "/opt/homebrew/lib/node_modules",
                "/usr/lib/python3*", "/usr/local/lib/python3*", "/opt/*/lib/python3*"):
        roots += glob.glob(pat)
    return roots


class Unclear(Exception):
    """Something about the installations is not certain: prune nothing."""


def parse_browsers(data, where):
    """Revision dir names of one browsers.json document; Unclear when it is malformed."""
    names = set()
    browsers = data.get("browsers") if isinstance(data, dict) else None
    if not isinstance(browsers, list):
        raise Unclear("%s has no browsers list" % where)
    for b in browsers:
        if not isinstance(b, dict) or not b.get("name") or not b.get("revision"):
            raise Unclear("%s has a malformed browser entry" % where)
        name = str(b["name"]).replace("-", "_")
        revs = [b.get("revision")] + list((b.get("revisionOverrides") or {}).values())
        for r in revs:
            if r:
                names.add("%s-%s" % (name, r))
    return names


def find_installations(roots, limit_s, cache):
    """Revision dir names every Playwright installation below the roots names: any browsers.json
    (Node playwright-core, the Python and .NET driver package, ...) and browsers.json inside
    Playwright jars (Java driver bundle). Raises Unclear on a timeout, an unreadable directory, a
    browsers.json in a Playwright path that does not parse, or a jar that cannot be read."""
    refs, files = set(), []
    t_end = time.time() + limit_s
    for root in roots:
        try:
            rst = os.lstat(root)
        except OSError:
            continue
        stack = [root]
        while stack:
            if time.time() > t_end:
                raise Unclear("the search did not finish in %ss" % limit_s)
            d = stack.pop()
            try:
                it = list(os.scandir(d))
            except OSError as exc:
                raise Unclear("%s unreadable (%s)" % (d, exc.strerror or exc))
            for de in it:
                if de.name in SKIP_NAMES:
                    continue
                try:
                    st = L.lstat_entry(de)
                except OSError as exc:
                    raise Unclear("%s unreadable (%s)" % (de.path, exc.strerror or exc))
                if L.NT and L.is_reparse(st):
                    continue  # junctions and other reparse points are never followed
                if stat.S_ISDIR(st.st_mode):
                    if st.st_dev != rst.st_dev or de.path in L.mount_points() or L.same_path(de.path, cache):
                        continue
                    if de.name == "projects" and os.path.basename(d).startswith(".claude"):
                        continue
                    stack.append(de.path)
                elif not stat.S_ISREG(st.st_mode):
                    continue
                elif de.name == "browsers.json":
                    try:
                        with open(de.path, encoding="utf-8") as fh:
                            data = json.load(fh)
                        refs |= parse_browsers(data, de.path)
                        files.append(de.path)
                    except (OSError, ValueError, Unclear) as exc:
                        if "playwright" in de.path.lower():
                            raise Unclear("%s: %s" % (de.path, exc))
                elif de.name.endswith(".jar") and ("playwright" in de.name.lower() or "driver-bundle" in de.name.lower()):
                    try:
                        with zipfile.ZipFile(de.path) as z:
                            for zn in z.namelist():
                                if zn.endswith("browsers.json"):
                                    refs |= parse_browsers(json.loads(z.read(zn).decode("utf-8")),
                                                           de.path + "!" + zn)
                                    files.append(de.path + "!" + zn)
                    except (OSError, ValueError, zipfile.BadZipFile, Unclear) as exc:
                        raise Unclear("%s: %s" % (de.path, exc))
    return refs, files


# Windows: a process whose image path and command line cannot be read (another user's, a
# protected one) is unclear when its image name could be a Playwright browser or tool
PW_EXE_NAMES = {"chrome.exe", "chrome-headless-shell.exe", "headless_shell.exe", "firefox.exe",
                "playwright.exe", "minibrowser.exe", "pw_run.exe"}


def revisions_in_use_nt(cache):
    """revisions_in_use on Windows: image path (QueryFullProcessImageNameW) and command line of
    every process (ctypes, credo_platform). Names are compared case-insensitively (lowercase)."""
    table = credo_platform.proc_table()
    if table is None:
        raise Unclear("the process list cannot be read")
    used = set()
    prefix = L.norm(cache).rstrip("\\/") + os.sep
    for pid, (_ppid, name) in sorted(table.items()):
        if pid in (0, 4):  # System Idle Process, System
            continue
        texts = [credo_platform.proc_exe(pid)] + credo_platform.proc_cmdline(pid)
        if not any(texts):
            nm = (name or "").lower()
            if nm in PW_EXE_NAMES or nm.startswith("ffmpeg"):
                raise Unclear("process %d (%s) cannot be inspected" % (pid, name))
            continue
        for t in texts:
            nt_ = L.norm(t) if t else ""
            i = nt_.find(prefix)
            if i >= 0:
                used.add(nt_[i + len(prefix):].split(os.sep)[0].split("/")[0])
    return used


def revisions_in_use(cache):
    """Revision dir names a running process uses (its executable or a command-line argument lies
    below cache/<rev>). Raises Unclear when /proc cannot be listed."""
    if L.NT:
        return revisions_in_use_nt(cache)
    used = set()
    try:
        pids = [n for n in os.listdir("/proc") if n.isdigit()]
    except OSError as exc:
        raise Unclear("/proc unreadable (%s)" % exc)
    prefix = cache.rstrip("/") + "/"
    for pid in pids:
        texts = []
        try:
            with open("/proc/%s/cmdline" % pid, "rb") as fh:
                texts += fh.read().decode("utf-8", "replace").split("\0")
        except OSError:
            pass
        try:
            texts.append(os.readlink("/proc/%s/exe" % pid))
        except OSError:
            pass
        for t in texts:
            i = t.find(prefix)
            if i >= 0:
                used.add(t[i + len(prefix):].split("/")[0])
    return used


def playwright_prune(args):
    """Delete browser revision dirs that no installation names and no process uses. Never
    installs or downloads anything; anything unclear prunes nothing."""
    cache = pw_cache_dir(args)
    if cache is None:
        out("playwright prune skipped: PLAYWRIGHT_BROWSERS_PATH does not look like a Playwright cache")
        return
    if not os.path.isdir(cache):
        out("playwright cache %s: none" % cache)
        return
    roots = args.search or default_search_roots()
    try:
        refs, files = find_installations([os.path.realpath(r) for r in roots], args.time_limit, cache)
        # playwright's own install markers: .links/<hash> holds a package dir path
        links_dir = os.path.join(cache, ".links")
        try:
            link_names = sorted(os.listdir(links_dir))
        except FileNotFoundError:
            link_names = []
        except OSError as exc:  # unreadable: the installations it names are unknown
            raise Unclear("%s unreadable (%s)" % (links_dir, exc.strerror or exc))
        for name in link_names:
            lf = os.path.join(links_dir, name)
            with open(lf, encoding="utf-8") as fh:
                pkg = fh.read().strip()
            if not pkg:
                continue
            bj = os.path.join(pkg, "browsers.json")
            try:
                bst = os.stat(bj)
            except FileNotFoundError:
                # gone for good, or only on a drive that is not mounted right now?
                if L.on_unavailable_mount(os.path.abspath(pkg)):
                    raise Unclear("%s lies on a drive or mount that is not available" % pkg)
                continue  # the package was removed: a stale link
            except OSError as exc:  # EIO, ENOTCONN, a drive that is down: unclear
                raise Unclear("%s unreachable (%s)" % (bj, exc.strerror or exc))
            if not stat.S_ISREG(bst.st_mode):
                raise Unclear("%s is no regular file" % bj)
            with open(bj, encoding="utf-8") as fh:
                refs |= parse_browsers(json.load(fh), bj)
            files.append(bj)
        used = revisions_in_use(cache)
    except (Unclear, OSError, ValueError) as exc:
        out("playwright prune skipped: %s; nothing is pruned when anything is unclear" % exc)
        L.log("playwright prune skipped: %s" % exc)
        return
    if not files:
        out("playwright prune skipped: no Playwright installation found (nothing is pruned blind)")
        return
    for f in sorted(files):
        out("installation %s" % f)
    now = time.time()
    for n in sorted(os.listdir(cache)):
        p = os.path.join(cache, n)
        if not PW_DIR_RE.match(n):
            continue  # mcp-chrome-*, .links and anything unknown are never touched
        try:
            st = os.lstat(p)
        except OSError:
            continue
        if not stat.S_ISDIR(st.st_mode) or (L.NT and L.is_reparse(st)):
            continue
        if n in refs or (L.NT and n.lower() in {r.lower() for r in refs}):
            out("referenced %s" % n)
            continue
        if n in used or (L.NT and n.lower() in used):
            out("in-use %s (a running process uses it, kept)" % n)
            continue
        if now - st.st_mtime < 2 * 3600:
            out("young %s (installed less than 2h ago, kept)" % n)
            continue
        if args.dry_run:
            out("would-remove %s" % p)
            continue
        errs = L.delete_path(p, st)
        if errs:
            out("failed %s: %s" % (p, "; ".join(errs[:3])))
            L.log("playwright prune failed %s: %s" % (p, "; ".join(errs[:3])))
        else:
            out("removed %s" % p)
            L.log("playwright prune removed %s" % p)


# --------------------------------------------------------------------------- maintenance


def stamp_due(name, every_s):
    sd = os.path.join(L.state_dir(), "stamps")
    L.ensure_dir(sd)
    f = os.path.join(sd, re.sub(r"[^A-Za-z0-9._-]", "_", name))
    try:
        if time.time() - os.lstat(f).st_mtime < every_s:
            return False
    except OSError:
        pass
    with open(f, "w") as fh:
        fh.write(L.iso())
    return True


def maintenance(args):
    out("maintenance %s cwd=%s" % (L.iso(), args.cwd))
    for name, fn in (("sweep", lambda: sweep(args)),):
        try:
            fn()
        except Exception as exc:  # noqa: BLE001 - background: log and continue
            L.log("maintenance %s failed: %r" % (name, exc))
    repo = project_of(args.cwd) if args.cwd and os.path.isdir(args.cwd) else None
    if repo and stamp_due("worktrees-" + repo, 3600):
        try:
            args.dir = repo
            worktrees(args)
        except Exception as exc:  # noqa: BLE001
            L.log("maintenance worktrees failed: %r" % exc)
    if stamp_due("playwright-prune", DAY):
        try:
            args.cache, args.search, args.dry_run, args.time_limit = None, None, False, 600
            playwright_prune(args)
        except Exception as exc:  # noqa: BLE001
            L.log("maintenance playwright-prune failed: %r" % exc)
    if stamp_due("caches", DAY):
        try:
            caches(args)
        except Exception as exc:  # noqa: BLE001
            L.log("maintenance caches failed: %r" % exc)
    # last: a hanging Windows drive must not hold up the other jobs
    if stamp_due("win-sweep", 3600):
        try:
            sweep_win()
        except Exception as exc:  # noqa: BLE001
            L.log("maintenance win-sweep failed: %r" % exc)


# --------------------------------------------------------------------------- cli


def main():
    ap = argparse.ArgumentParser(prog="credo-cleanup.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("own-rm")
    s.add_argument("paths", nargs="+")
    s.add_argument("--dry-run", action="store_true")
    s = sub.add_parser("keep")
    s.add_argument("path")
    s.add_argument("name")
    s.add_argument("--reason", required=True)
    s.add_argument("--item")
    s.add_argument("--licence")
    s.add_argument("--project")
    s = sub.add_parser("report")
    s.add_argument("--all", action="store_true")
    s.add_argument("--json", action="store_true")
    s = sub.add_parser("purge")
    s.add_argument("--dry-run", action="store_true")
    s.add_argument("--except", dest="excepts", action="append")
    s.add_argument("--now", action="store_true", help="also entries changed in the last 30 minutes")
    sub.add_parser("item-close")
    sub.add_parser("sweep")
    sub.add_parser("win-tmp")
    s = sub.add_parser("worktrees")
    s.add_argument("dir", nargs="?")
    sub.add_parser("caches")
    s = sub.add_parser("playwright-prune")
    s.add_argument("--dry-run", action="store_true")
    s.add_argument("--cache")
    s.add_argument("--search", action="append")
    s.add_argument("--time-limit", type=float, default=600)
    s = sub.add_parser("worktree-busy")
    s.add_argument("worktree")
    s = sub.add_parser("rescue-credo")
    s.add_argument("worktree")
    s.add_argument("--dry-run", action="store_true")
    s = sub.add_parser("maintenance")
    s.add_argument("--cwd", default=os.getcwd())
    args = ap.parse_args()
    try:
        if args.cmd == "own-rm":
            own_rm(args.paths, args.dry_run)
        elif args.cmd == "keep":
            keep(args)
        elif args.cmd == "report":
            report(args)
        elif args.cmd == "purge":
            purge(args)
        elif args.cmd == "item-close":
            item_close(args)
        elif args.cmd == "sweep":
            sweep(args)
            sweep_win()
        elif args.cmd == "win-tmp":
            win_tmp(args)
        elif args.cmd == "worktrees":
            worktrees(args)
        elif args.cmd == "caches":
            caches(args)
        elif args.cmd == "playwright-prune":
            playwright_prune(args)
        elif args.cmd == "worktree-busy":
            return worktree_busy(args)
        elif args.cmd == "rescue-credo":
            return rescue_credo(args)
        elif args.cmd == "maintenance":
            maintenance(args)
    except Exception as exc:  # noqa: BLE001 - never a blocker: report and exit 0
        L.log("%s failed: %r" % (args.cmd, exc))
        out("failed %s: %r" % (args.cmd, exc))
    return 0


if __name__ == "__main__":
    sys.exit(main())
