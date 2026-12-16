#!/usr/bin/env bash
# credo-decision-hint.sh - credo plugin (UserPromptSubmit hook), item #278.
#
# When an owner prompt answers typed codes ("Q148 a", "V2: keep the full text", "q12 ja" at
# the start of a line), the agent is reminded to write each decision READABLE into its target
# - the question/option text, the answer and the source, never only the code - BEFORE it acts
# on it or forwards it to a running subagent. The target class comes from the code registry
# (credo-code-next.sh --item ID | --target rule|new-item|none, --text): an item, the rules
# file, a new item, or only the requirements log. Known classes and question texts are named
# in the reminder; a code without a class gets the command to set one.
#
# The codes seen are also appended to <target>/code-answers (date, session, code, the prompt
# as one line capped at 300 characters), the local list credo-decision-check.py compares
# against the items. <target> is the counter directory of credo-code-next.sh: the project's
# .credo/ (git-excluded), the repo's git common dir or the profile - never a versioned file.
#
# Only Q and V codes count (a T answer is a test result, not a decision). Prompts that are
# no owner text are skipped: task notifications, cross-session (peer) messages, slash
# commands. Fast path: a prompt without a code shape exits after one grep.
#
# Toggle: CREDO_DECISION_HINT=false switches it off.
# Failure-safe: any problem -> exit 0 without output. Never blocks a prompt.

set -u

[ "${CREDO_DECISION_HINT:-true}" = "true" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || exit 0
CODE_NEXT="${CREDO_CODE_NEXT:-$HOOK_DIR/../scripts/credo-code-next.sh}"
SCRIPTS_ABS="$(cd "$HOOK_DIR/../scripts" 2>/dev/null && pwd)"
CHECK="$SCRIPTS_ABS/credo-decision-check.py"
CODE_NEXT_ABS="$SCRIPTS_ABS/credo-code-next.sh"

INPUT="$(cat 2>/dev/null)" || exit 0
[ -n "$INPUT" ] || exit 0

# Cheap pre-check on the raw JSON before any jq call.
printf '%s' "$INPUT" | LC_ALL=C grep -qE '[QVqv][0-9]{1,12}' 2>/dev/null || exit 0

prompt=""
sid=""
cwd_in=""
fields="$(printf '%s' "$INPUT" | jq -r '@sh "prompt=\((.prompt | strings) // "") sid=\((.session_id | strings) // "") cwd_in=\((.cwd | strings) // "")"' 2>/dev/null)" || exit 0
case "$fields" in "prompt="*) eval "$fields" 2>/dev/null || exit 0 ;; *) exit 0 ;; esac
case "$sid" in *[!A-Za-z0-9._-]*) sid="" ;; esac

case "$prompt" in "<task-notification"* | "/"*) exit 0 ;; esac
case "${prompt:0:400}" in *"<cross-session-message"*) exit 0 ;; esac

# Codes: upper case anywhere as a word, lower case only at the start of a line; then
# normalized to upper case, deduplicated in prompt order, at most 12.
codes="$(
    printf '%s\n' "${prompt:0:20000}" | {
        LC_ALL=C grep -oE '(^|[^A-Za-z0-9#])[QV][0-9]{1,12}(\.[0-9]+)?([^A-Za-z0-9]|$)|^[[:space:]]*[qv][0-9]{1,12}([[:space:]:]|$)' || true
    } | LC_ALL=C grep -oE '[QVqv][0-9]{1,12}' | LC_ALL=C tr 'qv' 'QV' | awk '!seen[$0]++' | head -n 12
)"
[ -n "$codes" ] || exit 0

[ -n "$cwd_in" ] && [ -d "$cwd_in" ] && { cd -- "$cwd_in" 2>/dev/null || true; }
target="$(CREDO_SESSION_ID="$sid" "${BASH:-bash}" "$CODE_NEXT" target 2>/dev/null)" || target=""
registry=""
[ -n "$target" ] && [ -f "$target/code-registry" ] && registry="$target/code-registry"

# Record the answers (best effort, only into an existing target dir).
if [ -n "$target" ] && [ -d "$target" ]; then
    snippet="$(printf '%s' "${prompt:0:2000}" | tr '\t\r\n' '   ' | cut -c1-300)"
    now="$(date +%Y-%m-%dT%H:%M 2>/dev/null)"
    while IFS= read -r code; do
        printf '%s\t%s\t%s\t%s\n' "$now" "${sid:--}" "$code" "$snippet" >> "$target/code-answers" 2>/dev/null || true
    done <<< "$codes"
fi

list=""
unclassed=""
while IFS= read -r code; do
    item=""
    text=""
    if [ -n "$registry" ]; then
        # newest registry fields of the code: class and question text
        line="$(awk -F '\t' -v c="$code" '$1 == c { if ($2 != "-" && $2 != "") it = $2; if ($5 != "") tx = $5 } END { if (it != "" || tx != "") print it "\t" tx }' "$registry" 2>/dev/null)"
        if [ -n "$line" ]; then
            item="${line%%$'\t'*}"
            text="${line#*$'\t'}"
            text="${text:0:120}"
        fi
    fi
    case "$item" in
        "") desc="no class yet"; unclassed="${unclassed:+$unclassed, }$code" ;;
        rule) desc="class rule: the rules file" ;;
        none) desc="class none: requirements log only" ;;
        new-item) desc="class new-item: create the item first" ;;
        *) desc="item #$item" ;;
    esac
    [ -n "$text" ] && desc="$desc: \"$text\""
    list="${list:+$list, }$code ($desc)"
done <<< "$codes"

msg="[credo] This prompt answers $list. Before you act on it or forward it to a running subagent: write each decision readable into its target (item: a DoD or History line; rule: the rules file; none: only the requirements log) with the question/option text, the owner's answer, date and source - never only the code; log it in the requirements log with a \"### Question answered\" zone (question text + Target: line); then act. A running subagent gets a pointer to that item line, never the decision only by message."
if [ -n "$unclassed" ]; then
    msg="$msg Set the target of $unclassed first: \"$CODE_NEXT_ABS\" register <code> --item <id> | --target rule|new-item|none --text \"<question>\". Question text unknown: python3 \"$CHECK\" locate --code <code> lists the transcript hits for a subagent to read."
fi

jq -n -c --arg c "$msg" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}' 2>/dev/null
exit 0
