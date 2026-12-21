#!/usr/bin/env python3
"""credo-voice-call.py - start, end, mute or unmute a Claude Code voice call in a session by
typing `/voice call`, `/voice hangup`, `/voice mute` or `/voice unmute` into that session's
own tmux pane (Claude Code: /voice [hold|tap|off|call|hangup|mute|unmute]).

Only on the owner's order: every typing action needs --owner-order. An agent never starts a
call on its own initiative (item #295); it runs this when the owner asks for it (dictated
"start a call" / "ruf mich an", "hang up" / "leg auf", the /credo:call command, or a peer
message that relays the owner's order).

Subcommands
-----------
  status (default) read-only: the target pane and whether a call runs there (the call row
         in the footer, credo_pane_guard.call_state). Nothing is typed.
  call | hangup | mute | unmute --owner-order [--session NAME] [--foreground]
         [--delay S] [--timeout S]
         Without --owner-order: exit 3, nothing started. Then the target is resolved and the
         call state read: `call` while a call already runs, or hangup / mute / unmute while
         none runs, is reported and nothing is typed (exit 0 for call, 1 otherwise).
         Otherwise a fully detached worker is spawned (the session must END ITS TURN so its
         pane gets idle); --foreground runs the worker in this process instead (for a pane
         of ANOTHER session, or tests).
  cancel  stop the pending worker of this target.

Target - by default the OWN pane of this Claude process (the nearest Claude Code ancestor,
its TMUX / TMUX_PANE, pane ownership verified as credo-self-reload.py does). --session NAME
(or a session id) types into another live session of this user instead: the session registry
resolves it (credo_session_registry, as credo-owner-type.py does), and the pane must still
belong to that session on every probe.

Worker - credo_pane_wake.typing_turn: waits until the pane is idle with an empty input field
and no dialog (a running call does NOT hold this tool off: plan["call_ok"]), takes the #293
pane typing lock, types the command literally, checks it, presses Enter, then polls the pane
for the command's result line ("Started a call with Claude.", "Ended the call.", "Muted the
microphone.", "Unmuted the microphone.", or one of Claude Code's error lines) for up to
CREDO_VOICE_CALL_RESULT_WAIT seconds (default 20). The marker records "done" (with the result line),
"unconfirmed" (no result line seen), "skipped" (the call state changed while the worker
waited, so the command no longer made sense; nothing typed) or "failed: ..." (nothing typed,
not submitted, or Claude Code's error line; one ntfy push).

Other writers - while a call runs, the reminder, the "." wake, self-reload, self-compact and
self-restart hold off (credo_pane_guard.assess block_on_call): the call row in the footer
makes the pane "not safe" for them, so typed text never lands in a running call.

Files (per target session id) in <configdir>/credo/: voice-call-<sid>.json (marker),
voice-call-<sid>.log, voice-call-plan-<sid>.json.

Env overrides (tests): CREDO_VOICE_CALL_SESSION_ID, CREDO_VOICE_CALL_TARGET_PID,
CREDO_VOICE_CALL_NTFY_URL ("off" or a URL), CREDO_VOICE_CALL_POLL, _RECHECK, _KEY_PAUSE,
_CONFIRM_WAIT, _RESULT_WAIT.

Python 3 stdlib only.
"""

import argparse
import datetime
import importlib.util
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time

SCRIPT_PATH = os.path.abspath(__file__)
SCRIPT_DIR = os.path.dirname(SCRIPT_PATH)
sys.path.insert(0, SCRIPT_DIR)
import credo_pane_guard as guard  # noqa: E402
import credo_pane_wake as wk  # noqa: E402


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(SCRIPT_DIR, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


csr = _load("credo_self_restart", "credo-self-restart.py")

EXIT_GUARD = 3
ACTIONS = ("call", "hangup", "mute", "unmute")
PANE_RE = re.compile(r"%[0-9]+")
ENV_KEYS = ("CLAUDE_CONFIG_DIR", "TMUX", "TMUX_PANE")
PREFIX = "CREDO_VOICE_CALL"

# Result lines of /voice <action> (Claude Code 2.1.353). OK lines first; any other line
# naming the call or the microphone after the echo counts as the (error) result.
RESULT_OK = {
    "call": ("Started a call with Claude",),
    "hangup": ("Ended the call",),
    "mute": ("Muted the microphone",),
    "unmute": ("Unmuted the microphone", "Unmuted, but the microphone"),
}
RESULT_ANY_RE = re.compile(
    r"\b(call|calls|microphone|speaker|voice mode|voice service|on a call|/voice|/login)\b", re.I)


def now_iso():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def log(msg):
    sys.stderr.write("[credo-voice-call %s] %s\n" % (now_iso(), msg))
    sys.stderr.flush()


def command_of(action):
    return "/voice %s" % action


# --- pure ------------------------------------------------------------------------

def _echo_rows(text, action):
    """(plain transcript rows above the input box, indices of the echo rows of the command)."""
    cmd = command_of(action)
    lines = (text or "").split("\n")
    box = guard.find_input_box(lines)
    plain = [guard.strip_ansi(l).strip() for l in (lines[:box[0]] if box else lines)]
    return plain, [i for i, l in enumerate(plain) if l.lstrip("❯> ").strip() == cmd]


def echo_count(text, action):
    """How many echo rows of `/voice <action>` a capture shows (the baseline before typing)."""
    return len(_echo_rows(text, action)[1])


def result_of(text, action, before=0):
    """(ok, line) of the result line of `/voice <action>` in a capture: the first non-empty
    transcript row below the last echo of the command (above the input box). ok True when it
    is the success line, False for another call / microphone line (an error), (None, None)
    when no result row is shown yet. `before` is the echo count seen before typing: only a
    capture with more echo rows counts, so the result of an earlier identical command still
    on screen is never taken for the new one (if the old echo scrolled away meanwhile, the
    run ends unconfirmed, never wrongly done)."""
    plain, echo = _echo_rows(text, action)
    if len(echo) <= before:
        return None, None
    for row in plain[echo[-1] + 1:]:
        body = row.lstrip("⎿ ").strip()
        if not body:
            continue
        if any(body.startswith(ok) for ok in RESULT_OK[action]):
            return True, body
        if RESULT_ANY_RE.search(body):
            return False, body
    return None, None


def precheck(state, action):
    """None when typing `/voice <action>` makes sense in this call state, else (exit code,
    message). state as credo_pane_guard.call_state."""
    if action == "call" and state["active"]:
        return 0, "already on a call (%s); nothing typed" % state["line"]
    if action != "call" and not state["active"]:
        return 1, "no call runs in that pane; nothing typed"
    if action == "mute" and state["muted"]:
        return 0, "the call is already muted; nothing typed"
    if action == "unmute" and state["active"] and not state["muted"]:
        return 0, "the call is not muted; nothing typed"
    return None


# --- target ------------------------------------------------------------------------

def find_target():
    override = os.environ.get(PREFIX + "_TARGET_PID")
    if override:
        if not override.isdigit():
            return None, PREFIX + "_TARGET_PID is not a pid"
        pids = [int(override)]
    else:
        pids = csr.ancestors(os.getppid())
    for pid in pids:
        if csr.claude_exe_end(csr.read_cmdline(pid), csr.read_exe(pid)) is not None \
                and csr.alive(pid):
            return pid, None
    return None, "no Claude Code process found in the parent chain"


def own_session_id():
    sid = os.environ.get(PREFIX + "_SESSION_ID") or os.environ.get("CLAUDE_CODE_SESSION_ID") or ""
    if not sid:
        return "", "no session id (CLAUDE_CODE_SESSION_ID is not set)"
    if not re.fullmatch(r"[A-Za-z0-9._-]+", sid) or sid in (".", ".."):
        return "", "session id has unexpected characters"
    return sid, None


def _files(config_dir, sid):
    state = os.path.join(config_dir, "credo")
    return {"marker": os.path.join(state, "voice-call-%s.json" % sid),
            "log": os.path.join(state, "voice-call-%s.log" % sid),
            "plan_file": os.path.join(state, "voice-call-plan-%s.json" % sid)}


def gather_own():
    """(plan, errors) for the own pane. Read-only."""
    errors = []
    plan = {"target": "own pane"}
    sid, serr = own_session_id()
    if serr:
        errors.append(serr)
    plan["session_id"] = sid
    cfg = os.environ.get("CLAUDE_CONFIG_DIR")
    pid, err = find_target()
    tenv = {}
    if err:
        errors.append(err)
    else:
        link = csr.daemon_link(pid)
        if link.get("error"):
            errors.append(link["error"])
            err = link["error"]
        owner = link.get("client") or pid
        plan.update(agent_pid=pid, agent_start=csr.proc_start(pid), target_pid=owner,
                    target_start=csr.proc_start(owner))
        tenv = csr.pane_env(pid, link, ENV_KEYS)
        if tenv is None:
            errors.append("cannot read the environment of the Claude process %d" % owner)
            tenv = {}
        else:
            cfg = tenv.get("CLAUDE_CONFIG_DIR") or cfg
    plan["config_dir"] = os.path.abspath(cfg) if cfg else \
        os.path.join(os.path.expanduser("~"), ".claude")
    plan["config_explicit"] = bool(cfg)
    pane = tenv.get("TMUX_PANE") or ""
    if not err:
        if not tenv.get("TMUX") or not pane:
            errors.append("not running inside tmux (the Claude process has no TMUX/TMUX_PANE); "
                          "a voice call can only be typed into a tmux pane - type /voice call "
                          "by hand")
        elif not PANE_RE.fullmatch(pane):
            errors.append("TMUX_PANE %r is not a pane id" % pane)
        elif not shutil.which("tmux"):
            errors.append("tmux is not on PATH")
        else:
            plan["pane"] = pane
            plan["socket"] = guard.socket_from_tmux_env(tenv.get("TMUX"))
            oerr = csr.pane_owner_error(pane, plan["socket"], plan["target_pid"],
                                        plan["target_start"])
            if oerr:
                errors.append(oerr)
    plan.update(_files(plan["config_dir"], sid or "none"))
    return plan, errors


def gather_session(query):
    """(plan, errors) for another live session, resolved by the session registry."""
    import credo_owner_type as ot
    t, problem = ot.resolve(query)
    if problem:
        return {"target": "session %s" % query}, ["session %r: %s" % (query, problem[2])]
    plan = {"target": "session %s" % t["name"], "session_id": t["session_id"],
            "pane": t["pane"], "socket": t["socket"], "target_pid": t["owner_pid"],
            "target_start": t["owner_start"], "agent_pid": t["agent_pid"],
            "agent_start": t["agent_start"], "config_dir": t["profile"],
            "config_explicit": True}
    errors = []
    pp = ot.pane_problem(t)
    if pp:
        errors.append(pp[1])
    plan.update(_files(plan["config_dir"], plan["session_id"]))
    return plan, errors


def gather(args):
    return gather_session(args.session) if args.session else gather_own()


def read_state(plan):
    cap = guard.capture(plan["pane"], plan.get("socket"))
    if cap is None:
        return None
    return guard.call_state(cap)


# --- marker and ntfy -----------------------------------------------------------------

def write_marker(plan, status, extra=None):
    data = {"session_id": plan.get("session_id"), "pane": plan.get("pane"),
            "action": plan.get("action"), "started": plan.get("started"), "status": status,
            "updated": now_iso(), "worker_pid": plan.get("worker_pid")}
    if extra:
        data.update(extra)
    csr.write_json(plan["marker"], data)


def marker_cancelled(plan):
    m = csr.read_marker(plan["marker"])
    return bool(m and m.get("status") == "cancelled" and m.get("started") == plan.get("started"))


def ntfy(title, body, plan):
    csr.ntfy(title, body, plan["config_dir"], plan["config_explicit"],
             override_var=PREFIX + "_NTFY_URL", logger=log)


def is_worker(pid):
    argv = csr.read_cmdline(pid)
    return "_worker" in argv and any(a.endswith("credo-voice-call.py") for a in argv)


def pending_worker(marker):
    m = csr.read_marker(marker)
    if not m or wk.finished(m.get("status")) or str(m.get("status") or "").startswith("done"):
        return None
    pid = m.get("worker_pid")
    if isinstance(pid, int) and csr.alive(pid) and is_worker(pid):
        return pid
    return None


# --- worker ------------------------------------------------------------------------

def wait_result(plan, seconds, before=0):
    end = time.time() + max(0.0, seconds)
    while True:
        if marker_cancelled(plan):
            raise wk.Cancelled()
        ok, line = result_of(guard.capture(plan["pane"], plan.get("socket")), plan["action"],
                             before)
        if ok is not None:
            return ok, line
        if time.time() >= end:
            return None, None
        time.sleep(min(0.3, max(0.0, end - time.time())))


def worker(plan):
    """Type `/voice <action>` into the pane and wait for its result. Returns the exit code."""
    plan["worker_pid"] = os.getpid()
    plan["call_ok"] = True  # this tool types during a call on purpose (hangup, mute, unmute)
    cmd = command_of(plan["action"])
    log("worker started: %s into pane %s (%s)" % (cmd, plan["pane"], plan["target"]))
    pane = wk.Pane(plan, csr.session_owner_check(plan), lambda: marker_cancelled(plan), log,
                   wk.timing(PREFIX),
                   on_blocked=lambda r: ntfy("credo voice call blocked",
                                             wk.blocked_text("the voice call command",
                                                             plan["pane"]), plan))
    try:
        end = time.time() + max(0.0, float(plan.get("delay") or 0))
        while time.time() < end:
            if marker_cancelled(plan):
                raise wk.Cancelled()
            time.sleep(min(0.3, max(0.0, end - time.time())))
        with wk.typing_turn(pane, plan["timeout"]):
            cap = guard.capture(plan["pane"], plan.get("socket"))
            # the call state can change while the worker waited (the owner hung up with
            # ctrl+x h, or started a call by hand): check it again right before typing
            pre = precheck(guard.call_state(cap), plan["action"]) if cap is not None else None
            if pre:
                write_marker(plan, "skipped", {"detail": pre[1]})
                log("skipped: %s" % pre[1])
                return pre[0]
            before = echo_count(cap, plan["action"]) if cap is not None else 0
            with csr.MarkerLock(plan["marker"]):
                if marker_cancelled(plan):
                    raise wk.Cancelled()
                write_marker(plan, "typing %s" % cmd)
            wk.type_and_enter(pane, cmd)
        ok, line = wait_result(plan, wk.env_float(PREFIX + "_RESULT_WAIT", 20.0), before)
        if ok is None:
            write_marker(plan, "unconfirmed", {"detail": "no result line of %s seen" % cmd})
            log("Enter sent, but no result line of %s seen" % cmd)
            return 4
        status = "done" if ok else "failed: claude code"
        write_marker(plan, status, {"result": line})
        log("%s: %s" % (status, line))
        if not ok:
            ntfy("credo voice call failed", "%s for %s: Claude Code answered with an error "
                 "line." % (cmd, plan["target"]), plan)
        return 0 if ok else 1
    except wk.Cancelled:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        log("voice call command cancelled")
        return 0
    except wk.StepFailed as exc:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        write_marker(plan, exc.status, {"detail": exc.detail})
        log("%s: %s" % (exc.status, exc.detail))
        ntfy("credo voice call not sent",
             "%s for %s: %s (%s)." % (cmd, plan["target"], exc.status, exc.detail), plan)
        return 1


def worker_main(plan_file):
    with open(plan_file) as fh:
        plan = json.load(fh)

    def on_term(*_):
        raise wk.Cancelled()

    signal.signal(signal.SIGTERM, on_term)
    return worker(plan)


def spawn_worker(plan):
    os.makedirs(os.path.dirname(plan["marker"]), exist_ok=True)
    with open(plan["plan_file"], "w") as fh:
        json.dump(plan, fh)
    logfh = open(plan["log"], "a")
    proc = subprocess.Popen([sys.executable, SCRIPT_PATH, "_worker", plan["plan_file"]],
                            stdin=subprocess.DEVNULL, stdout=logfh, stderr=logfh,
                            close_fds=True, start_new_session=True, cwd="/")
    logfh.close()
    return proc.pid


# --- commands ------------------------------------------------------------------------

def print_errors(errors):
    for e in errors:
        print("FAIL: %s" % e)


def cmd_status(args):
    plan, errors = gather(args)
    print("credo voice call (read-only, nothing typed)")
    print("  target:     %s, pane %s (tmux socket %s)" % (plan.get("target"),
                                                          plan.get("pane") or "-",
                                                          plan.get("socket") or "default"))
    if errors:
        print_errors(errors)
        return 1
    state = read_state(plan)
    if state is None:
        print("FAIL: capture of pane %s failed" % plan["pane"])
        return 1
    if state["active"]:
        print("  call:       active%s - %s" % (" (muted)" if state["muted"] else "", state["line"]))
    else:
        print("  call:       none")
    m = csr.read_marker(plan["marker"])
    if m:
        print("  last run:   %s %s (%s)" % (m.get("action") or "?", m.get("status") or "?",
                                           m.get("result") or m.get("detail") or "-"))
    return 0


def cmd_act(args):
    action = args.action
    if not args.owner_order:
        print("REFUSED: /voice %s only on the owner's order: pass --owner-order when the owner "
              "asked for it (an agent never starts a call on its own initiative)" % action)
        print("Nothing was started.")
        return EXIT_GUARD
    plan, errors = gather(args)
    if errors:
        print_errors(errors)
        return 1
    state = read_state(plan)
    if state is None:
        print("FAIL: capture of pane %s failed" % plan["pane"])
        return 1
    pre = precheck(state, action)
    if pre:
        print("credo voice call: %s" % pre[1])
        return pre[0]
    other = pending_worker(plan["marker"])
    if other:
        print("REFUSED: a voice call command for this session is still pending (worker %d); "
              "wait for it or cancel it first" % other)
        return 1
    plan.update(action=action, delay=args.delay, timeout=args.timeout, started=now_iso())
    with csr.MarkerLock(plan["marker"]):
        write_marker(plan, "pending")
    if args.foreground:
        plan["worker_pid"] = os.getpid()
        rc = worker(plan)
        m = csr.read_marker(plan["marker"]) or {}
        print("credo voice call: %s -> %s (%s)" % (command_of(action), m.get("status"),
                                                   m.get("result") or m.get("detail") or "-"))
        return rc
    plan["worker_pid"] = spawn_worker(plan)
    with csr.MarkerLock(plan["marker"]):
        m = csr.read_marker(plan["marker"])
        if m and m.get("status") == "pending" and m.get("started") == plan["started"]:
            write_marker(plan, "pending")
    print("credo voice call: worker %d detached; once %s is idle with an empty input field it "
          "types %s and waits for the result. Log: %s"
          % (plan["worker_pid"], "the pane %s" % plan["pane"], command_of(action), plan["log"]))
    print("Result: python3 %s status%s" % (SCRIPT_PATH,
                                           " --session %s" % args.session if args.session else ""))
    if not args.session:
        print("End your turn now.")
    return 0


def cmd_cancel(args):
    plan, errors = gather(args)
    if errors and not plan.get("marker"):
        print_errors(errors)
        return 1
    with csr.MarkerLock(plan["marker"]):
        m = csr.read_marker(plan["marker"])
        pid = (m or {}).get("worker_pid")
        if not m or not pending_worker(plan["marker"]):
            print("nothing to cancel (status: %s)" % ((m or {}).get("status") or "none"))
            return 1
        m["status"] = "cancelled"
        m["cancelled"] = m["updated"] = now_iso()
        csr.write_json(plan["marker"], m)
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        pass
    print("credo voice call command cancelled (worker %d)" % pid)
    return 0


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if argv[:1] == ["_worker"] and len(argv) == 2:
        return worker_main(argv[1])
    ap = argparse.ArgumentParser(prog="credo-voice-call.py")
    ap.add_argument("action", nargs="?", default="status",
                    choices=ACTIONS + ("status", "cancel"))
    ap.add_argument("--owner-order", action="store_true",
                    help="the owner asked for this call action (required to type anything)")
    ap.add_argument("--session", default="",
                    help="name or id of another live session (default: the own pane)")
    ap.add_argument("--foreground", action="store_true",
                    help="run the worker in this process instead of detaching it")
    ap.add_argument("--delay", type=float, default=2.0,
                    help="seconds before the first pane probe (default 2)")
    ap.add_argument("--timeout", type=float, default=600.0,
                    help="give up when the pane is not idle within this many seconds "
                         "(default 600)")
    args = ap.parse_args(argv)
    refusal = guard.windows_tmux_refusal("the voice call command")
    if refusal:
        print("FAIL: " + refusal)
        return 1
    if args.timeout <= 0 or args.delay < 0:
        ap.error("--timeout must be > 0 and --delay >= 0")
    if args.action == "status":
        return cmd_status(args)
    if args.action == "cancel":
        return cmd_cancel(args)
    return cmd_act(args)


if __name__ == "__main__":
    sys.exit(main())
