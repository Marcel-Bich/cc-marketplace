#!/usr/bin/env bash
# test-statusline-render.sh - End-to-end render of usage-statusline.sh against
# fixtures: fake profile, fake usage cache, fake JSONL transcripts. No network:
# the fake profile has no credentials, so any background refresh stops before
# the API. The real profile's cache and state files are never touched.
# shellcheck disable=SC2250

set -uo pipefail

# Start from a clean limit configuration: inherited CLAUDE_MB_LIMIT_* values
# (a preset, a per-feature flag) would change the layout under test.
while IFS= read -r limit_var; do unset "$limit_var"; done < <(compgen -e | grep '^CLAUDE_MB_LIMIT_')

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The test's own jq calls go through the same wrapper as the plugin (native
# Windows: LF output, `--arg p <path>` lookups not path-converted).
# shellcheck source=state-io.sh
source "$SCRIPT_DIR/state-io.sh"
TEST_DIR=$(mktemp -d)
FAKE_PROFILE="limit-render-$$-${RANDOM}"
SID="render-session-$$"
export HOME="$TEST_DIR/home"
export CLAUDE_CONFIG_DIR="$TEST_DIR/home/$FAKE_PROFILE"
export CLAUDE_MB_LIMIT_DEBUG=false
DATA_DIR="$CLAUDE_CONFIG_DIR/marcel-bich-claude-marketplace/limit"
PROJ="$CLAUDE_CONFIG_DIR/projects/-home-myuser-acme"
mkdir -p "$PROJ/$SID/subagents" "$DATA_DIR"
CACHE="/tmp/claude-mb-limit-cache_${FAKE_PROFILE}.json"
cleanup() {
    rm -rf "$TEST_DIR"
    rm -f "$CACHE" "/tmp/claude-mb-limit-refresh-status_${FAKE_PROFILE}" \
        "/tmp/claude-mb-limit-refresh_${FAKE_PROFILE}.lock" \
        "/tmp/claude-mb-context-cache_${SID}.json" "/tmp/claude-mb-limit-caption-${SID}" \
        "/tmp/claude-mb-limit-debug_${FAKE_PROFILE}.log" 2>/dev/null
}
trap cleanup EXIT

export CLAUDE_MB_LIMIT_GIT=false
export CLAUDE_MB_LIMIT_COLORS=false
export CLAUDE_MB_LIMIT_CAPTION=false
export CLAUDE_MB_LIMIT_DEVICE_LABEL=box-1
export CLAUDE_MB_LIMIT_SESSION_SCAN=0
export CLAUDE_MB_LIMIT_SCAN_SYNC=1
# The checks below pin the full layout (the former default). The preset checks
# set their own CLAUDE_MB_LIMIT_PRESET per render.
export CLAUDE_MB_LIMIT_PRESET=enthusiast

PASS=0
FAIL=0
has() { if grep -qF -- "$2" <<< "$3"; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1 (missing '$2')"; printf '%s\n' "$3" | sed 's/^/        | /'; fi; }
hasre() { if grep -qE -- "$2" <<< "$3"; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1 (no match for /$2/)"; fi; }
hasnt() { if grep -qF -- "$2" <<< "$3"; then FAIL=$((FAIL + 1)); echo "  FAIL: $1 (unexpected '$2')"; else PASS=$((PASS + 1)); echo "  PASS: $1"; fi; }

NOW=$(date -u +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000000+00:00; }
TS=$(date -u -d "@$((NOW - 300))" +%Y-%m-%dT%H:%M:%S.000Z)
line() { # id model in out cr cw
    jq -cn --arg id "$1" --arg m "$2" --arg ts "$TS" --argjson i "$3" --argjson o "$4" --argjson cr "$5" --argjson cw "$6" \
        '{type:"assistant", requestId:("r" + $id), timestamp:$ts,
          message:{id:$id, model:$m, content:[{type:"text"}],
                   usage:{input_tokens:$i, output_tokens:$o, cache_read_input_tokens:$cr, cache_creation_input_tokens:$cw}}}'
}
TRANSCRIPT="$PROJ/$SID.jsonl"
# 3 content-block lines of one message: counted once
{ line m1 claude-opus-5-5 1000 400000 9000000 99000; line m1 claude-opus-5-5 1000 400000 9000000 99000; line m1 claude-opus-5-5 1000 400000 9000000 99000; } > "$TRANSCRIPT"
line a1 claude-haiku-4-5 100000 400000 0 0 > "$PROJ/$SID/subagents/agent-a1.jsonl"
# session work tokens: 1000 + 400000 + 99000 + 100000 + 400000 = 1,000,000

write_cache() { # five_util five_reset seven_util
    jq -n --argjson f "$1" --arg fr "$2" --argjson s "$3" --arg sr "$(iso $((NOW + 3 * 86400)))" '{
        five_hour: {utilization: $f, resets_at: $fr},
        seven_day: {utilization: $s, resets_at: $sr},
        seven_day_opus: null, seven_day_sonnet: null,
        limits: [
          {kind: "session", group: "session", percent: $f, resets_at: $fr, scope: null},
          {kind: "weekly_all", group: "weekly", percent: $s, resets_at: $sr, scope: null},
          {kind: "weekly_scoped", group: "weekly", percent: 12, resets_at: $sr,
           scope: {model: {id: null, display_name: "Fable"}, surface: null}},
          {kind: "weekly_scoped", group: "weekly", percent: 0, resets_at: $sr,
           scope: {model: {id: null, display_name: "Zed"}, surface: null}},
          {kind: "weekly_scoped", group: "weekly", percent: 5, resets_at: $sr,
           scope: {model: {id: null, display_name: "Nova"}, surface: null}}
        ]}' > "$CACHE"
}
STDIN=$(jq -cn --arg sid "$SID" --arg tp "$TRANSCRIPT" --arg cwd "$TEST_DIR" '{
    session_id: $sid, transcript_path: $tp, cwd: $cwd,
    model: {id: "claude-opus-5-5", display_name: "Opus 5.5"},
    context_window: {total_input_tokens: 9100000, total_output_tokens: 400000, context_window_size: 1000000,
                     current_usage: {input_tokens: 1000, cache_read_input_tokens: 90000, cache_creation_input_tokens: 9000}},
    cost: {total_cost_usd: 1.5, total_duration_ms: 60000, total_api_duration_ms: 30000}}')
render() { printf '%s\n' "$STDIN" | bash "$SCRIPT_DIR/usage-statusline.sh" 2>&1; }

HS_STATE="$DATA_DIR/limit-highscore-state_${FAKE_PROFILE}.json"
LEDGER="$DATA_DIR/limit-ledger_${FAKE_PROFILE}.json"
est_samples() { jq -r --arg w "$1" '(.est[$w].samples // []) | length' "$HS_STATE" 2>/dev/null || echo 0; }

echo ">>> first render after an upgrade: bounded inline scan, no estimate samples while the backfill runs"
write_cache 50 "$(iso $((NOW + 7200)))" 30
TRANSCRIPT_SIZE=$(stat -c %s "$TRANSCRIPT")
out=$(CLAUDE_MB_LIMIT_SESSION_SCAN_BYTES=200 CLAUDE_MB_LIMIT_SCAN_BYTES=200 render)
off=$(jq -r --arg p "$TRANSCRIPT" '.files[$p].b // 0' "$LEDGER")
if [[ "$off" -gt 0 && "$off" -lt "$TRANSCRIPT_SIZE" ]]; then PASS=$((PASS + 1)); echo "  PASS: inline scan stops at its byte budget ($off of $TRANSCRIPT_SIZE bytes)"; else FAIL=$((FAIL + 1)); echo "  FAIL: inline scan read $off of $TRANSCRIPT_SIZE bytes"; fi
hasnt "no Est100% from an incomplete backfill" "Est100%" "$out"
has_n() { if [[ "$2" == "$3" ]]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1 (expected '$2', got '$3')"; fi; }
has_n "no 5h estimate sample while incomplete" "0" "$(est_samples 5h)"
has_n "no 7d estimate sample while incomplete" "0" "$(est_samples 7d)"

echo ">>> normal render"
render >/dev/null
out=$(render)
has "session token sums from deduplicated JSONL" "Tokens  -> Input: 200.0k" "$out"
hasre "cache reads shown separately" "Cached: +9\.0M" "$out"
has "session work tokens (input + output, cache reads excluded) are labelled Work Tokens" "Work Tokens: " "$out"
hasnt "the misleading User Tokens label is gone" "User Tokens" "$out"
has_n "context cache holds the last response input, not a session total" "9100000" "$(jq -r '.last_input_tokens // "missing"' "/tmp/claude-mb-context-cache_${SID}.json" 2>/dev/null)"
has_n "context cache holds the last response output, not a session total" "400000" "$(jq -r '.last_output_tokens // "missing"' "/tmp/claude-mb-context-cache_${SID}.json" 2>/dev/null)"
has "lifetime counts each message once" "LifetimeTotal: 1.0M" "$out"
has "Est100% sits on the device line with the device label" "[Highest:1.0M/1.0M] [Est100%:2.0M] (box-1)" "$out"
hasnt "Est100% is not shown on the account-wide API lines" "Est100%" "$(grep -v 'box-1' <<< "$out")"
has_n "one 5h estimate sample once the backfill is complete" "1" "$(est_samples 5h)"
hasnt "LimitAt is gone" "LimitAt" "$out"
hasnt "old fake Local/API average is gone" "[Average:" "$out"
has "weekly_scoped limit is shown" "7d Fable" "$out"
has "window tokens on the local line" "[Highest:1.0M/1.0M]" "$out"

echo ">>> two parallel renders against one state"
render >/dev/null & p1=$!
render >/dev/null & p2=$!
wait "$p1"; wait "$p2"
ok_state=1
for f in "$DATA_DIR"/limit-highscore-state_*.json "$DATA_DIR"/limit-ledger_*.json; do
    jq -e . "$f" >/dev/null 2>&1 || ok_state=0
done
if [[ "$ok_state" -eq 1 ]]; then PASS=$((PASS + 1)); echo "  PASS: state files valid after parallel renders"; else FAIL=$((FAIL + 1)); echo "  FAIL: state file corrupt after parallel renders"; fi
out=$(render)
has "window tokens unchanged by parallel renders" "[Highest:1.0M/1.0M]" "$out"

echo ">>> stale cache shows its age"
# 100 s old: younger than the refresh cadence (no background fetch attempt),
# older than the stale threshold set for this render.
touch -d "@$(($(date +%s) - 100))" "$CACHE"
samples_before=$(est_samples 5h)
out=$(CLAUDE_MB_LIMIT_STALE_AFTER=60 render)
has "stale marker" "[stale 1m]" "$out"
write_cache 60 "$(iso $((NOW + 7200)))" 30
touch -d "@$(($(date +%s) - 100))" "$CACHE"
CLAUDE_MB_LIMIT_STALE_AFTER=60 render >/dev/null
has_n "a stale API value adds no estimate sample" "$samples_before" "$(est_samples 5h)"
# I: not stale yet for the [stale] marker (600 s), but older than the
# estimate freshness limit: no sample either.
write_cache 70 "$(iso $((NOW + 7200)))" 30
touch -d "@$(($(date +%s) - 100))" "$CACHE"
out=$(CLAUDE_MB_LIMIT_EST_MAX_AGE=60 render)
hasnt "no stale marker below the stale threshold" "[stale" "$out"
has_n "an API value older than the estimate limit adds no sample" "$samples_before" "$(est_samples 5h)"
write_cache 80 "$(iso $((NOW + 7200)))" 30
CLAUDE_MB_LIMIT_EST_MAX_AGE=60 render >/dev/null
has_n "a fresh API value adds a sample" "$((samples_before + 1))" "$(est_samples 5h)"

echo ">>> after resets_at the window shows 0 % (reset)"
write_cache 87 "$(iso $((NOW - 60)))" 30
out=$(render)
has "reset window shows 0 %" "0.0% reset: " "$out"
has "reset marker" "(reset)" "$out"

echo ">>> idle 5h window: utilization 0 with resets_at null is a valid response"
# Invented fixture of the API shape for a profile without usage in the current 5h
# window: five_hour has utilization 0 and resets_at null, seven_day is valid.
write_idle_cache() {
    jq -n --arg sr "$(iso $((NOW + 3 * 86400)))" '{
        five_hour: {utilization: 0.0, resets_at: null},
        seven_day: {utilization: 9.0, resets_at: $sr},
        seven_day_opus: null, seven_day_sonnet: null,
        limits: [
          {kind: "session", group: "session", percent: 0, resets_at: null, is_active: false},
          {kind: "weekly_all", group: "weekly", percent: 9, resets_at: $sr, scope: null}
        ]}' > "$CACHE"
}
write_idle_cache
out=$(render)
hasnt "idle window is not an invalid response" "invalid_response" "$out"
# The global 5h line comes first; the local highscore line follows it.
first5=$(grep -E '^5h all \[' <<< "$out" | head -1)
hasre "idle 5h line shows 0.0 % with no reset part" '^5h all \[[=-]{10}\] +0\.0%' "$first5"
hasnt "idle 5h line has no reset text" "reset" "$first5"
hasnt "no reset text on any 5h line" "reset" "$(grep -F '5h all' <<< "$out")"
hasnt "no 1970 date in the output" "1970" "$out"
# The line format is shared by all layouts; check the other two presets too.
for pr in professional casual; do
    out_p=$(CLAUDE_MB_LIMIT_PRESET=$pr render)
    hasnt "idle window in the $pr preset is not an invalid response" "invalid_response" "$out_p"
    first5_p=$(grep -E '^5h all \[' <<< "$out_p" | head -1)
    hasre "idle 5h line in the $pr preset shows 0.0 % with no reset part" '^5h all \[[=-]{10}\] +0\.0%' "$first5_p"
    hasnt "idle 5h line in the $pr preset has no reset text" "reset" "$first5_p"
done
has "7d line present" "7d all [" "$out"
has "7d line keeps its reset" "reset: " "$(grep -F '7d all [' <<< "$out")"
echo ">>> plan without a 5h limit: five_hour.utilization null, no session entry"
# Invented fixture of the API shape for a plan that only has a weekly limit.
jq -n --arg r "$(iso $((NOW + 3 * 86400)))" '{
    five_hour: {utilization: null, resets_at: null},
    seven_day: {utilization: 74.0, resets_at: $r},
    limits: [{kind: "weekly_all", group: "weekly", percent: 74, resets_at: $r, scope: null, is_active: true}]}' > "$CACHE"
for pr in enthusiast professional casual; do
    out_p=$(CLAUDE_MB_LIMIT_PRESET=$pr render)
    hasnt "no 5h limit in the $pr preset is not an invalid response" "invalid_response" "$out_p"
    hasnt "no 5h limit in the $pr preset shows no 5h line" "5h all" "$out_p"
    hasre "no 5h limit in the $pr preset keeps the 7d line" '^7d all \[[=-]{10}\] +74\.0%' "$(grep -E '^7d all \[' <<< "$out_p" | head -1)"
done
write_cache 50 "$(iso $((NOW + 7200)))" 30

echo ">>> idle 7d window: utilization with resets_at null is valid while 5h is active"
jq -n --arg fr "$(iso $((NOW + 7200)))" '{
    five_hour: {utilization: 50.0, resets_at: $fr},
    seven_day: {utilization: 9.0, resets_at: null},
    seven_day_opus: null, seven_day_sonnet: null,
    limits: [
      {kind: "session", group: "session", percent: 50, resets_at: $fr, is_active: true},
      {kind: "weekly_all", group: "weekly", percent: 9, resets_at: null, scope: null}
    ]}' > "$CACHE"
out=$(render)
hasnt "7d idle window is not an invalid response" "invalid_response" "$out"
hasre "7d idle line shows 9.0 % with no reset part" '^7d all \[[=-]{10}\] +9\.0%' "$(grep -E '^7d all \[' <<< "$out" | head -1)"
hasnt "no reset text on the 7d line" "reset" "$(grep -F '7d all' <<< "$out")"
has "5h line keeps its reset" "reset: " "$(grep -F '5h all [' <<< "$out" | head -1)"
hasnt "no 1970 date with a 7d idle window" "1970" "$out"

echo ">>> both windows idle: utilization 0 and resets_at null on 5h and 7d"
jq -n '{
    five_hour: {utilization: 0.0, resets_at: null},
    seven_day: {utilization: 0.0, resets_at: null},
    seven_day_opus: null, seven_day_sonnet: null,
    limits: [{kind: "session", group: "session", percent: 0, resets_at: null, is_active: false}]}' > "$CACHE"
out=$(render)
hasnt "both idle is not an invalid response" "invalid_response" "$out"
hasre "idle 5h line shows 0.0 % (both idle)" '^5h all \[[=-]{10}\] +0\.0%' "$(grep -E '^5h all \[' <<< "$out" | head -1)"
hasre "idle 7d line shows 0.0 % (both idle)" '^7d all \[[=-]{10}\] +0\.0%' "$(grep -E '^7d all \[' <<< "$out" | head -1)"
hasnt "no reset text on any idle line (both idle)" "reset" "$(grep -E '^(5h|7d) all' <<< "$out")"
hasnt "no 1970 date (both idle)" "1970" "$out"

echo ">>> both five_hour and seven_day utilization missing: invalid_response"
jq -n --arg r "$(iso $((NOW + 7200)))" '{five_hour: {resets_at: null}, seven_day: {resets_at: $r}, limits: []}' > "$CACHE"
has "both utilizations missing gives invalid_response" "invalid_response" "$(render)"

echo ">>> scoped limit with resets_at null: its percent is shown without a reset part"
write_cache 50 "$(iso $((NOW + 7200)))" 30
jq '(.limits[] | select(.scope.model.display_name == "Fable") | .resets_at) = null' "$CACHE" > "$CACHE.tmp" && mv -f "$CACHE.tmp" "$CACHE"
out=$(render)
hasre "scoped line with null resets_at shows its percent" '7d Fable \[[=-]{10}\] +12\.0%' "$out"
hasnt "no reset text on the scoped line" "reset" "$(grep -F '7d Fable' <<< "$out")"
write_cache 50 "$(iso $((NOW + 7200)))" 30

echo ">>> presets: professional is the default, casual and enthusiast select the other layouts"
edit_cache() { jq "$@" "$CACHE" > "$CACHE.tmp" && mv -f "$CACHE.tmp" "$CACHE"; }
write_cache 50 "$(iso $((NOW + 7200)))" 30
pro=$(unset CLAUDE_MB_LIMIT_PRESET; render)
bogus=$(CLAUDE_MB_LIMIT_PRESET=nonsense render)
cas=$(CLAUDE_MB_LIMIT_PRESET=casual render)
ent=$(CLAUDE_MB_LIMIT_PRESET=enthusiast render)
has_n "unknown preset value renders like professional" "$pro" "$bogus"
hasnt "professional: no Tokens line" "Tokens  -> " "$pro"
hasnt "professional: no Context line" "Context -> " "$pro"
hasnt "professional: no local highscore line" "[Highest:" "$pro"
has "professional: session line keeps Sessn" "Session -> Sessn:" "$pro"
has "professional: Device stays on the model line" "| Device: box-1" "$pro"
hasre "professional: context bar stays on the session line" 'Session -> .*\[[=-]{10}\]' "$pro"
has "professional: API 5h line" "5h all [" "$pro"
has "professional: Session ID and Profile" "Profile: " "$pro"
has "enthusiast: Tokens line" "Tokens  -> Input:" "$ent"
has "enthusiast: Context line" "Context -> UsedT:" "$ent"
has "enthusiast: local highscore line" "[Highest:" "$ent"
has "enthusiast: session line keeps Sessn" "Session -> Sessn:" "$ent"
has "casual: cwd line" "cwd: " "$cas"
hasre "casual: session line shows SnCost and Device" 'Session -> SnCost: \$[0-9.]+ +Device: box-1' "$cas"
hasre "casual: context bar on the session line" 'Session -> .*\[[=-]{10}\]' "$cas"
hasnt "casual: session line has no Sessn" "Sessn:" "$cas"
hasnt "casual: session line has no APIuse" "APIuse:" "$cas"
has "casual: LifetimeTotal stays on the model line" "LifetimeTotal: " "$cas"
hasnt "casual: model line has no Device" "| Device:" "$cas"
hasnt "casual: no Tokens line" "Tokens  -> " "$cas"
hasnt "casual: no Context line" "Context -> " "$cas"
hasnt "casual: no local highscore line" "[Highest:" "$cas"
hasnt "casual: no averages" "AvgPeak" "$cas"
hasre "casual: 5h API line" '^5h all \[' "$cas"
hasre "casual: 7d API line" '^7d all \[' "$cas"
hasre "casual: separator lines" '^-$' "$(sed 's/\x1b\[[0-9;]*m//g' <<< "$cas")"
has "casual: Session ID and Profile" "Profile: " "$cas"
has "explicit CLAUDE_MB_LIMIT_TOKENS=true wins over professional" "Tokens  -> Input:" "$(CLAUDE_MB_LIMIT_TOKENS=true render)"
has "explicit CLAUDE_MB_LIMIT_CTX=true wins over professional" "Context -> UsedT:" "$(CLAUDE_MB_LIMIT_CTX=true render)"
has "explicit CLAUDE_MB_LIMIT_LOCAL=true wins over professional" "[Highest:" "$(CLAUDE_MB_LIMIT_LOCAL=true render)"
hasnt "explicit CLAUDE_MB_LIMIT_TOKENS=false hides Tokens in enthusiast" "Tokens  -> " "$(CLAUDE_MB_LIMIT_PRESET=enthusiast CLAUDE_MB_LIMIT_TOKENS=false render)"

echo ">>> scoped and model lines below 0.1 % are hidden in every preset"
hasnt "scoped 0.0 % line hidden (professional)" "7d Zed" "$pro"
hasnt "scoped 0.0 % line hidden (casual)" "7d Zed" "$cas"
hasnt "scoped 0.0 % line hidden (enthusiast)" "7d Zed" "$ent"
has "scoped 5 % line shown" "7d Nova" "$pro"
has "scoped 12 % line shown" "7d Fable" "$pro"
edit_cache --arg r "$(iso $((NOW - 60)))" '(.limits[] | select(.scope.model.display_name == "Zed") | .resets_at) = $r'
hasnt "scoped 0.0 % line stays hidden after its reset" "7d Zed" "$(render)"
write_cache 50 "$(iso $((NOW + 7200)))" 30
edit_cache --arg r "$(iso $((NOW - 60)))" '(.limits[] | select(.scope.model.display_name == "Fable") | .resets_at) = $r'
hasre "shown scoped line after its reset keeps the (reset) marker" '7d Fable .*0\.0% reset: .*\(reset\)' "$(render)"
write_cache 50 "$(iso $((NOW + 7200)))" 30
edit_cache --arg r "$(iso $((NOW + 7200)))" '.seven_day_opus = {utilization: 0, resets_at: $r} | .seven_day_sonnet = {utilization: 0, resets_at: $r}'
hasnt "Opus 0.0 % line hidden" "7d Opus" "$(render)"
hasnt "Sonnet 0.0 % line hidden" "7d Sonnet" "$(render)"
edit_cache --arg r "$(iso $((NOW + 7200)))" '.seven_day_opus = {utilization: 10, resets_at: $r}'
has "Opus 10 % line shown" "7d Opus" "$(render)"
write_cache 50 "$(iso $((NOW + 7200)))" 30

echo ">>> averages: AvgPeak and Avg values are right-aligned to 5 characters (100.0 is the widest)"
# Fixture history with invented values. Five completed 5h windows (each starts at 0,
# five hours before its reset) peak at 67, 68, 68, 68, 68: AvgPeak 67.8. Their rise
# is 339 over 10 h: 33.9 %/h. Two completed 7d windows start at 0 and peak at 100:
# AvgPeak 100.0. Their rise is 200 over 144 h: 33.3 %/d. The current samples sit at 0.
# The history write is held back so the renders above cannot add samples.
HIST="$DATA_DIR/limit-history_${FAKE_PROFILE}.jsonl"
# The rate divides by the span up to the real render time, so take a fresh NOW here:
# with the NOW from the start of the file, a slow run stretches the span and 33.9 drifts.
NOW=$(date -u +%s)
date +%s > "$DATA_DIR/history-last-write_${FAKE_PROFILE}"
H_5H_FUT=$(iso $((NOW + 5 * 3600)))
H_7D_FUT=$(iso $((NOW + 5 * 86400)))
ts_at() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
{
    for w in 0 1 2 3 4; do
        p=68; [[ $w -eq 0 ]] && p=67
        reset=$(iso $((NOW - (5 - w) * 3600)))
        jq -cn --arg ts "$(ts_at $((NOW - (5 - w) * 3600 - 18000)))" --arg r "$reset" \
            '{ts: $ts, "5h": {api: 0, reset: $r}}'
        jq -cn --arg ts "$(ts_at $((NOW - (5 - w) * 3600 - 2400)))" --arg r "$reset" --argjson v "$p" \
            '{ts: $ts, "5h": {api: $v, reset: $r}}'
    done
    for w in 2 1; do
        reset=$(iso $((NOW - w * 3600)))
        jq -cn --arg ts "$(ts_at $((NOW - 6 * 86400 + (2 - w) * 3600)))" --arg r "$reset" \
            '{ts: $ts, "7d": {api: 0, reset: $r}}'
        jq -cn --arg ts "$(ts_at $((NOW - w * 3600 - 2400)))" --arg r "$reset" \
            '{ts: $ts, "7d": {api: 100, reset: $r}}'
    done
    jq -cn --arg ts "$(ts_at $((NOW - 300)))" --arg f "$H_5H_FUT" --arg s "$H_7D_FUT" \
        '{ts: $ts, "5h": {api: 0, reset: $f}, "7d": {api: 0, reset: $s}}'
} > "$HIST"
write_cache 50 "$(iso $((NOW + 7200)))" 30
out=$(render)
has "5h AvgPeak keeps the width (67.8)" "[AvgPeak: 67.8%]" "$out"
has "7d AvgPeak 100.0 fills the width" "[AvgPeak:100.0%]" "$out"
has "5h Avg keeps the width (33.9)" "[Avg: 33.9%/h]" "$out"
has "7d Avg keeps the width (33.3)" "[Avg: 33.3%/d]" "$out"
widths=$(grep -oE '\[(AvgPeak|Avg):[ 0-9.]+%' <<< "$out" | sed -E 's/.*:([ 0-9.]+)%$/\1/' | awk '{print length($0)}' | sort -u | paste -sd, -)
has_n "every AvgPeak and Avg value is 5 characters wide" "5" "$widths"

echo ">>> averages: Opus and Sonnet AvgPeak use the same width; DoD example [Avg:  1.3%/h]"
# Opus: completed windows 30-60 and 5-40 give AvgPeak 50.0. Sonnet: completed window
# 99-100 gives AvgPeak 100.0. 5h: 5 -> 18 over 10 h gives 1.3 %/h (the DoD example).
{
    i=0
    for pair in "30 99" "60 100" "5 20" "40 20" "10 20"; do
        o=${pair% *}; s=${pair#* }
        jq -cn --arg ts "$(ts_at $((NOW - 1200 * (5 - i))))" --argjson o "$o" --argjson s "$s" \
            '{ts: $ts, opus: $o, sonnet: $s}'
        i=$((i + 1))
    done
    jq -cn --arg ts "$(ts_at $((NOW - 36000)))" --arg f "$H_5H_FUT" '{ts: $ts, "5h": {api: 5, reset: $f}}'
    jq -cn --arg ts "$(ts_at $((NOW - 300)))" --arg f "$H_5H_FUT" '{ts: $ts, "5h": {api: 18, reset: $f}}'
} > "$HIST"
write_cache 50 "$(iso $((NOW + 7200)))" 30
CACHE_JSON=$(jq --arg r "$(iso $((NOW + 7200)))" \
    '.seven_day_opus = {utilization: 10, resets_at: $r} | .seven_day_sonnet = {utilization: 25, resets_at: $r}' "$CACHE")
printf '%s\n' "$CACHE_JSON" > "$CACHE"
out=$(render)
has "Opus line carries its AvgPeak, padded (50.0)" "[AvgPeak: 50.0%]" "$(grep -F '7d Opus' <<< "$out")"
has "Sonnet line carries its AvgPeak (100.0 fills the width)" "[AvgPeak:100.0%]" "$(grep -F '7d Sonnet' <<< "$out")"
has "DoD example: 5h Avg 1.3 %/h is right-aligned" "[Avg:  1.3%/h]" "$out"
widths=$(grep -oE '\[(AvgPeak|Avg):[ 0-9.]+%' <<< "$out" | sed -E 's/.*:([ 0-9.]+)%$/\1/' | awk '{print length($0)}' | sort -u | paste -sd, -)
has_n "Opus, Sonnet and 5h values are all 5 characters wide" "5" "$widths"

# Idle history checks run after the averages above on purpose: the forced history
# writes would make the young history's average rate time-sensitive for the renders
# in between. The averages section rewrote HIST, so the last line is from this block.
echo ">>> idle 5h window: history sample and an unknown window start"
write_idle_cache
echo 0 > "$DATA_DIR/history-last-write_${FAKE_PROFILE}"
render >/dev/null
last_hist=$(tail -n 1 "$HIST")
has_n "idle history sample records 5h api 0" "0" "$(jq -r '."5h".api' <<< "$last_hist")"
has_n "idle history sample has no 5h reset key" "null" "$(jq -r '."5h".reset // "null"' <<< "$last_hist")"
# Forget the stored windows (highscores stay): no 5h reset stored yet, so the local
# window start is unknown (-1). The history sample must not take the all-time token
# sum as its 5h local value.
jq '.windows = {}' "$HS_STATE" > "$HS_STATE.tmp" && mv -f "$HS_STATE.tmp" "$HS_STATE"
echo 0 > "$DATA_DIR/history-last-write_${FAKE_PROFILE}"
render >/dev/null
last_hist=$(tail -n 1 "$HIST")
has_n "unknown 5h window start: history local 5h is 0, not the all-time sum" "0" "$(jq -r '."5h".local' <<< "$last_hist")"
# The highscore view reads the same cache: an idle 5h line has no "resets in n/a" note.
hs_idle=$(bash "$SCRIPT_DIR/show-highscores.sh" 2>&1)
has "highscore view: idle 5h line shows its utilization" "- **5h:** 0%" "$hs_idle"
hasnt "highscore view: no resets-in note for an idle window" "resets in n/a" "$hs_idle"
write_cache 50 "$(iso $((NOW + 7200)))" 30
echo "$(date +%s)" > "$DATA_DIR/history-last-write_${FAKE_PROFILE}"

echo ">>> credo pin fallback without a git repo"
# credo pin fallback (#258): a pinned credo project that is no git repo shows
# "pin: <parent>/<folder>"; a pinned git repo keeps the "git:" line. The render
# runs from a copy of the scripts with a stub credo-config.sh next to it, as in
# the marketplace layout (plugins/limit/scripts, plugins/credo/scripts).
PIN_TREE="$TEST_DIR/pintree"
mkdir -p "$PIN_TREE/plugins/limit" "$PIN_TREE/plugins/credo/scripts" "$TEST_DIR/hub" \
    "$TEST_DIR/notes/acme-notes/.credo" "$TEST_DIR/repos/acme-app"
cp -R "$SCRIPT_DIR" "$PIN_TREE/plugins/limit/scripts"
git -C "$TEST_DIR/repos/acme-app" init -q 2>/dev/null
pin_stub() {
    printf '#!/usr/bin/env bash\n[ "$1" = resolve-project ] || exit 2\necho "%s/.credo"\n' "$1" \
        > "$PIN_TREE/plugins/credo/scripts/credo-config.sh"
    chmod +x "$PIN_TREE/plugins/credo/scripts/credo-config.sh"
}
pin_render() {
    printf '%s\n' "$STDIN" | jq -c --arg cwd "$TEST_DIR/hub" '.cwd = $cwd | .workspace.current_dir = $cwd' \
        | CLAUDE_MB_LIMIT_GIT=true bash "$PIN_TREE/plugins/limit/scripts/usage-statusline.sh" 2>&1
}
pin_stub "$TEST_DIR/notes/acme-notes"
out=$(pin_render)
has "non-git pin shows the pinned place" "pin: notes/acme-notes" "$out"
hasnt "non-git pin shows no git line" "git: notes/acme-notes" "$out"
pin_stub "$TEST_DIR/repos/acme-app"
out=$(pin_render)
has "git pin keeps the git line" "git: repos/acme-app" "$out"
hasnt "git pin shows no pin line" "pin: " "$out"

echo ">>> show-highscores uses the device label"
out=$(bash "$SCRIPT_DIR/show-highscores.sh" 2>&1)
has "device label instead of hostname" "**Device:** box-1" "$out"
has "Est100% labelled as a per-device value" "**Est100% (box-1)**" "$out"
has "per-device limitation documented" "Est100% is therefore a lower bound" "$out"

echo ""
echo "passed: $PASS failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
