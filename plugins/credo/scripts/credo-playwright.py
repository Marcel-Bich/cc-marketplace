#!/usr/bin/env python3
"""credo-playwright - one browser per session, a RAM check before a new one starts.

Without settings every session started in the same folder shares one Playwright browser
profile, and a profile allows one browser: an idle session locks out all others ("Browser
is already in use"). `enable` gives each session its own in-memory profile and closes an
idle browser after 10 minutes. Work that needs saved logins uses a second, optional MCP
server ("playwright-login") with one fixed profile; one session at a time can hold it.

Usage:
  credo-playwright.py status        key=value lines: isolated, idle_timeout, login_server,
                                    login_profile, login_holder, restart_needed, and one
                                    browser= line per open Playwright browser
                                    ("shared-profile": its server does not isolate)
  credo-playwright.py enable        back up settings.json of the active profile, then set
                                    PLAYWRIGHT_MCP_ISOLATED=true and
                                    PLAYWRIGHT_MCP_IDLE_TIMEOUT=600000 in its "env" object
                                    (a value that is already set stays). After a user yes only.
  credo-playwright.py login-add     register the server "playwright-login" for this profile
                                    (claude mcp add, scope user). After a user yes only.
  credo-playwright.py hook          PreToolUse hook (stdin JSON) for Playwright browser tools

The hook only acts when the call would start a new browser. A session whose browser is
already open is never held up, and browser_close always passes. Otherwise:
  - playwright-login and the profile is held by another session -> deny, names the holder
  - RAM at resources.max_ram_percent or more (credo-resource-check.sh, on WSL also the
    Windows host) -> deny, names the free RAM and the sessions with an open browser
The RAM check needs a Playwright server process of the own session that starts its browser
itself. Without one (HTTP server, --cdp-endpoint, --endpoint, --extension, --config, unknown
start command) nobody can tell whether a browser is open, and the call passes. So does
everything unexpected (no process list, own session not found, check failed).

Env: CREDO_BROWSER_GATE=off switches the hook off. Tests: CREDO_PLAYWRIGHT_PS (file with
"pid ppid rss_kb elapsed_s args" lines instead of ps), CREDO_PLAYWRIGHT_PID (start pid),
CREDO_PLAYWRIGHT_LOGIN_DIR, CREDO_PLAYWRIGHT_RESOURCES (JSON instead of the RAM check).

Exit codes: 0 ok, 1 bad arguments, 2 nothing changed (settings.json or claude not usable).
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

WANTED = {"PLAYWRIGHT_MCP_ISOLATED": "true", "PLAYWRIGHT_MCP_IDLE_TIMEOUT": "600000"}
LOGIN = "playwright-login"
# not ".cache/ms-playwright-mcp/...", which stands in the arguments of a browser
SERVER_RE = re.compile(r"(?<![\w-])playwright-mcp(?![\w-])|@playwright[/\\]mcp(?![\w-])")
# a shell or search command that only names the package is no server
NO_SERVER_RE = re.compile(r"^[\"']?(\S*[/\\])?((ba|z|da|k|fi)?sh|cmd|powershell|pwsh|[efu]?grep|rg)(\.exe)?[\"']?\s", re.I)
REMOTE_RE = re.compile(r"\s--(cdp-endpoint|endpoint|extension|config)\b")
OWN_PROFILE_RE = re.compile(r"\s--(isolated|user-data-dir)\b")
REMOTE_ENV = ("PLAYWRIGHT_MCP_CDP_ENDPOINT", "PLAYWRIGHT_MCP_EXTENSION", "PLAYWRIGHT_MCP_CONFIG")
# the default profile, one per start folder; an isolated browser uses a temp dir instead
SHARED_RE = re.compile(r"ms-playwright-mcp[/\\]mcp-")
BROWSER_RE = re.compile(r"chrom|msedge|firefox|camoufox|webkit|minibrowser|pw_run", re.I)


def profile_dir():
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")


def login_dir():
    base = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    return os.environ.get("CREDO_PLAYWRIGHT_LOGIN_DIR") or os.path.join(base, "credo", LOGIN)


def enabled_marker():
    return os.path.join(profile_dir(), "credo", "playwright-enabled")


# --- processes ----------------------------------------------------------------------------
def processes():
    """{pid: (ppid, rss_kb, elapsed_s, args)}; {} when the list cannot be read."""
    fake = os.environ.get("CREDO_PLAYWRIGHT_PS")
    if os.name == "nt" and not fake:
        import credo_platform
        out = {}
        for pid, (ppid, exe) in (credo_platform.proc_table() or {}).items():
            known = re.match(r"node|chrome|chromium|msedge|firefox|webkit|headless", exe, re.I)
            out[pid] = (ppid, 0, 0, " ".join(credo_platform.proc_cmdline(pid)) if known else exe)
        return out
    if fake:
        with open(fake, encoding="utf-8") as f:
            text = f.read()
    else:
        # etime (not etimes) also exists on macOS
        text = subprocess.run(["ps", "-axo", "pid=,ppid=,rss=,etime=,args="], capture_output=True,
                              text=True, errors="replace", timeout=5).stdout
    out = {}
    for line in text.splitlines():
        p = line.split(None, 4)
        if len(p) == 5 and p[0].isdigit() and p[1].isdigit():
            out[int(p[0])] = (int(p[1]), int(p[2]) if p[2].isdigit() else 0, elapsed(p[3]), p[4])
    return out


def elapsed(text):
    """ps etime "[[dd-]hh:]mm:ss" (or plain seconds) -> seconds."""
    days, _, rest = text.rpartition("-")
    try:
        total = 0
        for part in rest.split(":"):
            total = total * 60 + int(part)
        return total + int(days or 0) * 86400
    except ValueError:
        return 0


def sessions():
    """{pid of a Claude Code process: session name}, from every profile's sessions/ dir."""
    import credo_profiles
    out = {}
    for d in credo_profiles.sessions_dirs():
        try:
            names = os.listdir(d)
        except OSError:
            continue
        for n in names:
            if not re.fullmatch(r"\d+\.json", n):
                continue
            try:
                with open(os.path.join(d, n), encoding="utf-8") as f:
                    s = json.load(f)
                out[int(n[:-5])] = s.get("name") or str(s.get("sessionId", ""))[:8] or n[:-5]
            except (OSError, ValueError, AttributeError):
                continue
    return out


def session_of(pid, procs, sess):
    """Pid of the Claude Code session the process belongs to, 0 when there is none."""
    seen = set()
    while pid in procs and pid not in seen:
        if pid in sess:
            return pid
        seen.add(pid)
        pid = procs[pid][0]
    return 0


def servers(procs, sess):
    """[{session, name, login, remote, open, rss_mb, minutes, shared, age, own_profile}] for every Playwright MCP server.
    A server started through npx shows up as npm, sh and node: the innermost one counts."""
    kids = {}
    for pid, row in procs.items():
        kids.setdefault(row[0], []).append(pid)

    def rss(pid):
        return procs[pid][1] + sum(rss(k) for k in kids.get(pid, []))

    def below_of(pid):
        found, todo = [], list(kids.get(pid, []))
        while todo:
            k = todo.pop(0)
            if k != pid and k not in found:
                found.append(k)
                todo += kids.get(k, [])
        return found

    def is_server(args):
        return SERVER_RE.search(args) and not NO_SERVER_RE.match(args)

    out = []
    for pid, (_, _, _, args) in procs.items():
        if not is_server(args):
            continue
        below = below_of(pid)
        if any(is_server(procs[k][3]) for k in below):
            continue
        own = session_of(pid, procs, sess)
        browser = next((k for k in below if BROWSER_RE.search(procs[k][3])), 0)
        out.append({"session": own, "name": sess.get(own, "unknown session"),
                    "login": login_dir() in args, "remote": bool(REMOTE_RE.search(args)),
                    "open": bool(browser), "rss_mb": rss(browser) // 1024 if browser else 0,
                    "minutes": procs[browser][2] // 60 if browser else 0,
                    "shared": bool(browser and SHARED_RE.search(procs[browser][3])), "age": procs[pid][2],
                    "own_profile": bool(OWN_PROFILE_RE.search(args))})
    return out


def describe(b):
    size = ", %d MB" % b["rss_mb"] if b["rss_mb"] else ""
    return "%s (open for %d min%s)" % (b["name"], b["minutes"], size)


# --- hook ---------------------------------------------------------------------------------
def resources():
    fake = os.environ.get("CREDO_PLAYWRIGHT_RESOURCES")
    if fake:
        return json.loads(fake)
    r = subprocess.run([os.path.join(HERE, "credo-resource-check.sh"), "--json"],
                       capture_output=True, text=True, timeout=20)
    return json.loads(r.stdout)


def deny(reason):
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse", "permissionDecision": "deny",
        "permissionDecisionReason": "[credo-browser] " + reason}}))


def hook():
    if os.environ.get("CREDO_BROWSER_GATE", "").lower() in ("off", "0", "false"):
        return
    tool = str(json.load(sys.stdin).get("tool_name") or "")
    m = re.fullmatch(r"mcp__(.*playwright.*)__(browser_\w+)", tool)
    if not m or m.group(2) in ("browser_close", "browser_install"):
        return
    login = LOGIN in m.group(1)
    procs, sess = processes(), sessions()
    own = session_of(int(os.environ.get("CREDO_PLAYWRIGHT_PID") or os.getpid()), procs, sess)
    if not own:
        return
    all_servers = servers(procs, sess)
    mine = [s for s in all_servers if s["session"] == own and s["login"] == login]
    if any(s["open"] for s in mine):
        return
    if login:
        holder = next((s for s in all_servers if s["login"] and s["open"]), None)
        if holder:
            deny("The login browser profile is in use by session %s. Only one session at a time can "
                 "use %s. Ask that session to call browser_close when it is done, or use the normal "
                 "playwright server when no saved login is needed." % (holder["name"], LOGIN))
            return
    if not mine or any(s["remote"] for s in mine) or any(os.environ.get(k) for k in REMOTE_ENV):
        return
    res = resources()
    limit = float(res.get("max_ram_percent") or 80)
    used = [float(v) for v in (res.get("ram_used_percent"), res.get("host_ram_used_percent")) if v is not None]
    if not used or max(used) < limit:
        return
    others = [describe(s) for s in all_servers if s["open"]]
    deny("RAM is short: %.0f%% used, %.0f%% free, new browsers start only below %.0f%% used. No new "
         "browser was started. %s Do other work first and try again later; never poll in a loop."
         % (max(used), 100 - max(used), limit,
            "Open Playwright browsers: %s. An idle one can be freed with browser_close in its session."
            % "; ".join(others) if others else "No other Playwright browser is open."))


# --- status and setup -----------------------------------------------------------------------
def settings_env(path):
    try:
        with open(path, encoding="utf-8") as f:
            env = json.load(f).get("env")
        return env if isinstance(env, dict) else {}
    except (OSError, ValueError, AttributeError):
        return {}


def has_login_server():
    # Claude Code keeps user-scope MCP servers in .claude.json: next to ~/.claude, inside any
    # other profile dir.
    d = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~")
    try:
        with open(os.path.join(d, ".claude.json"), encoding="utf-8") as f:
            return LOGIN in (json.load(f).get("mcpServers") or {})
    except (OSError, ValueError, AttributeError):
        return False


def restart_needed(procs, sess, found):
    """The env of this session is no proof: Claude Code takes over a settings change at once,
    a server that is already running keeps its old values. "unknown" when nobody can tell how old
    the setting or the server is (set by hand, or no process age on native Windows)."""
    if os.environ.get("PLAYWRIGHT_MCP_ISOLATED") != "true":
        return "yes"
    own = session_of(int(os.environ.get("CREDO_PLAYWRIGHT_PID") or os.getpid()), procs, sess)
    mine = [s for s in found if own and s["session"] == own and not s["login"] and not s["remote"]
            and not s["own_profile"]]
    try:
        since = time.time() - os.path.getmtime(enabled_marker())
    except OSError:
        since = None
    if any(s["shared"] or (since is not None and s["age"] > since) for s in mine):
        return "yes"
    return "unknown" if any(since is None or os.name == "nt" for s in mine if not s["open"]) else "no"


def status():
    env = settings_env(os.path.join(profile_dir(), "settings.json"))
    isolated = str(env.get("PLAYWRIGHT_MCP_ISOLATED", "")).lower() == "true"
    procs, sess = processes(), sessions()
    found = servers(procs, sess)
    opened = [s for s in found if s["open"]]
    print("isolated=%s" % ("on" if isolated else "off"))
    print("idle_timeout=%s" % env.get("PLAYWRIGHT_MCP_IDLE_TIMEOUT", ""))
    print("restart_needed=%s" % (restart_needed(procs, sess, found) if isolated else "no"))
    print("login_server=%s" % ("on" if has_login_server() else "off"))
    print("login_profile=%s" % login_dir())
    print("login_holder=%s" % next((b["name"] for b in opened if b["login"]), ""))
    for b in opened:
        print("browser=%s%s%s" % (describe(b), " login" if b["login"] else "", " shared-profile" if b["shared"] else ""))
    return 0


def fail(text):
    print("credo-playwright: %s; nothing changed" % text, file=sys.stderr)
    return 2


def enable():
    path = os.path.join(profile_dir(), "settings.json")
    real = os.path.realpath(path)
    data = {}
    if os.path.exists(real):
        try:
            with open(real, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError) as e:
            return fail("%s is not readable JSON (%s)" % (path, e))
    if not isinstance(data, dict) or not isinstance(data.get("env", {}), dict):
        return fail("%s or its \"env\" is not a JSON object" % path)
    env = data.setdefault("env", {})
    for k, v in WANTED.items():
        if k in env and env[k] != v:
            print("kept %s=%s (already set)" % (k, env[k]))
    missing = {k: v for k, v in WANTED.items() if k not in env}
    if not missing:
        print("already set in %s" % path)
        return 0
    env.update(missing)
    tmp = backup = ""
    try:
        os.makedirs(os.path.dirname(real), exist_ok=True)
        if os.path.exists(real):
            stamp = candidate = "%s.credo-bak.%d" % (real, time.time())
            n = 0
            while os.path.exists(candidate):
                n += 1
                candidate = "%s.%d" % (stamp, n)
            shutil.copy2(real, candidate)
            backup = candidate
        fd, tmp = tempfile.mkstemp(prefix=".settings.", dir=os.path.dirname(real))
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
        if backup:
            shutil.copymode(real, tmp)
        os.replace(tmp, real)
    except (OSError, UnicodeError) as e:
        for leftover in (tmp, backup):
            if leftover and os.path.exists(leftover):
                os.unlink(leftover)
        return fail("write failed (%s)" % e)
    try:  # its age tells status which running servers are older than the setting
        os.makedirs(os.path.dirname(enabled_marker()), exist_ok=True)
        with open(enabled_marker(), "w"):
            pass
    except OSError:
        pass
    print("set %s in %s" % (", ".join("%s=%s" % kv for kv in missing.items()), path))
    if backup:
        print("backup=%s" % backup)
    print("Restart Claude Code sessions to apply it (running ones keep their old browser server, a plugin reload does not renew it).")
    return 0


def login_add():
    if has_login_server():
        print("%s is already registered" % LOGIN)
        return 0
    claude = shutil.which("claude")
    if not claude:
        return fail("the claude command was not found")
    os.makedirs(login_dir(), mode=0o700, exist_ok=True)
    npx = ["cmd", "/c", "npx"] if os.name == "nt" else ["npx"]
    # Own env values: without them the server inherits "isolated" and refuses the fixed profile.
    cmd = [claude, "mcp", "add", "-s", "user", LOGIN, "-e", "PLAYWRIGHT_MCP_ISOLATED=false",
           "-e", "PLAYWRIGHT_MCP_IDLE_TIMEOUT=0", "--", *npx, "@playwright/mcp@latest",
           "--user-data-dir", login_dir()]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.SubprocessError) as e:
        return fail("claude mcp add did not finish (%s)" % e)
    if r.returncode:
        return fail("claude mcp add failed (%s)" % (r.stderr or r.stdout).strip()[:300])
    print("registered %s with the profile %s" % (LOGIN, login_dir()))
    print("Restart Claude Code sessions that need it.")
    return 0


def main(argv):
    if argv == ["hook"]:
        try:
            hook()
        except Exception:  # a guard must never break a tool call because of its own error
            pass
        return 0
    cmds = {"status": status, "enable": enable, "login-add": login_add}
    if len(argv) != 1 or argv[0] not in cmds:
        print("usage: credo-playwright.py {status|enable|login-add|hook}", file=sys.stderr)
        return 1
    return cmds[argv[0]]()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
