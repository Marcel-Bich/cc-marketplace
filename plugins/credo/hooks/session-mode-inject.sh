#!/usr/bin/env bash
# session-mode-inject.sh - credo plugin (UserPromptSubmit hook)
#
# Purpose: give every prompt a persistent, per-session view of its credo session
# mode (active | passive | autonomous). The mode survives compact, new sessions
# and subagents because it is stored on disk keyed by session_id, and this hook
# re-injects it on every prompt. It also surfaces the session_id itself, which
# the model otherwise cannot know (needed so the set command / skills can key
# their own per-session state).
#
# Pattern mirrors the limit plugin inject-status.sh: read session_id from the
# hook stdin JSON with jq, look up per-session state, emit a short line via
# hookSpecificOutput.additionalContext (suppressOutput so the user chat is not
# flooded).
#
# Per-session state: one file per session_id under the session-modes dir. The
# file content is the mode string. No file for this session -> inject nothing.
#
# Failure-safe: ANY problem -> exit 0 with no output. Never block a prompt.

# --- toggle (default on) ---
[[ "${CREDO_SESSION_MODE_INJECT:-true}" == "true" ]] || exit 0

command -v jq >/dev/null 2>&1 || exit 0

# --- read hook stdin ---
INPUT=$(cat 2>/dev/null) || exit 0
[[ -n "$INPUT" ]] || exit 0

session_id=$(printf '%s' "$INPUT" | jq -r '.session_id // ""' 2>/dev/null) || session_id=""
[[ "$session_id" == "null" ]] && session_id=""
[[ -n "$session_id" ]] || exit 0

# Guard against path tricks in the session_id (must be a plain token).
case "$session_id" in
    *[!A-Za-z0-9._-]*) exit 0 ;;
esac

# --- repeat subagent notification (#215) ---
# A prompt that only re-notifies an already finished subagent (credo-notify-lib.sh) gets
# ONE short mode line instead of the full bundle (no Ask rules, no bootstrap hint, no
# suspend directive). Without a mode it stays silent.
slim=false
NOTIFY_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/credo-notify-lib.sh"
if [[ -f "$NOTIFY_LIB" ]]; then
    prompt=$(printf '%s' "$INPUT" | jq -r '.prompt // ""' 2>/dev/null) || prompt=""
    # shellcheck source=credo-notify-lib.sh
    . "$NOTIFY_LIB" 2>/dev/null && credo_notify_repeat "$prompt" "$session_id" && slim=true
fi

# --- locate the per-session state file ---
# ASK_RULES: the Ask-tool rules, re-injected on every prompt in every mode that may ask
# (none, active, passive) - the SessionStart legend can be cut away when the session-start
# context is too large to stay inline.
# The text lives in credo-ask-text.sh (shared with credo-session-start.sh, #292).
CREDO_ASK_TEXT=""
# shellcheck source=credo-ask-text.sh
. "$(dirname "${BASH_SOURCE[0]}")/credo-ask-text.sh" 2>/dev/null || CREDO_ASK_TEXT=""
ASK_RULES="$CREDO_ASK_TEXT"

STATE_DIR="${CREDO_SESSION_MODES_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/session-modes}"
state_file="$STATE_DIR/$session_id"

# No mode set yet -> optionally inject one short, INFORMATIONAL bootstrap hint so
# the user can hand off unattended / full-autonomy work without any host CLAUDE.md
# line. The line only states that the option exists; it sets no flag, runs no
# command, and does NOT change behavior - the default (no mode) is normal,
# non-autonomous collaboration. Gated by its own toggle (default on); when off,
# preserve the old silent behavior.
if [[ ! -f "$state_file" ]]; then
    [[ "$slim" == true ]] && exit 0
    [[ "${CREDO_AUTONOMY_BOOTSTRAP:-true}" == "true" ]] || exit 0
    # Persistent per-directory opt-out: if this directory (git toplevel else PWD)
    # was declined, stay silent - do NOT inject the [credo] bootstrap line. Only
    # relevant when no session mode is set (an active mode is a deliberate opt-in
    # and keeps its own [credo-mode] line below).
    HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null)" || HOOK_DIR=""
    DIR_DECISION_SCRIPT="${HOOK_DIR}/../scripts/credo-dir-decision.sh"
    _scripts_dir="$(cd "${HOOK_DIR}/../scripts" 2>/dev/null && pwd)" || _scripts_dir=""
    if [[ -n "$_scripts_dir" ]]; then
        DIR_DECISION_SCRIPT="${_scripts_dir}/credo-dir-decision.sh"
    elif [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
        DIR_DECISION_SCRIPT="${CLAUDE_PLUGIN_ROOT}/scripts/credo-dir-decision.sh"
    fi
    if [[ -x "$DIR_DECISION_SCRIPT" ]]; then
        dir_decision=$("$DIR_DECISION_SCRIPT" get 2>/dev/null || echo "")
        dir_decision="${dir_decision//[[:space:]]/}"
        [[ "$dir_decision" == "declined" ]] && exit 0
    fi
    boot="[credo] No session mode set (default: normal collaboration). To hand off unattended or full-autonomy work you can enter autonomous mode with /credo:session-autonomous (or /credo:session-active | /credo:session-passive). $ASK_RULES"
    jq -n --arg ctx "$boot" \
        '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $ctx}, suppressOutput: true}' 2>/dev/null
    exit 0
fi

mode=$(tr -d '[:space:]' < "$state_file" 2>/dev/null | tr '[:upper:]' '[:lower:]') || mode=""

if [[ "$slim" == true ]]; then
    case "$mode" in
        autonomous)
            if [[ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/autonomy/${session_id}/paused" ]]; then
                short="[credo-mode] autonomous, keep-alive PAUSED - never use the Ask tool, no ScheduleWakeup while paused."
            else
                short="[credo-mode] autonomous - never use the Ask tool, keep-alive on (schedule your own wake)."
            fi
            ;;
        active | passive) short="[credo-mode] ${mode} - questions only via the Ask tool." ;;
        *) exit 0 ;;
    esac
    jq -n --arg ctx "$short (slim inject: repeat subagent notification)" \
        '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $ctx}, suppressOutput: true}' 2>/dev/null
    exit 0
fi

case "$mode" in
    active)
        rules="active collaboration: log progress via the limit thresholds and compact-plus, pick up open GO items alongside, clarify during subagent waits, no keep-alive. Load skill session-active."
        ;;
    passive)
        rules="passive: handle most work alongside, actively push every item to a 100 percent GO, less is more (only ambiguous items via the Ask tool), no keep-alive. Load skill session-passive."
        ;;
    autonomous)
        if [[ -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/autonomy/${session_id}/paused" ]]; then
            rules="autonomous, keep-alive PAUSED (the owner is present): never use the Ask tool, decide by the agreements and best effort; do NOT schedule ScheduleWakeup or wake markers (a hook blocks them while paused); react to owner and peer messages only. Load skill session-autonomous."
        else
        rules="autonomous: work approved GO items only (plus agent-owned clarify items decided under the agent decision rule, items skill), hook-enforced keep-alive (a Stop hook blocks a stop with no scheduled wake; schedule your own ScheduleWakeup plus wake marker), budget caps enforced, ntfy per task and question, secure progress via compact-plus. Load skill session-autonomous."
        fi
        ;;
    *)
        # Unknown value -> do not invent a rule set, stay silent.
        exit 0
        ;;
esac

status="[credo-mode] ${mode} (session ${session_id}) - ${rules}"
case "$mode" in active|passive) status="$status $ASK_RULES" ;; esac

# --- durable suspend-on-idle directive (survives compaction) ---------------
# If an explicit suspend-on-idle directive is set for THIS session, re-inject it
# on every prompt (mirrors the mode/role injection) so it survives compaction and
# the agent keeps the committed end-of-run posture in context. Only meaningful in
# autonomous mode; announced = committed. Fail-safe: any problem -> skip silently
# and still emit the mode line.
DIRECTIVES_DIR="${CREDO_SUSPEND_DIRECTIVES_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/suspend-directives}"
directive_file="$DIRECTIVES_DIR/$session_id"
if [[ "$mode" == "autonomous" && -f "$directive_file" ]]; then
    directive=$(sed -n '1p' "$directive_file" 2>/dev/null | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]') || directive=""
    if [[ "$directive" == "on" ]]; then
        status="$status [credo-suspend-directive] An explicit suspend-on-idle order is IN FORCE for this session (durable, survives compaction and re-invoke). At end-of-run (autonomous AND buildable queue empty) you WILL power down per the sleep gate, provided sleep.command is set - this directive OVERRIDES sleep.enabled:false. announced = committed: user presence is NOT a silent cancellation; only an explicit revocation clears it, and the 20-minute veto window is the intervention chance (see the session-autonomous skill)."
    fi
fi

jq -n --arg ctx "$status" \
    '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $ctx}, suppressOutput: true}' 2>/dev/null

exit 0
