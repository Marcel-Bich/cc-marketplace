"""credo_peer_outbox.py - the persistent offline outbox of the LAN peer relay (stdlib only).

A session leaves a message for a peer session on another machine that is not reachable
right now (`credo-peer-lan.py send --to <session name> "<text>"`). The sending machine's
relay keeps it in this outbox and sends it over the normal deliver path once a relay
that announces a live session with that name is linked again. Messages never expire:
they stay until they are delivered or the sender cancels them.

Delivered means RECEIVED, deterministically: the receiving relay puts the message id
into the opening tag of the envelope (credo-queued-id, a relay-made attribute the body
can never reach) and confirms delivery only when that tag shows up in the target
session's own transcript as context the session actually got (a user turn or a
mid-turn queued_command attachment; an enqueue record, a tool result or the session's
own output never counts). Until then the sender lists the message as "sent, awaiting
receipt" and keeps sending it again from time to time; the receiving relay never shows
an id twice to a live session (it re-acks instead) and injects it again only when the
session it went into is gone without having received it. Across machines a handed-over
message stays bound to the relay that may have injected it (pin_matches) until that relay
confirms the receipt or answers that it is in no session there; a receipt counts from
every address the message went to (ack_accepted).

Files (all next to the machine config, i.e. in the relay's state dir, 0600, written
atomically under a sidecar flock):
    peer-lan-outbox.json        the sender side: queued, sent, finished entries
    peer-lan-outbox-seen.json   the receiver side: ids injected here and their receipts
A per-profile flag file <profile>/credo/peer-lan-outbox.notice lists the sessionIds a
delivery notice waits for (the prompt hook runs Python only for a listed session).

Fail-safe: a file that cannot be parsed is moved aside (<name>.corrupt-<time>, never
deleted) and the store starts empty; single malformed entries are dropped. Nothing here
raises into the relay's loops for a bad file.
"""
import glob
import json
import os
import re
import secrets
import stat
import time

import credo_lock

OUTBOX_FILE = "peer-lan-outbox.json"
SEEN_FILE = "peer-lan-outbox-seen.json"
NOTICE_FLAG = "peer-lan-outbox.notice"
FEATURE = "outbox-v1"          # roster feature flag: this relay serves queued delivers
MARKER_ATTR = "credo-queued-id"

DEFAULT_MAX_PER_TARGET = 20    # open messages per target name
DEFAULT_MAX_TOTAL = 200        # open messages in all
BODY_MAX = 64 * 1024           # characters per message
DEFAULT_ACK_TIMEOUT = 60.0     # a sent message without any answer is queued again
DEFAULT_RETRY = 30.0           # wait after "no live session" / a failed send
DEFAULT_RESEND = 120.0         # a message awaiting its receipt is sent again this often
HISTORY_KEEP = 7 * 24 * 3600   # finished entries stay listed this long
HISTORY_MAX = 100              # and at most this many
SEEN_KEEP = 365 * 24 * 3600    # receiver: received ids remembered this long
SEEN_MAX = 10000               # and at most this many
SCAN_MAX = 8 * 1024 * 1024     # transcript bytes read per id and scan
SENT_ADDRS_MAX = 16            # relay addresses one message was sent to, remembered

ID_RE = re.compile(r"[0-9a-f]{32}")
# queued: waiting for the target; inflight: handed to the link, no answer yet;
# sent: the receiving relay injected it, awaiting the receipt
OPEN_STATES = ("queued", "inflight", "sent")
DONE_STATES = ("delivered", "cancelled")
STATES = OPEN_STATES + DONE_STATES
# answers of the receiving relay (kind outbox_ack)
ACK_STATUSES = ("delivered", "pending", "absent", "failed", "refused")
SEEN_STATES = ("injected", "received")


class OutboxFull(Exception):
    """A cap is reached; the new message is refused (nothing old is dropped)."""


class OutboxError(Exception):
    """A usage error (bad id, nothing to cancel, ...)."""


def new_id():
    return secrets.token_hex(16)


def name_key(text):
    """Case-insensitive comparison key of a session name."""
    return text.strip().casefold() if isinstance(text, str) else ""


def age_text(seconds):
    s = int(max(0, seconds))
    if s < 60:
        return "%ds" % s
    m = s // 60
    if m < 60:
        return "%dm" % m
    h, m = divmod(m, 60)
    if h < 24:
        return "%dh %dm" % (h, m) if m else "%dh" % h
    d, h = divmod(h, 24)
    return "%dd %dh" % (d, h) if h else "%dd" % d


def local_time_text(ts):
    try:
        return time.strftime("%Y-%m-%d %H:%M %Z", time.localtime(int(ts))).strip()
    except Exception:
        return "?"


def queued_note(queued_at, now=None):
    """The line the receiving relay appends to a queued message."""
    now = time.time() if now is None else now
    return ("[credo-peer-lan] Queued at %s in the sender's offline outbox, delivered after %s."
            % (local_time_text(queued_at), age_text(now - queued_at)))


def _num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _str(v, limit=4096):
    return isinstance(v, str) and len(v) <= limit


def entry_ok(e):
    """True for a well-formed outbox entry (everything else is dropped on load)."""
    if not isinstance(e, dict):
        return False
    if not (isinstance(e.get("id"), str) and ID_RE.fullmatch(e["id"])):
        return False
    if e.get("state") not in STATES:
        return False
    if not (_str(e.get("to"), 200) and e["to"].strip()):
        return False
    if not (_str(e.get("body"), BODY_MAX) and e["body"]):
        return False
    if not _num(e.get("queued_at")):
        return False
    for k in ("machine", "from_sid", "from_name", "from_cfg", "why", "sent_addr",
              "sent_sid", "sent_machine"):
        if e.get(k) is not None and not _str(e.get(k)):
            return False
    for k in ("attempts", "next_try", "sent_at", "done_at", "receipt_at", "acked_at"):
        if e.get(k) is not None and not _num(e.get(k)):
            return False
    if e.get("pinned") is not None and not isinstance(e.get("pinned"), bool):
        return False
    if e.get("sent_pair") is not None and not _str(e.get("sent_pair"), 200):
        return False
    addrs = e.get("sent_addrs")
    if addrs is not None and not (isinstance(addrs, list) and len(addrs) <= SENT_ADDRS_MAX
                                  and all(_str(a, 200) for a in addrs)):
        return False
    return True


# ---------------------------------------------------------------------------
# at most once across machines: where a handed-over message may go and whose answer counts
# ---------------------------------------------------------------------------
def pin_matches(e, addr, machine, pair=""):
    """May entry e go to the relay at addr (announcing machine, linked as paired peer id
    pair or "" when the link is not paired)? A message handed to a relay is pinned to it
    until that relay answers authoritatively that the message is in no session there
    (absent / failed / refused): that relay may have injected it, so a session of the
    same name on another machine must not get a second copy. After an address change
    the pin follows the paired peer id when the message went over a paired link (a
    machine name is only announced, another relay could claim the same one), else the
    announced machine name (an unpaired link has no stronger identity). pair None = the
    pairing of addr cannot be told right now: only the address counts. Unpinned:
    anywhere."""
    if not e.get("pinned") or not e.get("sent_addr"):
        return True
    if addr == e["sent_addr"]:
        return True
    if pair is None:
        return False
    if e.get("sent_pair"):
        return pair == e["sent_pair"]
    pm = name_key(e.get("sent_machine") or "")
    return bool(pm) and not pair and name_key(machine or "") == pm


def ack_accepted(e, addr, status):
    """Does an answer from the relay at addr count for entry e? "delivered" (a receipt)
    from every address the message was ever sent to; any other answer only from the
    current target (a stale answer from an earlier one must not move the message)."""
    if status == "delivered":
        return addr == e.get("sent_addr") or addr in (e.get("sent_addrs") or [])
    return addr == e.get("sent_addr")


def note_sent(e, addr, sid, machine, pair=""):
    """Record a send to addr on entry e: current target, its paired peer id ("" for an
    unpaired link), address list, pin."""
    e["sent_addr"], e["sent_sid"], e["sent_machine"] = addr, sid, machine
    e["sent_pair"] = pair if isinstance(pair, str) else ""
    addrs = [a for a in (e.get("sent_addrs") or []) if a != addr] + [addr]
    e["sent_addrs"] = addrs[-SENT_ADDRS_MAX:]
    e["pinned"] = True


class _JsonStore(object):
    """One JSON object in a 0600 file, read-modify-write under a sidecar flock."""

    def __init__(self, path, log=None):
        self.path = path
        self.log = log or (lambda _m: None)

    def _empty(self):
        raise NotImplementedError

    def _clean(self, data):
        raise NotImplementedError

    def _lock(self):
        if not credo_lock.AVAILABLE:
            return None
        d = os.path.dirname(self.path) or "."
        os.makedirs(d, exist_ok=True)
        fd = os.open(self.path + ".lock", os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
                     | getattr(os, "O_CLOEXEC", 0), 0o600)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or (hasattr(os, "geteuid")
                                                   and info.st_uid != os.geteuid()):
                raise OSError("lock %s.lock is not a regular file of this user" % self.path)
            credo_lock.lock(fd)
        except BaseException:
            os.close(fd)
            raise
        return fd

    def _move_aside(self, why):
        dest = "%s.corrupt-%d" % (self.path, int(time.time()))
        try:
            os.replace(self.path, dest)
            self.log("%s unreadable (%s); moved aside to %s, starting empty"
                     % (self.path, why, dest))
        except OSError as exc:
            self.log("%s unreadable (%s) and could not be moved aside (%s); starting empty"
                     % (self.path, why, exc))

    def _load(self):
        try:
            fd = os.open(self.path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        except FileNotFoundError:
            return self._empty()
        except OSError as exc:
            self._move_aside(exc)
            return self._empty()
        try:
            with os.fdopen(fd, "r", encoding="utf-8") as fh:
                data = json.load(fh)
            if not isinstance(data, dict):
                raise ValueError("not a JSON object")
            return self._clean(data)
        except Exception as exc:
            self._move_aside(exc)
            return self._empty()

    def _write(self, obj):
        d = os.path.dirname(self.path) or "."
        os.makedirs(d, exist_ok=True)
        tmp = os.path.join(d, ".%s.tmp-%d-%s" % (os.path.basename(self.path), os.getpid(),
                                                 secrets.token_hex(4)))
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
                     0o600)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                os.fchmod(fh.fileno(), 0o600)
                json.dump(obj, fh, indent=1)
                fh.write("\n")
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp, self.path)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise

    def change(self, fn):
        """fn(data) -> (result, write?) under the lock."""
        lock = self._lock()
        try:
            data = self._load()
            result, write = fn(data)
            if write:
                self._write(data)
            return result
        finally:
            if lock is not None:
                os.close(lock)

    def read(self):
        return self.change(lambda data: (data, False))


class OutboxStore(_JsonStore):
    """The sender side: {"version": 1, "entries": [entry, ...]}."""

    def _empty(self):
        return {"version": 1, "entries": []}

    def _clean(self, data):
        raw = data.get("entries")
        if not isinstance(raw, list):
            raise ValueError("entries is not a list")
        good = [e for e in raw if entry_ok(e)]
        if len(good) != len(raw):
            self.log("outbox: %d malformed entr%s dropped"
                     % (len(raw) - len(good), "y" if len(raw) - len(good) == 1 else "ies"))
        return {"version": 1, "entries": good}

    @staticmethod
    def prune_history(data, now):
        """Finished entries older than HISTORY_KEEP go, and beyond HISTORY_MAX those whose
        notice was shown; a delivered notice nobody picked up ages out with the history
        (the sending session never prompted again). Open entries are never touched (no
        expiry for messages)."""
        done = [e for e in data["entries"] if e["state"] in DONE_STATES]
        keep_done = set()
        for e in sorted(done, key=lambda x: x.get("done_at") or 0, reverse=True):
            if now - (e.get("done_at") or now) < HISTORY_KEEP and (
                    e.get("notice_pending") or len(keep_done) < HISTORY_MAX):
                keep_done.add(e["id"])
        before = len(data["entries"])
        data["entries"] = [e for e in data["entries"]
                           if e["state"] in OPEN_STATES or e["id"] in keep_done]
        return before != len(data["entries"])

    def add(self, entry, max_per_target=DEFAULT_MAX_PER_TARGET, max_total=DEFAULT_MAX_TOTAL):
        if not entry_ok(entry):
            raise OutboxError("invalid message")

        def change(data):
            open_ = [e for e in data["entries"] if e["state"] in OPEN_STATES]
            if len(open_) >= max_total:
                raise OutboxFull("the outbox is full (%d open messages, cap %d); nothing was "
                                 "queued. Cancel one (outbox cancel <id>) or wait until some are "
                                 "delivered" % (len(open_), max_total))
            same = [e for e in open_ if name_key(e["to"]) == name_key(entry["to"])]
            if len(same) >= max_per_target:
                raise OutboxFull("%d messages for %r are already open (cap %d); nothing was "
                                 "queued. Cancel one (outbox cancel <id>) or wait until they "
                                 "are delivered" % (len(same), entry["to"], max_per_target))
            self.prune_history(data, time.time())
            data["entries"].append(entry)
            return entry, True
        return self.change(change)

    def cancel(self, sel=None, to=None):
        """Cancel open entries: by id (full or a unique prefix of 6+ hex digits) or every
        open entry for the target name `to`. Returns the cancelled entries."""
        now = time.time()

        def change(data):
            open_ = [e for e in data["entries"] if e["state"] in OPEN_STATES]
            if to is not None:
                hits = [e for e in open_ if name_key(e["to"]) == name_key(to)]
            else:
                s = (sel or "").strip().lower()
                if not re.fullmatch(r"[0-9a-f]{6,32}", s):
                    raise OutboxError("give a message id (6+ hex digits) or --to <name>")
                hits = [e for e in data["entries"] if e["id"].startswith(s)]
                if len(hits) > 1:
                    raise OutboxError("id %s is ambiguous (%d messages)" % (s, len(hits)))
                if hits and hits[0]["state"] not in OPEN_STATES:
                    raise OutboxError("message %s is already %s" % (s, hits[0]["state"]))
            if not hits:
                raise OutboxError("no open message matches")
            for e in hits:
                was = e["state"]
                e["state"], e["done_at"] = "cancelled", now
                e["why"] = ("cancelled after it was handed to the receiving relay; it may still "
                            "reach the session" if was != "queued" else "cancelled by the sender")
            return [dict(e) for e in hits], True
        return self.change(change)


def seen_ok(r):
    if not isinstance(r, dict) or r.get("state") not in SEEN_STATES or not _num(r.get("t")):
        return False
    for k in ("sid", "cfg", "path", "from"):
        if r.get(k) is not None and not _str(r.get(k)):
            return False
    for k in ("offset", "rt"):
        if r.get(k) is not None and not _num(r.get(k)):
            return False
    return True


class SeenStore(_JsonStore):
    """The receiver side: {"version": 1, "ids": {id: record}}. A record is
    {state: injected|received, t, sid, cfg (target profile dir), path (its transcript or
    absent), offset (transcript size before the inject), from (sender relay address),
    rt (receipt time)}."""

    def _empty(self):
        return {"version": 1, "ids": {}}

    def _clean(self, data):
        raw = data.get("ids")
        if not isinstance(raw, dict):
            raise ValueError("ids is not an object")
        return {"version": 1,
                "ids": dict((k, v) for k, v in raw.items()
                            if isinstance(k, str) and ID_RE.fullmatch(k) and seen_ok(v))}

    @staticmethod
    def prune(ids, now):
        for k in [k for k, r in ids.items()
                  if r["state"] == "received" and now - r["t"] > SEEN_KEEP]:
            del ids[k]
        while len(ids) >= SEEN_MAX:
            del ids[min(ids, key=lambda k: ids[k]["t"])]

    def get(self, qid):
        r = self.read()["ids"].get(qid)
        return dict(r) if r else None

    def put(self, qid, rec):
        def change(data):
            if qid not in data["ids"]:
                self.prune(data["ids"], time.time())
            data["ids"][qid] = rec
            return None, True
        return self.change(change)

    def drop(self, qid):
        def change(data):
            if qid not in data["ids"]:
                return None, False
            del data["ids"][qid]
            return None, True
        return self.change(change)


# ---------------------------------------------------------------------------
# receipts: did the target session really get the message into its context?
# ---------------------------------------------------------------------------
def marker_re(qid):
    """The id inside the OPENING tag of an envelope (the relay writes it there; a LAN
    body can never contain an envelope delimiter)."""
    return re.compile(r'<cross-session-message[^>\n]*\s' + MARKER_ATTR + r'="' + qid + r'"')


def find_transcript(cfg_dir, sid):
    """<profile>/projects/<slug>/<sid>.jsonl of a session, newest when several, or None."""
    if not cfg_dir or not sid or "/" in sid or sid in (".", ".."):
        return None
    hits = glob.glob(os.path.join(glob.escape(cfg_dir), "projects", "*", glob.escape(sid) + ".jsonl"))
    if not hits:
        return None
    try:
        return max(hits, key=os.path.getmtime)
    except OSError:
        return None


def _texts(content):
    if isinstance(content, str):
        return [content]
    out = []
    if isinstance(content, list):
        for b in content:
            if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str):
                out.append(b["text"])
    return out


def context_texts(d):
    """The texts a transcript record put into the session's context as INPUT from
    outside: a user turn (string or text blocks, never tool results) or a mid-turn
    queued_command attachment. Enqueue records, the session's own output and anything
    else give nothing."""
    if not isinstance(d, dict):
        return []
    t = d.get("type")
    if t == "user":
        msg = d.get("message")
        return _texts(msg.get("content")) if isinstance(msg, dict) else []
    if t == "attachment":
        a = d.get("attachment")
        if isinstance(a, dict) and a.get("type") == "queued_command":
            return _texts(a.get("prompt"))
    return []


def scan_transcript(path, offset, qid, max_bytes=SCAN_MAX):
    """(received?, new offset): look for the id's envelope in the transcript from byte
    offset on (complete lines only). A file shorter than offset was rewritten: start
    over at 0."""
    try:
        size = os.path.getsize(path)
    except OSError:
        return False, offset
    if size < offset:
        offset = 0
    if size == offset:
        return False, offset
    rx = marker_re(qid)
    try:
        with open(path, "rb") as fh:
            fh.seek(offset)
            chunk = fh.read(max_bytes)
    except OSError:
        return False, offset
    end = chunk.rfind(b"\n")
    if end < 0:
        # a full read without any line end is one record larger than max_bytes (a big
        # tool result or image); a receipt line is far smaller, so step over it instead
        # of waiting on it forever (the rest of that line fails to parse and is skipped)
        if len(chunk) >= max_bytes:
            return False, offset + len(chunk)
        return False, offset
    needle = qid.encode("ascii")
    for line in chunk[:end + 1].splitlines():
        if needle not in line:
            continue
        try:
            d = json.loads(line.decode("utf-8"))
        except Exception:
            continue
        if any(rx.search(t) for t in context_texts(d)):
            return True, offset + end + 1
    return False, offset + end + 1


# ---------------------------------------------------------------------------
# the per-profile notice flag: the sessionIds a delivered notice waits for
# ---------------------------------------------------------------------------
SID_RE = re.compile(r"[A-Za-z0-9._-]{1,128}")


def notice_flag_path(cfg_dir):
    return os.path.join(cfg_dir, "credo", NOTICE_FLAG)


def read_notice_flag(cfg_dir):
    try:
        with open(notice_flag_path(cfg_dir), "r", encoding="utf-8") as fh:
            return [s for s in fh.read(65536).split() if SID_RE.fullmatch(s)]
    except (OSError, ValueError):
        return []


def write_notice_flag(cfg_dir, sids):
    """Write the flag of profile cfg_dir: one sessionId per line (the prompt hook runs
    Python only for a session listed there); no sessions -> the flag is removed."""
    sids = sorted(set(s for s in sids if isinstance(s, str) and SID_RE.fullmatch(s)))
    path = notice_flag_path(cfg_dir)
    if not sids:
        try:
            os.unlink(path)
        except OSError:
            pass
        return
    d = os.path.dirname(path)
    os.makedirs(d, exist_ok=True)
    tmp = os.path.join(d, ".%s.tmp-%d-%s" % (NOTICE_FLAG, os.getpid(), secrets.token_hex(4)))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write("\n".join(sids) + "\n")
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def flag_remove_sid(cfg_dir, sid):
    """Take session sid off the flag of profile cfg_dir (its notices were shown)."""
    left = [s for s in read_notice_flag(cfg_dir) if s != sid]
    write_notice_flag(cfg_dir, left)


def notice_text(e, now=None):
    """One sender notice line for a delivered entry."""
    now = time.time() if now is None else now
    where = (" on %s" % e["sent_machine"]) if e.get("sent_machine") else ""
    rt = e.get("receipt_at") or e.get("done_at") or now
    return ("[credo-peer-lan outbox] Your queued message %s to %r%s was delivered: the session "
            "received it at %s, %s after it was queued." % (
                e["id"][:8], e["to"], where, local_time_text(rt), age_text(rt - e["queued_at"])))
