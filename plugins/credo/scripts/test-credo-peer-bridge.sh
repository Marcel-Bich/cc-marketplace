#!/bin/bash
# Tests for credo-peer-bridge.sh - the cross-profile peer discovery bridge.
#
# Everything runs against throwaway HOME/profile dirs in a temp tree. No real
# session is ever touched, nothing is installed, no daemon is started.
#
# It checks the N3 guard: the bridge mirrors a plain sibling-profile descriptor
# into the current profile, but must NOT mirror a sibling descriptor that carries
# the credo-peer-lan marker ("credoPeerLan") - those proxy descriptors belong to
# the LAN relay and bridging them would create a confusing double mirror.
#
# Usage: bash test-credo-peer-bridge.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRIDGE="$SCRIPT_DIR/../hooks/credo-peer-bridge.sh"
PY="$(command -v python3 || true)"
if [ -z "$PY" ]; then echo "SKIP: python3 not found"; exit 0; fi
if [ ! -f "$BRIDGE" ]; then echo "FAIL: $BRIDGE missing"; exit 1; fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/clb.XXXXXX")"

PIDS=""
cleanup() {
    for p in $PIDS; do kill -KILL "$p" 2>/dev/null || true; done
    rm -rf -- "$TMP"
}
trap cleanup EXIT

PASS=0
FAIL=0
ok() { # name cond(0=pass)
    if [ "$2" = "0" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; fi
}

# current profile and a sibling profile (both match the bridge's "$HOME"/.claude* glob)
HOME_DIR="$TMP/home"
CUR_CFG="$HOME_DIR/.claude"
SIB_CFG="$HOME_DIR/.claude-sibling"
mkdir -p "$CUR_CFG/sessions" "$SIB_CFG/sessions"

# two live processes so the sibling descriptors have alive pids (the bridge skips
# descriptors whose pid is not alive)
sleep 600 & PLAIN_PID=$!; PIDS="$PIDS $PLAIN_PID"
sleep 600 & LAN_PID=$!;   PIDS="$PIDS $LAN_PID"

# plain real-local descriptor (no marker) - the bridge SHOULD mirror this one
"$PY" - "$SIB_CFG/sessions/$PLAIN_PID.json" "$PLAIN_PID" <<'PYEOF'
import json, sys
path, pid = sys.argv[1], int(sys.argv[2])
json.dump({"pid": pid, "sessionId": "sid-plain",
           "messagingSocketPath": "/tmp/plain.sock", "name": "plain-session"},
          open(path, "w"))
PYEOF

# credo-peer-lan descriptor (marker is a real top-level key) - MUST NOT be mirrored
"$PY" - "$SIB_CFG/sessions/$LAN_PID.json" "$LAN_PID" <<'PYEOF'
import json, sys
path, pid = sys.argv[1], int(sys.argv[2])
json.dump({"pid": pid, "sessionId": "sid-lan",
           "messagingSocketPath": "/tmp/lan.sock", "name": "lan-session@remote",
           "credoPeerLan": True, "credoPeerLanFrom": "remote"},
          open(path, "w"))
PYEOF

# run the bridge against the current profile
HOME="$HOME_DIR" CLAUDE_CONFIG_DIR="$CUR_CFG" bash "$BRIDGE"

# the plain descriptor must be mirrored (present and carrying the bridge marker)
mirrored_plain=1
if [ -f "$CUR_CFG/sessions/$PLAIN_PID.json" ]; then
    grep -q '"credoPeerBridge"' "$CUR_CFG/sessions/$PLAIN_PID.json" 2>/dev/null && mirrored_plain=0
fi
ok "plain sibling descriptor is mirrored into the current profile" "$mirrored_plain"

# the credoPeerLan descriptor must NOT be mirrored
mirrored_lan=1
[ -e "$CUR_CFG/sessions/$LAN_PID.json" ] || mirrored_lan=0
ok "credoPeerLan sibling descriptor is NOT mirrored (bridge skips it)" "$mirrored_lan"

# --- more fixtures: pids above the largest possible pid_max (2^22) are never alive ---
DEAD1=5000001; DEAD2=5000002; DEAD3=5000003; DEAD4=5000004; DEAD5=5000005; DEAD6=5000006
mkdesc() { # path pid [extra-json-object]
    "$PY" - "$1" "$2" "${3:-{\}}" <<'PYEOF'
import json, sys
d = {"pid": int(sys.argv[2]), "sessionId": "sid-%s" % sys.argv[2], "name": "s-%s" % sys.argv[2]}
d.update(json.loads(sys.argv[3]))
json.dump(d, open(sys.argv[1], "w"))
PYEOF
}
field() { # path key -> value of a top-level key ("" when missing)
    "$PY" - "$1" "$2" <<'PYEOF'
import json, sys
try:
    print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except Exception:
    print("")
PYEOF
}
run_bridge() { HOME="$HOME_DIR" CLAUDE_CONFIG_DIR="$CUR_CFG" bash "$BRIDGE" </dev/null; }
CS="$CUR_CFG/sessions"; SS="$SIB_CFG/sessions"

# credoWinBridge sibling descriptor: never mirrored
sleep 600 & WIN_PID=$!; PIDS="$PIDS $WIN_PID"
mkdesc "$SS/$WIN_PID.json" "$WIN_PID" '{"credoWinBridge": true}'
# prune fixtures: ours + dead (removed), local without marker + dead (kept), the marker
# only as a value + dead (kept)
mkdesc "$CS/$DEAD1.json" "$DEAD1" '{"credoPeerBridge": true}'
mkdesc "$CS/$DEAD2.json" "$DEAD2"
mkdesc "$CS/$DEAD3.json" "$DEAD3" '{"note": "credoPeerBridge"}'
# a real local descriptor whose pid a sibling also lists: never overwritten
sleep 600 & LOCAL_PID=$!; PIDS="$PIDS $LOCAL_PID"
mkdesc "$CS/$LOCAL_PID.json" "$LOCAL_PID" '{"name": "local-real"}'
mkdesc "$SS/$LOCAL_PID.json" "$LOCAL_PID" '{"name": "sibling-copy"}'
# v1 symlinks: into a sibling sessions/ dir (removed), elsewhere (kept)
ln -s "$SS/$PLAIN_PID.json" "$CS/$DEAD4.json"
mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere/x.json" "$CS/$DEAD5.json"
# temp files: of a dead run (removed), of a live run (kept)
: > "$CS/.credo-bridge.1.tmp.$DEAD6"
: > "$CS/.credo-bridge.1.tmp.$LOCAL_PID"
# refresh: the sibling descriptor changes after the first mirror
mkdesc "$SS/$PLAIN_PID.json" "$PLAIN_PID" '{"name": "plain-renamed"}'
touch -d '+5 seconds' "$SS/$PLAIN_PID.json" 2>/dev/null || touch "$SS/$PLAIN_PID.json"

run_bridge; rc=$?
ok "bridge exits 0" "$rc"
[ -e "$CS/$WIN_PID.json" ]; ok "credoWinBridge sibling descriptor is NOT mirrored" "$(( $? == 0 ))"
[ -e "$CS/$DEAD1.json" ]; ok "own mirror of a dead session is pruned" "$(( $? == 0 ))"
[ -e "$CS/$DEAD2.json" ]; ok "local descriptor without marker is kept" "$?"
[ -e "$CS/$DEAD3.json" ]; ok "marker only as a value is not ours, kept" "$?"
[ "$(field "$CS/$LOCAL_PID.json" name)" = "local-real" ]; ok "real local descriptor is never overwritten" "$?"
[ -n "$(field "$CS/$LOCAL_PID.json" credoPeerBridge)" ]; ok "real local descriptor gets no marker" "$(( $? == 0 ))"
[ -L "$CS/$DEAD4.json" ]; ok "v1 symlink into a sibling sessions dir is removed" "$(( $? == 0 ))"
[ -L "$CS/$DEAD5.json" ]; ok "foreign symlink is kept" "$?"
[ -e "$CS/.credo-bridge.1.tmp.$DEAD6" ]; ok "temp file of a dead run is removed" "$(( $? == 0 ))"
[ -e "$CS/.credo-bridge.1.tmp.$LOCAL_PID" ]; ok "temp file of a live run is kept" "$?"
[ "$(field "$CS/$PLAIN_PID.json" name)" = "plain-renamed" ]; ok "newer sibling descriptor refreshes the mirror" "$?"
[ "$(field "$CS/$PLAIN_PID.json" credoPeerBridgeFrom)" = "$SIB_CFG" ]; ok "mirror names its origin profile" "$?"
[ -e "$CS/$PLAIN_PID.json" ]; ok "own mirror of a live session is kept" "$?"

# --- worst case from the field: many stale descriptors, a sessions dir shared through a
# symlinked profile, a loaded machine. The run must stay far below the 10 s hook timeout.
HOME_DIR="$TMP/home2"; CUR_CFG="$HOME_DIR/.claude"; CS="$CUR_CFG/sessions"
mkdir -p "$CS" "$HOME_DIR/.claude-other/sessions" "$HOME_DIR/.claude-alias"
ln -s "$CS" "$HOME_DIR/.claude-alias/sessions"           # same dir under a second profile name
"$PY" - "$CS" "$HOME_DIR/.claude-other/sessions" <<'PYEOF'
import json, os, sys
for i in range(400):                                 # stale descriptors, pids never alive
    for d in sys.argv[1:]:
        pid = 6000000 + i
        json.dump({"pid": pid, "sessionId": "sid-%d" % pid}, open(os.path.join(d, "%d.json" % pid), "w"))
PYEOF
sleep 600 & OTHER_PID=$!; PIDS="$PIDS $OTHER_PID"
mkdesc "$HOME_DIR/.claude-other/sessions/$OTHER_PID.json" "$OTHER_PID"
before="$(ls "$CS" | wc -l)"
t0=$(date +%s%N); run_bridge; rc=$?; t1=$(date +%s%N)
ms=$(( (t1 - t0) / 1000000 ))
ok "many stale descriptors: exit 0" "$rc"
[ "$ms" -lt 3000 ]; ok "many stale descriptors: finishes in under 3 s (took ${ms} ms)" "$?"
[ "$(field "$CS/$OTHER_PID.json" credoPeerBridge)" = "True" ]; ok "live peer behind many stale files is mirrored" "$?"
[ "$(ls "$CS" | wc -l)" -eq $(( before + 1 )) ]; ok "symlinked profile adds no self-mirror, stale local files untouched" "$?"
[ -z "$(grep -l credoPeerBridge "$CS"/6000*.json 2>/dev/null)" ]; ok "no local stale descriptor got a marker" "$?"

# --- an unreadable sibling sessions dir never stops the scan of the others
mkdir -p "$HOME_DIR/.claude-a-locked/sessions"; chmod 000 "$HOME_DIR/.claude-a-locked/sessions"
sleep 600 & AFTER_PID=$!; PIDS="$PIDS $AFTER_PID"
mkdesc "$HOME_DIR/.claude-other/sessions/$AFTER_PID.json" "$AFTER_PID"
run_bridge; rc=$?
chmod 700 "$HOME_DIR/.claude-a-locked/sessions"
ok "unreadable sibling: exit 0" "$rc"
[ -e "$CS/$AFTER_PID.json" ]; ok "unreadable sibling: later sibling is still mirrored" "$?"

# --- a file name with a pid larger than any C long never aborts the scan
printf '{"pid": 1}' > "$HOME_DIR/.claude-other/sessions/09999999999.json"
: > "$CS/.credo-bridge.1.tmp.99999999999999999999"
sleep 600 & BIG_PID=$!; PIDS="$PIDS $BIG_PID"
mkdesc "$HOME_DIR/.claude-other/sessions/$BIG_PID.json" "$BIG_PID"
run_bridge; rc=$?
ok "oversized pid name: exit 0" "$rc"
[ -e "$CS/$BIG_PID.json" ]; ok "oversized pid name: later live peer is still mirrored" "$?"
[ -e "$CS/.credo-bridge.1.tmp.99999999999999999999" ]; ok "oversized pid name: its temp file counts as dead" "$(( $? == 0 ))"
# a pid owned by another user (pid 1, a reused pid) counts as dead, like kill -0
if [ "$(id -u)" != "0" ]; then
    printf '{"pid": 1}' > "$HOME_DIR/.claude-other/sessions/1.json"
    run_bridge
    [ -e "$CS/1.json" ]; ok "another user's pid is not mirrored" "$(( $? == 0 ))"
fi

# --- pid reuse (#268): an ended or restarted instance whose pid now belongs to another
# process is not the session any more. Its sibling descriptor is not mirrored and our
# own mirror of it is pruned; a descriptor whose procStart matches is mirrored.
procstart() { local st; st="$(cat /proc/"$1"/stat 2>/dev/null)" || return 1; st="${st##*) }"; set -- $st; echo "${20}"; }
if [ -r "/proc/$$/stat" ]; then
    sleep 600 & REUSE_PID=$!; PIDS="$PIDS $REUSE_PID"
    sleep 600 & OWNR_PID=$!; PIDS="$PIDS $OWNR_PID"
    sleep 600 & MATCH_PID=$!; PIDS="$PIDS $MATCH_PID"
    mkdesc "$HOME_DIR/.claude-other/sessions/$REUSE_PID.json" "$REUSE_PID" '{"name": "alice", "procStart": "1"}'
    mkdesc "$CS/$OWNR_PID.json" "$OWNR_PID" '{"name": "alice", "procStart": "1", "credoPeerBridge": true}'
    mkdesc "$HOME_DIR/.claude-other/sessions/$MATCH_PID.json" "$MATCH_PID" \
        "{\"name\": \"alice\", \"procStart\": \"$(procstart "$MATCH_PID")\"}"
    run_bridge
    [ -e "$CS/$REUSE_PID.json" ]; ok "pid reuse: a sibling descriptor of an ended instance is not mirrored" "$(( $? == 0 ))"
    [ -e "$CS/$OWNR_PID.json" ]; ok "pid reuse: our mirror of an ended instance is pruned" "$(( $? == 0 ))"
    [ "$(field "$CS/$MATCH_PID.json" credoPeerBridge)" = "True" ]; ok "pid reuse: matching procStart is mirrored" "$?"
fi

# --- budget: fail-open, the next run finishes the work
sleep 600 & LATE_PID=$!; PIDS="$PIDS $LATE_PID"
mkdesc "$HOME_DIR/.claude-other/sessions/$LATE_PID.json" "$LATE_PID"
CREDO_PEER_BRIDGE_BUDGET=0 run_bridge; rc=$?
ok "budget 0: exit 0" "$rc"
[ -e "$CS/$LATE_PID.json" ]; ok "budget 0: work is skipped" "$(( $? == 0 ))"
run_bridge
[ -e "$CS/$LATE_PID.json" ]; ok "next run with budget mirrors the skipped peer" "$?"

# --- hard stop: a hanging Python is cut off shortly after the budget
STUB_DIR="$TMP/stub"; mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/python3" <<EOF
#!/bin/bash
case "\$*" in *credo-python*) exec "$PY" "\$@" ;; esac
exec sleep 30
EOF
chmod +x "$STUB_DIR/python3"
t0=$(date +%s%N)
PATH="$STUB_DIR:$PATH" CREDO_PEER_BRIDGE_BUDGET=1 HOME="$HOME_DIR" CLAUDE_CONFIG_DIR="$CUR_CFG" \
    bash "$BRIDGE" </dev/null >/dev/null 2>&1; rc=$?
t1=$(date +%s%N); ms=$(( (t1 - t0) / 1000000 ))
ok "hanging python: exit 0" "$rc"
[ "$ms" -lt 5000 ]; ok "hanging python: hook returns within 5 s (took ${ms} ms)" "$?"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
