#!/bin/bash
# Tests for credo-code-next.sh (one shared, locked counter per project for the typed
# codes T, Q, V) and for the credo-counter-lib.sh refactor of credo-id-next.sh.
# Builds throwaway credo projects and profile dirs in a temp dir (removed on exit);
# nothing touches a real project or the real profile.
# Usage: bash test-credo-code-next.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/credo-code-next.sh"
ID_NEXT="$SCRIPT_DIR/credo-id-next.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-code-next-test.XXXXXX")"
cleanup() {
    case "$TMP" in
        "${TMPDIR:-/tmp}"/credo-code-next-test.??????) rm -rf -- "$TMP" ;;
        *) echo "refusing to remove unexpected temp root: '$TMP'" >&2 ;;
    esac
}
trap cleanup EXIT

# Emoji of the question and veto headings as byte escapes, so the source stays ASCII.
QMARK=$'\xe2\x9d\x93'
VETO=$'\xe2\x9c\x8b'

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
has() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}

# Isolated environment: no real profile, no session pin, no project override.
unset CREDO_DIR CREDO_PROJECT CREDO_SESSION_ID CREDO_SESSION_PROJECTS_DIR
unset CLAUDE_CODE_SESSION_ID CLAUDE_CONFIG_DIR CLAUDE_PLUGIN_ROOT
export HOME="$TMP/home"
mkdir -p "$HOME"

# A fresh .credo directory with the process layout; prints its path.
new_credo() { # name
    local dir="$TMP/$1/.credo"
    mkdir -p "$dir/process/requirements" "$dir/process/handoffs/archive"
    printf '%s\n' "$dir"
}

# Highest HEADED codes in the floor fixture: Q 401, T 12, V 5 (Q 382 headed below it).
# Mentions without a heading (Q390, Q900, T99, V40) never count (item #181).
fixture_floor() { # credo_dir
    printf '%s\n' "### $QMARK Q382) fixture question" 'answer Q390: option two' \
        "**$QMARK: Q4, #177** and item #903 and #904 (item ids are no codes)" \
        "see the other repo's Q900 and its T99 and V40" \
        > "$1/process/requirements/req-fixture.md"
    printf '%s\n' "### $QMARK Q401) open question" "### $VETO$VETO V5) Veto possible: x $VETO$VETO" \
        "#### 🧪 T12) a test [blocking]" "**$VETO: V5** and T12" > "$1/process/handoffs/archive/handoff-fixture.md"
}

# Tokens that must NOT count as codes: glued letters, lower case, item ids, too long.
fixture_noise() { # credo_dir
    printf '%s\n' 'xQ900 and Q900x and CT50 and q902 are no codes' \
        'Q1234567890123 and T1234567890123 are too long' 'item #903 and #904 have no letter' \
        > "$1/process/requirements/req-noise.md"
}

run_sut() { # args...  -> OUT (stdout), ERR (stderr), RC
    OUT="$("$SUT" "$@" 2>"$TMP/err.txt")"
    RC=$?
    ERR="$(cat "$TMP/err.txt")"
}

# --- 1. usage errors ----------------------------------------------------------
export CREDO_DIR="$(new_credo usage)"
run_sut
check "no args: exit 2" "2" "$RC"
check "no args: nothing on stdout" "" "$OUT"
run_sut X
check "bad type: exit 2" "2" "$RC"
run_sut q
check "lower-case type is not a type: exit 2" "2" "$RC"
run_sut Q 0
check "count 0: exit 2" "2" "$RC"
run_sut Q abc
check "count not a number: exit 2" "2" "$RC"
run_sut Q 5x
check "count with a letter: exit 2" "2" "$RC"
run_sut T 1001
check "count above the cap: exit 2" "2" "$RC"
check "usage errors create no counter file" "no" "$([ -e "$CREDO_DIR/code-counters" ] && echo yes || echo no)"

# --- 2. fresh project, no logs ------------------------------------------------
export CREDO_DIR="$(new_credo fresh)"
run_sut Q
check "fresh Q: first number is 1" "1" "$OUT"
check "fresh Q: exit 0" "0" "$RC"
check "fresh Q: no warning on stderr" "" "$ERR"
run_sut T
check "fresh T: counters are per type" "1" "$OUT"
run_sut Q 3
check "count 3: three consecutive numbers, one per line" "$(printf '2\n3\n4')" "$OUT"
check "counter file: one line per type" "$(printf 'T 1\nQ 4\nV 0')" "$(cat "$CREDO_DIR/code-counters")"
check "counter file: the lock file sits beside it" "yes" "$([ -e "$CREDO_DIR/code-counters.lock" ] && echo yes || echo no)"

# --- 3. floor from the project's own logs -------------------------------------
export CREDO_DIR="$(new_credo floor)"
fixture_floor "$CREDO_DIR"
run_sut Q
check "floor: Q continues above the highest logged Q (401)" "402" "$OUT"
has "floor: reconcile warning names the counter and the floor" "reconciled to 402" "$ERR"
run_sut Q
check "floor: second Q is 403, no warning once the counter is ahead" "403" "$OUT"
check "floor: no warning on the second call" "" "$ERR"
run_sut T
check "floor: T continues above T12 from handoffs/archive" "13" "$OUT"
run_sut V
check "floor: V continues above V5 from a veto footer" "6" "$OUT"

# --- 3b. a foreign code mentioned in the logs does not push the counter (item #181) ---
export CREDO_DIR="$(new_credo foreign)"
printf 'T 0\nQ 5\nV 1\n' > "$CREDO_DIR/code-counters"
printf '%s\n' "see the other repo's Q398 and its V3" "**$QMARK: Q398**" > "$CREDO_DIR/process/requirements/req-foreign.md"
run_sut Q
check "foreign: a mentioned Q398 of another project does not raise Q (6)" "6" "$OUT"
check "foreign: no reconcile warning" "" "$ERR"
run_sut V
check "foreign: a mentioned V3 does not raise V (2)" "2" "$OUT"

# --- 3c. a large reconcile jump warns loudly --------------------------------------
export CREDO_DIR="$(new_credo jump)"
printf 'T 0\nQ 5\nV 0\n' > "$CREDO_DIR/code-counters"
printf '%s\n' "### $QMARK Q120) own question" > "$CREDO_DIR/process/requirements/req-jump.md"
run_sut Q
check "jump: a headed Q120 still reconciles (121)" "121" "$OUT"
has "jump: a jump over 50 warns loudly" "WARNING: that is a jump of 115 numbers" "$ERR"

# --- 3d. block-format headings "### <emoji> Q12 <middle dot> topic" count too (item #213) ---
DOT=$'\xc2\xb7'
export CREDO_DIR="$(new_credo blockfmt)"
printf '%s\n' "### $QMARK Q130 $DOT block question" "### 🧪 T40 $DOT block test" \
    "### $VETO$VETO V9 $DOT Veto possible: x $VETO$VETO" "### $QMARK Q999${DOT}glued, no space" \
    "### $QMARK Q125) older form" > "$CREDO_DIR/process/requirements/req-block.md"
run_sut Q
check "block format: Q continues above a headed Q130 (glued Q999 ignored)" "131" "$OUT"
run_sut T
check "block format: T continues above T40" "41" "$OUT"
run_sut V
check "block format: V continues above V9" "10" "$OUT"

# --- 4. the regex ignores glued, lower-case, item-id and over-long tokens ------
export CREDO_DIR="$(new_credo noise)"
fixture_noise "$CREDO_DIR"
run_sut Q
check "noise: Q ignores xQ900, Q900x, q902 and the 13-digit token" "1" "$OUT"
check "noise: no warning for noise" "" "$ERR"
run_sut T
check "noise: T ignores CT50 and the 13-digit token" "1" "$OUT"
run_sut V
check "noise: V gets 1" "1" "$OUT"

# --- 5. counter rules: never lowered, corrupt values, missing lines -----------
export CREDO_DIR="$(new_credo rules)"
printf 'Q 382\nT 50\n' > "$CREDO_DIR/code-counters"
run_sut Q
check "rules: a stored counter with no logs continues (382 -> 383)" "383" "$OUT"
check "rules: no warning when the counter is ahead of the logs" "" "$ERR"
check "rules: the other type's line is kept" "yes" "$(grep -qx 'T 50' "$CREDO_DIR/code-counters" && echo yes || echo no)"
run_sut Q
check "rules: deleting logs cannot lower the counter (next is 384)" "384" "$OUT"
run_sut T
check "rules: T continues from its stored 50" "51" "$OUT"
printf 'Q abc\n' > "$CREDO_DIR/code-counters"
run_sut Q
check "rules: a non-numeric counter counts as 0" "1" "$OUT"
run_sut V
check "rules: a missing type line counts as 0" "1" "$OUT"

# --- 6. parallel race: 20 concurrent calls, every number once -----------------
export CREDO_DIR="$(new_credo race)"
fixture_floor "$CREDO_DIR"
RACE="$TMP/race"
mkdir -p "$RACE"
for i in $(seq 1 20); do
    "$SUT" Q > "$RACE/q$i.out" 2> "$RACE/q$i.err" &
done
wait
check "race: 20 concurrent Q calls return 402..421, each once" "$(seq 402 421)" "$(sort -n "$RACE"/q*.out)"
check "race: the counter ends at the last issued Q" "yes" "$(grep -qx 'Q 421' "$CREDO_DIR/code-counters" && echo yes || echo no)"

export CREDO_DIR="$(new_credo race-count)"
fixture_floor "$CREDO_DIR"
for i in $(seq 1 10); do
    "$SUT" T 3 > "$RACE/t$i.out" 2> "$RACE/t$i.err" &
done
wait
check "race: 10 concurrent T calls of count 3 return 13..42, each once" "$(seq 13 42)" "$(sort -n "$RACE"/t*.out)"
check "race: the counter ends at T 42" "yes" "$(grep -qx 'T 42' "$CREDO_DIR/code-counters" && echo yes || echo no)"
check "race: no temp files left behind" "0" "$(find "$CREDO_DIR" -name '*.tmp.*' | wc -l | tr -d ' ')"

# --- 7. target resolution (same resolver as credo-id-next) --------------------
unset CREDO_DIR
CWDPROJ="$TMP/cwd-project"
mkdir -p "$CWDPROJ"
fixture_floor "$(new_credo cwd-project)" >/dev/null
(cd "$CWDPROJ" && "$SUT" Q > "$TMP/cwd.out" 2> "$TMP/cwd.err")
check "cwd: a cwd project with .credo is used (floor applies, 402)" "402" "$(cat "$TMP/cwd.out")"

PINNED="$TMP/pinned-project"
mkdir -p "$PINNED"
fixture_floor "$(new_credo pinned-project)" >/dev/null
mkdir -p "$TMP/pin-profile/credo/session-projects"
printf '%s\n' "$PINNED" > "$TMP/pin-profile/credo/session-projects/sid-fixture"
CLAUDE_CONFIG_DIR="$TMP/pin-profile" CREDO_SESSION_ID=sid-fixture "$SUT" T > "$TMP/pin.out" 2> "$TMP/pin.err"
check "pin: a session pin wins over the cwd (T continues above 12)" "13" "$(cat "$TMP/pin.out")"
check "pin: the counter is in the pinned project" "yes" "$([ -e "$PINNED/.credo/code-counters" ] && echo yes || echo no)"

HUB="$TMP/hub-project"
mkdir -p "$HUB"
new_credo hub-project >/dev/null
printf 'hub: true\n' > "$HUB/.credo/config"
fixture_floor "$HUB/.credo"
printf 'open Q500\n' > "$HUB/.credo/process/requirements/req-hub.md"
(cd "$HUB" && CLAUDE_CONFIG_DIR="$TMP/hub-profile" "$SUT" Q > "$TMP/hub.out" 2> "$TMP/hub.err")
check "hub: a hub cwd falls back to the profile counter (no project floor, 1)" "1" "$(cat "$TMP/hub.out")"
has "hub: the fallback names the profile counter" "profile counter" "$(cat "$TMP/hub.err")"
check "hub: the profile counter file is created" "yes" "$([ -e "$TMP/hub-profile/credo/code-counters" ] && echo yes || echo no)"
check "hub: the project's own counter file is not touched" "no" "$([ -e "$HUB/.credo/code-counters" ] && echo yes || echo no)"

BARE="$TMP/bare"
mkdir -p "$BARE"
(cd "$BARE" && CLAUDE_CONFIG_DIR="$TMP/bare-profile" "$SUT" V > "$TMP/bare1.out" 2>/dev/null)
(cd "$BARE" && CLAUDE_CONFIG_DIR="$TMP/bare-profile" "$SUT" V > "$TMP/bare2.out" 2>/dev/null)
check "no project: fallback counter continues (1 then 2)" "$(printf '1\n2')" "$(cat "$TMP/bare1.out" "$TMP/bare2.out")"

(cd "$BARE" && env -u CLAUDE_CONFIG_DIR "$SUT" T > "$TMP/default.out" 2>/dev/null)
check "no project, no CLAUDE_CONFIG_DIR: default profile is ~/.claude (HOME set to temp)" "1" "$(cat "$TMP/default.out")"
check "no project, no CLAUDE_CONFIG_DIR: counter under the default profile" "yes" "$([ -e "$HOME/.claude/credo/code-counters" ] && echo yes || echo no)"

# --- 8. credo-id-next still works through the shared library ------------------
export CREDO_DIR="$(new_credo idnext)"
mkdir -p "$CREDO_DIR/items/1_todo/1_clarify"
printf -- '---\nid: 10\n---\n' > "$CREDO_DIR/items/1_todo/1_clarify/10-fixture-item.md"
ID_OUT="$("$ID_NEXT" 2>"$TMP/id1.err")"
check "credo-id-next: first id continues above the items floor (11)" "11" "$ID_OUT"
has "credo-id-next: reconcile warning kept" "reconciled to 11" "$(cat "$TMP/id1.err")"
ID_OUT="$("$ID_NEXT" 2>"$TMP/id2.err")"
check "credo-id-next: next id is 12" "12" "$ID_OUT"
check "credo-id-next: no warning once the counter is ahead" "" "$(cat "$TMP/id2.err")"
check "credo-id-next: counter file holds the last id" "12" "$(cat "$CREDO_DIR/id-counter")"

# --- 9. reconcile: codes written by hand in a reply raise the counter (item #217) ---
DOT=$'\xc2\xb7'
FENCE='```'
export CREDO_DIR="$(new_credo reconcile)"
printf 'T 3\nQ 433\nV 0\n' > "$CREDO_DIR/code-counters"
reply() { # the reply text of the fixture turn
    printf '%s\n' "Intro text, see Q900 and answer Q901: x" \
        "### $QMARK Q434 $DOT first question" "**Recommendation:** a" "---" \
        "### $QMARK Q435 $DOT second question" "#### 🧪 T2) an old test [blocking]" \
        "> ### $QMARK Q950 $DOT quoted from the owner" "$FENCE" "### $QMARK Q999 $DOT example in a fence" "$FENCE" \
        "### $QMARK Q998${DOT}glued" "**$QMARK: Q434, Q435**"
}
OUT="$(reply | "$SUT" reconcile 2>"$TMP/rec.err")"
RC=$?
check "reconcile: exit 0" "0" "$RC"
has "reconcile: names the target" "target $CREDO_DIR" "$OUT"
has "reconcile: Q raised from 433 to 435, hand codes 434 435" "raised Q 433 435 434 435" "$OUT"
has "reconcile: reports each code with its topic" "$(printf 'code Q 435\tsecond question')" "$OUT"
has "reconcile: older form with its topic" "$(printf 'code T 2\tan old test [blocking]')" "$OUT"
check "reconcile: T below its counter is not raised" "0" "$(printf '%s\n' "$OUT" | grep -c '^raised T')"
check "reconcile: quote, fence, glued and mentions never count (no 9xx)" "0" "$(printf '%s\n' "$OUT" | grep -c ' 9[0-9][0-9]')"
check "reconcile: counter file raised, other types kept" "$(printf 'T 3\nQ 435\nV 0')" "$(cat "$CREDO_DIR/code-counters")"
run_sut Q
check "reconcile: the next draw never repeats a shown code (436)" "436" "$OUT"
OUT="$(reply | "$SUT" reconcile 2>/dev/null)"
check "reconcile: a second run raises nothing" "0" "$(printf '%s\n' "$OUT" | grep -c '^raised')"
check "reconcile: never lowers the counter" "yes" "$(grep -qx 'Q 436' "$CREDO_DIR/code-counters" && echo yes || echo no)"

export CREDO_DIR="$(new_credo reconcile-none)"
OUT="$(printf 'no code here, only Q5 and V2 mentioned\n' | "$SUT" reconcile 2>&1)"
check "reconcile: no heading -> no output" "" "$OUT"
check "reconcile: no heading -> no counter or lock file" "no" "$([ -e "$CREDO_DIR/code-counters" ] || [ -e "$CREDO_DIR/code-counters.lock" ] && echo yes || echo no)"
run_sut reconcile extra
check "reconcile: an extra argument is a usage error" "2" "$RC"

export CREDO_DIR="$(new_credo reconcile-veto)"
OUT="$(printf '%s\n' "### $VETO$VETO V7 $DOT Veto possible: x $VETO$VETO" | "$SUT" reconcile 2>/dev/null)"
has "reconcile: a fresh project (no counter file) counts a veto heading as hand-issued" "raised V 0 7 7" "$OUT"

# --- 10. the Stop / UserPromptSubmit hook credo-code-reconcile.sh (item #217) -----
HOOK="$SCRIPT_DIR/../hooks/credo-code-reconcile.sh"
export CREDO_CODE_TOPICS_DIR="$TMP/code-topics"
export CREDO_DIR="$(new_credo hook)"
printf 'T 0\nQ 10\nV 0\n' > "$CREDO_DIR/code-counters"
TRANS="$TMP/transcript.jsonl"
# A transcript: an older turn with a hand-issued Q20 (already past), the owner prompt that
# quotes a heading, then the reply: a text block with Q11 before a tool call, a tool result
# with a heading, and the final text with Q12.
jq -n -c --arg t "### $QMARK Q20 $DOT older turn" '{type:"assistant",message:{content:[{type:"text",text:$t}]}}' > "$TRANS"
jq -n -c --arg t "please look at ### $QMARK Q30 $DOT
### $QMARK Q31 $DOT quoted by the owner" '{type:"user",message:{content:$t}}' >> "$TRANS"
jq -n -c --arg t "### $QMARK Q11 $DOT first topic" '{type:"assistant",message:{content:[{type:"text",text:$t},{type:"tool_use",id:"x",name:"Bash",input:{}}]}}' >> "$TRANS"
jq -n -c --arg t "### $QMARK Q40 $DOT inside a tool result" '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"x",content:$t}]}}' >> "$TRANS"
jq -n -c --arg t "### $QMARK Q12 $DOT second topic" '{type:"assistant",message:{content:[{type:"text",text:$t}]}}' >> "$TRANS"
hook_input() { # session last_message
    jq -n -c --arg s "$1" --arg p "$TRANS" --arg m "$2" --arg c "$TMP" \
        '{session_id:$s, transcript_path:$p, last_assistant_message:$m, cwd:$c, hook_event_name:"Stop"}'
}
HOUT="$(hook_input sid-a "### $QMARK Q12 $DOT second topic" | "$HOOK" stop 2>"$TMP/hook.err")"
check "hook: exit 0, nothing on stderr" "" "$(cat "$TMP/hook.err")"
has "hook: a visible note for the hand-issued codes" "warning: codes Q11, Q12 were written without credo-code-next.sh - counter reconciled. Next time draw every T/Q/V number with credo-code-next.sh before writing it" "$(printf '%s' "$HOUT" | jq -r '.systemMessage')"
check "hook: counter raised to Q12 only (owner quote, tool result, older turn ignored)" "$(printf 'T 0\nQ 12\nV 0')" "$(cat "$CREDO_DIR/code-counters")"
has "hook: the note names the command to run" "scripts/credo-code-next.sh\" Q" "$(printf '%s' "$HOUT" | jq -r '.systemMessage')"
has "hook: the note is queued for the agent" "codes Q11, Q12" "$(cat "$CREDO_CODE_TOPICS_DIR/sid-a.note")"
POUT="$(printf '{"session_id":"sid-a","prompt":"hi"}' | "$HOOK" prompt)"
has "hook prompt: the queued note reaches the agent as context" "Next time draw every T/Q/V number" "$(printf '%s' "$POUT" | jq -r '.hookSpecificOutput.additionalContext')"
check "hook prompt: UserPromptSubmit event name" "UserPromptSubmit" "$(printf '%s' "$POUT" | jq -r '.hookSpecificOutput.hookEventName')"
check "hook prompt: the note is consumed" "no" "$([ -e "$CREDO_CODE_TOPICS_DIR/sid-a.note" ] && echo yes || echo no)"
check "hook prompt: nothing queued -> no output" "" "$(printf '{"session_id":"sid-a","prompt":"hi"}' | "$HOOK" prompt)"
HOUT="$(hook_input sid-a "### $QMARK Q12 $DOT second topic" | "$HOOK" stop 2>&1)"
check "hook: the same reply again -> silent" "" "$HOUT"

# reused code with a different topic: noted once per code and session
: > "$TRANS"
HOUT="$(hook_input sid-a "### $QMARK Q11 $DOT a completely other thing" | "$HOOK" stop 2>&1)"
has "hook: a code shown again with another topic is noted" "code Q11 was shown earlier in this session with a different topic" "$(printf '%s' "$HOUT" | jq -r '.systemMessage')"
HOUT="$(hook_input sid-a "### $QMARK Q11 $DOT yet another thing" | "$HOOK" stop 2>&1)"
check "hook: the reuse note comes only once per code" "" "$HOUT"
HOUT="$(hook_input sid-a "### $QMARK Q12 $DOT second topic, extended [blocking]" | "$HOOK" stop 2>&1)"
check "hook: an extended title of the same topic is no reuse" "" "$HOUT"
HOUT="$(hook_input sid-b "### $QMARK Q11 $DOT a third thing" | "$HOOK" stop 2>&1)"
check "hook: the topic map is per session" "" "$HOUT"

# fail open
check "hook: no session id -> no output" "" "$(printf '{"last_assistant_message":"### x Q99 %s t"}' "$DOT" | "$HOOK" stop 2>&1)"
check "hook: garbage input -> no output, exit 0" "0:" "$(printf 'not json' | "$HOOK" stop >"$TMP/g.out" 2>&1; echo "$?:$(cat "$TMP/g.out")")"
check "hook: unknown mode -> no output" "" "$(hook_input sid-a "### $QMARK Q50 $DOT x" | "$HOOK" bogus 2>&1)"
check "hook: a broken code-next fails open" "0:" "$(hook_input sid-c "### $QMARK Q60 $DOT x" | CREDO_CODE_NEXT=/nonexistent "$HOOK" stop >"$TMP/b.out" 2>&1; echo "$?:$(cat "$TMP/b.out")")"
check "hook: a missing transcript still scans the last message" "yes" "$(jq -n -c --arg m "### $QMARK Q70 $DOT x" '{session_id:"sid-d",transcript_path:"/nonexistent",last_assistant_message:$m}' | "$HOOK" stop >/dev/null 2>&1; grep -qx 'Q 70' "$CREDO_DIR/code-counters" && echo yes || echo no)"

# --- 11. resolution order and carry-over (item #261) ------------------------------
# Wanted order: CREDO_DIR > session pin > cwd .credo/ > a git repo without .credo/ gets its
# own counter in its git dir > the profile counter only for a hub or a folder without a repo.
unset CREDO_DIR CREDO_CODE_TOPICS_DIR
if command -v git >/dev/null 2>&1; then
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    PROF="$TMP/p261"
    export CREDO_CODE_SESSIONS_DIR="$TMP/p261-sessions"
    REPO="$TMP/plain-repo"
    mkdir -p "$REPO/sub"
    git -C "$REPO" init -q
    (cd "$REPO/sub" && CLAUDE_CONFIG_DIR="$PROF" "$SUT" Q > "$TMP/r1.out" 2> "$TMP/r1.err")
    check "repo without .credo: own counter starts at 1" "1" "$(cat "$TMP/r1.out")"
    has "repo without .credo: the note names the repo counter" "repo counter" "$(cat "$TMP/r1.err")"
    check "repo without .credo: counter lives in the git dir" "$(printf 'T 0\nQ 1\nV 0')" "$(cat "$REPO/.git/credo/code-counters" 2>/dev/null)"
    check "repo without .credo: the profile counter is not used" "no" "$([ -e "$PROF/credo/code-counters" ] && echo yes || echo no)"
    check "repo without .credo: no .credo dir created, worktree stays clean" "no:" "$([ -e "$REPO/.credo" ] && echo yes || echo no):$(git -C "$REPO" status --porcelain)"

    # a linked worktree of the same repo shares the counter (git common dir)
    git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
    git -C "$REPO" worktree add -q "$TMP/plain-repo-wt" 2>/dev/null
    (cd "$TMP/plain-repo-wt" && CLAUDE_CONFIG_DIR="$PROF" "$SUT" Q > "$TMP/r2.out" 2>/dev/null)
    check "repo without .credo: a linked worktree shares the counter (2)" "2" "$(cat "$TMP/r2.out")"

    # a hub that is a git repo (hub: true) and a folder without a repo keep the profile counter
    HUBREPO="$TMP/hub-repo"
    mkdir -p "$HUBREPO/.credo"
    git -C "$HUBREPO" init -q
    printf 'hub: true\n' > "$HUBREPO/.credo/config"
    (cd "$HUBREPO" && CLAUDE_CONFIG_DIR="$PROF" "$SUT" V > "$TMP/r3.out" 2>/dev/null)
    check "hub repo: the profile counter is used" "yes:1" "$([ -e "$PROF/credo/code-counters" ] && echo yes || echo no):$(cat "$TMP/r3.out")"
    check "hub repo: no counter in its git dir" "no" "$([ -e "$HUBREPO/.git/credo/code-counters" ] && echo yes || echo no)"

    # the repo counter is a floor once the repo gets its own .credo/ (numbers never run back)
    mkdir -p "$REPO/.credo"
    (cd "$REPO" && CLAUDE_CONFIG_DIR="$PROF" "$SUT" Q > "$TMP/r4.out" 2>/dev/null)
    check "repo gets .credo: continues above its old repo counter (3)" "3" "$(cat "$TMP/r4.out")"

    # carry-over: codes drawn in this conversation before the pin go into the pinned counter
    HUBDIR="$TMP/hub-folder"
    mkdir -p "$HUBDIR"
    printf 'T 0\nQ 67\nV 0\n' > "$PROF/credo/code-counters"
    (cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" CREDO_SESSION_ID=sid-carry "$SUT" Q 3 > "$TMP/c1.out" 2>/dev/null)
    check "carry: hub folder draws Q68-Q70 from the profile counter" "$(printf '68\n69\n70')" "$(cat "$TMP/c1.out")"
    check "carry: the session ledger holds the highest drawn code" "yes" "$(grep -qx 'Q 70' "$CREDO_CODE_SESSIONS_DIR/sid-carry" && echo yes || echo no)"
    TGT="$TMP/pin-target"
    mkdir -p "$TGT"
    new_credo pin-target >/dev/null
    PIN_OUT="$(cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" "$SCRIPT_DIR/../hooks/session-project-set.sh" "$TGT" sid-carry 2>&1)"
    has "carry: the pin reports the carried code" "carried Q 0 70" "$PIN_OUT"
    check "carry: the pinned counter holds Q70 right after the pin" "$(printf 'T 0\nQ 70\nV 0')" "$(cat "$TGT/.credo/code-counters" 2>/dev/null)"
    (cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" CREDO_SESSION_ID=sid-carry "$SUT" Q > "$TMP/c2.out" 2>/dev/null)
    check "carry: the next code after the pin is Q71, never Q1" "71" "$(cat "$TMP/c2.out")"
    (cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" CREDO_SESSION_ID=sid-other "$SUT" Q > "$TMP/c3.out" 2>/dev/null)
    check "carry: another session's ledger does not leak into a hub draw" "71" "$(cat "$TMP/c3.out")"

    # draw: the ledger is a floor even without the pin's carry (pin file written by hand)
    TGT2="$TMP/pin-target2"
    mkdir -p "$TGT2"
    new_credo pin-target2 >/dev/null
    printf '%s\n' "$TGT2" > "$PROF/credo/session-projects/sid-carry"
    (cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" CREDO_SESSION_ID=sid-carry "$SUT" Q > "$TMP/c4.out" 2> "$TMP/c4.err")
    check "carry: a draw continues above the conversation's codes (72)" "72" "$(cat "$TMP/c4.out")"
    has "carry: the draw names the carry" "this conversation" "$(cat "$TMP/c4.err")"

    # reconcile carries the ledger too, and a carried code is no hand-issued code
    TGT3="$TMP/pin-target3"
    mkdir -p "$TGT3"
    new_credo pin-target3 >/dev/null
    printf '%s\n' "$TGT3" > "$PROF/credo/session-projects/sid-carry"
    ROUT="$(printf '%s\n' "### $QMARK Q72 $DOT shown again" "#### 🧪 T4) new test" | (cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" CREDO_SESSION_ID=sid-carry "$SUT" reconcile 2>/dev/null))"
    has "reconcile: carries the conversation's codes" "carried Q 0 72" "$ROUT"
    check "reconcile: a carried code is not reported as hand-issued" "0" "$(printf '%s\n' "$ROUT" | grep -c '^raised Q')"
    has "reconcile: a really hand-written code is still raised" "raised T 0 4 4" "$ROUT"
    check "reconcile: the pinned counter holds the carried and raised codes" "$(printf 'T 4\nQ 72\nV 0')" "$(cat "$TGT3/.credo/code-counters" 2>/dev/null)"
    check "reconcile: the ledger learns the hand-written code" "yes" "$(grep -qx 'T 4' "$CREDO_CODE_SESSIONS_DIR/sid-carry" && echo yes || echo no)"

    # carry without a session id or ledger: nothing to do, nothing created
    TGT4="$TMP/pin-target4"
    mkdir -p "$TGT4"
    (CLAUDE_CONFIG_DIR="$PROF" "$SCRIPT_DIR/../hooks/session-project-set.sh" "$TGT4" sid-fresh > "$TMP/c5.out" 2>&1)
    check "carry: a session without codes creates no .credo in the pinned repo" "no" "$([ -e "$TGT4/.credo" ] && echo yes || echo no)"
    has "carry: the pin itself still works" "credo project pinned" "$(cat "$TMP/c5.out")"

    # a pin on a git repo without .credo/ carries into the repo's git-dir counter instead
    # of creating an untracked .credo/ in its working tree
    TGT5="$TMP/pin-plain-repo"
    mkdir -p "$TGT5"
    git -C "$TGT5" init -q
    PIN5="$(cd "$HUBDIR" && CLAUDE_CONFIG_DIR="$PROF" "$SCRIPT_DIR/../hooks/session-project-set.sh" "$TGT5" sid-carry 2>&1)"
    has "carry: a pin on a plain repo reports the carry" "carried Q 0 72" "$PIN5"
    check "carry: a pin on a plain repo creates no .credo, worktree stays clean" "no:" "$([ -e "$TGT5/.credo" ] && echo yes || echo no):$(git -C "$TGT5" status --porcelain)"
    check "carry: a pin on a plain repo fills its git-dir counter" "$(printf 'T 4\nQ 72\nV 0')" "$(cat "$TGT5/.git/credo/code-counters" 2>/dev/null)"

    # a read-only git dir falls back to the profile counter instead of failing the draw
    if [ "$(id -u)" != "0" ]; then
        RO="$TMP/ro-repo"
        mkdir -p "$RO"
        git -C "$RO" init -q
        chmod a-w "$RO/.git"
        (cd "$RO" && CLAUDE_CONFIG_DIR="$PROF" "$SUT" V > "$TMP/ro.out" 2> "$TMP/ro.err"; echo "rc=$?" >> "$TMP/ro.out")
        chmod u+w "$RO/.git"
        check "read-only git dir: the draw still succeeds (V1)" "$(printf '1\nrc=0')" "$(cat "$TMP/ro.out")"
        has "read-only git dir: falls back to the profile counter" "profile counter" "$(cat "$TMP/ro.err")"
    fi
    unset CREDO_CODE_SESSIONS_DIR GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL
else
    echo "SKIP section 11: git not available"
fi

# --- 12. code registry: target class and question text (item #278) -----------------------
unset CREDO_SESSION_ID CLAUDE_CODE_SESSION_ID CREDO_CODE_SESSIONS_DIR
export CREDO_DIR="$(new_credo registry)"
REG="$CREDO_DIR/code-registry"
run_sut Q 2 --item '#12' --text $'Which limit:\ta) 3\nb) 5?'
check "registry: draw with --item still prints only the numbers" "$(printf '1\n2')" "$OUT"
check "registry: one line per drawn code, item, one-line text" \
    "$(printf 'Q1\t12\tWhich limit: a) 3 b) 5?\nQ2\t12\tWhich limit: a) 3 b) 5?')" "$(cut -f1,2,5 "$REG")"
check "registry: date column" "yes" "$(cut -f3 "$REG" | head -n 1 | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' && echo yes || echo no)"
check "registry: no session -> dash" "-" "$(cut -f4 "$REG" | sort -u)"
run_sut V --target rule
check "registry: --target rule" "$(printf 'V1\trule')" "$(tail -n 1 "$REG" | cut -f1,2)"
run_sut register Q1 --target none --text "later text"
check "registry: register appends, the counter is untouched" "0:$(printf 'Q1\tnone\tlater text'):Q 2" \
    "$RC:$(tail -n 1 "$REG" | cut -f1,2,5):$(grep '^Q ' "$CREDO_DIR/code-counters")"
run_sut register Q3 --target new-item
check "registry: new-item class" "$(printf 'Q3\tnew-item')" "$(tail -n 1 "$REG" | cut -f1,2)"
LONGTEXT="$(printf 'x%.0s' $(seq 1 700))"
run_sut register Q4 --text "$LONGTEXT"
check "registry: text capped at 500 characters" "500" "$(tail -n 1 "$REG" | cut -f5 | tr -d '\n' | wc -c | tr -d ' ')"
check "registry: no class -> dash" "-" "$(tail -n 1 "$REG" | cut -f2)"
run_sut Q
check "registry: a plain draw writes no registry line" "6" "$(wc -l < "$REG" | tr -d ' ')"
run_sut Q --item 3 --target rule
check "registry: --item and --target exclude each other" "2" "$RC"
run_sut Q --target item
check "registry: --target item needs --item" "2" "$RC"
run_sut Q --target bogus
check "registry: unknown class" "2" "$RC"
run_sut Q --item abc
check "registry: bad item" "2" "$RC"
run_sut Q --text
check "registry: --text without a value" "2" "$RC"
run_sut register Q5
check "registry: register without options" "2" "$RC"
run_sut register X5 --item 1
check "registry: register with a bad code" "2" "$RC"
run_sut Q 2 3
check "registry: two counts" "2" "$RC"
run_sut target
check "target: prints the counter dir" "0:$CREDO_DIR" "$RC:$OUT"
check "registry: no line was written by the usage errors" "6" "$(wc -l < "$REG" | tr -d ' ')"
unset CREDO_DIR

echo "test-credo-code-next: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
