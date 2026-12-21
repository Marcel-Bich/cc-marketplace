"""credo_pane_wake.py - shared worker steps of credo-self-reload.py and
credo-self-compact.py: wait until the session's OWN tmux pane is idle and safe, type
a line and press Enter only after verifying it, and wake the session with a "." prompt
plus a bounded fallback timer.

Why the "." - /reload-plugins, /reload-skills and a finished /compact do not start a
model turn, so the session would sit idle. The worker types "." + Enter to start one.

Wake file - <configdir>/credo/self-wake-<session-id> (JSON with "kind": "reload" or
"compact" and details). It is written FIRST, before the worker waits for the idle
pane: from then on ANY new turn counts as woken, and when a turn already started
(file consumed) no "." is typed at all. The UserPromptSubmit hook credo-autonomy-clear.sh consumes it when the next prompt of this
session arrives (any prompt: the ".", a user message, a peer message, a task
notification - every new turn counts as woken) and injects a short note for the agent.
The worker watches the file: gone -> woken, the fallback timer is cancelled. Still
there after `nudge_wait` seconds -> the "." is sent again, but only when the pane is
idle with an empty input field (no turn running: a busy model may start the turn later
than the timer) and the wake file is still pending; a "." still left in the input field
only gets Enter again. At most `max_nudges` re-sends, then the caller reports failure
and the wake file stays for the next prompt.

Typing lock (credo_pane_lock): every writer that types into a pane holds that pane's one
shared lock from its last empty-input check through typing and Enter (typing_turn,
type_and_enter, send_whole, nudge), so two credo writers (reminder, self-compact,
self-reload, self-restart, owner-type) never type into the same input field at once.

Pane safety comes from credo_pane_guard (block_on_background=False: background
subagents, shells, scripts, monitors and other background services never block - they
survive a reload and a compact). Every probe re-verifies that the pane belongs to the
target Claude process (credo-self-restart.py pane_owner_error).

Python 3 stdlib only.
"""

import contextlib
import datetime
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

import credo_pane_guard as guard
import credo_pane_lock

WAKE_TEXT = "."
PANE_RE = re.compile(r"%[0-9]+")
# Claude Code collapses one burst of input (one send of about 800 to 1000 characters, measured
# on Claude Code 2.1.316) into a "[Pasted text #N]" placeholder, which type_and_enter cannot
# confirm against its text. Text for type_and_enter is therefore typed in pieces of at most
# TYPE_CHUNK_CHARS characters, TYPE_PAUSE seconds apart (read as typing, not as a paste). The
# periodic reminder uses send_whole instead: one burst, the placeholder is accepted.
TYPE_CHUNK_CHARS = 200
TYPE_PAUSE = 0.1
# Longest wait for the pane typing lock inside type_and_enter / send_whole / nudge when the
# caller does not hold it yet (another writer types, enters and confirms within seconds).
LOCK_WAIT = 60.0


class Cancelled(Exception):
    pass


class StepFailed(Exception):
    def __init__(self, status, detail):
        Exception.__init__(self, status)
        self.status, self.detail = status, detail


class Woken(Exception):
    pass


def now_iso():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def env_float(name, default):
    try:
        return float(os.environ.get(name, default))
    except (TypeError, ValueError):
        return float(default)


def timing(prefix):
    """Poll / recheck / key pause / confirm wait from <prefix>_POLL etc."""
    return {"poll": env_float(prefix + "_POLL", 2.0),
            "recheck": env_float(prefix + "_RECHECK", 1.5),
            "key_pause": env_float(prefix + "_KEY_PAUSE", 0.5),
            "confirm_wait": env_float(prefix + "_CONFIRM_WAIT", 10.0),
            "blocked_notify": env_float(prefix + "_BLOCKED_NOTIFY", 120.0),
            "type_pause": env_float(prefix + "_TYPE_PAUSE", TYPE_PAUSE),
            "lock_wait": env_float(prefix + "_LOCK_WAIT", LOCK_WAIT)}


def wake_path(state, sid):
    return os.path.join(state, "self-wake-%s" % sid)


def norm(s):
    return "".join((s or "").split())


def send_keys(plan, keys, literal=False):
    """The ONLY place that sends keys. Always the resolved own pane."""
    pane = plan["pane"]
    if not PANE_RE.fullmatch(pane or ""):
        raise RuntimeError("refusing to send keys: no valid own pane")
    argv = guard.tmux_base(plan.get("socket")) + ["send-keys", "-t", pane]
    if literal:
        # end-of-options separator first, without it tmux reads a text starting with a dash as an option
        argv += ["-l"] + (["--"] if keys.startswith("-") else []) + [keys]
    else:
        argv += [keys]
    r = subprocess.run(argv, capture_output=True, text=True, timeout=10)
    return r.returncode == 0


class Pane(object):
    """Probes of the own pane with the ownership re-check (background ignored).
    owner_error(pane, socket, pid, start) -> None or the reason; cancelled() -> bool;
    log(msg)."""

    def __init__(self, plan, owner_error, cancelled, log, tim, on_blocked=None):
        self.plan, self.owner_error, self.cancelled, self.log = plan, owner_error, cancelled, log
        self.tim = tim
        self.owner_fail = []
        # on_blocked(reason): called once per wait when a dialog / permission prompt
        # has blocked the pane for tim["blocked_notify"] seconds (early ntfy).
        self.on_blocked = on_blocked

    def owner(self):
        p = self.plan
        return self.owner_error(p["pane"], p.get("socket"), p["target_pid"], p["target_start"])

    def probe(self, expect=None):
        oerr = self.owner()
        if oerr:
            self.owner_fail.append(oerr)
            return False, "pane ownership lost: " + oerr
        # a running voice call holds every writer off (item #295), except the voice-call
        # tool itself (plan["call_ok"]): typed text could disturb the call
        return guard.probe_pane(self.plan["pane"], self.plan.get("socket"), expect=expect,
                                block_on_background=False,
                                block_on_call=not self.plan.get("call_ok"))

    def wait_safe(self, timeout, stop=None):
        """Until idle + empty input + no dialog, confirmed twice. Raises StepFailed
        ("failed: pane ownership" / "failed: not idle"), Cancelled, or Woken when
        stop() turns true meanwhile."""
        ok, reason = guard.wait_until_safe(
            self.probe, timeout, poll=self.tim["poll"], recheck=self.tim["recheck"],
            should_stop=lambda: bool(self.owner_fail) or self.cancelled() or
            bool(stop and stop()),
            on_state=lambda r: self.log("pane state: %s" % r),
            on_blocked=self._blocked, blocked_after=self.tim.get("blocked_notify", 120.0))
        if stop and stop():
            raise Woken()
        if self.owner_fail:
            raise StepFailed("failed: pane ownership", self.owner_fail[0])
        if reason == "cancelled":
            raise Cancelled()
        if not ok:
            raise StepFailed("failed: not idle", reason)
        return reason

    def _blocked(self, reason):
        self.log("pane blocked by a dialog for %gs, user notified, still waiting: %s"
                 % (self.tim.get("blocked_notify", 120.0), reason))
        if self.on_blocked:
            self.on_blocked(reason)


def _lock_of(pane):
    return credo_pane_lock.for_plan(pane.plan)


@contextlib.contextmanager
def _pane_locked(pane):
    """The pane typing lock for one typing step (reentrant: free when the caller holds it).
    Raises StepFailed("failed: not idle") when another writer keeps it longer than the lock
    wait, Cancelled when the worker is cancelled meanwhile."""
    lock = _lock_of(pane)
    if not lock.acquire(pane.tim.get("lock_wait", LOCK_WAIT), should_stop=pane.cancelled):
        if pane.cancelled():
            raise Cancelled()
        raise StepFailed("failed: not idle", "another credo writer kept typing into the pane")
    try:
        yield lock
    finally:
        lock.release()


@contextlib.contextmanager
def typing_turn(pane, timeout, stop=None):
    """Wait until the pane is safe (Pane.wait_safe), take the pane typing lock and check the
    pane once more inside the lock (idle, empty input, no dialog). The block runs with the lock
    held, so no other credo writer types between that last check and the own Enter. When the
    lock is taken by another writer, or the pane changed before the lock was ours (another
    writer typed), the lock is given back and the wait starts again, within `timeout` seconds
    in all. Raises like wait_safe: StepFailed, Cancelled, Woken (stop() turned true)."""
    lock = _lock_of(pane)
    end = time.time() + max(0.0, float(timeout))

    def halt():
        return pane.cancelled() or bool(stop and stop())

    while True:
        pane.wait_safe(max(0.0, end - time.time()), stop=stop)
        if not lock.acquire(max(0.0, end - time.time()), should_stop=halt):
            if stop and stop():
                raise Woken()
            if pane.cancelled():
                raise Cancelled()
            raise StepFailed("failed: not idle", "timeout: another credo writer kept typing "
                             "into the pane")
        try:
            safe, why = pane.probe()
        except BaseException:
            lock.release()
            raise
        if safe:
            break
        lock.release()
        pane.log("pane changed before the typing lock was taken (%s); waiting again" % why)
        if pane.owner_fail:
            raise StepFailed("failed: pane ownership", pane.owner_fail[0])
        if time.time() >= end:
            raise StepFailed("failed: not idle", why)
    try:
        yield
    finally:
        lock.release()


def blocked_text(tool, pane):
    """ntfy body for a dialog that blocks a self-* worker. Never carries the dialog
    text (the push goes to a public topic)."""
    return ("A dialog or permission prompt in tmux pane %s blocks %s - please answer it. "
            "The worker keeps waiting and continues by itself once it is closed."
            % (pane, tool))


def send_key_list(plan, keys):
    """Several non-literal keys in one send-keys call. Always the resolved own pane."""
    pane = plan["pane"]
    if not PANE_RE.fullmatch(pane or "") or not keys:
        return False
    argv = guard.tmux_base(plan.get("socket")) + ["send-keys", "-t", pane] + list(keys)
    r = subprocess.run(argv, capture_output=True, text=True, timeout=10)
    return r.returncode == 0


def take_back(pane, text):
    """After an abort before Enter, remove the own typed `text` from the input field -
    only when the field ends with it (at most one stray character in front), the pane
    still belongs to the target, is not in copy mode and shows no dialog, picker or menu (keys would land there). A busy
    session is fine (typing only edits the input). Anything else stays untouched, so
    user input is never deleted. Returns True when removed."""
    plan = pane.plan
    if pane.owner():
        return False
    info = guard.pane_info(plan["pane"], plan.get("socket"))
    if info is None or info["in_mode"] or info["dead"]:
        return False
    cap = guard.capture(plan["pane"], plan.get("socket"))
    content = guard.input_content(cap)
    if content is None or not guard.own_text_at_end(content, text):
        pane.log("own text left as it is: the input field no longer ends with it")
        return False
    safe, why = guard.assess(cap, expect=content, block_on_background=False)
    if not safe and not why.startswith("busy"):
        return False
    if send_key_list(plan, ["BSpace"] * len(text)):
        pane.log("took the own text back out of the input field: %s" % text)
        return True
    return False


def clear_leftover(pane):
    """Owner rule: fewer than 2 visible characters count as an empty input field, but such
    a leftover is removed before anything is typed: End (to the end of the field), then one
    BSpace per character of the leftover. The field is captured again. True when it is empty
    and idle now (nothing to remove, or removed), False when text is still there, in which
    case the caller stops and types nothing."""
    plan = pane.plan
    cap = guard.capture(plan["pane"], plan.get("socket"))
    count = guard.leftover(cap)
    if count is None:
        return guard.assess(cap, block_on_background=False)[0]
    if not (send_key_list(plan, ["End"]) and send_key_list(plan, ["BSpace"] * count)):
        return False
    pane.log("removed a leftover of %d character(s) from the input field" % count)
    cap = guard.capture(plan["pane"], plan.get("socket"))
    return guard.assess(cap, block_on_background=False)[0]


def type_chunks(text, size=TYPE_CHUNK_CHARS):
    """Split `text` into runs of `size` characters, never splitting a character."""
    return [text[i:i + size] for i in range(0, len(text), size)]


def type_text(pane, text, done):
    """Type `text` literally, piece by piece (type_chunks), TYPE_PAUSE apart. A piece is
    appended to `done` BEFORE it is sent. An abort inside the send (SIGTERM while tmux runs)
    may already have typed it, and take_back only removes what the field really ends with.
    A send that tmux reports as failed is taken off again. Raises StepFailed when a piece
    could not be sent, Cancelled when the worker is cancelled between two pieces."""
    for i, piece in enumerate(type_chunks(text)):
        if i:
            time.sleep(pane.tim.get("type_pause", TYPE_PAUSE))
        if pane.cancelled():
            raise Cancelled()
        done.append(piece)
        if not send_keys(pane.plan, piece, literal=True):
            done.pop()
            raise StepFailed("failed: send-keys", "typing failed after %d piece(s)" % len(done))


def type_and_enter(pane, text, before_enter=None):
    """Type `text` literally in pieces (type_text), run the full check again expecting
    exactly it, then Enter. A leftover in the field is removed first (clear_leftover);
    if text is still there, StepFailed before anything is typed. before_enter() runs
    right before Enter.
    Runs under the pane typing lock (taken here unless the caller holds it, typing_turn).
    Returns True when the input visibly changed after Enter within the confirm wait,
    False when unconfirmed; StepFailed("failed: left in field") when the field still shows
    the own text next to other text after Enter (nothing submitted, nothing deleted). Raises StepFailed (no Enter sent), Cancelled or Woken; on any
    abort between typing and Enter the own text is taken back (take_back: only when the
    field ends with it), so it never stays in the input field."""
    with _pane_locked(pane):
        return _type_and_enter(pane, text, before_enter)


def _mixed(seen, own):
    """True when the field (`seen`, normalized) still shows the own text `own` (normalized,
    at least guard.EMPTY_BELOW visible characters) at its start or end with other text next
    to it: the own text was not submitted and something else was typed into the same field."""
    return (len(own) >= guard.EMPTY_BELOW and seen != own and
            (seen.endswith(own) or seen.startswith(own)))


def _type_and_enter(pane, text, before_enter=None):
    plan, log = pane.plan, pane.log
    if pane.cancelled():
        raise Cancelled()
    if not clear_leftover(pane):
        raise StepFailed("failed: not idle", "the input field still holds text after "
                         "removing the leftover")
    done = []  # pieces sent so far (an abort may leave exactly these behind)
    try:
        type_text(pane, text, done)
        log("typed: %s" % text)
        time.sleep(pane.tim["key_pause"])
        safe, why = pane.probe(expect=text)
        if not safe:
            # someone typed in between, a dialog opened, ...: never press Enter
            raise StepFailed("failed: typed text not confirmed", why)
        if pane.cancelled():
            raise Cancelled()
        if before_enter:
            before_enter()
        entered = send_keys(plan, "Enter")
    except (StepFailed, Cancelled, Woken):
        if done:
            take_back(pane, "".join(done))
        raise
    if not entered:
        take_back(pane, text)
        raise StepFailed("failed: send-keys Enter", "Enter after %s failed" % text)
    log("Enter sent after %s" % text)
    end = time.time() + pane.tim["confirm_wait"]
    mixed = False
    while time.time() < end:
        seen = guard.input_content(guard.capture(plan["pane"], plan.get("socket")))
        mixed = False
        if seen is not None and norm(seen) != norm(text):
            if not _mixed(norm(seen), norm(text)):
                return True  # submitted: the field is empty or shows later input only
            mixed = True  # the own text is still there, with other text next to it
        time.sleep(0.2)
    if mixed:
        # nothing is pressed into the other text and nothing of it is deleted: report
        log("WARNING: after Enter the input field holds the own text mixed with other text; "
            "left as it is (%s)" % text)
        raise StepFailed("failed: left in field", "after Enter the input field still holds the "
                         "own text mixed with other text, so nothing was submitted; the field "
                         "is left as it is")
    log("input did not visibly change after Enter (%s)" % text)
    return False


# Exactly one paste placeholder (both forms Claude Code shows for one burst).
PLACEHOLDER_ONE_RE = re.compile(r"^\[Pasted text #\d+(?: \+\d+ lines?)?\]$")
# Before the first Enter a field that shows plain text counts as the own burst only when it is
# a part of the typed text of at least this many visible characters (or the whole text).
OWN_MIN_CHARS = 20
# After the first Enter of a reminder burst: at most this many re-sends of Enter, each after
# a growing wait of SUBMIT_WAIT_SHARES[i] * confirm_wait seconds (default 1, 2, 3, 4 s).
ENTER_RESENDS = 3
SUBMIT_WAIT_SHARES = (0.1, 0.2, 0.3, 0.4)
STATE_POLL = 0.2
# Plain text is removed in chunks of this many BSpace, the field is captured between chunks.
REMOVE_CHUNK = 200


def field_of(cap):
    """(kind, content) of the input field in one capture: kind "dialog" when no input box is
    visible or a dialog, picker or menu is drawn next to it (classify_pane: transcript rows
    above the box never count), else "input" with the field content (whitespace collapsed,
    "" when empty)."""
    info = guard.classify_pane(cap or "")
    if info.get("kind") != "input":
        return "dialog", info.get("reason") or "no input box"
    content = guard.input_content(cap)
    if content is None:
        return "dialog", "no input box"
    return "input", content.strip()


def burst_state(cap, text, snap=None):
    """(state, reason) of the input field around a reminder burst, from one capture. No compare
    against the reminder text after Enter (owner Q56): the field scrolls and a burst may show
    as a paste placeholder.
      dialog   no input box, or something dialog-shaped next to it - no key may be sent
      empty    the field is empty (after Enter: the reminder was submitted)
      own      without `snap` (before the first Enter): exactly one paste placeholder, or a
               part of `text` of at least OWN_MIN_CHARS visible characters; with `snap` (after
               Enter): exactly the field content captured right before the first Enter
      foreign  anything else (someone typed or pasted) - it is never touched"""
    kind, content = field_of(cap)
    if kind != "input":
        return "dialog", content
    seen = norm(content)
    if not seen:
        return "empty", "the input field is empty"
    if snap is not None:
        if seen == snap:
            return "own", "the input field still shows the own burst"
        return "foreign", "the input field changed (someone typed or pasted)"
    whole = norm(text)
    if PLACEHOLDER_ONE_RE.match(content) or (
            seen in whole and len(seen) >= min(len(whole), OWN_MIN_CHARS)):
        return "own", "the input field shows the own burst"
    return "foreign", "the input field holds other text"


def _field_state(pane, text, snap=None):
    plan = pane.plan
    return burst_state(guard.capture(plan["pane"], plan.get("socket")), text, snap)


def _poll_state(pane, text, seconds, until, snap=None):
    """Capture every STATE_POLL seconds until the state is in `until` or `seconds` are over
    (at least one capture). Returns the last (state, reason)."""
    end = time.time() + max(0.0, seconds)
    while True:
        state = _field_state(pane, text, snap)
        if state[0] in until or time.time() >= end:
            return state
        time.sleep(min(STATE_POLL, max(0.0, end - time.time())))


def _pane_unfit(pane):
    """Why no key may go to the pane now (ownership lost, pane gone or dead, copy mode), or
    None. Checked before every key after the burst."""
    plan = pane.plan
    oerr = pane.owner()
    if oerr:
        return "pane ownership lost: " + oerr
    info = guard.pane_info(plan["pane"], plan.get("socket"))
    if info is None or info["dead"]:
        return "pane gone or dead"
    if info["in_mode"]:
        return "pane in tmux copy/view mode"
    return None


def _await_change(pane, before, seconds=1.0):
    """(kind, content) of the field, captured every STATE_POLL seconds until it no longer
    shows `before` (normalized) or no input box is drawn, at most `seconds` (Claude Code
    redraws after a key, not at once)."""
    end = time.time() + seconds
    while True:
        kind, content = field_of(guard.capture(pane.plan["pane"], pane.plan.get("socket")))
        if kind != "input" or norm(content) != before or time.time() >= end:
            return kind, content
        time.sleep(STATE_POLL)


def _remove_own(pane, text, snap, ctx):
    """Remove the own, unsubmitted burst from the field, only while every capture shows
    exactly what is expected. A placeholder (the snapshot is exactly one): one BSpace, then
    the field is captured until it changed. Plain text: End, then chunks of REMOVE_CHUNK
    BSpace, the field captured (until it changed) between chunks; it must show a tail of the
    not yet removed own text, else
    removal stops. ctx["removing"] is set, so a stop meanwhile never submits a half removed
    reminder. True when the field is empty afterwards."""
    if _pane_unfit(pane) or _field_state(pane, text, snap)[0] != "own":
        return False
    kind, content = field_of(guard.capture(pane.plan["pane"], pane.plan.get("socket")))
    if kind != "input" or norm(content) != snap:
        return False
    ctx["removing"] = True
    try:
        if PLACEHOLDER_ONE_RE.match(content):
            # the snapshot is one placeholder (the own burst): one BSpace removes it whole
            if _pane_unfit(pane) or not send_key_list(pane.plan, ["BSpace"]):
                return False
            kind, now = _await_change(pane, snap)
            return kind == "input" and not norm(now)
        left = text
        if _pane_unfit(pane) or not send_key_list(pane.plan, ["End"]):
            return False
        while left:
            n = min(REMOVE_CHUNK, len(left))
            if _pane_unfit(pane) or not send_key_list(pane.plan, ["BSpace"] * n):
                return False
            left = left[:-n]
            kind, now = _await_change(pane, norm(content))
            content = now
            if kind != "input":
                return False
            if not norm(now):
                return True
            if not norm(left).endswith(norm(now)):
                return False  # the field is no longer the own text: stop
        return False
    except (OSError, subprocess.SubprocessError):
        return False


def _submit_burst(pane, text, ctx):
    """Enter after the burst, confirmed. The burst must show in the field first (waited for up
    to confirm_wait); the field content right then is the snapshot ctx["snap"]. Enter; the
    reminder counts as submitted once the field is empty. While the field still shows exactly
    the snapshot, Enter is re-sent up to ENTER_RESENDS times with a growing wait; never while a
    dialog is visible, never after the field changed (someone typed or pasted). Not submitted in
    the end: the own burst is removed (_remove_own). Raises StepFailed whose status says what is
    left: "failed: not submitted" (removed), "failed: left in field", "failed: dialog open"
    (the own text is or may be in the field), "failed: pane ownership"."""
    plan, log = pane.plan, pane.log
    waits = [pane.tim["confirm_wait"] * s for s in SUBMIT_WAIT_SHARES[:ENTER_RESENDS + 1]]
    state, why = _poll_state(pane, text, pane.tim["confirm_wait"], ("own", "foreign"))
    if state == "dialog":
        raise StepFailed("failed: dialog open", "a dialog opened, Enter withheld, the own "
                         "text is left in the field: %s" % why)
    if state == "foreign":
        raise StepFailed("failed: left in field", "the input field holds other text after "
                         "the burst, Enter withheld, left as it is")
    if state == "empty":
        raise StepFailed("failed: left in field", "the burst did not show in the input field "
                         "within %gs, no Enter sent; it may still show up there"
                         % pane.tim["confirm_wait"])
    kind, content = field_of(guard.capture(plan["pane"], plan.get("socket")))
    if kind != "input" or not norm(content):
        raise StepFailed("failed: left in field", "the input field changed right before "
                         "Enter, no Enter sent")
    ctx["snap"] = snap = norm(content)
    for i, wait in enumerate(waits):
        unfit = _pane_unfit(pane)
        if unfit:
            raise StepFailed("failed: pane ownership" if unfit.startswith("pane ownership")
                             else "failed: left in field",
                             "no further Enter (%s); the reminder may still be in the input "
                             "field" % unfit)
        if not send_keys(plan, "Enter"):
            raise StepFailed("failed: send-keys Enter", "Enter after the reminder failed")
        log("Enter sent after the reminder burst" if not i else
            "the reminder was still in the input field, Enter re-sent (%d of %d)"
            % (i, ENTER_RESENDS))
        state, why = _poll_state(pane, text, wait, ("empty", "foreign"), snap)
        if state == "empty":
            log("reminder submitted (the input field is empty again)")
            return True
        if state == "foreign":
            # someone typed or pasted: that is not the reminder any more, never touched
            log("after Enter: %s; no further Enter, nothing removed" % why)
            return False
        if state == "dialog":
            # a dialog right after Enter (the new turn may ask something): no key; it may
            # also have opened before the Enter took effect, so the own text may still be there
            raise StepFailed("failed: dialog open", "a dialog is open after Enter, no further "
                             "Enter; the reminder may still be in the input field: %s" % why)
    if _remove_own(pane, text, snap, ctx):
        raise StepFailed("failed: not submitted", "WARNING: the reminder stayed in the input "
                         "field after %d Enter presses; the own text was removed from it"
                         % len(waits))
    raise StepFailed("failed: left in field", "WARNING: the reminder stayed in the input field "
                     "after %d Enter presses and could not be removed" % len(waits))


def send_whole(pane, text):
    """Periodic reminder delivery: `text` in ONE burst (one literal send-keys), then the
    pane settles for the key pause, then Enter with confirmation (_submit_burst). Claude Code
    shows a fast burst as a paste placeholder ("[Pasted text #1]" or "[Pasted text #1 +11
    lines]") or as text; either rendering is accepted, the text is not compared exactly
    (owner Q56). The caller has waited for an idle pane. The field must be empty
    (clear_leftover, as in type_and_enter) and burst_state must call it empty too (the same
    classification as after the burst), else nothing is typed. Enter is pressed only while the
    pane shows the input box with nothing dialog-shaped next to it (classify_pane), so Enter
    never answers a dialog; transcript rows above the box (an earlier numbered message, a
    quoted prompt) do not count.
    Failures: before the burst nothing is typed; a burst that is not submitted after the
    re-sends is removed again (only the own burst), one that cannot be removed safely is left
    and reported in the StepFailed. A stop after the burst still sends one Enter when the field
    shows the own burst (exactly the snapshot once one is taken) and no removal has started.
    Returns True when submitted, False when someone typed after Enter. Raises StepFailed or
    Cancelled."""
    with _pane_locked(pane):
        return _send_whole(pane, text)


def _send_whole(pane, text):
    plan, log = pane.plan, pane.log
    if pane.cancelled():
        raise Cancelled()
    if not clear_leftover(pane):
        raise StepFailed("failed: not idle", "the input field still holds text")
    state, why = burst_state(guard.capture(plan["pane"], plan.get("socket")), text)
    if state != "empty":
        raise StepFailed("failed: not idle", "the input field is not clearly empty and free "
                         "(%s), nothing typed" % why)
    if not send_keys(plan, text, literal=True):
        raise StepFailed("failed: send-keys", "typing the reminder failed, nothing typed")
    log("typed %d characters in one burst" % len(text))
    ctx = {"snap": None, "removing": False}
    try:
        time.sleep(pane.tim["key_pause"])
        return _submit_burst(pane, text, ctx)
    except Cancelled:
        try:
            if (not ctx["removing"] and not _pane_unfit(pane) and
                    _field_state(pane, text, ctx["snap"])[0] == "own" and
                    send_keys(plan, "Enter")):
                log("stopped after the burst: Enter sent once")
        except Exception:
            pass
        raise


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w") as fh:
        json.dump(data, fh, indent=2)
    os.replace(tmp, path)


def wait_for_turn(path, seconds, cancelled):
    """True when the wake file `path` is consumed (a new turn started) in time."""
    end = time.time() + max(0.0, seconds)
    while True:
        if not os.path.exists(path):
            return True
        if cancelled():
            raise Cancelled()
        if time.time() >= end:
            return False
        time.sleep(min(0.2, max(0.0, end - time.time())))


def nudge(pane, path):
    """Send the "." again when the pane allows it, under the pane typing lock. Returns a
    short result text."""
    lock = _lock_of(pane)
    if not lock.acquire(pane.tim.get("lock_wait", LOCK_WAIT), should_stop=pane.cancelled):
        return "not re-sent (another credo writer is typing into the pane)"
    try:
        return _nudge(pane, path)
    finally:
        lock.release()


def _nudge(pane, path):
    plan = pane.plan
    content = guard.input_content(guard.capture(plan["pane"], plan.get("socket")))
    if content is not None and norm(content) == norm(WAKE_TEXT):
        safe, why = pane.probe(expect=WAKE_TEXT)
        if safe and os.path.exists(path):
            send_keys(plan, "Enter")
            return "Enter sent again (the \".\" was still in the input field)"
        return "not re-sent (%s)" % why
    # idle twice (no turn running) and the wake file still pending
    safe, why = pane.probe()
    if not safe:
        return "not re-sent (%s)" % why
    time.sleep(pane.tim["recheck"])
    safe, why = pane.probe()
    if not safe or not os.path.exists(path):
        return "not re-sent (%s)" % (why if not safe else "the turn started meanwhile")

    try:
        type_dot(pane, path)
    except Woken:
        return "not re-sent (the turn started meanwhile)"
    return "\".\" re-sent"


def type_dot(pane, path):
    """Type "." + Enter while the wake file is pending. The file is checked again as
    the very last step before Enter. When a turn started meanwhile (file consumed,
    e.g. during the typing window or the pre-Enter check), the "." is taken back
    (only when the input holds exactly it) and Woken is raised instead of any
    failure; with the file still pending a failed step stays a failure."""
    def still_pending():
        if not os.path.exists(path):
            raise Woken()

    try:
        type_and_enter(pane, WAKE_TEXT, before_enter=still_pending)
    except (StepFailed, Woken):
        if os.path.exists(path):
            raise
        take_back(pane, WAKE_TEXT)
        raise Woken()


def wake(pane, path, data, timeout, nudge_wait, max_nudges, on_nudge=None):
    """Write the wake file `path` (data + "written") first - from now on ANY new turn
    of the session counts as woken -, wait for idle, type "." + Enter, then the
    fallback loop. No "." at all when a turn started before (wake file consumed).
    Returns the number of re-sends when a new turn started; raises
    StepFailed("failed: no new turn after N re-sends") otherwise (the wake file stays
    for the next prompt), StepFailed from the pane steps, or Cancelled."""
    payload = dict(data)
    payload["written"] = now_iso()
    write_json(path, payload)

    def consumed():
        return not os.path.exists(path)

    try:
        with typing_turn(pane, timeout, stop=consumed):
            type_dot(pane, path)
    except Woken:
        pane.log("a new turn started before the \".\" was needed; nothing sent")
        return 0
    nudges = 0
    while True:
        if wait_for_turn(path, nudge_wait, pane.cancelled):
            pane.log("new turn started; fallback timer cancelled")
            return nudges
        if nudges >= max_nudges:
            raise StepFailed("failed: no new turn after %d re-sends" % nudges,
                             "the wake file was never consumed")
        nudges += 1
        result = nudge(pane, path)
        pane.log("no new turn within %gs: %s (re-send %d of %d)"
                 % (nudge_wait, result, nudges, max_nudges))
        if on_nudge:
            on_nudge(nudges)


SELF_TOOLS = ("reload", "compact")


def finished(status):
    return status in ("woken", "cancelled") or str(status or "").startswith("failed")


def other_pending(state, sid, me):
    """(name, pid) of a live, unfinished worker of the OTHER self tool (self-reload vs
    self-compact) of this session, else None. Both type into the same pane and share
    the wake file, so they never run at the same time."""
    for other in SELF_TOOLS:
        if other == me:
            continue
        try:
            with open(os.path.join(state, "self-%s-%s.json" % (other, sid))) as fh:
                m = json.load(fh)
        except (OSError, ValueError):
            continue
        if not isinstance(m, dict) or finished(m.get("status")):
            continue
        pid = m.get("worker_pid")
        if not isinstance(pid, int) or pid <= 1:
            continue
        try:
            with open("/proc/%d/cmdline" % pid, "rb") as fh:
                argv = [a.decode("utf-8", "replace") for a in fh.read().split(b"\0") if a]
        except OSError:
            continue
        if "_worker" in argv and any(a.endswith("credo-self-%s.py" % other) for a in argv):
            return "self-" + other, pid
    return None


def drop_wake(path):
    """Remove a pending wake file (on cancel). True when one was removed."""
    try:
        os.remove(path)
        return True
    except OSError:
        return False


def ntfy(title, body, override_var, config_get, log):
    """The one ntfy push of the self-* helpers. The variable `override_var` ("off" or
    a full URL) overrides; else personal.ntfy_relay (a local loopback relay, see
    credo_ntfy_relay.py) is the ONLY path when set - a failed relay never falls back to
    the direct server; without a relay personal.ntfy_topic (+ personal.ntfy_server,
    default ntfy.sh) via config_get(key). The url is never logged (the topic is a
    secret). Returns True when the push went out."""
    url = os.environ.get(override_var)
    if url == "off":
        log("ntfy disabled: %s - %s" % (title, body))
        return False
    if not url:
        relay = config_get("personal.ntfy_relay")
        if relay:
            try:
                here = os.path.dirname(os.path.abspath(__file__))
                if here not in sys.path:
                    sys.path.insert(0, here)
                import credo_ntfy_relay
                sent, reason = credo_ntfy_relay.send(relay, title, body, "high")
            except Exception as exc:
                sent, reason = False, "relay helper unavailable (%s)" % type(exc).__name__
            if sent:
                log("ntfy sent via relay: %s" % title)
                return True
            log("ntfy relay failed (no direct fallback): %s" % reason)
            return False
        topic = config_get("personal.ntfy_topic")
        if not topic:
            log("ntfy not configured: %s - %s" % (title, body))
            return False
        server = config_get("personal.ntfy_server") or "https://ntfy.sh"
        url = server.rstrip("/") + "/" + topic
    req = urllib.request.Request(url, data=body.encode("utf-8"), method="POST",
                                 headers={"Title": title, "Priority": "high"})
    try:
        urllib.request.urlopen(req, timeout=15).read()
        log("ntfy sent: %s" % title)
        return True
    except Exception as exc:
        log("ntfy failed: %s" % type(exc).__name__)
        return False
