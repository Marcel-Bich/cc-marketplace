#!/usr/bin/env bash
# test-state-io.sh - The state-io primitives under parallel writers: a
# read-modify-write held under limit_with_lock loses no update, a reader of
# limit_atomic_write never sees a partial file, and a rejected write leaves the
# target untouched. Temp dir only.
# shellcheck disable=SC2250

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
export LIMIT_LOCK_WAIT=10

# shellcheck source=state-io.sh
source "$SCRIPT_DIR/state-io.sh"

PASS=0
FAIL=0
check() {
    if [[ "$2" == "$3" ]]; then PASS=$((PASS + 1)); echo "  PASS: $1"
    else FAIL=$((FAIL + 1)); echo "  FAIL: $1 (expected '$2', got '$3')"; fi
}

COUNTER="$TEST_DIR/counter.json"
LOCK="$TEST_DIR/counter.json.lock"
echo '{"n":0}' > "$COUNTER"

increment_once() {
    local n
    n=$(jq -r '.n' "$COUNTER") || return 1
    jq -n --argjson n "$((n + 1))" '{n: $n}' | limit_atomic_write "$COUNTER"
}

echo ">>> 12 parallel writers, 5 locked read-modify-write cycles each"
pids=()
for _ in $(seq 1 12); do
    ( for _ in 1 2 3 4 5; do limit_with_lock "$LOCK" increment_once || exit 1; done ) &
    pids+=("$!")
done

# A reader running alongside the writers must always see complete JSON. A file
# that cannot be opened at that instant is no partial read: native Windows can
# refuse an open for a moment while a rename replaces the file.
( bad=0; for _ in $(seq 1 300); do
      c=$(cat "$COUNTER" 2>/dev/null) || continue
      jq -e . <<< "$c" >/dev/null 2>&1 || bad=$((bad + 1))
  done; echo "$bad" > "$TEST_DIR/reader-bad" ) &
pids+=("$!")

for pid in "${pids[@]}"; do wait "$pid"; done

check "no lost update under the lock" "60" "$(jq -r '.n' "$COUNTER")"
check "reader never saw a partial file" "0" "$(cat "$TEST_DIR/reader-bad" 2>/dev/null)"
check "no temp file left behind" "0" "$(find "$TEST_DIR" -name 'counter.json.tmp.*' | wc -l | tr -d ' ')"

echo ">>> mkdir fallback lock (used where flock is missing)"
_limit_mkdir_acquire "$TEST_DIR/fallback.lock.d" 2; rc1=$?
_limit_mkdir_acquire "$TEST_DIR/fallback.lock.d" 2; rc2=$?
rmdir "$TEST_DIR/fallback.lock.d" 2>/dev/null
check "first acquire succeeds" "0" "$rc1"
check "second acquire is refused while the lock is held" "1" "$rc2"
# The holder releases the lock between our failed mkdir and the stat: the lock
# must be retried, not taken for a stale one that cannot be removed (that gave
# up at once and lost updates on native Windows, where this window is wide).
check "a lock released between mkdir and stat is retried" "0" "$(
    mkdir_calls=0
    mkdir() { mkdir_calls=$((mkdir_calls + 1)); [[ "$mkdir_calls" -gt 1 ]] && command mkdir "$@"; }
    _limit_mkdir_acquire "$TEST_DIR/vanish.lock.d" 2; echo $?
)"
rmdir "$TEST_DIR/vanish.lock.d" 2>/dev/null
check "mkdir that keeps failing still gives up" "1" "$(
    mkdir() { return 1; }
    _limit_mkdir_acquire "$TEST_DIR/never.lock.d" 3; echo $?
)"

echo ">>> cancelled write removes its temp file"
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do echo "$c"; descendants "$c"; done; }
CW="$TEST_DIR/cancel"
mkdir -p "$CW"
mkfifo "$CW/pipe"
sleep 5 > "$CW/pipe" &
feeder=$!
limit_atomic_write "$CW/c.json" < "$CW/pipe" &
writer=$!
sleep 0.5
check "temp file exists while the write runs" "1" "$(find "$CW" -name 'c.json.tmp.*' | wc -l | tr -d ' ')"
# Like a cancelled statusline: the write and its children get the signal.
# shellcheck disable=SC2046
kill -TERM "$writer" $(descendants "$writer") 2>/dev/null
sleep 0.2
kill "$feeder" 2>/dev/null
wait "$writer" "$feeder" 2>/dev/null
check "temp file is gone after TERM" "0" "$(find "$CW" -name 'c.json.tmp.*' | wc -l | tr -d ' ')"
check "a write does not replace the caller's trap" "yes" "$(
    trap 'echo mine' TERM
    limit_atomic_write "$CW/t.json" <<< '{"a":1}'
    [[ "$(trap -p TERM)" == *"echo mine"* ]] && echo yes)"

echo ">>> debug log cap"
DL="$TEST_DIR/debug.log"
seq 1 5000 > "$DL"
LIMIT_DEBUG_LOG_MAX_BYTES=100000 limit_cap_debug_log "$DL"
check "a log below the cap is untouched" "5000" "$(wc -l < "$DL" | tr -d ' ')"
LIMIT_DEBUG_LOG_MAX_BYTES=2000 limit_cap_debug_log "$DL"
size=$(wc -c < "$DL" | tr -d ' ')
check "an oversized log shrinks to half the cap" "yes" "$([[ "$size" -le 1000 && "$size" -gt 900 ]] && echo yes)"
check "the newest line is kept" "5000" "$(tail -n 1 "$DL")"
check "no temp file left by the cut" "0" "$(find "$TEST_DIR" -name 'debug.log.tmp.*' | wc -l | tr -d ' ')"
check "a missing log is no error" "0" "$(limit_cap_debug_log "$TEST_DIR/none.log"; echo $?)"

echo ">>> sweep of leftovers after SIGKILL"
SW="$TEST_DIR/sweep-tmp"
SW2="$TEST_DIR/sweep-tmp2"   # stands for /tmp, the real one is never swept by a test
ST="$TEST_DIR/sweep-state"
OLD=202001010000
mkdir -p "$SW" "$SW2" "$ST" "$SW/claude-mb-limit-scan.OLD001" "$SW/claude-mb-limit-scan.NEW001" "$SW/claude-mb-limit-scan.toolong1"
: > "$SW/claude-mb-limit-scan.OLD001/state"
old=("$SW/claude-mb-limit-rows.OLD001" "$SW/claude-mb-limit-exist.OLD001" "$SW/claude-mb-limit-ctx.OLD001"
    "$SW/claude-mb-limit-refresh-cfg_.p.OLD001" "$SW/claude-mb-limit-refresh-status_.p.tmp.4711"
    "$SW/claude-mb-limit-cache_.p.json.OLD001" "$ST/limit-ledger_.p.json.tmp.OLD001"
    "$ST/backoff-state_.p.json.tmp.OLD001" "$SW2/claude-mb-limit-rows.OLD002")
keep=("$SW/claude-mb-limit-cache_.p.json" "$SW/claude-mb-limit-debug_.p.log" "$SW/claude-mb-limit-refresh-status_.p"
    "$SW/claude-mb-limit-refresh_.p.lock" "$SW/other.OLD001" "$ST/limit-ledger_.p.json" "$ST/limit-ledger_.p.json.lock")
fresh=("$SW/claude-mb-limit-rows.NEW001" "$ST/limit-ledger_.p.json.tmp.NEW001" "$SW/claude-mb-limit-scan.NEW001")
touch "${old[@]}" "${keep[@]}" "${fresh[@]}"
old+=("$SW/claude-mb-limit-scan.OLD001")
keep+=("$SW/claude-mb-limit-scan.toolong1")
ln -s "$ST" "$SW/claude-mb-limit-scan.LINK01"
touch -h -t "$OLD" "$SW/claude-mb-limit-scan.LINK01"
touch -t "$OLD" "${old[@]}" "${keep[@]}"
keep+=("$SW/claude-mb-limit-scan.LINK01")
present() { local n=0 f; for f in "$@"; do [[ -e "$f" ]] && n=$((n + 1)); done; echo "$n"; }
TMPDIR="$SW" LIMIT_SWEEP_TMP="$SW2" limit_sweep_leftovers "$ST"
check "old leftovers are removed" "0" "$(present "${old[@]}")"
check "state, lock, log, foreign files and links stay" "${#keep[@]}" "$(present "${keep[@]}")"
check "fresh files of a running scan stay" "${#fresh[@]}" "$(present "${fresh[@]}")"
touch -t "$OLD" "${fresh[0]}"
TMPDIR="$SW" LIMIT_SWEEP_TMP="$SW2" limit_sweep_leftovers "$ST"
check "no second sweep on the same day" "1" "$(present "${fresh[0]}")"
touch -t "$OLD" "$ST/limit-sweep.ts"
TMPDIR="$SW" LIMIT_SWEEP_TMP="$SW2" limit_sweep_leftovers "$ST"
check "the next day sweeps again" "0" "$(present "${fresh[0]}")"

echo ">>> rejected write"
before=$(cksum < "$COUNTER")
printf 'not json {' | limit_atomic_write "$COUNTER"; rc=$?
check "invalid JSON is rejected" "1" "$rc"
check "target untouched by a rejected write" "$before" "$(cksum < "$COUNTER")"

echo ""
echo "passed: $PASS failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
