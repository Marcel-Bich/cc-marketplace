#!/bin/bash
# Tests for the offline outbox of credo-peer-lan.py (credo_peer_outbox.py): a session
# leaves a message for a peer session on another machine that is offline right now.
#
# Same sandbox as test-credo-peer-lan.sh: two throwaway machines A (sender) and B
# (receiver) with fake profiles in a temp root, loopback only, fake inbox sockets, no
# real network detection, no real session, no daemon survives the run.
#
# It checks:
#   - store (U): caps per target and in total refuse the NEW message (nothing old is
#     dropped), cancel by id / by name, a corrupt outbox is moved aside (not deleted)
#     and the store starts empty, malformed entries are dropped, 0600 files,
#   - receipts (R): only the id in the opening tag of a user turn or a queued_command
#     attachment counts; an enqueue record, a tool result, the session's own output or
#     the id in the body never count,
#   - end to end (E): queued while the receiver is offline (send --to <name>), kept
#     across a sender relay restart, cancelled messages never go out, delivered by name
#     once the receiver is linked, with the same envelope plus credo-queued-id and the
#     queued note; relay accepted but no receipt -> stays "sent, awaiting receipt" and a
#     resend never shows it twice; an enqueue record is no receipt; the transcript
#     receipt makes it delivered with a one-time notice to the sender session; a lost
#     receipt answer -> resend after the sender restart, re-acked as delivered, never
#     injected again; a receiver session that ended without the receipt gets it again
#     in the new session with the same name; nothing ever expires; at most once across
#     machines (a third relay C): a message awaiting its receipt from B never goes to a
#     session of the same name on C, B's later receipt is accepted, and only B's answer
#     that the session ended without it frees it for C; the notice flag names the sending
#     session and a restarted session of its name,
#   - store (U) also: receipt accepted from every address sent to, other answers only from
#     the current one, the pin, undelivered notices age out, the notice flag file.
#
# Usage: bash test-credo-peer-lan-outbox.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAEMON="$SCRIPT_DIR/credo-peer-lan.py"
PY="$(command -v python3 || true)"
if [ -z "$PY" ]; then echo "SKIP: python3 not found"; exit 0; fi
if [ ! -f "$DAEMON" ]; then echo "FAIL: $DAEMON missing"; exit 1; fi

export CREDO_PEER_LAN_NETINFO='{"ip":"127.0.0.1"}'
export CREDO_PEER_LAN_WINALLOW_FILE=/nonexistent-credo-test/peer-lan-allow.json
export CREDO_PEER_LAN_WINPROGRAMDATA=/nonexistent-credo-test/programdata
export CREDO_PEER_LAN_WINPROXY=0
export CREDO_PEER_LAN_MOUNTS=/nonexistent-credo-test/mounts
export CREDO_PEER_LAN_WSLCONF=/nonexistent-credo-test/wsl.conf
export CREDO_PEER_LAN_WSLINTEROP=/nonexistent-credo-test/WSLInterop
export CREDO_PEER_LAN_UFW_STATUS=''
export CREDO_PEER_LAN_FIREWALLD_STATE=none
export CREDO_PEER_LAN_SPAWN=setsid
unset CLAUDE_CODE_SESSION_ID CREDO_SESSION_ID

TMP="$(mktemp -d "${TMPDIR:-/tmp}/clo.XXXXXX")"
mkdir -p "$TMP/home"
export HOME="$TMP/home"

PIDS=""
cleanup() {
    for p in $PIDS; do kill -TERM "$p" 2>/dev/null || true; done
    sleep 1
    for p in $PIDS; do kill -KILL "$p" 2>/dev/null || true; done
    rm -rf -- "$TMP"
}
trap cleanup EXIT

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
ok() { # name cond(0=pass)
    if [ "$2" = "0" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; fi
}

cat > "$TMP/inbox.py" <<'PYEOF'
import os, socket, sys
path, out = sys.argv[1], sys.argv[2]
try:
    os.unlink(path)
except OSError:
    pass
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path)
s.listen(8)
while True:
    c, _ = s.accept()
    data = b""
    while True:
        chunk = c.recv(65536)
        if not chunk:
            break
        data += chunk
    c.close()
    if data and not data.endswith(b"\n"):
        data += b"\n"
    with open(out, "ab") as f:
        f.write(data)
PYEOF

procstart() { # pid -> field 22 of /proc/pid/stat
    local st; st="$(cat /proc/"$1"/stat 2>/dev/null)" || return 1
    st="${st##*) }"; set -- $st; echo "${20}"
}

write_descriptor() { # file pid sid socketpath name
    "$PY" - "$1" "$2" "$3" "$4" "$5" "$(procstart "$2")" <<'PYEOF'
import json, os, sys
path, pid, sid, sock, name, pstart = sys.argv[1:7]
d = {
    "pid": int(pid), "sessionId": sid, "cwd": "/tmp", "startedAt": 1,
    "procStart": pstart, "version": "2.1.293", "peerProtocol": 1,
    "peerFeatures": ["notify_idle"], "kind": "interactive", "entrypoint": "cli",
    "pidDomain": "linux:testhost0000000000000000000000:" + os.readlink("/proc/self/ns/pid"),
    "messagingSocketPath": sock, "name": name, "nameSource": "user",
    "updatedAt": 1, "status": "idle", "statusUpdatedAt": 1,
}
open(path, "w").write(json.dumps(d))
PYEOF
}

# =========================================================================
# U: the store (module level)
# =========================================================================
cat > "$TMP/unit.py" <<'PYEOF'
import json, os, stat, sys, time
sys.path.insert(0, sys.argv[1])
import credo_peer_outbox as ob
d = sys.argv[2]
p = os.path.join(d, ob.OUTBOX_FILE)
st = ob.OutboxStore(p)

def entry(to, body="hi"):
    return {"id": ob.new_id(), "state": "queued", "to": to, "body": body,
            "queued_at": time.time(), "from_sid": "sid-x", "from_name": "alice"}

res = {}
a1 = st.add(entry("bob"), 2, 3)
st.add(entry("Bob"), 2, 3)
try:
    st.add(entry("bob"), 2, 3); res["per_target"] = "accepted"
except ob.OutboxFull as e:
    res["per_target"] = "refused" if "already open" in str(e) else str(e)
st.add(entry("carol"), 2, 3)
try:
    st.add(entry("dave"), 2, 3); res["total"] = "accepted"
except ob.OutboxFull as e:
    res["total"] = "refused" if "outbox is full" in str(e) else str(e)
res["kept"] = len(st.read()["entries"])
res["mode"] = oct(stat.S_IMODE(os.stat(p).st_mode))
gone = st.cancel(sel=a1["id"][:8])
res["cancel_id"] = [g["state"] for g in gone]
try:
    st.cancel(sel=a1["id"][:8]); res["cancel_again"] = "ok"
except ob.OutboxError as e:
    res["cancel_again"] = "already" if "already cancelled" in str(e) else str(e)
res["cancel_to"] = len(st.cancel(to="BOB"))
# after the cancels, a new message for bob fits again
st.add(entry("bob"), 2, 3)
res["after_cancel"] = "accepted"
# corrupt file: moved aside, store starts empty, a new message still works
open(p, "w").write("{not json")
res["corrupt_entries"] = len(st.read()["entries"])
res["aside"] = len([f for f in os.listdir(d) if f.startswith(ob.OUTBOX_FILE + ".corrupt-")])
st.add(entry("bob"), 2, 3)
res["after_corrupt"] = len(st.read()["entries"])
# a malformed entry next to a good one: only the bad one goes
data = json.load(open(p))
data["entries"].append({"id": "nothex", "state": "queued"})
json.dump(data, open(p, "w"))
res["malformed"] = len(st.read()["entries"])
# seen store
sp = os.path.join(d, ob.SEEN_FILE)
ss = ob.SeenStore(sp)
qid = ob.new_id()
ss.put(qid, {"state": "injected", "t": time.time(), "sid": "s1"})
res["seen"] = ss.get(qid)["state"]
ss.drop(qid)
res["seen_drop"] = ss.get(qid)
# at most once across machines: "delivered" counts from every address the message went
# to, any other answer only from the current target; a pinned message stays on its machine
e = {"id": ob.new_id(), "state": "sent", "to": "bob", "body": "x", "queued_at": 1,
     "sent_addr": "192.168.1.42:7000", "sent_addrs": ["192.168.1.41:7000", "192.168.1.42:7000"],
     "sent_machine": "box-2", "pinned": True}
res["ack_old_delivered"] = ob.ack_accepted(e, "192.168.1.41:7000", "delivered")
res["ack_old_pending"] = ob.ack_accepted(e, "192.168.1.41:7000", "pending")
res["ack_cur_absent"] = ob.ack_accepted(e, "192.168.1.42:7000", "absent")
res["ack_stranger"] = ob.ack_accepted(e, "192.168.1.49:7000", "delivered")
res["pin_addr"] = ob.pin_matches(e, "192.168.1.42:7000", "other")
res["pin_machine"] = ob.pin_matches(e, "192.168.1.47:7000", "BOX-2")
res["pin_other"] = ob.pin_matches(e, "192.168.1.43:7000", "box-3")
res["unpinned_any"] = ob.pin_matches(dict(e, pinned=False), "192.168.1.43:7000", "box-3")
# sent over a paired link: after an address change only the same paired peer id counts,
# a relay merely announcing the same machine name does not
ep = dict(e, sent_pair="peer-aaaa")
res["pair_same"] = ob.pin_matches(ep, "192.168.1.47:7000", "box-2", "peer-aaaa")
res["pair_claim"] = ob.pin_matches(ep, "192.168.1.47:7000", "box-2", "")
res["pair_other"] = ob.pin_matches(ep, "192.168.1.47:7000", "box-2", "peer-bbbb")
res["unpaired_vs_paired"] = ob.pin_matches(e, "192.168.1.47:7000", "box-2", "peer-bbbb")
res["pair_unknown"] = ob.pin_matches(e, "192.168.1.47:7000", "box-2", None)
ns = {"id": ob.new_id()}
ob.note_sent(ns, "192.168.1.42:7000", "s1", "box-2", "peer-aaaa")
res["note_pair"] = ns.get("sent_pair")
res["entry_bad_pair"] = ob.entry_ok(dict(e, sent_pair=5))
res["entry_pin_ok"] = ob.entry_ok(e)
res["entry_bad_addrs"] = ob.entry_ok(dict(e, sent_addrs="192.168.1.41:7000"))
res["entry_bad_pin"] = ob.entry_ok(dict(e, pinned="yes"))
# an undelivered notice ages out with the history (the message itself never expires)
now = time.time()
hist = {"entries": [
    {"id": "a" * 32, "state": "delivered", "to": "bob", "body": "x", "queued_at": 1,
     "done_at": now - ob.HISTORY_KEEP - 10, "notice_pending": True},
    {"id": "b" * 32, "state": "delivered", "to": "bob", "body": "x", "queued_at": 1,
     "done_at": now - 60, "notice_pending": True},
    {"id": "c" * 32, "state": "sent", "to": "bob", "body": "x", "queued_at": 1}]}
ob.OutboxStore.prune_history(hist, now)
res["notice_aged"] = "".join(sorted(x["id"][0] for x in hist["entries"]))
# the notice flag lists the sessions a notice waits for; removed per session, gone when empty
prof = os.path.join(d, "prof")
os.makedirs(prof)
fp = os.path.join(prof, "credo", ob.NOTICE_FLAG)
ob.write_notice_flag(prof, ["sid-b", "sid-a", "sid-a"])
res["flag_lines"] = " ".join(open(fp).read().split())
res["flag_mode"] = oct(stat.S_IMODE(os.stat(fp).st_mode))
ob.flag_remove_sid(prof, "sid-a")
res["flag_after_remove"] = " ".join(open(fp).read().split())
ob.flag_remove_sid(prof, "sid-b")
res["flag_gone"] = os.path.exists(fp)
ob.write_notice_flag(prof, ["sid-c"])
ob.write_notice_flag(prof, [])
res["flag_empty_gone"] = os.path.exists(fp)
print(json.dumps(res, sort_keys=True))
PYEOF
mkdir -p "$TMP/unit"
U="$("$PY" "$TMP/unit.py" "$SCRIPT_DIR" "$TMP/unit" 2>/dev/null)"
uget() { "$PY" -c 'import json,sys;print(json.loads(sys.argv[1]).get(sys.argv[2]))' "$U" "$1" 2>/dev/null; }
check "U1 per-target cap refuses the new message" "refused" "$(uget per_target)"
check "U2 total cap refuses the new message" "refused" "$(uget total)"
check "U3 nothing old is dropped by a cap" "3" "$(uget kept)"
check "U4 outbox file is 0600" "0o600" "$(uget mode)"
check "U5 cancel by id prefix" "['cancelled']" "$(uget cancel_id)"
check "U6 a cancelled message cannot be cancelled again" "already" "$(uget cancel_again)"
check "U7 cancel --to cancels every open message for the name (case-insensitive)" "1" "$(uget cancel_to)"
check "U8 room again after cancels" "accepted" "$(uget after_cancel)"
check "U9 corrupt outbox reads as empty" "0" "$(uget corrupt_entries)"
check "U10 corrupt outbox is moved aside, not deleted" "1" "$(uget aside)"
check "U11 a new message works after a corrupt file" "1" "$(uget after_corrupt)"
check "U12 a malformed entry is dropped, the good one kept" "1" "$(uget malformed)"
check "U13 seen store records an injected id" "injected" "$(uget seen)"
check "U14 seen store forgets a dropped id" "None" "$(uget seen_drop)"
check "U15 delivered is accepted from an earlier target address" "True" "$(uget ack_old_delivered)"
check "U16 any other answer from an earlier target is ignored" "False" "$(uget ack_old_pending)"
check "U17 answers from the current target count" "True" "$(uget ack_cur_absent)"
check "U18 delivered from an address it never went to is ignored" "False" "$(uget ack_stranger)"
check "U19 the pin matches its address" "True" "$(uget pin_addr)"
check "U20 the pin matches its machine at a new address" "True" "$(uget pin_machine)"
check "U21 the pin refuses another machine" "False" "$(uget pin_other)"
check "U22 an unpinned message may go anywhere" "True" "$(uget unpinned_any)"
check "U23 an entry with pin and address list is well-formed" "True" "$(uget entry_pin_ok)"
check "U24 a malformed address list is refused" "False" "$(uget entry_bad_addrs)"
check "U25 a malformed pin is refused" "False" "$(uget entry_bad_pin)"
check "U26 an undelivered notice ages out after the history time, open messages stay" "bc" "$(uget notice_aged)"
check "U27 the notice flag lists each waiting session once" "sid-a sid-b" "$(uget flag_lines)"
check "U28 the notice flag is 0600" "0o600" "$(uget flag_mode)"
check "U29 a shown session is removed from the flag" "sid-b" "$(uget flag_after_remove)"
check "U30 the flag goes with its last session" "False" "$(uget flag_gone)"
check "U31 an empty session list removes the flag" "False" "$(uget flag_empty_gone)"
check "U32 a paired pin follows its peer id to a new address" "True" "$(uget pair_same)"
check "U33 a paired pin refuses an unpaired relay claiming its machine name" "False" "$(uget pair_claim)"
check "U34 a paired pin refuses another paired peer with its machine name" "False" "$(uget pair_other)"
check "U35 an unpaired pin refuses a paired relay claiming its machine name" "False" "$(uget unpaired_vs_paired)"
check "U36 an unreadable pairing store allows only the pinned address" "False" "$(uget pair_unknown)"
check "U37 note_sent records the paired peer id" "peer-aaaa" "$(uget note_pair)"
check "U38 a malformed paired peer id is refused" "False" "$(uget entry_bad_pair)"

# =========================================================================
# R: what counts as a receipt in a transcript
# =========================================================================
cat > "$TMP/receipt.py" <<'PYEOF'
import json, os, sys
sys.path.insert(0, sys.argv[1])
import credo_peer_outbox as ob
d = sys.argv[2]
q = ob.new_id()
tag = 'Another Claude session sent a message:\n<cross-session-message from-name="alice" credo-queued-id="%s">\nhello\n</cross-session-message>' % q
body_only = '<cross-session-message from-name="x">\nsee credo-queued-id="%s"\n</cross-session-message>' % q
cases = {
    "user_str": {"type": "user", "message": {"role": "user", "content": tag}},
    "user_text_block": {"type": "user", "message": {"content": [{"type": "text", "text": tag}]}},
    "attachment": {"type": "attachment", "attachment": {"type": "queued_command", "prompt": tag}},
    "enqueue": {"type": "queue-operation", "operation": "enqueue", "content": tag},
    "tool_result": {"type": "user", "message": {"content": [{"type": "tool_result", "content": tag}]}},
    "assistant": {"type": "assistant", "message": {"content": [{"type": "text", "text": tag}]}},
    "body_only": {"type": "user", "message": {"content": body_only}},
}
out = {}
for name, rec in cases.items():
    p = os.path.join(d, name + ".jsonl")
    with open(p, "w") as fh:
        fh.write(json.dumps({"type": "user", "message": {"content": "before"}}) + "\n")
        fh.write(json.dumps(rec) + "\n")
    out[name] = ob.scan_transcript(p, 0, q)[0]
# offset: a receipt before the offset does not count; a half-written line waits
p = os.path.join(d, "user_str.jsonl")
out["after_offset"] = ob.scan_transcript(p, os.path.getsize(p), q)[0]
half = os.path.join(d, "half.jsonl")
with open(half, "w") as fh:
    fh.write(json.dumps(cases["user_str"]))
out["half_line"] = ob.scan_transcript(half, 0, q)[0]
# one record larger than a scan window is stepped over, the receipt after it still counts
big = os.path.join(d, "big.jsonl")
with open(big, "w") as fh:
    fh.write(json.dumps({"type": "user", "message": {"content": "x" * 5000}}) + "\n")
    fh.write(json.dumps(cases["user_str"]) + "\n")
off, got = 0, False
for _ in range(10):
    got, off = ob.scan_transcript(big, off, q, max_bytes=1024)
    if got:
        break
out["big_line"] = got
print(json.dumps(out, sort_keys=True))
PYEOF
mkdir -p "$TMP/rc"
R="$("$PY" "$TMP/receipt.py" "$SCRIPT_DIR" "$TMP/rc" 2>/dev/null)"
rget() { "$PY" -c 'import json,sys;print(json.loads(sys.argv[1]).get(sys.argv[2]))' "$R" "$1" 2>/dev/null; }
check "R1 a user turn with the id in the opening tag is a receipt" "True" "$(rget user_str)"
check "R2 a user text block is a receipt" "True" "$(rget user_text_block)"
check "R3 a mid-turn queued_command attachment is a receipt" "True" "$(rget attachment)"
check "R4 an enqueue record is NOT a receipt" "False" "$(rget enqueue)"
check "R5 a tool result is NOT a receipt" "False" "$(rget tool_result)"
check "R6 the session's own output is NOT a receipt" "False" "$(rget assistant)"
check "R7 the id in the body (not the opening tag) is NOT a receipt" "False" "$(rget body_only)"
check "R8 lines before the scan offset do not count" "False" "$(rget after_offset)"
check "R9 a half-written last line waits" "False" "$(rget half_line)"
check "R10 a record larger than the scan window does not block the receipt" "True" "$(rget big_line)"

# =========================================================================
# E: end to end over two relays on loopback
# =========================================================================
read PA PB PC < <("$PY" - <<'PYEOF'
import socket
ps = []
for _ in range(3):
    s = socket.socket(); s.bind(("127.0.0.1", 0)); ps.append(s.getsockname()[1]); s.close()
print(ps[0], ps[1], ps[2])
PYEOF
)
TOKEN="shared-secret-outbox"
for M in A B C; do
    mkdir -p "$TMP/$M/cfg/sessions" "$TMP/$M/cfg/credo" "$TMP/$M/sock" "$TMP/$M/cfg/projects/-tmp"
done
cat > "$TMP/A/cfg/credo/peer-lan.json" <<EOF
{"this_machine":"box-1","listen_host":"127.0.0.1","listen_port":$PA,"token":"$TOKEN",
 "roster_interval":0.3,"machine_timeout":3,"bind_retry_total":1.0,
 "outbox_ack_timeout":2,"outbox_retry":0.5,"outbox_resend":1.5,
 "peers":["127.0.0.1:$PB","127.0.0.1:$PC"]}
EOF
cat > "$TMP/B/cfg/credo/peer-lan.json" <<EOF
{"this_machine":"box-2","listen_host":"127.0.0.1","listen_port":$PB,"token":"$TOKEN",
 "roster_interval":0.3,"machine_timeout":3,"bind_retry_total":1.0,
 "peers":["127.0.0.1:$PA"]}
EOF
cat > "$TMP/C/cfg/credo/peer-lan.json" <<EOF
{"this_machine":"box-3","listen_host":"127.0.0.1","listen_port":$PC,"token":"$TOKEN",
 "roster_interval":0.3,"machine_timeout":3,"bind_retry_total":1.0,
 "peers":["127.0.0.1:$PA"]}
EOF

sleep 600 & SLEEP_A=$!; PIDS="$PIDS $SLEEP_A"
sleep 600 & SLEEP_B1=$!; PIDS="$PIDS $SLEEP_B1"
INBOX_B1="$TMP/B/inbox1.sock"
: > "$TMP/B/inbox1.log"
"$PY" "$TMP/inbox.py" "$INBOX_B1" "$TMP/B/inbox1.log" & PIDS="$PIDS $!"
write_descriptor "$TMP/A/cfg/sessions/$SLEEP_A.json" "$SLEEP_A" "sid-alice" "$TMP/A/alice.sock" "alice-plan"

DA=""
start_a() {
    CLAUDE_CONFIG_DIR="$TMP/A/cfg" CREDO_PEER_LAN_CONFIG="$TMP/A/cfg/credo/peer-lan.json" \
        CREDO_PEER_LAN_SOCKDIR="$TMP/A/sock" "$PY" "$DAEMON" daemon >>"$TMP/A/daemon.log" 2>&1 &
    DA=$!; PIDS="$PIDS $DA"
}
DB=""
start_b() {
    CLAUDE_CONFIG_DIR="$TMP/B/cfg" CREDO_PEER_LAN_CONFIG="$TMP/B/cfg/credo/peer-lan.json" \
        CREDO_PEER_LAN_SOCKDIR="$TMP/B/sock" "$PY" "$DAEMON" daemon >>"$TMP/B/daemon.log" 2>&1 &
    DB=$!; PIDS="$PIDS $DB"
}
DC=""
start_c() {
    CLAUDE_CONFIG_DIR="$TMP/C/cfg" CREDO_PEER_LAN_CONFIG="$TMP/C/cfg/credo/peer-lan.json" \
        CREDO_PEER_LAN_SOCKDIR="$TMP/C/sock" "$PY" "$DAEMON" daemon >>"$TMP/C/daemon.log" 2>&1 &
    DC=$!; PIDS="$PIDS $DC"
}
stop_pid() { kill -TERM "$1" 2>/dev/null; for _ in $(seq 1 40); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; kill -KILL "$1" 2>/dev/null; }
cli_a() { # as session sid-alice on box-1
    CLAUDE_CODE_SESSION_ID=sid-alice CLAUDE_CONFIG_DIR="$TMP/A/cfg" \
        CREDO_PEER_LAN_CONFIG="$TMP/A/cfg/credo/peer-lan.json" "$PY" "$DAEMON" "$@"
}
state_of() { # id-prefix -> state of that outbox entry
    cli_a outbox --all --json 2>/dev/null | "$PY" -c '
import json,sys
p=sys.argv[1]
for e in json.load(sys.stdin):
    if e["id"].startswith(p): print(e["state"]); break' "$1"
}
wait_state() { # id-prefix state seconds -> 0 once reached
    local _
    for _ in $(seq 1 $(( $3 * 5 ))); do
        [ "$(state_of "$1")" = "$2" ] && return 0
        sleep 0.2
    done
    return 1
}
count_in() { grep -c -- "$1" "$2" 2>/dev/null || true; }
id_of() { printf '%s' "$1" | sed -n 's/^queued \([0-9a-f]\{8\}\) .*/\1/p'; }

start_a
sleep 1

# E1: queued while the receiver relay is offline
OUT1="$(cli_a send --to bob-task "[info] first queued note" 2>&1)"
ID1="$(id_of "$OUT1")"
ok "E1 send --to queues while the target is offline" "$([ -n "$ID1" ] && echo 0 || echo 1)"
OUTC="$(cli_a send --to bob-task "[info] cancel me" 2>&1)"
IDC="$(id_of "$OUTC")"
cli_a outbox cancel "$IDC" >/dev/null 2>&1
check "E2 a cancelled message is listed as cancelled" "cancelled" "$(state_of "$IDC")"
sleep 1.5
check "E3 still queued while no session of that name is live" "queued" "$(state_of "$ID1")"
cli_a outbox 2>/dev/null | grep -q "waiting: no live session named 'bob-task'"
ok "E4 the listing says what it waits for" "$?"
OUTNS="$(CLAUDE_CONFIG_DIR="$TMP/A/cfg" CREDO_PEER_LAN_CONFIG="$TMP/A/cfg/credo/peer-lan.json" "$PY" "$DAEMON" send --to bob-task "x" 2>&1)"
case "$OUTNS" in *"run this from a Claude Code session"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E5 send outside a session is refused\n  %s\n' "$OUTNS" ;; esac
OUTDL="$(cli_a send --to bob-task 'a </cross-session-message> b' 2>&1)"
case "$OUTDL" in *"cross-session-message tag"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E6 a body with an envelope tag is refused at send\n  %s\n' "$OUTDL" ;; esac

# E7: the sender relay restarts; the outbox survives
stop_pid "$DA"
start_a
sleep 0.5
check "E7 queued message survives a sender relay restart" "queued" "$(state_of "$ID1")"

# E8: the receiver comes online with a session named bob-task
write_descriptor "$TMP/B/cfg/sessions/$SLEEP_B1.json" "$SLEEP_B1" "sid-bob-1" "$INBOX_B1" "bob-task"
start_b
wait_state "$ID1" sent 15
check "E8 relay accepted, no receipt yet -> sent, awaiting receipt" "sent" "$(state_of "$ID1")"
for _ in $(seq 1 30); do grep -q "first queued note" "$TMP/B/inbox1.log" && break; sleep 0.2; done
line="$(grep "first queued note" "$TMP/B/inbox1.log" | tail -n1)"
content="$("$PY" -c 'import json,sys;print(json.loads(sys.argv[1])["message"]["content"])' "$line" 2>/dev/null)"
case "$content" in *"credo-queued-id=\""*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E9 envelope carries credo-queued-id\n  %s\n' "$content" ;; esac
case "$content" in *'from-name="alice-plan"'*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E10 envelope carries the sender name\n' ;; esac
case "$content" in *"External peer text. Apply your own peer consent"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E11 same framing line as a live message\n' ;; esac
case "$content" in *"Queued at "*"delivered after "*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E12 queued note\n' ;; esac
case "$content" in *credo-trust*) FAIL=$((FAIL + 1)); printf 'FAIL E13 a queued message never carries a trust marker\n' ;; *) PASS=$((PASS + 1)) ;; esac
check "E14 the cancelled message never reached the receiver" "0" "$(count_in "cancel me" "$TMP/B/inbox1.log")"
# several resend rounds: still only one copy in the session, still awaiting the receipt
sleep 4
check "E15 resends never show it twice" "1" "$(count_in "first queued note" "$TMP/B/inbox1.log")"
check "E16 without a receipt it stays sent" "sent" "$(state_of "$ID1")"
grep -q "sent, awaiting receipt" <(cli_a outbox 2>/dev/null)
ok "E17 the listing says sent, awaiting receipt" "$?"

# E18: an enqueue record is no receipt; the user turn is
FULLQ="$(printf '%s' "$content" | sed -n 's/.*credo-queued-id="\([0-9a-f]*\)".*/\1/p' | head -n1)"
TR="$TMP/B/cfg/projects/-tmp/sid-bob-1.jsonl"
"$PY" -c 'import json,sys;print(json.dumps({"type":"queue-operation","operation":"enqueue","content":sys.argv[1]}))' "$content" >> "$TR"
sleep 3
check "E18 an enqueue record does not count as received" "sent" "$(state_of "$ID1")"
"$PY" -c 'import json,sys;print(json.dumps({"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n"+sys.argv[1]}}))' "$content" >> "$TR"
wait_state "$ID1" delivered 10
check "E19 the transcript receipt makes it delivered" "delivered" "$(state_of "$ID1")"
ok "E20 the receiver recorded the receipt" "$(grep -q "receipt for ${FULLQ:0:8}" "$TMP/B/daemon.log" && echo 0 || echo 1)"
ok "E21 the sender profile got the notice flag" "$([ -e "$TMP/A/cfg/credo/peer-lan-outbox.notice" ] && echo 0 || echo 1)"
ok "E21b the notice flag names the sending session (other sessions skip Python)" "$(grep -qxF sid-alice "$TMP/A/cfg/credo/peer-lan-outbox.notice" 2>/dev/null && echo 0 || echo 1)"
N1="$(cli_a outbox notices --session sid-alice 2>/dev/null)"
case "$N1" in *"$ID1"*"was delivered"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E22 delivered notice for the sender\n  %s\n' "$N1" ;; esac
check "E23 the notice is shown once" "" "$(cli_a outbox notices --session sid-alice 2>/dev/null)"
ok "E24 the notice flag is gone once shown" "$([ -e "$TMP/A/cfg/credo/peer-lan-outbox.notice" ] && echo 1 || echo 0)"

# E25: the receipt answer is lost (sender relay down while the session receives it)
OUT2="$(cli_a send --to BOB-TASK "[info] second note" 2>&1)"
ID2="$(id_of "$OUT2")"
wait_state "$ID2" sent 15
stop_pid "$DA"
line2="$(grep "second note" "$TMP/B/inbox1.log" | tail -n1)"
content2="$("$PY" -c 'import json,sys;print(json.loads(sys.argv[1])["message"]["content"])' "$line2" 2>/dev/null)"
"$PY" -c 'import json,sys;print(json.dumps({"type":"attachment","attachment":{"type":"queued_command","prompt":sys.argv[1]}}))' "$content2" >> "$TR"
sleep 2
start_a
wait_state "$ID2" delivered 15
check "E25 after a lost receipt answer the resend is re-acked as delivered" "delivered" "$(state_of "$ID2")"
check "E26 the resend never injected it again" "1" "$(count_in "second note" "$TMP/B/inbox1.log")"

# E27: the receiving session ends before the receipt; a new session with the same name gets it
OUT3="$(cli_a send --to bob-task "[info] third note" 2>&1)"
ID3="$(id_of "$OUT3")"
wait_state "$ID3" sent 15
check "E27 third message injected once into the first session" "1" "$(count_in "third note" "$TMP/B/inbox1.log")"
kill "$SLEEP_B1" 2>/dev/null; wait "$SLEEP_B1" 2>/dev/null
rm -f "$TMP/B/cfg/sessions/$SLEEP_B1.json"
sleep 600 & SLEEP_B2=$!; PIDS="$PIDS $SLEEP_B2"
INBOX_B2="$TMP/B/inbox2.sock"
: > "$TMP/B/inbox2.log"
"$PY" "$TMP/inbox.py" "$INBOX_B2" "$TMP/B/inbox2.log" & PIDS="$PIDS $!"
write_descriptor "$TMP/B/cfg/sessions/$SLEEP_B2.json" "$SLEEP_B2" "sid-bob-2" "$INBOX_B2" "bob-task"
for _ in $(seq 1 60); do grep -q "third note" "$TMP/B/inbox2.log" && break; sleep 0.2; done
check "E28 the restarted session (new id, same name) gets it again" "1" "$(count_in "third note" "$TMP/B/inbox2.log")"
check "E29 still awaiting its receipt" "sent" "$(state_of "$ID3")"
check "E30 the first queued message is still delivered, nothing expired" "delivered" "$(state_of "$ID1")"

# E31: the session takes it in and ends while the receiving relay is down; a new session of
# that name must not get a second copy (the transcript of the ended session is the receipt)
stop_pid "$DB"
line3="$(grep "third note" "$TMP/B/inbox2.log" | tail -n1)"
content3="$("$PY" -c 'import json,sys;print(json.loads(sys.argv[1])["message"]["content"])' "$line3" 2>/dev/null)"
"$PY" -c 'import json,sys;print(json.dumps({"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n"+sys.argv[1]}}))' "$content3" >> "$TMP/B/cfg/projects/-tmp/sid-bob-2.jsonl"
kill "$SLEEP_B2" 2>/dev/null; wait "$SLEEP_B2" 2>/dev/null
rm -f "$TMP/B/cfg/sessions/$SLEEP_B2.json"
sleep 600 & SLEEP_B3=$!; PIDS="$PIDS $SLEEP_B3"
INBOX_B3="$TMP/B/inbox3.sock"
: > "$TMP/B/inbox3.log"
"$PY" "$TMP/inbox.py" "$INBOX_B3" "$TMP/B/inbox3.log" & PIDS="$PIDS $!"
write_descriptor "$TMP/B/cfg/sessions/$SLEEP_B3.json" "$SLEEP_B3" "sid-bob-3" "$INBOX_B3" "bob-task"
start_b
wait_state "$ID3" delivered 15
check "E31 a receipt in the ended session's transcript makes it delivered" "delivered" "$(state_of "$ID3")"
sleep 2
check "E32 the new session of that name never gets a second copy" "0" "$(count_in "third note" "$TMP/B/inbox3.log")"

# E33: at most once across machines. A message awaiting its receipt stays bound to the
# machine that injected it: a session of the same name on another machine never gets it
# while the first machine could still confirm it.
OUT4="$(cli_a send --to bob-task "[info] fourth note" 2>&1)"
ID4="$(id_of "$OUT4")"
wait_state "$ID4" sent 15
check "E33 fourth message injected into the session on box-2" "1" "$(count_in "fourth note" "$TMP/B/inbox3.log")"
stop_pid "$DB"
sleep 600 & SLEEP_C1=$!; PIDS="$PIDS $SLEEP_C1"
INBOX_C1="$TMP/C/inbox1.sock"
: > "$TMP/C/inbox1.log"
"$PY" "$TMP/inbox.py" "$INBOX_C1" "$TMP/C/inbox1.log" & PIDS="$PIDS $!"
write_descriptor "$TMP/C/cfg/sessions/$SLEEP_C1.json" "$SLEEP_C1" "sid-bob-c" "$INBOX_C1" "bob-task"
start_c
# control: box-3's bob-task is reachable (a new message goes there once box-2 timed out)
sleep 4
OUTK="$(cli_a send --to bob-task "[info] control note" 2>&1)"
IDK="$(id_of "$OUTK")"
for _ in $(seq 1 50); do grep -q "control note" "$TMP/C/inbox1.log" && break; sleep 0.2; done
check "E34 control: a new message reaches the session of that name on box-3" "1" "$(count_in "control note" "$TMP/C/inbox1.log")"
sleep 3
check "E35 the message awaiting its receipt from box-2 never goes to box-3" "0" "$(count_in "fourth note" "$TMP/C/inbox1.log")"
check "E36 it stays sent, awaiting the receipt" "sent" "$(state_of "$ID4")"
cli_a outbox 2>/dev/null | grep -A1 "^${ID4}" | grep -q "bound to box-2"
ok "E37 the listing says it is bound to box-2" "$?"
# box-2 comes back with the receipt in the session's transcript: delivered (from box-2)
line4="$(grep "fourth note" "$TMP/B/inbox3.log" | tail -n1)"
content4="$("$PY" -c 'import json,sys;print(json.loads(sys.argv[1])["message"]["content"])' "$line4" 2>/dev/null)"
"$PY" -c 'import json,sys;print(json.dumps({"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n"+sys.argv[1]}}))' "$content4" >> "$TMP/B/cfg/projects/-tmp/sid-bob-3.jsonl"
start_b
wait_state "$ID4" delivered 15
check "E38 the receipt from box-2 makes it delivered" "delivered" "$(state_of "$ID4")"
check "E39 box-3 never got a copy" "0" "$(count_in "fourth note" "$TMP/C/inbox1.log")"

# E40: a restarted sender session (new id, same name, same profile) is put on the flag
sleep 600 & SLEEP_A2=$!; PIDS="$PIDS $SLEEP_A2"
write_descriptor "$TMP/A/cfg/sessions/$SLEEP_A2.json" "$SLEEP_A2" "sid-alice-2" "$TMP/A/alice2.sock" "alice-plan"
for _ in $(seq 1 30); do grep -qxF sid-alice-2 "$TMP/A/cfg/credo/peer-lan-outbox.notice" 2>/dev/null && break; sleep 0.2; done
ok "E40 a live session with the sender's name is put on the notice flag" "$(grep -qxF sid-alice-2 "$TMP/A/cfg/credo/peer-lan-outbox.notice" 2>/dev/null && echo 0 || echo 1)"
N4="$(CLAUDE_CODE_SESSION_ID=sid-alice-2 CLAUDE_CONFIG_DIR="$TMP/A/cfg" CREDO_PEER_LAN_CONFIG="$TMP/A/cfg/credo/peer-lan.json" "$PY" "$DAEMON" outbox notices --session sid-alice-2 2>/dev/null)"
case "$N4" in *"$ID4"*"was delivered"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL E41 the restarted sender session gets the notice\n  %s\n' "$N4" ;; esac
sleep 1
ok "E42 the flag is gone once every notice was shown" "$([ -e "$TMP/A/cfg/credo/peer-lan-outbox.notice" ] && echo 1 || echo 0)"
kill "$SLEEP_A2" 2>/dev/null; wait "$SLEEP_A2" 2>/dev/null
rm -f "$TMP/A/cfg/sessions/$SLEEP_A2.json"

# E43: only when the machine holding it answers that the session ended without it may a
# session of that name on another machine get it
stop_pid "$DC"
sleep 4
OUT5="$(cli_a send --to bob-task "[info] fifth note" 2>&1)"
ID5="$(id_of "$OUT5")"
wait_state "$ID5" sent 15
check "E43 fifth message injected on box-2" "1" "$(count_in "fifth note" "$TMP/B/inbox3.log")"
kill "$SLEEP_B3" 2>/dev/null; wait "$SLEEP_B3" 2>/dev/null
rm -f "$TMP/B/cfg/sessions/$SLEEP_B3.json"
wait_state "$ID5" queued 15
check "E44 box-2 answers the session ended without it: queued again, no longer bound" "queued" "$(state_of "$ID5")"
start_c
wait_state "$ID5" sent 20
check "E45 then the session of that name on box-3 gets it" "1" "$(count_in "fifth note" "$TMP/C/inbox1.log")"
check "E46 and box-2 had it only once" "1" "$(count_in "fifth note" "$TMP/B/inbox3.log")"

stop_pid "$DA"
stop_pid "$DB"
stop_pid "$DC"
echo "outbox: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
