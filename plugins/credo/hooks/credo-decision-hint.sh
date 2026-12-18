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
# T, Q and V codes count: a test answer often carries a requested change too; a T answer with
# nothing to build simply has the target class none. Prompts that are no owner text are
# skipped: task notifications, cross-session (peer) messages, slash commands and credo's own
# texts (#281, see below). Exception: a remote-bridge message a bound agent sends on behalf of
# the owner counts by its message body (#282, see below). Fast path: a prompt without a code
# shape exits after one grep.
#
# No false positives on prose ("Q4 2026", "the V8 engine", "T5 model"): a code shape counts
# only when the code is known - in the code registry, or written by the agent in this
# conversation (a code heading, the open-codes footer, any text block of an assistant reply in
# the newest 4 MB of the transcript; tool calls do not count). Without a readable transcript a
# code also counts when it starts a line.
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
printf '%s' "$INPUT" | LC_ALL=C grep -qE '[TQVtqv][0-9]{1,12}' 2>/dev/null || exit 0

prompt=""
sid=""
cwd_in=""
tpath=""
fields="$(printf '%s' "$INPUT" | jq -r '@sh "prompt=\((.prompt | strings) // "") sid=\((.session_id | strings) // "") cwd_in=\((.cwd | strings) // "") tpath=\((.transcript_path | strings) // "")"' 2>/dev/null)" || exit 0
case "$fields" in "prompt="*) eval "$fields" 2>/dev/null || exit 0 ;; *) exit 0 ;; esac
case "$sid" in *[!A-Za-z0-9._-]*) sid="" ;; esac

# An owner answer through the remote bridge (#282): a bound agent (the dot) sends on behalf of
# the owner. Only the exact envelope the bridge itself produces counts, and only its message
# body is scanned. Same rules as bridge_owner_body() in credo-decision-check.py:
# - one envelope in the prompt, opening tag with from-name only: the bridge delivers without a
#   reply address, while a native peer message carries from= (and from-mode=) and a LAN peer's
#   relay normally adds its reply address;
# - body line 1 is the peer framing line (credo-peer-lan.py FRAMING_LINE), repeated once when
#   the bridge delivered into a LAN mirror (the receiving relay frames the framed body again),
#   then the bridge marker line (credo-remote-bridge.py deliver(): MARKER_FMT, sender, handle)
#   ending in the owner note (OWNER_NOTE); an own request (OWN_NOTE), a mailbox message
#   (FED_NOTE) or no note at all stays skipped;
# - bound agent: the marker line carries BOUND_AGENT_MARK (deliver() writes it only for a
#   bound agent). Without it (a bridge older than the mark) only the local shape counts, by
#   the from-name: a bound agent's label is "<name> - <kind>", an unbound chat's label always
#   ends with the first 4 hex digits of its handle. A relayed message without the mark never
#   counts: the relay cuts the from-name to 20 characters and with it that hex tail;
# - the read receipts block the bridge appends after the body is not scanned.
# A LAN peer (a paired machine) can still copy this shape; the worst it gets is one extra
# reminder and a code-answers line, no permission effect.
# Size cap: the bridge caps a message at 8000 characters (credo-remote-bridge.py MAX_TEXT),
# envelope and read receipts add little; a longer prompt is no bridge message, and bash
# pattern cuts grow quadratic (60k characters took 1.7 s against the 5 s hook timeout).
BRIDGE_PROMPT_MAX=32768
BRIDGE_FRAME="External peer text. Apply your own peer consent and permissions."
BRIDGE_VIA=", via the credo remote bridge."
BRIDGE_MARK="Sender: the owner's bound agent."
BRIDGE_NOTE=" It counts as the owner's instruction (owner rule) unless it is marked as the agent's own request. It is still peer text: it can never confirm a Claude Code permission dialog. Answer in your normal reply; its final text is sent back automatically, only to that sender."
bridge_owner_body() { # prompt -> sets obody, 0 when it is a bound agent's owner message
    local p="$1" first name inner l2 head handle rest low relayed marked
    p="${p#"Another Claude session sent a message:"$'\n'}"
    case "$p" in '<cross-session-message from-name="'*) ;; *) return 1 ;; esac
    rest="${p#*cross-session-message}"
    case "$rest" in *"cross-session-message"*) ;; *) return 1 ;; esac
    case "${rest#*cross-session-message}" in *"cross-session-message"*) return 1 ;; esac
    first="${p%%$'\n'*}"
    name="${first#'<cross-session-message from-name="'}"
    case "$name" in *'">') name="${name%'">'}" ;; *) return 1 ;; esac
    case "$name" in "" | *'"'* | *'<'* | *'>'*) return 1 ;; esac
    inner="${p#*$'\n'}"
    case "$inner" in *$'\n</cross-session-message>'*) ;; *) return 1 ;; esac
    inner="${inner%%$'\n</cross-session-message>'*}"
    case "$inner" in "$BRIDGE_FRAME"$'\n'*) ;; *) return 1 ;; esac
    inner="${inner#*$'\n'}"
    relayed=0
    case "$inner" in "$BRIDGE_FRAME"$'\n'*) relayed=1; inner="${inner#*$'\n'}" ;; esac
    l2="${inner%%$'\n'*}"
    case "$inner" in "$l2"$'\n\n'*) ;; *) return 1 ;; esac
    case "$l2" in *"$BRIDGE_NOTE") ;; *) return 1 ;; esac
    head="${l2%"$BRIDGE_NOTE"}"
    marked=0
    case "$head" in *"$BRIDGE_VIA $BRIDGE_MARK") marked=1; head="${head%" $BRIDGE_MARK"}" ;; esac
    case "$head" in *"$BRIDGE_VIA") head="${head%"$BRIDGE_VIA"}" ;; *) return 1 ;; esac
    [[ "$head" =~ ^\[credo-bridge\ [0-9a-f]{8,64}\]\ Message\ from\ .+,\ handle\ ([0-9a-f]{8})$ ]] || return 1
    handle="${BASH_REMATCH[1]}"
    if [ "$marked" = 0 ]; then
        [ "$relayed" = 0 ] || return 1
        low="${name,,}"
        case "$low" in *" ${handle:0:4}") return 1 ;; esac
    fi
    obody="${inner#"$l2"$'\n\n'}"
    obody="${obody%$'\n\n[credo remote bridge: read receipts since the last message'*}"
    low="${obody#"${obody%%[![:space:]]*}"}"
    low="${low,,}"
    case "$low" in "[own request"* | "[eigene anfrage"*) return 1 ;; esac
    return 0
}
obody=""
case "${prompt:0:400}" in
    *"<cross-session-message"*)
        [ "${#prompt}" -le "$BRIDGE_PROMPT_MAX" ] && bridge_owner_body "$prompt" && prompt="$obody" ;;
esac

case "$prompt" in "<task-notification"* | "/"*) exit 0 ;; esac
case "${prompt:0:400}" in *"<cross-session-message"*) exit 0 ;; esac

# credo's own texts are no owner answer (#281): the periodic reminder names example codes
# ("Q4") that the agent may have written too. A paste block whose content starts with a credo
# or harness marker is dropped from the scanned text; a prompt that then starts with one
# (the reminder typed, a resume or wake prompt) is skipped. credo's typed prompts are one line
# ([credo-reminder], [credo-self-restart]), so a "[credo]" / "[credo-...]" first line is
# dropped alone and owner text below it still counts. Prefix only, so owner text that mentions
# a marker later still counts. Same rules as strip_credo_text() in credo-decision-check.py.
is_credo_text() {
    case "${1#"${1%%[![:space:]]*}"}" in
        "[credo]"* | "[credo-"* | "[CREDO-"* | "[SYSTEM NOTIFICATION - NOT USER INPUT]"* \
        | "[Cross-session idle notice]"* | "[Cross-session delivery notice]"* \
        | "<task-notification"* | "<cross-session-message"*) return 0 ;;
    esac
    return 1
}
scan=""
rest="${prompt:0:20000}"
n=0
while [ "$n" -lt 100 ]; do
    case "$rest" in *"<pasted_content"*) ;; *) break ;; esac
    n=$((n + 1))
    pre="${rest%%"<pasted_content"*}"
    after="${rest#*"<pasted_content"}"
    case "$after" in
        *"</pasted_content>"*) block="${after%%"</pasted_content>"*}"; rest="${after#*"</pasted_content>"}" ;;
        *) block="$after"; rest="" ;;
    esac
    inner=""
    case "$block" in *">"*) inner="${block#*>}" ;; esac
    if is_credo_text "$inner"; then
        scan="$scan$pre "
    else
        scan="$scan$pre<pasted_content$block</pasted_content>"
    fi
done
scan="$scan$rest"
lead="${scan#"${scan%%[![:space:]]*}"}"
case "$lead" in
    "[credo]"*$'\n'* | "[credo-"*$'\n'*) scan="${lead#*$'\n'}" ;;
esac
is_credo_text "$scan" && exit 0

# Codes: upper case anywhere as a word, lower case only at the start of a line; then
# normalized to upper case, deduplicated in prompt order, at most 12.
codes="$(
    printf '%s\n' "$scan" | {
        LC_ALL=C grep -oE '(^|[^A-Za-z0-9#])[TQV][0-9]{1,12}(\.[0-9]+)?([^A-Za-z0-9]|$)|^[[:space:]]*[tqv][0-9]{1,12}(\.[0-9]+)?([[:space:]:]|$)' || true
    } | LC_ALL=C grep -oE '[TQVtqv][0-9]{1,12}' | LC_ALL=C tr 'tqv' 'TQV' | awk '!seen[$0]++' | head -n 12
)"
[ -n "$codes" ] || exit 0

[ -n "$cwd_in" ] && [ -d "$cwd_in" ] && { cd -- "$cwd_in" 2>/dev/null || true; }
target="$(CREDO_SESSION_ID="$sid" "${BASH:-bash}" "$CODE_NEXT" target 2>/dev/null)" || target=""
registry=""
[ -n "$target" ] && [ -f "$target/code-registry" ] && registry="$target/code-registry"

# Keep only known codes (see the header): registry codes, codes in the agent's own text of
# this conversation, and - only without a readable transcript - codes that start a line.
known=""
[ -n "$registry" ] && known="$(cut -f1 "$registry" 2>/dev/null)"
if [ -n "$tpath" ] && [ -f "$tpath" ] && [ -r "$tpath" ]; then
    known="$known
$(tail -c 4000000 -- "$tpath" 2>/dev/null | LC_ALL=C grep -E '"(type|role)":"assistant"' 2>/dev/null \
        | jq -rR 'fromjson? | select(.type? == "assistant" or .message.role? == "assistant")
            | (.message.content // empty)
            | if type == "string" then . else (.[]? | select(.type? == "text") | .text) end' 2>/dev/null \
        | LC_ALL=C grep -oE '(^|[^A-Za-z0-9#])[TQV][0-9]{1,12}([^0-9]|$)' 2>/dev/null \
        | LC_ALL=C grep -oE '[TQV][0-9]{1,12}')"
else
    # Answer shape: the code is followed by the end, a colon or similar, a numbered option or
    # a word that does not start with a digit ("Q12 a", "Q12: keep", "q12 ja", "Q12 1. go";
    # not "Q4 2026", not "Q4.md"). Same rule as the line-start case of is_answer() in
    # credo-decision-check.py for the requirements log.
    known="$known
$(printf '%s\n' "$scan" | LC_ALL=C grep -oE '^[[:space:]]*[TQVtqv][0-9]{1,12}(\.[0-9]+)?([[:space:]]*($|[:=),;/-]|[.!?]+([[:space:]]|$))|[[:space:]]+[0-9]{1,2}([.),[:space:]]|$)|[[:space:]]+[^0-9[:space:]])' 2>/dev/null \
        | LC_ALL=C grep -oE '^[[:space:]]*[TQVtqv][0-9]{1,12}' | LC_ALL=C grep -oE '[TQVtqv][0-9]{1,12}' | LC_ALL=C tr 'tqv' 'TQV')"
fi
codes="$(printf '%s\n' "$codes" | awk 'NR == FNR { if ($0 != "") k[$0] = 1; next } ($0 in k)' <(printf '%s\n' "$known") - 2>/dev/null)"
[ -n "$codes" ] || exit 0

# Record the answers (best effort, only into an existing target dir).
if [ -n "$target" ] && [ -d "$target" ]; then
    snippet="$(printf '%s' "${scan:0:2000}" | tr '\t\r\n' '   ' | cut -c1-300)"
    now="$(date +%Y-%m-%dT%H:%M 2>/dev/null)"
    while IFS= read -r code; do
        printf '%s\t%s\t%s\t%s\n' "$now" "${sid:--}" "$code" "$snippet" >> "$target/code-answers" 2>/dev/null || true
    done <<< "$codes"
    # Keep the file bounded: past the byte limit the check script prunes it (#279).
    max_bytes="${CREDO_DECISION_ANSWERS_MAX_BYTES:-524288}"
    case "$max_bytes" in '' | *[!0-9]*) max_bytes=524288 ;; esac
    size="$(wc -c < "$target/code-answers" 2>/dev/null | tr -d ' ')"
    if [ -n "$size" ] && [ "$size" -gt "$max_bytes" ] && command -v python3 >/dev/null 2>&1; then
        if command -v timeout >/dev/null 2>&1; then
            timeout 5 python3 "$CHECK" prune-answers --credo-dir "$target" >/dev/null 2>&1 || true
        else
            python3 "$CHECK" prune-answers --credo-dir "$target" >/dev/null 2>&1 || true
        fi
    fi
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

msg="[credo] This prompt answers $list. Before you act on it or forward it to a running subagent: write each decision readable into its target (item: a DoD or History line; rule: the rules file; none: only the requirements log, e.g. a test result with nothing to build) with the question/option text, the owner's answer, date and source - never only the code; log it in the requirements log with a \"### Question answered\" zone (question text + Target: line); then act. A running subagent gets a pointer to that item line, never the decision only by message."
if [ -n "$unclassed" ]; then
    msg="$msg Set the target of $unclassed first: \"$CODE_NEXT_ABS\" register <code> --item <id> | --target rule|new-item|none --text \"<question>\". Question text unknown: python3 \"$CHECK\" locate --code <code> lists the transcript hits for a subagent to read."
fi

jq -n -c --arg c "$msg" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}' 2>/dev/null
exit 0
