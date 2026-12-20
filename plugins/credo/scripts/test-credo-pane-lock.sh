#!/bin/bash
# A host BASH_ENV can prepend PATH dirs in every non-interactive bash and shadow the fake tmux (#294).
unset BASH_ENV ENV
# Tests for credo_pane_lock.py - the one typing lock per tmux pane shared by every credo
# writer (reminder, self-compact, self-reload, self-restart, owner-type) - and its use in
# credo_pane_wake.py, credo-self-restart.py and credo_owner_type.py.
#
# NOTHING real is ever typed into: tmux is a FAKE binary first on a restricted PATH (the input
# box is a file, Enter submits it into a log), the pane id and socket are invented, every lock
# lives in a temp dir. No real tmux pane is ever addressed.
#
# It checks:
#   - the lock: same file for every writer of a pane (socket None = the default socket), a
#     different file per pane and per socket, exclusive across processes, reentrant inside one
#     process, dropped when the holding process dies, a directory that is not private to the
#     user is never used (the lock is skipped then)
#   - the regression (two writers on one pane): a reminder burst (send_whole) and a typed
#     /compact line (type_and_enter), both started at the same moment against one empty input
#     field, with a slow pane between the empty check and the typing: each text is submitted
#     on its own, the field never holds both texts, nothing is left in the field
#   - after Enter the field shows the own text next to foreign text (it was not submitted):
#     type_and_enter reports "failed: left in field" and deletes nothing
#   - nudge does not type while another writer holds the lock
#   - owner-type refuses with pane-busy while another writer holds the lock
#   - self-restart takes the lock after the idle wait (lock_idle_pane) and waits for a holder
#
# Usage: bash test-credo-pane-lock.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="$(command -v python3 || true)"
if [ -z "$PY" ]; then echo "SKIP: python3 not found"; exit 0; fi
for f in credo_pane_lock.py credo_pane_wake.py credo_owner_type.py credo-self-restart.py; do
    [ -f "$SCRIPT_DIR/$f" ] || { echo "FAIL: $f missing"; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cpl.XXXXXX")"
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

export CREDO_PANE_LOCK_DIR="$TMP/locks"
export PYTHONDONTWRITEBYTECODE=1

# --- the lock itself --------------------------------------------------------------------
cat > "$TMP/unit.py" <<'PYEOF'
import os, subprocess, sys, time
sys.path.insert(0, sys.argv[1])
import credo_pane_lock as L

out = []
def t(name, cond):
    out.append("%s %s" % ("ok" if cond else "FAIL", name))

t("same pane and socket -> same file",
  L.lock_name("%5", "/tmp/s/default") == L.lock_name("%5", "/tmp/s/default"))
t("no socket = the default socket", L.lock_name("%5") == L.lock_name("%5", L.default_socket()))
t("other pane -> other file", L.lock_name("%5", "/tmp/s/a") != L.lock_name("%6", "/tmp/s/a"))
t("other socket -> other file", L.lock_name("%5", "/tmp/s/a") != L.lock_name("%5", "/tmp/s/b"))
t("not a pane id -> disabled", not L.PaneLock("main:0.1").enabled)

a = L.PaneLock("%5", "/tmp/fake-sock")
t("enabled in a private dir", a.enabled and a.path.startswith(os.environ["CREDO_PANE_LOCK_DIR"]))
t("acquire", a.acquire(0))
b = L.PaneLock("%5", "/tmp/fake-sock")
t("reentrant in one process", b.acquire(0) and L.held_by_me("%5", "/tmp/fake-sock"))
b.release()
t("still held after the inner release", L.held_by_me("%5", "/tmp/fake-sock"))
probe = ("import sys; sys.path.insert(0, %r); import credo_pane_lock as L; "
         "print(L.PaneLock('%%5', '/tmp/fake-sock').acquire(0.3))" % sys.argv[1])
r = subprocess.run([sys.executable, "-c", probe], capture_output=True, text=True)
t("another process cannot take it", r.stdout.strip() == "False")
a.release()
t("released", not L.held_by_me("%5", "/tmp/fake-sock"))
r = subprocess.run([sys.executable, "-c", probe], capture_output=True, text=True)
t("another process takes it after release", r.stdout.strip() == "True")

# a holder that dies leaves no stale lock
hold = ("import sys, time; sys.path.insert(0, %r); import credo_pane_lock as L; "
        "L.PaneLock('%%7', '/tmp/fake-sock').acquire(0); print('held', flush=True); "
        "time.sleep(30)" % sys.argv[1])
p = subprocess.Popen([sys.executable, "-c", hold], stdout=subprocess.PIPE, text=True)
p.stdout.readline()
c = L.PaneLock("%7", "/tmp/fake-sock")
t("held by a live process", not c.acquire(0.2))
p.kill(); p.wait()
t("free once the holder died", c.acquire(1.0))
c.release()

# should_stop ends the wait early
p = subprocess.Popen([sys.executable, "-c", hold.replace("%7", "%8")], stdout=subprocess.PIPE,
                     text=True)
p.stdout.readline()
t0 = time.time()
t("should_stop ends the wait", not L.PaneLock("%8", "/tmp/fake-sock").acquire(
    10, should_stop=lambda: True) and time.time() - t0 < 2)
try:
    with L.PaneLock("%8", "/tmp/fake-sock").held(0.2):
        t("held() raises Busy", False)
except L.Busy:
    t("held() raises Busy", True)
p.kill(); p.wait()

# a shared (group-writable) directory is never used
bad = os.path.join(os.environ["CREDO_PANE_LOCK_DIR"] + "-shared")
os.makedirs(bad, exist_ok=True)
os.chmod(bad, 0o777)
os.environ["CREDO_PANE_LOCK_DIR"] = bad
d = L.PaneLock("%5", "/tmp/fake-sock")
t("a shared lock dir is not used", not d.enabled and d.acquire(0))
d.release()
print("\n".join(out))
PYEOF
while read -r res name; do
    if [ "$res" = ok ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL lock: $name"; fi
done < <("$PY" "$TMP/unit.py" "$SCRIPT_DIR" 2>&1)

# --- fake tmux: the input box is $FAKE_BUF, Enter submits it into $FAKE_SUBMITS --------------
BASE="$TMP/base"; FT="$TMP/ftmux"; mkdir -p "$BASE" "$FT"
for t in python3 bash cat sleep printf grep date flock rm; do
    p="$(command -v "$t" 2>/dev/null)" && ln -s "$p" "$BASE/$t"
done
cat > "$FT/tmux" <<'EOF'
#!/bin/bash
[ "$1" = "-S" ] && shift 2
R="────────────────────────────────────────────────────────────"
# every change of the box runs under one file lock (the fake pane is one terminal)
exec 9>>"$FAKE_BUF.fakelock"; flock 9
case "$1" in
    display-message)
        [ "$4" = "%5" ] || exit 1
        printf '%s\t%s\t0\t0\n' "$4" "$$" ;;
    capture-pane)
        printf '%s\n' "● Done." "" "$R" "❯ $(cat "$FAKE_BUF" 2>/dev/null)" "$R" "  ? for shortcuts" ;;
    send-keys)
        [ "$3" = "%5" ] || exit 1
        case "$4" in
            -l) txt="$5"; [ "$txt" = "--" ] && txt="$6"
                printf '%s' "$txt" >> "$FAKE_BUF"
                printf '%s\n' "$(cat "$FAKE_BUF")" >> "$FAKE_BUFLOG" ;;
            Enter)
                buf="$(cat "$FAKE_BUF" 2>/dev/null)"
                if [ -n "${FAKE_ENTER_MIX:-}" ]; then
                    # the owner typed in front meanwhile: Enter submits nothing
                    printf '%s%s' "$FAKE_ENTER_MIX" "$buf" > "$FAKE_BUF"
                elif [ -n "$buf" ]; then
                    printf '%s\n' "$buf" >> "$FAKE_SUBMITS"; : > "$FAKE_BUF"
                fi ;;
            End) ;;
            *) n=$(( $# - 3 )); buf="$(cat "$FAKE_BUF" 2>/dev/null)"
               if [ "$n" -ge "${#buf}" ]; then : > "$FAKE_BUF"
               else printf '%s' "${buf:0:$(( ${#buf} - n ))}" > "$FAKE_BUF"; fi ;;
        esac ;;
esac
exit 0
EOF
chmod +x "$FT/tmux"
export PATH="$FT:$BASE"
export FAKE_BUF="$TMP/buf.txt" FAKE_SUBMITS="$TMP/submits.txt" FAKE_BUFLOG="$TMP/buflog.txt"
: > "$FAKE_BUF"; : > "$FAKE_SUBMITS"; : > "$FAKE_BUFLOG"

# A writer as the reminder and self-compact run it: typing_turn (idle wait, lock, last check),
# then send_whole (burst) or type_and_enter (typed line). $SLOW_PROBE seconds pass after every
# probe that found the pane safe: the moment between the empty check and the typing, made long
# so two writers that start together both pass their check before either types.
cat > "$TMP/writer.py" <<'PYEOF'
import os, sys, time
sys.path.insert(0, sys.argv[1])
import credo_pane_wake as wk
kind, text, start = sys.argv[2], sys.argv[3], float(sys.argv[4])
plan = {"pane": "%5", "socket": "/tmp/fake-sock", "target_pid": 1, "target_start": ""}
logf = open(os.environ["WRITER_LOG"], "a")
def log(msg):
    logf.write("%s %s\n" % (kind, msg)); logf.flush()

class SlowPane(wk.Pane):
    def probe(self, expect=None):
        safe, why = wk.Pane.probe(self, expect)
        if safe and expect is None:
            time.sleep(float(os.environ.get("SLOW_PROBE", "0")))
        return safe, why

pane = SlowPane(plan, lambda *a: None, lambda: False, log, wk.timing("CPL"))
while time.time() < start:
    time.sleep(0.01)
try:
    with wk.typing_turn(pane, 20):
        if kind == "burst":
            ok = wk.send_whole(pane, text)
        else:
            ok = wk.type_and_enter(pane, text)
    print("%s %s" % (kind, "ok" if ok else "unconfirmed"))
except wk.StepFailed as exc:
    print("%s %s: %s" % (kind, exc.status, exc.detail))
PYEOF
export CPL_POLL=0.1 CPL_RECHECK=0.1 CPL_KEY_PAUSE=0.1 CPL_CONFIRM_WAIT=1.5 CPL_TYPE_PAUSE=0.02 \
    CPL_LOCK_WAIT=20 WRITER_LOG="$TMP/writers.log" SLOW_PROBE=0.6
REM="[credo-reminder] Check yourself against what we agreed (an invented reminder text)."
CMP="/compact Afterwards reload HANDOFF.md (secured by compact-plus) and continue from it."
START="$("$PY" -c 'import time; print(time.time() + 1.0)')"
"$PY" "$TMP/writer.py" "$SCRIPT_DIR" burst "$REM" "$START" > "$TMP/w1.out" 2>&1 &
W1=$!; PIDS="$PIDS $W1"
"$PY" "$TMP/writer.py" "$SCRIPT_DIR" type "$CMP" "$START" > "$TMP/w2.out" 2>&1 &
W2=$!; PIDS="$PIDS $W2"
wait "$W1"; wait "$W2"
check "two writers: the reminder burst was submitted" "burst ok" "$(cat "$TMP/w1.out")"
check "two writers: the /compact line was submitted" "type ok" "$(cat "$TMP/w2.out")"
check "two writers: exactly two submits" "2" "$(grep -c '' "$FAKE_SUBMITS")"
check "two writers: the reminder submitted on its own" "1" "$(grep -cxF -- "$REM" "$FAKE_SUBMITS")"
check "two writers: the /compact line submitted on its own" "1" "$(grep -cxF -- "$CMP" "$FAKE_SUBMITS")"
both=0
while IFS= read -r line; do
    case "$line" in *"[credo-reminder]"*"/compact"*|*"/compact"*"[credo-reminder]"*) both=1 ;; esac
done < "$FAKE_BUFLOG"
check "two writers: the field never held both texts" "0" "$both"
check "two writers: the field is empty at the end" "" "$(cat "$FAKE_BUF")"

# --- after Enter the own text sits next to foreign text: report, delete nothing ----------------
: > "$FAKE_BUF"; : > "$FAKE_SUBMITS"
out="$(FAKE_ENTER_MIX="[Pasted text #5]" SLOW_PROBE=0 "$PY" "$TMP/writer.py" "$SCRIPT_DIR" type "$CMP" 0)"
case "$out" in "type failed: left in field:"*) r=0 ;; *) r=1 ;; esac
check "mixed after Enter: reported as left in field" "0" "$r"
check "mixed after Enter: nothing submitted" "0" "$(grep -c '' "$FAKE_SUBMITS")"
check "mixed after Enter: the foreign text is not deleted" "[Pasted text #5]$CMP" "$(cat "$FAKE_BUF")"

# --- nudge, owner-type and self-restart wait for / refuse on a held lock ---------------------
: > "$FAKE_BUF"
cat > "$TMP/others.py" <<'PYEOF'
import importlib.util, os, subprocess, sys, time
here = sys.argv[1]
sys.path.insert(0, here)
import credo_pane_lock as L
import credo_pane_wake as wk
import credo_owner_type as ot

out = []
def t(name, cond):
    out.append("%s %s" % ("ok" if cond else "FAIL", name))

hold = ("import sys, time; sys.path.insert(0, %r); import credo_pane_lock as L; "
        "L.PaneLock('%%5', '/tmp/fake-sock').acquire(0); print('held', flush=True); "
        "time.sleep(float(sys.argv[1]))" % here)

def holder(seconds):
    p = subprocess.Popen([sys.executable, "-c", hold, str(seconds)], stdout=subprocess.PIPE,
                         text=True)
    p.stdout.readline()
    return p

plan = {"pane": "%5", "socket": "/tmp/fake-sock", "target_pid": 1, "target_start": ""}
tim = dict(wk.timing("CPL"), lock_wait=0.3)
pane = wk.Pane(plan, lambda *a: None, lambda: False, lambda m: None, tim)
wake_file = os.path.join(os.environ["TMPDIR_T"], "wake")
open(wake_file, "w").close()
p = holder(30)
res = wk.nudge(pane, wake_file)
t("nudge: not re-sent while another writer holds the lock", "another credo writer" in res)
t("nudge: nothing typed", open(os.environ["FAKE_BUF"]).read() == "")
try:
    with wk._pane_locked(pane):
        t("type step: refused while the lock is held", False)
except wk.StepFailed as exc:
    t("type step: refused while the lock is held", exc.status == "failed: not idle")

try:
    ot.pane_lock({"pane": "%5", "socket": "/tmp/fake-sock"}, {"lock_wait": 0.3})
    t("owner-type: pane-busy while the lock is held", False)
except ot.Refused as exc:
    t("owner-type: pane-busy while the lock is held", exc.code == "pane-busy")
p.kill(); p.wait()
lk = ot.pane_lock({"pane": "%5", "socket": "/tmp/fake-sock"}, {"lock_wait": 0.3})
t("owner-type: takes the free lock", L.held_by_me("%5", "/tmp/fake-sock"))
lk.release()

spec = importlib.util.spec_from_file_location("sr", os.path.join(here, "credo-self-restart.py"))
sr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sr)
sr.log = lambda m: None
calls = []
sr.wait_idle = lambda plan: calls.append(1)
sr.pane_owner_error = lambda *a: None
sr.marker_cancelled = lambda plan: False
rplan = {"method": "tmux", "method_details": {"pane": "%5", "socket": "/tmp/fake-sock"},
         "target_pid": 1, "target_start": ""}
os.environ["CREDO_SELF_RESTART_LOCK_WAIT"] = "5"
p = holder(0.8)
t0 = time.time()
err, lk = sr.lock_idle_pane(rplan)
t("self-restart: waits for the holder, then holds the lock",
  err is None and lk is not None and L.held_by_me("%5", "/tmp/fake-sock") and
  time.time() - t0 >= 0.5)
lk.release()
p.wait()
# a holder that keeps the lock past the idle timeout ends the wait (one deadline in all)
os.environ["CREDO_SELF_RESTART_LOCK_WAIT"] = "0.3"
os.environ["CREDO_SELF_RESTART_IDLE_TIMEOUT"] = "1"
p = holder(5)
t0 = time.time()
err, lk = sr.lock_idle_pane(rplan)
t("self-restart: gives up at the idle timeout while the lock stays busy",
  lk is None and (err or "").startswith("timeout") and time.time() - t0 < 4)
p.kill(); p.wait()
del os.environ["CREDO_SELF_RESTART_IDLE_TIMEOUT"]
t("self-restart: other methods take no lock",
  sr.lock_idle_pane({"method": "wt"}) == (None, None))
print("\n".join(out))
PYEOF
while read -r res name; do
    if [ "$res" = ok ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL others: $res $name"; fi
done < <(TMPDIR_T="$TMP" "$PY" "$TMP/others.py" "$SCRIPT_DIR" 2>&1)

echo "test-credo-pane-lock: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
