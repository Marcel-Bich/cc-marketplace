#!/bin/bash
# A host BASH_ENV can prepend PATH dirs in every non-interactive bash and shadow the fake tmux (#294).
unset BASH_ENV ENV
# Tests for credo-voice-call.py and the voice call hold-off of the other pane writers.
#
# NOTHING real is ever typed into: tmux is a FAKE binary first on a restricted PATH (it records
# every call and serves invented pane fixtures), every target is a FAKE process this test starts
# itself (argv[0] "claude"), every config dir is a temp dir, ntfy is off. No real tmux pane is
# ever addressed and no real call is started.
#
# It checks:
#   - pure: call_line / call_state (footer row only, muted), assess(block_on_call),
#     result_of (ok line, error line, no echo yet), precheck
#   - the wake Pane probe holds off during a call unless plan["call_ok"]; self-restart's
#     idle probe passes block_on_call=True
#   - without --owner-order nothing is started (exit 3, no marker, no keys)
#   - call on an idle pane: "/voice call" typed literally into the own pane, verified, Enter,
#     result "Started a call with Claude." -> done
#   - call while a call runs: nothing typed; hangup / mute while no call runs: nothing typed
#   - hangup / mute / unmute during a call: typed although the call row is shown (the voice
#     tool is not held off), results recorded
#   - typed user text: gives up, nothing typed; no result line -> unconfirmed (exit 4)
#   - detached worker: done in the marker; status reads the call state; unknown --session
#     refused without keys
#
# Usage: bash test-credo-voice-call.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/credo-voice-call.py"
PY="$(command -v python3 || true)"
if [ -z "$PY" ]; then echo "SKIP: python3 not found"; exit 0; fi
[ -f "$HELPER" ] || { echo "FAIL: $HELPER missing"; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cvc.XXXXXX")"
export CREDO_PANE_LOCK_DIR="$TMP/pane-locks"
PIDS=""
cleanup() {
    for p in $PIDS; do kill -TERM "$p" 2>/dev/null || true; done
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

# --- pure ---------------------------------------------------------------------------
"$PY" - "$SCRIPT_DIR" "$HELPER" <<'PYEOF'
import importlib.util, sys
sys.path.insert(0, sys.argv[1])
import credo_pane_guard as g
s = importlib.util.spec_from_file_location("vc", sys.argv[2])
m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
R = "─" * 60
CALL = "  ✔ Call · listening · ctrl+x m to mute · ctrl+x h to hang up"
MUTED = "  ✔ Call muted · ctrl+x m to unmute · ctrl+x h to hang up"
idle = ["● Done.", "", R, "❯ ", R, "  ? for shortcuts"]
incall = ["● Done.", "", R, "❯ ", R, "  ? for shortcuts", "  ◯ general-purpose  Fixture audit", CALL]
st = g.call_state("\n".join(incall))
assert st["active"] and not st["muted"] and st["line"].startswith("✔ Call · listening"), st
assert g.call_state("\n".join(idle + [MUTED]))["muted"]
assert not g.call_state("\n".join(idle))["active"]
# a transcript row above the box that quotes the call row never counts
assert not g.call_state("\n".join([CALL.strip(), "Call · speaking"] + idle))["active"]
# a background agent whose description mentions a call is no call row
assert not g.call_state("\n".join(idle + ["  ◯ general-purpose  Check the Call indicator"]))["active"]
# no input box: the bottom rows are read
assert g.call_state("\n".join(["Do you want to proceed?", " ❯ 1. Yes", CALL]))["active"]
# the guard: block_on_call holds off, default does not
safe, why = g.assess("\n".join(incall), block_on_background=False, block_on_call=True)
assert not safe and why.startswith("voice call active: ✔ Call · listening"), why
assert g.assess("\n".join(incall), block_on_background=False)[0]
# result lines
cap = "\n".join(["❯ /voice call", "  ⎿  Started a call with Claude.", ""] + idle)
assert m.result_of(cap, "call") == (True, "Started a call with Claude."), m.result_of(cap, "call")
cap = "\n".join(["❯ /voice call", "  ⎿  No microphone found. Connect one, then run /voice call."] + idle)
assert m.result_of(cap, "call")[0] is False
cap = "\n".join(["❯ /voice hangup", "  ⎿  Ended the call.", "❯ /voice hangup"] + idle)
assert m.result_of(cap, "hangup") == (None, None), "an older result above a newer echo does not count"
assert m.result_of("\n".join(["● Done.", "", R, "❯ /voice call", R]), "call") == (None, None)
# an earlier identical command and its result still on screen: not taken for the new one
old = ["❯ /voice mute", "  ⎿  Muted the microphone.", "❯ /voice unmute", "  ⎿  Unmuted the microphone."]
before = m.echo_count("\n".join(old + idle), "mute")
assert before == 1
assert m.result_of("\n".join(old + idle), "mute", before) == (None, None), "stale result taken"
new = old + ["❯ /voice mute", "  ⎿  Muted the microphone."]
assert m.result_of("\n".join(new + idle), "mute", before) == (True, "Muted the microphone.")
assert m.result_of("\n".join(["❯ /voice unmute", "  ⎿  Unmuted the microphone."] + idle), "unmute")[0] is True
# precheck
on = {"active": True, "muted": False, "line": "✔ Call · listening"}
off = {"active": False, "muted": False, "line": None}
mu = {"active": True, "muted": True, "line": "✔ Call muted"}
assert m.precheck(on, "call")[0] == 0 and m.precheck(off, "call") is None
assert m.precheck(off, "hangup")[0] == 1 and m.precheck(on, "hangup") is None
assert m.precheck(mu, "mute")[0] == 0 and m.precheck(on, "mute") is None
assert m.precheck(on, "unmute")[0] == 0 and m.precheck(mu, "unmute") is None
PYEOF
ok "pure: call state, guard hold-off, result lines, precheck" "$?"

# the wake Pane probe passes block_on_call unless call_ok; self-restart passes it too
"$PY" - "$SCRIPT_DIR" <<'PYEOF'
import importlib.util, os, sys
sys.path.insert(0, sys.argv[1])
import credo_pane_guard as g
import credo_pane_wake as wk
seen = []
g.probe_pane = lambda *a, **k: (seen.append(k.get("block_on_call")) or (True, "ok"))
plan = {"pane": "%5", "socket": None, "target_pid": 1, "target_start": ""}
p = wk.Pane(plan, lambda *a: None, lambda: False, lambda m: None, wk.timing("X"))
p.probe()
plan["call_ok"] = True
p.probe()
assert seen == [True, False], seen
src = open(os.path.join(sys.argv[1], "credo-self-restart.py")).read()
assert src.count("pane_guard.probe_pane(pane, sock, block_on_call=True)") == 2
PYEOF
ok "hold-off: wake Pane probe and self-restart pass block_on_call" "$?"

# --- fakes ---------------------------------------------------------------------------
BASE="$TMP/base"; FT="$TMP/ftmux"; mkdir -p "$BASE" "$FT"
for t in python3 bash dirname cat mkdir mv cp sleep env kill rm printf tr sed grep head; do
    p="$(command -v "$t" 2>/dev/null)" && ln -s "$p" "$BASE/$t"
done
# fake tmux: records argv; display-message answers for $FAKE_PANE_ID; capture-pane serves the
# file named in $FAKE_STATE; send-keys -l renders the typed text into the input box (the call
# row stays under it while a call runs); Enter renders the echo, the result line of the typed
# /voice command (none with FAKE_NO_RESULT=1) and the pane after it (call row or not).
cat > "$FT/tmux" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$FAKE_TMUX_LOG"
[ "$1" = "-S" ] && shift 2
R="────────────────────────────────────────────────────────────"
case "$1" in
    display-message)
        [ "$4" = "$FAKE_PANE_ID" ] || exit 1
        printf '%s\t%s\t0\t0\n' "$4" "$(cat "$FAKE_PANE_PIDFILE")" ;;
    capture-pane)
        cat "$(cat "$FAKE_STATE")" ;;
    send-keys)
        if [ "$4" = "-l" ]; then
            foot="$(grep -E '(Call|hang up)' "$(cat "$FAKE_STATE")" | tail -1)"
            printf '%s\n' "● Done." "" "$R" "❯ $5" "$R" > "$FAKE_STATE.typed"
            [ -n "$foot" ] && printf '%s\n' "$foot" >> "$FAKE_STATE.typed"
            echo "$FAKE_STATE.typed" > "$FAKE_STATE"
            printf '%s' "$5" > "$FAKE_STATE.last"
        elif [ "$4" = "Enter" ]; then
            last="$(cat "$FAKE_STATE.last" 2>/dev/null)"
            case "$last" in
                "/voice call") res="Started a call with Claude."; after="$FAKE_DIR/incall.txt" ;;
                "/voice hangup") res="Ended the call."; after="$FAKE_DIR/idle.txt" ;;
                "/voice mute") res="Muted the microphone."; after="$FAKE_DIR/muted.txt" ;;
                "/voice unmute") res="Unmuted the microphone."; after="$FAKE_DIR/incall.txt" ;;
                *) res=""; after="$FAKE_DIR/idle.txt" ;;
            esac
            { printf '%s\n' "❯ $last"; [ -z "${FAKE_NO_RESULT:-}" ] && [ -n "$res" ] && printf '%s\n' "  ⎿  $res"; cat "$after"; } > "$FAKE_STATE.after"
            echo "$FAKE_STATE.after" > "$FAKE_STATE"
        fi ;;
esac
exit 0
EOF
chmod +x "$FT/tmux"
export FAKE_DIR="$TMP" FAKE_TMUX_LOG="$TMP/tmux.log" CREDO_VOICE_CALL_NTFY_URL=off CREDO_SKIP_ENSURE=1
export CREDO_VOICE_CALL_POLL=0.2 CREDO_VOICE_CALL_RECHECK=0.2 CREDO_VOICE_CALL_KEY_PAUSE=0.1 \
    CREDO_VOICE_CALL_CONFIRM_WAIT=1 CREDO_VOICE_CALL_RESULT_WAIT=1.5
export CREDO_GLOBAL="$TMP/global.yaml" CREDO_PROFILE="$TMP/none-profile" CREDO_PROJECT="$TMP/none-project"
: > "$CREDO_GLOBAL"
R="────────────────────────────────────────────────────────────"
CALLROW="  ✔ Call · listening · ctrl+x m to mute · ctrl+x h to hang up"
printf '%s\n' "● Done, fixture finished." "" "$R" "❯ " "$R" "  ? for shortcuts" > "$TMP/idle.txt"
printf '%s\n' "● Done, fixture finished." "" "$R" "❯ " "$R" "  ? for shortcuts" "$CALLROW" > "$TMP/incall.txt"
printf '%s\n' "● Done, fixture finished." "" "$R" "❯ " "$R" "  ? for shortcuts" "  ✔ Call muted · ctrl+x m to unmute · ctrl+x h to hang up" > "$TMP/muted.txt"
printf '%s\n' "● Done." "" "$R" "❯ a half typed user prompt" "$R" > "$TMP/typed.txt"
export FAKE_STATE="$TMP/state" FAKE_PANE_ID=%5

SID="aaaaaaaa-1111-2222-3333-cccccccccccc"
CFG="$TMP/cfg"; mkdir -p "$CFG/credo"
MARK="$CFG/credo/voice-call-$SID.json"
cat > "$TMP/fake_target.py" <<'PYEOF'
import time
for _ in range(1200):
    time.sleep(0.1)
PYEOF
(exec env CLAUDE_CONFIG_DIR="$CFG" TMUX=/tmp/fake-sock,1,0 TMUX_PANE=%5 bash -c 'exec -a claude "$0" "$@"' "$PY" "$TMP/fake_target.py") &
TGT=$!; PIDS="$PIDS $TGT"; echo "$TGT" > "$TMP/t.pid"; sleep 0.3
export FAKE_PANE_PIDFILE="$TMP/t.pid"

H() {
    env CREDO_VOICE_CALL_SESSION_ID=$SID CREDO_VOICE_CALL_TARGET_PID="$TGT" PATH="$FT:$BASE" "$PY" "$HELPER" "$@" 2>&1
}
reset() { echo "$1" > "$FAKE_STATE"; : > "$FAKE_TMUX_LOG"; rm -f "$FAKE_STATE.last" "$MARK"; }
keys() { grep -c 'send-keys' "$FAKE_TMUX_LOG"; }

# --- owner order required ---------------------------------------------------------------
reset "$TMP/idle.txt"
out="$(H call --foreground --delay 0)"; rc=$?
check "no --owner-order -> rc 3" "3" "$rc"
case "$out" in *"only on the owner's order"*"Nothing was started."*) ok "refusal message" 0 ;; *) ok "refusal message ($out)" 1 ;; esac
check "refusal sends no keys" "0" "$(keys)"
ok "refusal writes no marker" "$([ ! -e "$MARK" ] && echo 0 || echo 1)"

# --- status -------------------------------------------------------------------------
reset "$TMP/incall.txt"
out="$(H status)"; rc=$?
check "status rc 0" "0" "$rc"
case "$out" in *"pane %5"*"call:       active - ✔ Call · listening"*) ok "status shows the call" 0 ;; *) ok "status call ($out)" 1 ;; esac
check "status sends no keys" "0" "$(keys)"

# --- call on an idle pane ------------------------------------------------------------
reset "$TMP/idle.txt"
out="$(H call --owner-order --foreground --delay 0)"; rc=$?
check "call -> rc 0" "0" "$rc"
case "$out" in *"/voice call -> done (Started a call with Claude.)"*) ok "call result reported" 0 ;; *) ok "call result ($out)" 1 ;; esac
"$PY" - "$FAKE_TMUX_LOG" <<'PYEOF'
import sys
lines = open(sys.argv[1]).read().splitlines()
keys = [l for l in lines if " send-keys " in l]
assert keys == ["-S /tmp/fake-sock send-keys -t %5 -l /voice call",
                "-S /tmp/fake-sock send-keys -t %5 Enter"], keys
i, j = [n for n, l in enumerate(lines) if " send-keys " in l]
assert any(i < n < j and "capture-pane" in l for n, l in enumerate(lines)), "verified before Enter"
assert all("-t %5" in l for l in lines if "-t " in l)
PYEOF
ok "call: exact keys into the own pane only, verified before Enter" "$?"
grep -q '"status": "done"' "$MARK"; ok "call: marker done" "$?"

# --- call while a call runs / hangup while none runs: nothing typed ----------------------
reset "$TMP/incall.txt"
out="$(H call --owner-order --foreground --delay 0)"; rc=$?
check "call during a call -> rc 0" "0" "$rc"
case "$out" in *"already on a call"*) ok "call during a call: reported" 0 ;; *) ok "call during a call ($out)" 1 ;; esac
check "call during a call: no keys" "0" "$(keys)"
reset "$TMP/idle.txt"
out="$(H hangup --owner-order --foreground --delay 0)"; rc=$?
check "hangup without a call -> rc 1" "1" "$rc"
check "hangup without a call: no keys" "0" "$(keys)"

# --- hangup / mute / unmute during a call: the voice tool is not held off ---------------
reset "$TMP/incall.txt"
out="$(H mute --owner-order --foreground --delay 0)"; rc=$?
check "mute during a call -> rc 0" "0" "$rc"
case "$out" in *"done (Muted the microphone.)"*) ok "mute result" 0 ;; *) ok "mute result ($out)" 1 ;; esac
out="$(H unmute --owner-order --foreground --delay 0)"; rc=$?
check "unmute -> rc 0" "0" "$rc"
case "$out" in *"done (Unmuted the microphone.)"*) ok "unmute result" 0 ;; *) ok "unmute result ($out)" 1 ;; esac
out="$(H hangup --owner-order --foreground --delay 0)"; rc=$?
check "hangup during a call -> rc 0" "0" "$rc"
case "$out" in *"done (Ended the call.)"*) ok "hangup result" 0 ;; *) ok "hangup result ($out)" 1 ;; esac
check "mute, unmute, hangup typed" "3" "$(grep -c 'send-keys -t %5 -l /voice ' "$FAKE_TMUX_LOG")"

# --- typed user text: gives up, nothing typed -------------------------------------------
reset "$TMP/typed.txt"
out="$(H call --owner-order --foreground --delay 0 --timeout 1.2)"; rc=$?
check "typed text -> rc 1" "1" "$rc"
check "typed text: no keys" "0" "$(keys)"
grep -q '"status": "failed: not idle"' "$MARK"; ok "typed text: marker failed: not idle" "$?"

# --- no result line -> unconfirmed --------------------------------------------------------
reset "$TMP/idle.txt"
out="$(FAKE_NO_RESULT=1 H call --owner-order --foreground --delay 0)"; rc=$?
check "no result line -> rc 4" "4" "$rc"
grep -q '"status": "unconfirmed"' "$MARK"; ok "no result line: marker unconfirmed" "$?"

# --- detached worker -------------------------------------------------------------------
reset "$TMP/idle.txt"
out="$(H call --owner-order --delay 0.1)"; rc=$?
check "detached call -> rc 0" "0" "$rc"
case "$out" in *"End your turn now."*) ok "detached: tells the agent to end the turn" 0 ;; *) ok "detached end turn ($out)" 1 ;; esac
for _ in $(seq 1 50); do grep -q '"status": "done"' "$MARK" 2>/dev/null && break; sleep 0.2; done
grep -q '"status": "done"' "$MARK"; ok "detached: marker done" "$?"

# --- the call ended while the worker waited: re-checked before typing, nothing typed ----
reset "$TMP/incall.txt"
out="$(H hangup --owner-order --delay 1.5)"; rc=$?
check "detached hangup -> rc 0" "0" "$rc"
echo "$TMP/idle.txt" > "$FAKE_STATE"
for _ in $(seq 1 50); do grep -q '"status": "skipped"' "$MARK" 2>/dev/null && break; sleep 0.2; done
grep -q '"status": "skipped"' "$MARK"; ok "call ended meanwhile: marker skipped" "$?"
check "call ended meanwhile: no keys" "0" "$(keys)"

# --- unknown --session: refused, nothing typed ------------------------------------------
reset "$TMP/idle.txt"
out="$(CLAUDE_CONFIG_DIR="$CFG" H hangup --owner-order --session no-such-session --foreground)"; rc=$?
check "unknown session -> rc 1" "1" "$rc"
case "$out" in *"FAIL: session 'no-such-session'"*) ok "unknown session message" 0 ;; *) ok "unknown session ($out)" 1 ;; esac
check "unknown session: no keys" "0" "$(keys)"

echo "credo-voice-call: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
