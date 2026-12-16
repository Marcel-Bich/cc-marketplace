"""credo_write_targets.py - literal file write targets of a Bash command (#212, stdlib only).

Shared by the provenance ledger (credo-ledger.py: which targets did not exist before the call,
the new-file guard for /tmp and /var/tmp) and the cleanup library (the transcript check of
own-rm). The command is parsed with the small bash lexer of credo-inline-guard.py (quotes,
escapes, heredoc bodies, $(...) and backticks), so a heredoc body or a quoted ">" is never a
target.

A write target is, per simple command (after env assignments and wrappers like sudo, nice,
taskset, timeout):
  > / >> / >| / &> / &>> / <> FILE (fd numbers in front included; >&N and >&- are fd copies)
  tee [-a ...] FILE...
  cp / mv / install ... DEST   (the last operand; not with -t/--target-directory or -T forms
                                that name a directory, not with fewer than two operands)
  dd ... of=FILE

mv targets count for the new-file guard only (write_targets), never as own-rm evidence
(evidence_targets): a cross-filesystem mv copies and then deletes the source, so its target is
a new inode born during the call that holds the only copy of someone else's file.

creation_targets (#252) is separate: the paths well-known creating commands make (mkdir, git
clone, curl/wget downloads, venvs, pip --target, huggingface-cli --local-dir, extracts, cmake -B);
there a relative literal path counts too, joined to the call's cwd when the command has no cd, or
(#267) to the dir of the literal `cd <dir>` steps before it in a plain top-level &&/;/newline chain.

Conservative on purpose: only absolute literal paths count. A word with a variable, command
substitution, glob or brace character ($ ` * ? [ ] { }), a ~ path, a relative path or a path
ending in / never counts. Commands inside bash -c "..." strings are not parsed. Any parse error
returns no targets.
"""
import importlib.util
import os
import re

_HERE = os.path.dirname(os.path.abspath(__file__))
_GUARD = None

COPY_CMDS = {"cp", "mv", "install"}
UNSAFE_CHARS = set("$`*?[]{}")


def _guard():
    global _GUARD
    if _GUARD is None:
        spec = importlib.util.spec_from_file_location(
            "credo_inline_guard_parser", os.path.join(_HERE, "credo-inline-guard.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _GUARD = mod
    return _GUARD


def literal_path(word):
    """The normalized absolute path of a literal word, else None."""
    if not isinstance(word, str) or not word.startswith("/") or word.endswith("/"):
        return None
    if any(c in UNSAFE_CHARS for c in word) or "\n" in word or "\0" in word:
        return None
    return os.path.normpath(word)


def _copy_dest(name, args):
    """The destination operand of cp/mv/install, or None (directory forms, too few operands)."""
    operands, i, opts_done = [], 0, False
    valued = {"-m", "-o", "-g", "-S", "--mode", "--owner", "--group", "--suffix"} if name == "install" \
        else {"-S", "--suffix"}
    while i < len(args):
        a = args[i]
        if not opts_done and a == "--":
            opts_done = True
        elif not opts_done and a.startswith("-") and len(a) > 1:
            if a in ("-t", "--target-directory") or a.startswith("--target-directory=") \
                    or (re.match(r"^-[A-Za-z]*t", a) and not a.startswith("--")):
                return None
            if a in ("-d", "-D") and name == "install":
                return None  # install -d creates directories
            if a in valued:
                i += 1
        else:
            operands.append(a)
        i += 1
    if len(operands) < 2:
        return None
    return operands[-1]


def _targets_of(words, redirects, moves=True):
    out = []
    for op, word in redirects:
        if "<" in op and ">" not in op:
            continue  # input redirect
        if op.endswith("&") and (word.isdigit() or word == "-"):
            continue  # >&2, >&- : fd copy or close
        out.append(word)
    g = _guard()
    words = g.strip_prefix(words)
    if not words:
        return out
    name = g.basename(words[0])
    args = words[1:]
    if name == "tee":
        opts_done = False
        for a in args:
            if not opts_done and a == "--":
                opts_done = True
            elif not opts_done and a.startswith("-") and len(a) > 1:
                continue
            else:
                out.append(a)
    elif name in COPY_CMDS and (moves or name != "mv"):
        dest = _copy_dest(name, args)
        if dest is not None:
            out.append(dest)
    elif name == "dd":
        out.extend(a[3:] for a in args if a.startswith("of="))
    return out


_LAST = [None, None]  # (command, parsed simple commands): the ledger pre hook asks twice


def _commands(command):
    if _LAST[0] != command:
        try:
            parser = _guard().Parser(command)
            parser.parse()
            cmds = parser.commands
        except Exception:  # noqa: BLE001 - unparsable: no evidence, no guard decision
            cmds = []
        _LAST[0], _LAST[1] = command, cmds
    return _LAST[1]


def write_targets(command, moves=True):
    """Sorted list of the absolute literal paths the command writes as a file target (moves=False:
    without mv destinations)."""
    if not isinstance(command, str) or not command:
        return []
    found = set()
    for cmd in _commands(command):
        for word in _targets_of(cmd.words, cmd.redirects, moves):
            p = literal_path(word)
            if p:
                found.add(p)
    return sorted(found)


def evidence_targets(command):
    """The write targets that may count as own-rm evidence: write_targets without mv (see above)."""
    return write_targets(command, moves=False)


HELPER_NAME = "credo-cleanup.py"
HELPER_CMDS = ("own-rm", "purge", "keep")


HELPER_VARS = ("$CREDO_CLEANUP", "${CREDO_CLEANUP}")  # exported by credo's SessionStart hook
PYTHON_RE = re.compile(r"^python(3(\.\d+)?)?(\.exe)?$")
PYTHON_FLAGS_RE = re.compile(r"^-[BEIOPRSsuvqx]+$")  # flags without a value; -c, -m, -W, -X end the match


def _helper_word(w, g):
    return w in HELPER_VARS or (g.basename(w) == HELPER_NAME and "$" not in w and "`" not in w)


def helper_calls(command):
    """The argument lists (the words after the helper, starting with own-rm, purge or keep) of the
    credo-cleanup.py calls the command runs (#248, for the caller ticket of the ledger hook). Only
    an executed helper counts: the helper path (literal, or the exported $CREDO_CLEANUP) is the
    command word, or the script a python interpreter runs (python3 [-I ...] <helper>). The helper
    named as an argument of another program (echo, grep, git commit -m) is no call."""
    if not isinstance(command, str) or (HELPER_NAME not in command and "CREDO_CLEANUP" not in command):
        return []
    out = []
    g = _guard()
    for cmd in _commands(command):
        words = g.strip_prefix(cmd.words)
        if not words:
            continue
        i = 0
        if PYTHON_RE.match(g.basename(words[0])):
            i = 1
            while i < len(words) and PYTHON_FLAGS_RE.match(words[i]):
                i += 1
        if i + 1 < len(words) and _helper_word(words[i], g) and words[i + 1] in HELPER_CMDS:
            out.append(list(words[i + 1:]))
    return out


def _mv_operands(args, git):
    """(sources, dest, into) of mv / git mv arguments; into: True (-t DIR), False (-T), None (decided
    by the file system). None when the form is not understood."""
    operands, into, tdir, i, opts_done = [], None, None, 0, False
    while i < len(args):
        a = args[i]
        if not opts_done and a == "--":
            opts_done = True
        elif not opts_done and a.startswith("-") and len(a) > 1:
            if git:
                if a not in ("-f", "-k", "-v", "--force", "--verbose"):
                    return None  # -n / --dry-run moves nothing; unknown options are not guessed
            elif a in ("-t", "--target-directory"):
                if i + 1 >= len(args):
                    return None
                into, i = True, i + 1
                tdir = args[i]
            elif a.startswith("--target-directory="):
                into, tdir = True, a.split("=", 1)[1]
            elif a in ("-T", "--no-target-directory"):
                into = False
            elif not re.match(r"^-[finvub]+$", a) and a not in ("--force", "--no-clobber", "--verbose",
                                                                   "--interactive", "--update"):
                return None
        else:
            operands.append(a)
        i += 1
    if into is True:
        dest, sources = tdir, operands
    else:
        if len(operands) < 2:
            return None
        dest, sources = operands[-1], operands[:-1]
    if not sources or (into is False and len(sources) != 1):
        return None
    return sources, dest, into


def literal_moves(command, cwd=None):
    """[(sources, dest, into)] of the mv and git mv calls in the command whose operands are literal
    paths: absolute, or relative and joined to the dir the command runs in (cwd_plan: the call's
    cwd, or the dir of literal cd steps before it in a plain chain, #267) (#248: the ledger entry
    follows a move of own material). into as in _mv_operands."""
    if not isinstance(command, str) or "mv" not in command:
        return []
    g = _guard()
    cmds = _commands(command)
    plan = cwd_plan(cmds, cwd)
    out = []
    for cmd, (here, after_cd) in zip(cmds, plan):
        words = g.strip_prefix(cmd.words)
        if not words:
            continue
        name = g.basename(words[0])
        if name == "mv":
            parsed = _mv_operands(words[1:], False)
        elif name == "git" and words[1:2] == ["mv"]:
            parsed = _mv_operands(words[2:], True)
        else:
            continue
        if parsed is None:
            continue
        sources, dest, into = parsed
        paths = []
        for w in sources + [dest]:
            if not isinstance(w, str) or not w or any(c in UNSAFE_CHARS for c in w) or w.startswith("~"):
                paths = None
                break
            if not w.startswith("/"):
                if not here or (after_cd and ".." in w.split("/")):
                    paths = None
                    break
                w = os.path.join(here, w)
            paths.append(os.path.normpath(w))
        if paths:
            out.append((paths[:-1], paths[-1], into))
    return out


# --------------------------------------------------------------------------- creations (#252)
# The paths well-known creating commands make: a new directory or a downloaded file. The ledger
# records the topmost of them that was missing before the call (see credo-ledger.py), so own-rm can
# later remove a download, a venv, a clone or an extracted archive as a whole.

CURL_VALUED = set("AbcCdDeEFHKmoPQrTuUwxXyYzt")  # short options of curl that take a value
CURL_LONG_VALUED = {"--output", "--output-dir", "--user-agent", "--header", "--data", "--data-raw",
                    "--data-binary", "--data-urlencode", "--form", "--user", "--request", "--referer",
                    "--proxy", "--cookie", "--cookie-jar", "--max-time", "--connect-timeout", "--range",
                    "--retry", "--config", "--cert", "--key", "--cacert", "--write-out", "--upload-file",
                    "--continue-at", "--dump-header", "--limit-rate", "--resolve", "--url"}
GIT_CLONE_VALUED = {"-b", "--branch", "-o", "--origin", "-c", "--config", "-j", "--jobs", "-u",
                    "--upload-pack", "--depth", "--reference", "--reference-if-able", "--template",
                    "--filter", "--shallow-since", "--shallow-exclude", "--server-option", "--bundle-uri",
                    "--separate-git-dir"}
VIRTUALENV_VALUED = {"-p", "--python", "--prompt", "--activators", "--seeder", "--creator", "--app-data",
                     "--extra-search-dir", "--pip", "--setuptools", "--wheel"}
UV_VENV_VALUED = {"-p", "--python", "--prompt", "--index-url", "--extra-index-url", "--find-links",
                  "--index-strategy", "--keyring-provider", "--link-mode", "--exclude-newer", "--cache-dir",
                  "--directory", "--project", "--config-file"}


def _resolve(word, cwd, has_cd, after_cd=False):
    """Normalized absolute path of a literal path word: absolute, or relative and joined to cwd when
    the command has no cd / pushd. None for variables, globs, ~ paths, '-' and /dev paths.
    after_cd (#267): cwd is the dir a literal cd led to; a relative word with a '..' part is then
    not resolved (the kernel follows '..' physically, a symlinked cd dir would mislead normpath)."""
    if not isinstance(word, str) or not word or word == "-" or word.startswith("~"):
        return None
    if any(c in UNSAFE_CHARS for c in word) or "\n" in word or "\0" in word:
        return None
    if not word.startswith("/"):
        if has_cd or not cwd or not os.path.isabs(cwd):
            return None
        if after_cd and ".." in word.split("/"):
            return None
        word = os.path.join(cwd, word)
    p = os.path.normpath(word)
    if p == "/" or p == "/dev" or p.startswith("/dev/"):
        return None
    return p


def _url_name(url):
    """The file name curl -O gives a URL (last path segment, query and fragment cut), else None."""
    if "://" not in url:
        return None
    rest = url.split("://", 1)[1].split("?", 1)[0].split("#", 1)[0]
    if "/" not in rest:
        return None
    name = rest.rsplit("/", 1)[1]
    return name if name and name not in (".", "..") else None


def _clone_dir(url):
    """The directory git clone derives from a URL (its last path part without .git)."""
    u = url.rstrip("/")
    if u.endswith("/.git"):
        u = u[:-5]
    name = re.split(r"[/:]", u)[-1] if u else ""
    if name.endswith(".git"):
        name = name[:-4]
    return name if name and name not in (".", "..") else None


def _operands(args, valued, flag_values=False):
    """(operands, options {name: value}) of an argument list; options in `valued` take the next word
    (or --opt=value). flag_values: a long option with '=' also counts as given."""
    operands, opts, i, done = [], {}, 0, False
    while i < len(args):
        a = args[i]
        if not done and a == "--":
            done = True
        elif not done and a.startswith("--") and "=" in a:
            k, v = a.split("=", 1)
            opts[k] = v
        elif not done and a.startswith("-") and len(a) > 1:
            if a in valued:
                opts[a] = args[i + 1] if i + 1 < len(args) else None
                i += 1
            elif len(a) > 2 and not a.startswith("--") and a[:2] in valued:
                opts[a[:2]] = a[2:]  # -tDIR, -BDIR
            else:
                opts[a] = True
        else:
            operands.append(a)
        i += 1
    return operands, opts


def _curl(args):
    """[(word, base)] of the files curl writes: -o FILE values, or one -O URL name (with
    --output-dir). base: the --output-dir word for -O names, else None."""
    outs, remote, header_name, urls, out_dir, i = [], 0, False, [], None, 0
    while i < len(args):
        a = args[i]
        if a in ("-O", "--remote-name"):
            remote += 1
        elif a == "--remote-name-all":
            remote += 1
        elif a in ("-J", "--remote-header-name"):
            header_name = True
        elif a == "--output" or a == "--output-dir":
            if i + 1 < len(args):
                if a == "--output":
                    outs.append(args[i + 1])
                else:
                    out_dir = args[i + 1]
            i += 1
        elif a.startswith("--"):
            if a in CURL_LONG_VALUED:
                i += 1
        elif a.startswith("-") and len(a) > 1:
            j = 1
            while j < len(a):
                c = a[j]
                if c == "O":
                    remote += 1
                elif c == "J":
                    header_name = True
                elif c in CURL_VALUED:
                    val = a[j + 1:]
                    if not val:
                        val = args[i + 1] if i + 1 < len(args) else None
                        i += 1
                    if c == "o" and val is not None:
                        outs.append(val)
                    break
                j += 1
        elif "://" in a:
            urls.append(a)
        i += 1
    found = [(w, None) for w in outs]
    if remote and not outs and not header_name and len(urls) == 1:
        name = _url_name(urls[0])
        if name:
            found.append((name, out_dir))
    return found


def _creations_of(words, cwd, has_cd):
    """[(word, kind, base)] the simple command creates; base: a dir word the word is relative to."""
    g = _guard()
    words = g.strip_prefix(words)
    if not words:
        return []
    name, args = g.basename(words[0]), words[1:]
    py = PYTHON_RE.match(name) is not None
    if py:  # python3 [flags] -m venv|pip ...
        i = 0
        while i < len(args) and PYTHON_FLAGS_RE.match(args[i]):
            i += 1
        if i + 1 < len(args) and args[i] == "-m":
            name, args = args[i + 1], args[i + 2:]
        else:
            return []
    elif name == "uv" and args[:1] in (["venv"], ["pip"]):
        if args[0] == "venv":
            ops, _ = _operands(args[1:], UV_VENV_VALUED)
            return [((ops[0] if ops else ".venv"), "venv", None)]
        name, args = "pip", args[1:]
    elif name == "git":
        if args[:1] != ["clone"]:
            return []
        ops, opts = _operands(args[1:], GIT_CLONE_VALUED)
        if any(k in opts for k in ("--separate-git-dir", "--bare", "--mirror")) or not ops or len(ops) > 2:
            return []
        d = ops[1] if len(ops) == 2 else _clone_dir(ops[0])
        return [(d, "clone", None)] if d else []
    if name == "mkdir":
        ops, _ = _operands(args, {"-m", "--mode", "--context"})
        return [(o, "mkdir", None) for o in ops]
    if name == "venv" and py:
        ops, _ = _operands(args, {"--prompt"})
        return [(o, "venv", None) for o in ops]
    if name == "virtualenv":
        ops, _ = _operands(args, VIRTUALENV_VALUED)
        return [(ops[0], "venv", None)] if len(ops) == 1 else []
    if name in ("pip", "pip3") or (name.startswith("pip3.") and name[5:].isdigit()):
        if args[:1] != ["install"]:
            return []
        _, opts = _operands(args[1:], {"-t", "--target", "-r", "--requirement", "-c", "--constraint",
                                       "-i", "--index-url", "--extra-index-url", "-f", "--find-links",
                                       "-e", "--editable", "--prefix", "--root", "--python"})
        t = opts.get("--target") or opts.get("-t")
        return [(t, "pip", None)] if isinstance(t, str) else []
    if name in ("huggingface-cli", "hf"):
        if args[:1] != ["download"]:
            return []
        _, opts = _operands(args[1:], {"--local-dir", "--cache-dir", "--revision", "--repo-type", "--token",
                                       "--include", "--exclude", "--max-workers"})
        t = opts.get("--local-dir")
        return [(t, "download", None)] if isinstance(t, str) else []
    if name == "curl":
        return [(w, "download", base) for w, base in _curl(args)]
    if name == "wget":
        _, opts = _operands(args, {"-O", "--output-document", "-P", "--directory-prefix", "-o",
                                   "--output-file", "-a", "--append-output", "-i", "--input-file",
                                   "-U", "--user-agent", "--header", "-e", "--execute", "-t", "--tries",
                                   "-T", "--timeout", "-w", "--wait"})
        out = []
        for k in ("-O", "--output-document"):
            if isinstance(opts.get(k), str):
                out.append((opts[k], "download", None))
        for k in ("-P", "--directory-prefix"):
            if isinstance(opts.get(k), str):
                out.append((opts[k], "download", None))
        return out
    if name == "tar":
        first = next((a for a in args if a), "")
        extract = any(a in ("--extract", "--get") for a in args) or \
            any(re.match(r"^-[A-Za-z]*x", a) and not a.startswith("--") for a in args) or \
            (not first.startswith("-") and "x" in first)
        if not extract:
            return []
        out = []
        for i, a in enumerate(args):
            if a in ("-C", "--directory") and i + 1 < len(args):
                out.append((args[i + 1], "extract", None))
            elif a.startswith("--directory="):
                out.append((a.split("=", 1)[1], "extract", None))
        return out
    if name == "unzip":
        for i, a in enumerate(args):
            if a == "-d" and i + 1 < len(args):
                return [(args[i + 1], "extract", None)]
            if a.startswith("-d") and len(a) > 2:
                return [(a[2:], "extract", None)]
        return []
    if name in ("7z", "7za", "7zz", "7zr"):
        if args[:1] not in (["x"], ["e"]):
            return []
        return [(a[2:], "extract", None) for a in args[1:] if a.startswith("-o") and len(a) > 2]
    if name == "cmake":
        _, opts = _operands(args, {"-B", "-S", "-G", "-T", "-A", "-C", "-D", "-U", "-P"})
        t = opts.get("-B")
        return [(t, "build", None)] if isinstance(t, str) else []
    return []


def creation_targets(command, cwd=None):
    """Sorted [(path, kind)] of what the command's well-known creating commands make (#252): mkdir
    dirs, git clone dirs, curl -o / -O and wget -O / -P downloads, python -m venv / virtualenv /
    uv venv dirs, pip install --target dirs, huggingface-cli download --local-dir dirs, tar -x -C /
    unzip -d / 7z x -o dirs and cmake -B dirs. kind: mkdir, clone, download, venv, pip, extract,
    build. Literal paths only: absolute, or relative to the dir the command runs in (cwd_plan: the
    call's cwd, or the dir of the literal cd steps before it in a plain top-level chain, #267); a
    word with a variable, glob, brace or ~ never counts. Commands inside bash -c strings and
    scripts are not seen."""
    if not isinstance(command, str) or not command:
        return []
    cmds = _commands(command)
    plan = cwd_plan(cmds, cwd)
    found = set()
    for cmd, (here, after_cd) in zip(cmds, plan):
        try:
            made = _creations_of(cmd.words, here, False)
        except Exception:  # noqa: BLE001 - an odd argument list is no creation
            continue
        for word, kind, base in made:
            if base is not None:
                b = _resolve(base, here, False, after_cd)
                p = _resolve(os.path.join(b, word), here, False, after_cd) if b else None
            else:
                p = _resolve(word, here, False, after_cd)
            if p:
                found.add((p, kind))
    return sorted(found)


# #267: words at command position that open or close a compound command (if, loops, case, a brace
# group, a negation); a cd inside one may run conditionally or not at all
COMPOUND_WORDS = {"if", "then", "elif", "else", "fi", "while", "until", "do", "done", "for", "case",
                  "esac", "select", "function", "coproc", "{", "}", "!", "time", "in"}
# #267: separators after which the previous cd has surely run in this shell (or the rest is skipped)
CHAIN_SEPS = (None, "&&", ";", "\n")


def _moves_dir(words):
    """True when the simple command may change the shell's directory (cd, pushd, popd, env -C,
    sudo -D)."""
    g = _guard()
    return _changes_dir(words) or g.basename((g.strip_prefix(words) or [""])[0]) == "popd"


def _cd_step(words, here):
    """#267: the dir a plain literal `cd <dir>` leads to from here, else None (another form: a
    variable, cd -, bare cd, ~, an option other than -L, a wrapper or assignment in front)."""
    if not words or words[0] != "cd":
        return None
    args = [a for a in words[1:] if a not in ("-L", "--")]
    if len(args) != 1:
        return None
    arg = args[0]
    if not arg or arg == "-" or arg.startswith(("-", "~")) or any(c in UNSAFE_CHARS for c in arg) \
            or "\n" in arg or "\0" in arg:
        return None
    p = os.path.normpath(arg if arg.startswith("/") else os.path.join(here, arg))
    return p if os.path.isabs(p) else None


def cwd_plan(cmds, cwd):
    """#267: [(dir, after_cd)] per parsed simple command: the dir its relative literal paths resolve
    against, or (None, False) when that is not known. Without any cd / pushd / popd / env -C /
    sudo -D in the command every command gets the call's cwd (the #252 rule). With one, only the
    top-level commands of a plain chain get a dir: the call's cwd, moved by each literal `cd <dir>`
    before them, as long as every separator so far is &&, ; or a newline. From the first other
    form on (||, a pipe, &, a compound word like if / { / !, a non-literal cd, pushd / popd, a cd
    behind a wrapper) no later command gets one; a cd inside $(...) or a subshell leaves none at
    all. A cd reached through && (`test -d x && cd x`) may have been skipped, so no command after
    a later ; or newline gets one. Commands inside $(...) and subshells never get one when the
    command changes its dir."""
    base = cwd if isinstance(cwd, str) and os.path.isabs(cwd) else None
    moves = [_moves_dir(c.words) for c in cmds]
    if not any(moves):
        return [(base, False)] * len(cmds)
    none = (None, False)
    if any(m and getattr(c, "level", 1) != 0 for c, m in zip(cmds, moves)):
        return [none] * len(cmds)
    out, here, after, cond = [], base, False, False
    for c, m in zip(cmds, moves):
        if getattr(c, "level", 1) != 0:
            out.append(none)
            continue
        sep = getattr(c, "sep", "|")
        if here is not None and (sep not in CHAIN_SEPS or (c.words and c.words[0] in COMPOUND_WORDS)
                                 or (cond and sep in (";", "\n"))):
            here = None
        if m and here is not None:
            # a plain cd creates nothing itself; env -C / sudo -D / pushd / popd run elsewhere
            out.append(none)
            here, after = _cd_step(c.words, here), True
            cond = cond or sep == "&&"
            continue
        out.append((here, after) if here is not None else none)
    return out


# #252: utilities that create no file of their own (output only through redirects, which are
# checked separately). sed, awk, sort, uniq, find, xargs, git, source and the like are missing on
# purpose: they can write files or run other programs.
NO_CREATE_CMDS = {"echo", "printf", "cat", "ls", "grep", "egrep", "fgrep", "head", "tail", "wc",
                  "cut", "tr", "true", "false", ":", "test", "[", "[[", "sleep", "stat", "du", "df",
                  "pwd", "basename", "dirname", "realpath", "readlink", "which", "type", "whoami", "id",
                  "uname", "date", "nproc", "md5sum", "sha1sum", "sha256sum", "diff", "cmp",
                  "export", "unset", "set", "exit", "cd", "pushd", "popd"}


# #252 re-audit: env / sudo options that leave the command as plain as without the wrapper; any
# other (env -C / -S, sudo -D / -s / -i, ...) changes the dir or runs a string as a command
WRAPPER_PLAIN_OPTS = {"env": {"-i", "-u", "-0", "--ignore-environment", "--null"},
                      "sudo": {"-u", "-g", "-n", "-E", "-H", "-k", "-P", "--non-interactive"}}
# curl / wget options that write a file the creation parser does not name
CURL_EXTRA_WRITES = {"--dump-header", "--cookie-jar", "--trace", "--trace-ascii", "--stderr",
                     "--etag-save", "--hsts", "--alt-svc", "--libcurl", "--config",
                     "--remote-name", "--remote-name-all", "--remote-header-name"}
WGET_EXTRA_WRITES = {"-o", "--output-file", "-a", "--append-output", "-e", "--execute", "--config",
                     "--save-cookies", "--save-headers", "--warc-file", "-r", "--recursive", "-m",
                     "--mirror", "-x", "--force-directories"}
# tar options that run a program or extract outside the -C dir
TAR_RUNS = ("--to-command", "--use-compress-program", "--absolute-names", "--info-script",
            "--new-volume-script", "--checkpoint-action", "-I", "-P", "-F")


def _wrapper_opts(words):
    """[(wrapper, option)] of the env / sudo wrappers in front of the command word."""
    g = _guard()
    head = words[:len(words) - len(g.strip_prefix(words))]
    out, cur = [], None
    for w in head:
        b = g.basename(w)
        if b in g.WRAPPERS:
            cur = b if b in WRAPPER_PLAIN_OPTS else None
        elif cur and w.startswith("-") and len(w) > 1:
            out.append((cur, w))
    return out


def _changes_dir(words):
    """True when the simple command is cd / pushd or runs under env -C / sudo -D (--chdir)."""
    g = _guard()
    if g.basename((g.strip_prefix(words) or [""])[0]) in ("cd", "pushd"):
        return True
    for wrapper, opt in _wrapper_opts(words):
        letter = "C" if wrapper == "env" else "D"
        if opt.startswith("--chdir") or (not opt.startswith("--") and letter in opt[1:]):
            return True
    return False


def _hidden_code(cmd):
    """True when the simple command holds code the parser does not split out: backticks, a $(...)
    inside ${...}, a substitution in a heredoc body (an unquoted heredoc expands it)."""
    texts = list(cmd.words) + [w for _, w in cmd.redirects] + list(cmd.herestrings)
    for t in texts:
        if "`" in t or ("${" in t and "$(" in t):
            return True
    return any("`" in h or "$(" in h for h in cmd.heredocs)


def _extra_writes(name, args):
    """True when a known creating command also writes or runs something it does not name."""
    if name == "curl":
        remote = outs = False
        for a in args:
            if a.startswith("--"):
                key = a.split("=", 1)[0]
                if key in CURL_EXTRA_WRITES:
                    return True
                outs = outs or key in ("--output", "--output-dir")
            elif a.startswith("-") and len(a) > 1:
                for c in a[1:]:
                    if c in "DcKJ":
                        return True
                    if c == "O":
                        remote = True
                    if c in CURL_VALUED:
                        outs = outs or c == "o"
                        break
        return remote and outs
    if name == "wget":
        for a in args:
            key = a.split("=", 1)[0]
            if key in WGET_EXTRA_WRITES or (re.match(r"^-[A-Za-z]+$", a) and set(a[1:]) & set("oaerxm")):
                return True
        return False
    if name == "git":  # a hook path or template brings its own hooks, which run during the clone
        return any(a == "-c" or a.startswith(("--config", "--template", "-c")) for a in args)
    if name == "tar":
        for a in args:
            if a.startswith("--"):
                if a.split("=", 1)[0] in TAR_RUNS:
                    return True
            elif a.startswith("-") and set(a[1:]) & set("IPF"):
                return True
            elif a is args[0] and set(a) & set("IPF"):
                return True
        return False
    return False


def _simple_known(cmd, cwd, has_cd_):
    """True when this simple command creates nothing beyond literal targets the ledger names."""
    g = _guard()
    if _hidden_code(cmd):
        return False
    for wrapper, opt in _wrapper_opts(cmd.words):
        if opt.split("=", 1)[0] not in WRAPPER_PLAIN_OPTS[wrapper]:
            return False  # env -C / -S, sudo -D / -s / -i ...: another dir or a command string
    for op, word in cmd.redirects:
        if "<" in op and ">" not in op:
            continue
        if op.endswith("&") and (word.isdigit() or word == "-"):
            continue
        if not literal_path(word):
            return False  # a relative or variable redirect target: not named
    words = g.strip_prefix(cmd.words)
    if not words:
        return len(_wrapper_opts(cmd.words)) == 0 and not any(
            g.basename(w) in g.WRAPPERS for w in cmd.words)  # a bare wrapper (sudo -s) is not known
    name, args = g.basename(words[0]), words[1:]
    if name in NO_CREATE_CMDS:
        return True
    made = _creations_of(cmd.words, cwd, has_cd_)
    if made:
        if any(kind in ("pip", "build") for _, kind, _ in made):
            return False  # pip builds and cmake configure run the project's own code
        if _extra_writes(name, args):
            return False
        for word, _, base in made:
            if base is not None:
                b = _resolve(base, cwd, has_cd_)
                if not b or not _resolve(os.path.join(b, word), cwd, has_cd_):
                    return False
            elif not _resolve(word, cwd, has_cd_):
                return False
        return True
    if name == "tee":
        ops, _ = _operands(args, set())
        return all(literal_path(a) for a in ops)
    if name in ("cp", "install"):
        dest = _copy_dest(name, args)
        return dest is not None and literal_path(dest) is not None
    if name == "mv" or (name == "git" and args[:1] == ["mv"]):
        parsed = _mv_operands(args[1:] if name == "git" else args, name == "git")
        return parsed is not None and _resolve(parsed[1], cwd, has_cd_) is not None
    if name == "dd":
        outs = [a[3:] for a in args if a.startswith("of=")]
        return all(literal_path(o) for o in outs)
    return False


def fully_known(command, cwd=None):
    """True when every simple command of the command (substitutions included) is understood (#252):
    a well-known creating form or cp / mv / install / tee / dd with literal targets, or a utility
    that creates nothing (NO_CREATE_CMDS); every file redirect has a literal absolute target. Then
    the ledger's named targets are the whole set of paths the call can create. Anything else (a
    script, a build tool, bash -c, python, an unparsable command) is not fully known."""
    if not isinstance(command, str) or not command:
        return False
    cmds = _commands(command)
    if not cmds:
        return False
    has_cd_ = any(_changes_dir(c.words) for c in cmds)
    try:
        return all(_simple_known(c, cwd, has_cd_) for c in cmds)
    except Exception:  # noqa: BLE001 - an odd argument list is not understood
        return False


def has_cd(command):
    """True when the command changes its directory (cd / pushd) or cannot be parsed."""
    if not isinstance(command, str) or not command:
        return False
    cmds = _commands(command)
    if not cmds:
        return True
    return any(_changes_dir(c.words) for c in cmds)


def cd_dirs(command, cwd=None):
    """The literal directories the command changes into (cd / pushd; bare cd = $HOME), resolved
    like creation targets (relative ones against cwd and the previous cd); None when one of them is
    not literal (a variable, cd -, ~user) or the command cannot be parsed (#252: the other session's
    call may then have worked anywhere)."""
    if not isinstance(command, str) or not command:
        return []
    cmds = _commands(command)
    if not cmds:
        return None
    g = _guard()
    out, here = [], cwd
    for c in cmds:
        words = g.strip_prefix(c.words)
        if not words or g.basename(words[0]) not in ("cd", "pushd"):
            if _changes_dir(c.words):
                return None  # env -C / sudo -D: the dir is not followed here, it may be anywhere
            continue
        args = [a for a in words[1:] if a not in ("-L", "-P", "--")]
        if not args:
            target = os.path.expanduser("~")
        elif args[0].startswith("~/") or args[0] == "~":
            target = os.path.expanduser(args[0])
        else:
            target = _resolve(args[0], here, False)
        if not target:
            return None
        out.append(os.path.normpath(target))
        here = out[-1]
    return out


def uses_mktemp(command):
    """True when the command calls mktemp (its output is unknown before the call)."""
    return isinstance(command, str) and re.search(r"(^|[^A-Za-z0-9_.-])mktemp\b", command) is not None
