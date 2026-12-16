#!/usr/bin/env bash
# credo-session-start.sh - credo plugin (SessionStart hook)
#
# Purpose: make a session reliably aware of the credo workflow. Two SEPARATE
# mechanisms, driven by on-disk per-session state (which survives compaction,
# because compaction wipes the model context but NOT the disk files or the
# session_id):
#
#   1. ASK (one-time activation). While the session has made NO credo decision
#      yet, and only on a genuine (re)start where a human is present, inject an
#      instruction telling the agent to ask the user - via AskUserQuestion -
#      whether to use the credo workflow. Yes -> /credo:session-init; No -> record
#      a "declined" marker so this is never asked again. Never in autonomous work.
#      In a git repo whose optimisation-audit opt-in is due (never answered, or
#      "later" a while ago: credo-optimize-state.sh optin-due), the same Ask round also asks whether the
#      optimisation audit is wanted (the recurring returner offer itself lives in
#      credo-optimize-hook.sh). While the project config sets neither preset nor
#      preset_onboarded (credo-preset.sh ask-due), the same round also asks for the
#      model preset, with the overview of credo-preset.sh describe --all; the answer
#      is stored by credo-preset.sh set <name> or keep. Both helpers run only on this
#      ASK path, never on an ordinary start.
#
#   2. KNOWLEDGE (re-feed after every reset). Once credo is ACTIVE for the
#      session, re-inject the full credo command + skill list on every
#      SessionStart (startup, resume, clear, compact, fork), because the model
#      context - and thus that knowledge - is gone after each reset. The list is
#      tagged with an execution class (A/B/C) so the agent knows which commands
#      it may run itself, which need the user, and which it must never trigger
#      autonomously.
#
#   3. SHORTHANDS (always). A compact legend of the user's chat shorthands
#      (dd / vf / cf / ??? / ?? / ? / cc-up / cm / ph / exclude) is appended to EVERY output of
#      this hook, and emitted on its own where the hook would otherwise stay
#      silent (declined dir, open decision on compact/resume/fork, gsd backend).
#      It is pure user-intent parsing, not workflow, so it also applies in hub
#      dirs, dirs without .credo/, and dirs silenced via /credo:disable - and the
#      user needs no line in their own CLAUDE.md. Each shorthand has a general
#      meaning first plus the credo-item mapping. Toggle:
#      CREDO_SESSION_START_SHORTHANDS (default on); CREDO_SESSION_START_INJECT
#      =false still silences the whole hook, legend included.
#
#   4. PRESET (every session, not gated by the credo decision or the task backend).
#      The universal-prompt and mainagent-prompt of the active model preset are
#      appended (credo-preset.sh mainagent --field prompt), plus a one-line per-spawn
#      rule (credo-preset.sh stage). Declining credo declines only the items workflow
#      (mechanisms 1 and 2), so the preset keeps working in a declined directory and
#      under the gsd backend. Subagents do not get it here. The main agent appends the
#      per-stage prompt itself when it spawns one (SubagentStart carries no role or
#      prompt). When the config key dont_ask_twice is true (default false), one more
#      line rides with this block: search the requirement logs, items, handoff and
#      earlier Ask answers before every question.
#
#   5. RESTART CHECK (startup and resume only, a new process). credo_runtime.py check
#      reports background services that are not running, SSH panes to reconnect (tmux
#      only) and, once, the scratchpad snapshot of the previous run. Silent when
#      .credo/process/runtime/ holds nothing to report.
#
#   6. PROJECT RULES (credo active, every source). When the target repo has .credo/RULES.md,
#      a short reminder with its absolute path and line count follows the Ask-tool rules at
#      the top, so it stays in the visible part of a long context (#269).
#
# State (keyed by session_id, mirrors session-mode-set.sh / credo-decision-set.sh):
#   mode      : ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/session-modes/<id>      (active|passive|autonomous)
#   decision  : ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/session-decisions/<id>  (accepted|declined)
# Plus a PERSISTENT per-directory decision (survives across sessions), keyed by
# the working directory (git toplevel else PWD) via credo-dir-decision.sh:
#   dir       : ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/dir-decisions/<hash>    (accepted|declined)
# Derived session state:
#   active   = a mode is set, OR decision == accepted, OR dir == accepted -> KNOWLEDGE (any source)
#   declined = decision == declined, OR dir == declined (and not active)  -> no workflow text
#   open     = none of the above                                          -> ASK on startup/clear only
# ("silent" / "nothing" below refers to the workflow text; the SHORTHANDS
# legend and the PRESET block are still emitted in every state, see mechanisms
# 3 and 4.)
# The per-dir layer makes a "No" stick: once declined for a directory, that
# directory never ASKs again, in this or any future session.
#
# The decision x source matrix (open state only; active always feeds KNOWLEDGE,
# declined always stays silent):
#   startup -> ASK        clear   -> ASK
#   compact -> nothing    resume  -> nothing    fork -> nothing
# (compact/resume/fork never ASK: after a reset the decision is either already
# made, or - if still open - we do not push an unrequested workflow.)
#
# Pattern mirrors session-mode-inject.sh: emit hookSpecificOutput.additionalContext
# with jq, suppressOutput so the user chat is not flooded.
#
# Failure-safe: ANY problem (no jq, no/invalid stdin, bad session_id) -> exit 0
# with no output. Never disrupt a session.

# --- toggle (default on) ---
[[ "${CREDO_SESSION_START_INJECT:-true}" == "true" ]] || exit 0

command -v jq >/dev/null 2>&1 || exit 0

# --- read hook stdin ---
INPUT=$(cat 2>/dev/null) || exit 0
[[ -n "$INPUT" ]] || exit 0

session_id=$(printf '%s' "$INPUT" | jq -r '.session_id // ""' 2>/dev/null) || session_id=""
[[ "$session_id" == "null" ]] && session_id=""
[[ -n "$session_id" ]] || exit 0
case "$session_id" in
    *[!A-Za-z0-9._-]*) exit 0 ;;
esac

source=$(printf '%s' "$INPUT" | jq -r '.source // ""' 2>/dev/null) || source=""
[[ "$source" == "null" ]] && source=""

# --- read per-session state ---
MODES_DIR="${CREDO_SESSION_MODES_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/session-modes}"
DECISIONS_DIR="${CREDO_SESSION_DECISIONS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/session-decisions}"

mode=""
[[ -f "$MODES_DIR/$session_id" ]] && \
    mode=$(tr -d '[:space:]' < "$MODES_DIR/$session_id" 2>/dev/null | tr '[:upper:]' '[:lower:]')
decision=""
[[ -f "$DECISIONS_DIR/$session_id" ]] && \
    decision=$(tr -d '[:space:]' < "$DECISIONS_DIR/$session_id" 2>/dev/null | tr '[:upper:]' '[:lower:]')

active=false
case "$mode" in active|passive|autonomous) active=true ;; esac
[[ "$decision" == "accepted" ]] && active=true

# --- resolve the decision-set script path for the ASK instruction ---
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null)" || HOOK_DIR=""
# shellcheck source-path=SCRIPTDIR source=credo-python-lib.sh
. "$HOOK_DIR/credo-python-lib.sh" 2>/dev/null || credo_python_ready() { return 1; }
DECISION_SCRIPT="${HOOK_DIR}/../scripts/credo-decision-set.sh"
# Prefer the normalized absolute path (drops the ../ for a cleaner instruction);
# if HOOK_DIR could not be resolved, fall back to ${CLAUDE_PLUGIN_ROOT} rather
# than emitting a broken /../ path.
_scripts_dir="$(cd "${HOOK_DIR}/../scripts" 2>/dev/null && pwd)" || _scripts_dir=""
if [[ -n "$_scripts_dir" ]]; then
    DECISION_SCRIPT="${_scripts_dir}/credo-decision-set.sh"
elif [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    DECISION_SCRIPT="${CLAUDE_PLUGIN_ROOT}/scripts/credo-decision-set.sh"
fi

# --- resolve the per-directory decision helper (persistent per-dir) ----------
# Same resolution as DECISION_SCRIPT. This helper carries a decision across
# sessions, keyed by the working directory (git toplevel else PWD), so a "No"
# stays remembered and this hook never re-asks in that directory.
DIR_DECISION_SCRIPT="${HOOK_DIR}/../scripts/credo-dir-decision.sh"
if [[ -n "$_scripts_dir" ]]; then
    DIR_DECISION_SCRIPT="${_scripts_dir}/credo-dir-decision.sh"
elif [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    DIR_DECISION_SCRIPT="${CLAUDE_PLUGIN_ROOT}/scripts/credo-dir-decision.sh"
fi

# --- read the persistent per-directory decision (accepted|declined|empty) ----
# accepted -> treat this dir as opted-in (KNOWLEDGE, no ASK).
# declined -> stay silent for onboarding (no ASK); KNOWLEDGE only if a session
#             mode is already active, which is handled by the "active" flag.
dir_decision=""
if [[ -x "$DIR_DECISION_SCRIPT" ]]; then
    dir_decision=$("$DIR_DECISION_SCRIPT" get 2>/dev/null || echo "")
    dir_decision="${dir_decision//[[:space:]]/}"
fi
[[ "$dir_decision" == "accepted" ]] && active=true

# --- gating: whole-hook backend gate + a dedicated ASK toggle ---------------
# Backend is resolved via credo-config.sh (env CREDO_TASK_BACKEND > .credo/config
# cascade > default credo); any error falls back to credo. When the backend is
# gsd, the credo workflow text stands down (no ASK, no KNOWLEDGE): GSD is the task
# system, so advertising the credo item workflow would mislead. The preset block
# and the shorthand legend still apply there.
# ASK_TOP leads every session-start context: a context over the inline limit is saved to a
# file and only its first ~2 KB stay visible, so the Ask-tool rules must come first.
ASK_TOP='[credo-ask] Ask tool rules (credo, they win over the question format of any other skill): text that follows a tool call in the same turn reaches the owner only as a one-line summary. So an explanation before an Ask call is the FIRST text of the turn (no tool call before it), then credo-code-next.sh Q (the code goes into the Ask question text as "❓ Qn"), then one separate Bash call whose ENTIRE command is `echo ok`, then the Ask call. If a tool call is needed first, END the turn with the explanation and "### ❓ Qn · <topic>" as text instead, in the block format of the credo verify skill ("---" before it, context inside the block, "**Recommendation:**" on its own line; the owner answers "Qn: ..." in chat); a hook denies an Ask call after other tool calls. End the reply with the open-codes footer (**❓: Qn**).'
# RULES_TOP (#269, mechanism 6) rides right after ASK_TOP for the same reason; empty unless set
# below.
RULES_TOP=""
emit() {
    jq -n --arg ctx "$ASK_TOP"$'\n\n'"${RULES_TOP:+$RULES_TOP$'\n\n'}$1" \
        '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $ctx}, suppressOutput: true}' 2>/dev/null
}

# --- SHORTHANDS legend (mechanism 3): emitted in every state, see header ---
SHORTHANDS=""
if [[ "${CREDO_SESSION_START_SHORTHANDS:-true}" == "true" ]]; then
read -r -d '' SHORTHANDS <<'SH'
[credo] USER SHORTHANDS (valid in any directory, credo workflow active or not; each refers to what precedes it):
- "dd" = done: the referenced thing (task, step; bare "dd" = the last discussed/requested one) is done; "cc-up dd" = update done. A single DoD point: tick only that point, never the whole item. For a credo item ("#123 dd"): run its normal DoD gate (audit, verify if ui), on pass move it via credo-item-move.sh 123 done; if the gate fails, report instead (a user statement, never a gate bypass).
- "vf" = verified or verify. In a manual test round where the user was asked to check something: checked and passing - scope is exactly what it refers to: a single DoD point -> tick only that point (user-verified), the item stays where it is; only the whole item under test ("#123 vf") -> credo-item-move.sh 123 verified --user-authorized, main agent only. Otherwise: verify it for real with runtime proof, not code review (in credo: verify skill via subagents). Unclear which? Ask briefly.
- "cf" = start or continue a clarify round: structured questions until the open points are resolved (in credo: the 1_clarify items one per Ask round, or the named one, "#57 cf").
- "go" / "bk" / "pk" / "ar" = credo item moves, valid ONLY right after an item ref ("#57 go"); bare, they are ordinary words. "#N go" = the user's GO approval: add a "(GO: <user quote>)" line to the item History, check the GO entry gate (G1-G6), on pass credo-item-move.sh N go; if the gate fails, report instead (never a gate bypass). "#N bk" = block it: ask for the concrete blocker if unnamed (blocked_by is mandatory), then credo-item-move.sh N blocked. "#N pk" = park on hold (credo-item-move.sh N hold), "#N pk future" = park for later (N future). "#N ar" = archive (credo-item-move.sh N archived).
- "???" (alone, or at the end of any message: after a term/statement, or attached to a word) = explain that thing in depth: What / Why / Example / Consequences (explain skill, same as /credo:explain). Full length, the reference for the two shorter levels.
- "??" (alone, or at the end of any message: "the audit gate ??", "is that safe??") = the same explanation at medium depth: the four labeled parts, each short, about 66 percent of the "???" length (explain skill).
- "?" (alone, or at the end of any message: "the audit gate ?", "is xyz so bad?") = the short explanation: two or three bullets, about 33 percent of the "???" length (explain skill).
- The longest ending wins ("???" before "??" before "?"). A normal question ending with "?" (e.g. "is xyz so bad?") gets the "?" depth and format, that is short and cleanly structured, answered as the question it is.
- The markers also work inside a message: each "?", "??" or "???" applies to the part right before it ("what about xyz ?? and explain zxy ???" = xyz at medium depth, zxy in full). Several markers in one message = several explanations, each at its own depth.
- All three explain levels use clean structure: bold labels or bullet points, one item per line, never crammed into a single line.
- Explanation before an Ask call: Text before an Ask call stays visible only as the FIRST text of a turn: with the current models, text that follows a tool call in the same turn reaches the owner only as a one-line summary ("· summary"), and nothing can bring the original back. So (1) when the explanation needs no tool call first, write it as the first text of the turn, before any tool call; then get the code with credo-code-next.sh Q (its number goes into the Ask question text as "❓ Qn"), then make one separate Bash call whose ENTIRE command is `echo ok` (never appended to another command; kept in case the summary behaviour goes away again), then call the Ask tool. (2) When a tool call is needed first (check a file, run a command), do it, then END the turn with the explanation and the question "### ❓ Qn · <topic>" as text in the block format of the credo verify skill, and the owner answers "Qn: ..." in chat - no Ask call in that turn. A hook denies an Ask call after any other tool call in the same turn (only credo-code-next.sh and `echo ok` may come before it).
- "cc-up" = the user fully updated Claude Code (plugins + marketplaces fetched and installed, /reload-plugins, full quit and restart, maybe resumed): the running state is current. Take it at face value - never doubt it, never ask for steps or proof, just continue. Also valid in passing.
- "fastfast" anywhere in a message = speed order: do it immediately and as fast as possible; skip audits, full test suites, verify runs and detours; only the commit gate and the hard safety rules (credo safety, secrets, no installs) still apply. Thoroughness is done AFTERWARDS: record it in the item (create one if none) with a History line "fastfast: <what>, <commit>, <deploy>" and an open DoD for the deferred audit/tests/verify/done gate. "deploy fastfast" deploys the current main right away to the target(s) the project defines (a project rule, e.g. in .credo/RULES.md), through its own deploy path with its gate order; if it is unclear what goes where (stage, prod, both), clarify the target first, then deploy fast. It jumps to the front of the build queue; the builder cap (config or .credo/RULES.md) and the same-files rule stay, except ONE extra slot when clearly simple (no touches overlap with running builders, no migration or shared hot file, small change) - in doubt ask the owner first, autonomous with the owner absent: wait for a free slot. The resource gate always stays; its builders run only the relevant tests. fastfast is for fast results, never for bypassing the workflow.
- "cm" = commit (per the repo's commit rules, no push). "ph" = commit + push (same rules; push only where the repo rules allow it).
- "exclude" / "excluded" = always the local .git/info/exclude, never .gitignore; only "ignore" / "ignored" / "gitignore" means .gitignore.
- Typed codes: every manual test block, every question to the user and every product-visible decision the owner may overrule gets a code from its own monotonic counter: tests T1, T2, T3 ... under a visible heading "### 🧪 T3 · <topic>" (steps numbered 1. 2., 1-2 items per round; the user answers "T3 vf", or "T3.2 vf" for step 2); questions Q1, Q2 ... under "### ❓ Q4 · <topic>" (the user answers "Q4: ..."); vetos V1, V2 ... under their own heading line "### ✋✋ V2 · Veto possible: <what was decided or done> ✋✋" (German conversation: "Veto möglich"), only when you decided or did something on your own that the owner notices in the product (behaviour, visible text, money, taste, data) and may overrule (the user answers "V12 <objection>", which you then act on, or "V12 ok"); internal process, measurement, test-set or tooling decisions get no veto code, only the requirements log and the item History. A veto has no deadline and stays open until the user resolves it by code ("V12 ok", "V12 <objection>"), with "drop all vetos", or implicitly when the user already accepted that point elsewhere; you close a veto yourself, noting it in the handoff, when its item is done or verified and nothing of the decision is still open, or when later work superseded it. Numbers are never reused, reset or wrapped; when unsure, skip a number rather than repeat one. Get every new T/Q/V number from credo-code-next.sh <type>; never count yourself; the handoff's next free number is informational only. End each reply with ALL still-open codes in bold in the language-neutral form "**🧪: T3** · **❓: Q4, `#177`** · **✋: V2, V5**" (same in every conversation language; omit an empty part, omit the line when nothing is open; the band reads only the last reply's footer). Block format: a line "---" (blank line above and below) before the first block and between blocks; each block starts with its heading, below it the context and options of that code, then the question or steps, and the recommendation on its own line "**Recommendation:** ..." (label in the reply language, German "**Empfehlung:**"); free text never stands between two blocks. Legacy single letters (B, DX) stay until closed. The next free number per type and all open codes go into any compact handoff. Details: credo verify skill, "Typed codes: tests, questions, vetos". The emoji is mandatory wherever a code asks something of the user (heading, Ask question text, inline mention): always "🧪 T5", "❓ Q4", "✋ V2", never a bare "T5" or "**T5, test ...**", so the user can match each block to its footer entry at a glance. A blocker only the owner can lift starts its line with "Blocker:" (the remote mirror sends that line and the lines below it, up to the next heading, as the blocker text), and a test block that blocks further work gets "[blocking]" in its heading.
- "#N" vs "§cct_N": "#N" is reserved for real items (credo items, issues, PRs, tickets). Harness task-list entries (TaskCreate / TaskList ids) and any other numbering that is not a real item are written "§cct_N" (cct = Claude Code task) in replies and task subjects (e.g. "§cct_2", never "#2"), so the two never get confused. The user uses it the same way: "§cct_2 dd" = harness task 2 done.
SH
fi

backend="$(CREDO_SESSION_ID="$session_id" "${HOOK_DIR}/../scripts/credo-config.sh" backend 2>/dev/null || echo credo)"
[[ -n "$backend" ]] || backend="credo"

# --- post-restart check (mechanism 5, credo runtime) -------------------------
# Only on a new process (startup|resume). credo_runtime.py check prints nothing unless
# .credo/process/runtime/ has something to report, and a failure leaves the session
# start untouched.
RUNTIME_NOTE=""
RUNTIME_PY="${_scripts_dir:-${CLAUDE_PLUGIN_ROOT:-}/scripts}/credo_runtime.py"
case "$source" in
    startup|resume)
        if [[ -f "$RUNTIME_PY" ]] && credo_python_ready; then
            RUNTIME_NOTE="$("$CREDO_PYTHON" "$RUNTIME_PY" check --session "$session_id" 2>/dev/null)" || RUNTIME_NOTE=""
        fi
        ;;
esac

# --- model preset: main-agent prompt + per-spawn rule (every session) -------
# The universal-prompt and mainagent-prompt of the active preset (credo-preset.sh)
# reach the main agent here, at every SessionStart including the one after a
# compaction. The per-spawn line sends the main agent to credo-preset.sh stage for
# model and effort (same rule as the orchestration skill). Not gated by the credo
# decision or the task backend. Missing prompt keys add nothing; the block is then
# omitted.
PRESET_BLOCK=""
PRESET_SCRIPT="${_scripts_dir:-${CLAUDE_PLUGIN_ROOT:-}/scripts}/credo-preset.sh"
if [[ -x "$PRESET_SCRIPT" ]]; then
    _preset_prompt="$(CREDO_SESSION_ID="$session_id" "$PRESET_SCRIPT" mainagent --field prompt 2>/dev/null)" || _preset_prompt=""
    if [[ -n "$_preset_prompt" ]]; then
        _preset_name="$(CREDO_SESSION_ID="$session_id" "$PRESET_SCRIPT" active 2>/dev/null)" || _preset_name="balanced"
        _spawn_rule="Before each subagent spawn, run \"${PRESET_SCRIPT}\" stage <role> <attempt> (roles explore, build, review and hard; attempt 1 for the first try of that role on an item, plus one per failed try). Pass its alias as the Agent model, its effort as effort, append its prompt block to the Agent prompt and tag role and attempt in the Agent description ([credo-role: <role>#<attempt>], e.g. [credo-role: review#3]); the spawn guard checks exactly that rung and denies anything below it. action back-to-human means do not spawn."
        PRESET_BLOCK="[credo] Model preset '${_preset_name}' - instructions for the main agent (they apply to the whole session, also after a compaction):"$'\n'"${_preset_prompt}"$'\n\n'"${_spawn_rule}"
    fi
fi

# --- dont_ask_twice (opt-in config key, default off): one line with the preset block.
# One config read; only the value "true" turns it on, any read error counts as off.
_dat="$(CREDO_SKIP_ENSURE=1 CREDO_SESSION_ID="$session_id" "${HOOK_DIR}/../scripts/credo-config.sh" get dont_ask_twice 2>/dev/null)" || _dat=""
if [[ "$(printf '%s' "$_dat" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')" == "true" ]]; then
    _dat_line="[credo] dont_ask_twice is on: before every question, search the requirement logs, the items, the handoff and earlier Ask answers; an earlier approval counts as the owner's answer."
    if [[ -n "$PRESET_BLOCK" ]]; then
        PRESET_BLOCK="$PRESET_BLOCK"$'\n\n'"$_dat_line"
    else
        PRESET_BLOCK="$_dat_line"
    fi
fi

# gsd: no credo workflow text at all; the preset block and the shorthand legend still apply.
if [[ "$backend" == "gsd" ]]; then
    OUT="$PRESET_BLOCK"
    if [[ -n "$RUNTIME_NOTE" ]]; then
        if [[ -n "$OUT" ]]; then OUT="$OUT"$'\n\n'"$RUNTIME_NOTE"; else OUT="$RUNTIME_NOTE"; fi
    fi
    if [[ -n "$SHORTHANDS" ]]; then
        if [[ -n "$OUT" ]]; then
            OUT="$OUT"$'\n\n'"$SHORTHANDS"
        else
            OUT="$SHORTHANDS"
        fi
    fi
    [[ -n "$OUT" ]] && emit "$OUT"
    exit 0
fi

# --- project rules reminder (mechanism 6, #269) --------------------------------
# While credo is active and the target repo (credo-config.sh rules: session pin, else the cwd
# repo) has .credo/RULES.md, a short reminder with its absolute path and line count goes right
# after ASK_TOP. The file content is not inlined: the whole context is usually saved to a file
# with only its first ~2 KB visible, so a bounded pointer near the top is what reliably reaches
# the agent. Toggle: CREDO_SESSION_START_RULES (default on).
if [[ "$active" == true && "${CREDO_SESSION_START_RULES:-true}" == "true" ]]; then
    _rules_out="$(CREDO_SESSION_ID="$session_id" "${HOOK_DIR}/../scripts/credo-config.sh" rules 2>/dev/null)" || _rules_out=""
    case "$_rules_out" in
        *" (present)")
            _rules_path="${_rules_out% (present)}"
            _rules_n="$(wc -l < "$_rules_path" 2>/dev/null | tr -d '[:space:]')"
            RULES_TOP="[credo-rules] This project has per-repo credo rules at ${_rules_path} (${_rules_n:-?} lines). Read the whole file with the Read tool now, before any other work, and honor it all session (rules skill): its grants and limits win over the credo defaults, never over the safety rules. Re-read it after every compaction."
            ;;
    esac
fi

# CREDO_SESSION_START_ASK (default on) turns ONLY the one-time activation ASK
# off, independently of the KNOWLEDGE re-feed (CREDO_SESSION_START_INJECT still
# gates the whole hook).
ask_enabled=true
[[ "${CREDO_SESSION_START_ASK:-true}" == "true" ]] || ask_enabled=false
# Autonomy guard: if a full-autonomy run is active FOR THIS SESSION (the same
# per-session state the keep-alive Stop hook uses, credo/autonomy/<session_id>/),
# never inject the ASK - nobody is at the keyboard to answer AskUserQuestion.
# Another session's autonomous run never affects this session. Missing lib ->
# treated as "not autonomous".
# shellcheck source=credo-autonomy-lib.sh
if . "$(dirname "${BASH_SOURCE[0]}")/credo-autonomy-lib.sh" 2>/dev/null; then
    credo_autonomy_running "$session_id" && ask_enabled=false
fi

# --- KNOWLEDGE block (credo active): full list, tagged by execution class ---
read -r -d '' KNOWLEDGE <<'K'
[credo] credo workflow is ACTIVE for this session. On non-trivial or complex work, actively use the fitting credo skill below instead of an ad-hoc approach (skip it for small/trivial changes - your judgment) so the workflow runs cleanly.

SKILLS (auto-trigger by their description - use them actively whenever they apply): items (the work-item model = the task system), audit (mandatory post-completion review gate), verify (visual Definition of Done for any UI/runtime surface), diag (read-only root-cause diagnosis), safety (before ANY delete or install), rules (per-repo special rules from .credo/RULES.md - load and honor at start), requirements-verbatim (log approved intent word-for-word), sandbox (writing clarify pre-work - measurement/mockup/feasibility - under .credo/sandbox-tmp/, no production code, no commit), optimize (opt-in optimisation audit: read-only scan, findings offered one by one), orchestration (delegation rules), budget (API cap + reset rules), compact-plus (secure approved state before a compact), pr-vetting, pr-review (opinionated PR review, /credo:pr-review), issue-prep (prepare an issue locally, publish at go-live, /credo:issue-prep), issue-triage, skill-capture, cross-cutting-checklist-generator, wsl-env.

COMMANDS by execution class:
[A] harmless, no question in any mode (nothing is lost; run them yourself whenever useful, never ask first, in autonomous, active, passive or no mode alike): /credo:session-init, /credo:project (show only, no path argument), /credo:explain, /credo:self-reload (after a plugin update, see below: run --auto [--update]), /credo:self-restart (see below: run --auto --no-background-work [--update]; the one caveat - a restart ends background work, so only once none of your own background subagents, shells or monitors is still running; wait for them, never stop them), and the read-only actions check / status of /credo:self-reload, /credo:self-compact and /credo:self-restart, status / check --no-install / whoami / netinfo / pairs of /credo:peer-lan and status of /credo:peer-remote.
[A only in autonomous mode] /credo:self-compact. After a plugin update run /credo:self-reload FIRST - it belongs to the harmless group above and runs in every mode without a question (types /reload-plugins and /reload-skills into this session's own tmux pane only once it is idle with an empty input field and no dialog, Ask, permission prompt or menu open, then "." to wake it, 60 s fallback re-send; on the woken turn check whether the reload was enough; run --auto [--update] in every mode; no background work of any kind blocks it; end the turn right after run) - the full restart /credo:self-restart --update (cc-up) only as fallback when the reload was not enough. /credo:self-restart (no question in any mode, never with running background subagents; autonomous mode: run it when it suits you, e.g. once the subagents are done, announced 5 min ahead via ntfy + message, cancellable: run --auto --announce 300 --no-background-work; every other mode: announce it in chat (reason, cancel command), then run --auto --no-background-work - 20 s cancel window, then it restarts only once the pane is idle with an empty input field and no dialog, Ask, permission prompt or menu open; outside tmux --auto is refused there - ask once and use run --user-confirmed after the explicit yes; the user asking for the restart himself: run --user-confirmed --no-background-work). /credo:self-compact (real /compact typed into this session's own tmux pane, only after a green compact-plus report and only once idle with an empty input field and no dialog open: autonomous mode run --auto without a question; in every other mode ask once via the Ask tool and only after the explicit yes run --user-confirmed (no second ask after the compact-plus mode-gate yes); never another session; running background subagents, shells, scripts, monitors and other background services do not block it - they survive /compact, the background check applies only to self-restart; after the compact the session wakes itself with "."; end the turn right after run).
[B] only on explicit user request (interactive or the user's call to make): /credo:session-active, /credo:session-passive, /credo:psalm, /credo:project <path> (pin a target), /credo:optimize (optimisation audit; also right after the user says Yes to a credo-optimize offer), /credo:pr-review (opinionated PR review; posts nothing without the owner confirming that exact action), /credo:issue-prep (prepare an issue, idea or bug report locally; creates nothing without the owner confirming that exact action).
[C] NEVER run autonomously - only the user decides these (mode escalation / installs / structural migration / moving sessions between profiles): /credo:session-autonomous, /credo:setup, /credo:setup-for-extern, /credo:migrate, /credo:session-move (only on the user's explicit invocation, from a new session that is not one of the moved ones; the agent never deletes - the user runs the generated cleanup script).
K

# --- optimisation audit opt-in (asked together with the credo decision) -----
# Only in a git repo whose per-repo opt-in is due (optin-due); the answer lives in
# credo-optimize-state.sh. Nothing is scanned before the user answers.
OPTIMIZE_ASK=""
OPTIMIZE_STATE="${_scripts_dir:-${CLAUDE_PLUGIN_ROOT:-}/scripts}/credo-optimize-state.sh"
if [[ -x "$OPTIMIZE_STATE" ]] && git rev-parse --git-dir >/dev/null 2>&1; then
    if "$OPTIMIZE_STATE" optin-due >/dev/null 2>&1; then
        OPTIMIZE_ASK="

In the same AskUserQuestion round, add a second question: is an optimisation audit wanted for this repo? It is a read-only scan (conflict hotspots, changelog fragments, test-stage convention, dogma settings, parallelism readiness) whose findings are then offered one by one; nothing is scanned or changed without consent. Apply its answer only if the user opted in to credo (Active or Passive). Options:
- Yes -> run \`\"${OPTIMIZE_STATE}\" optin yes\`, then run /credo:optimize once the setup steps here are done (later it is offered again only when the user returns after a longer break)
- Later -> run \`\"${OPTIMIZE_STATE}\" optin later\` (asked again on a fresh start in a few days, after optimize.idle_days, default 7)
- No  -> run \`\"${OPTIMIZE_STATE}\" optin no\` (never offered automatically again; /credo:optimize stays available manually)
Skip this question if the user chose No for credo."
    fi
fi

# --- model preset question (asked together with the credo decision, #266) -----
# Only on the path that really emits the ASK below (decision open, human-present
# startup/clear, not autonomous), and only while the project config sets neither
# preset nor preset_onboarded (credo-preset.sh ask-due reads that one file). The
# overview comes from credo-preset.sh describe --all, generated from the preset data;
# that python call runs only here, never on an ordinary start.
PRESET_ASK=""
_ask_path=false
if [[ "$active" != true && "$decision" != "declined" && "$dir_decision" != "declined" \
      && "$mode" != "autonomous" && "$ask_enabled" == true ]]; then
    case "$source" in startup|clear) _ask_path=true ;; esac
fi
if [[ "$_ask_path" == true && -x "$PRESET_SCRIPT" ]] \
    && CREDO_SESSION_ID="$session_id" "$PRESET_SCRIPT" ask-due >/dev/null 2>&1; then
    _preset_overview="$(CREDO_SESSION_ID="$session_id" "$PRESET_SCRIPT" describe --all 2>/dev/null)" || _preset_overview=""
    _preset_cur="$(printf '%s\n' "$_preset_overview" | sed -n '1s/^current preset: \([^ ]*\).*/\1/p')"
    if [[ -n "$_preset_cur" ]]; then
        PRESET_ASK="

In the same AskUserQuestion round, add one more question: which model preset should credo use for the subagents of this project (keep the current one or pick another)? Put this overview into the reminder text you show before the Ask call (it is generated from the preset definitions; keep names, models, efforts and numbers exactly, translate only the prose into the user's language):

${_preset_overview}

Options: \"Keep ${_preset_cur}\" first, then the other presets of the overview (at most four options in total; the user can type any other preset name). Apply the answer only if the user opted in to credo (Active or Passive), after the pin step, so it lands in the pinned project's .credo/config:
- Keep -> run \`\"${PRESET_SCRIPT}\" keep\` (records the answer, the current preset stays)
- another preset -> run \`\"${PRESET_SCRIPT}\" set <name>\` (writes preset: <name> into the project config)
Subagents use a new preset right away, its main-agent prompt from the next session start or /compact. The question is never asked again for this project once answered; /credo:setup can change it any time.
Skip this question if the user chose No for credo."
    fi
fi

# --- ASK block (credo decision still open) ---
read -r -d '' ASK <<K
[credo] The credo workflow is available but NOT yet activated for this session. Before doing anything else, ask the user via the AskUserQuestion tool HOW to work this session (a mode choice, not a plain yes/no). First show this short reminder to the user (render each slash-command in code-style so they read as commands):

Use the credo workflow this session? Quick reminder:
- work is tracked as "items" with a strict done-gate
- /compact-plus saves your approved state so a /compact cannot drop it
- /credo:session-active - intensive live collaboration
- /credo:session-passive - available only for clarifications
- /credo:session-autonomous - full unattended work, turn on when needed
- /credo:psalm - the full credo guide (all commands + workflow); run it anytime you need help or want to learn more

Then offer exactly these AskUserQuestion options:
- Active  -> run the /credo:session-active command (sets the mode to active and records the credo decision), then run \`"${DIR_DECISION_SCRIPT}" set accepted\` so this directory is remembered as opted-in
- Passive -> run the /credo:session-passive command (sets the mode to passive and records the credo decision), then run \`"${DIR_DECISION_SCRIPT}" set accepted\` so this directory is remembered as opted-in
- No      -> run \`"${DECISION_SCRIPT}" declined ${session_id}\` AND \`"${DIR_DECISION_SCRIPT}" set declined\` so this is never asked again in this directory

After the user picks Active or Passive (opting in), also pin the credo project target for this session, so credo operates on the intended repo (this matters when the cwd is a launch hub rather than the work repo):
1. Run /credo:project with no argument to show the currently resolved target and whether the cwd is a hub.
2. Ask via AskUserQuestion which repo credo should target this session. If the current directory is a git repo (git rev-parse --show-toplevel succeeds), offer its top-level path as the default option AND an option to enter a different target path. If the cwd is NOT a git repo, ask only for the target repo path (no cwd default).
3. Pin the chosen repo with /credo:project <absolute path>, then confirm the resolved target.
Skip this pin step if the user chose No.${OPTIMIZE_ASK}${PRESET_ASK}

Do NOT offer autonomous as a selectable option - only mention it can be turned on anytime via /credo:session-autonomous. Do NOT ask this in autonomous/unattended work. This is a one-time setup question - handle it first, then continue with the user's request.
K

# --- Gap A: one-shot post-reset rehydrate breadcrumb (left by compact-plus) --
# After a reset (compact|resume|fork), if compact-plus dropped a breadcrumb for
# this session, tell the agent to reload the state it secured to disk, then
# consume (delete) the breadcrumb so it never fires again on stale info.
REHYDRATE=""
REHYDRATE_DIR="${CREDO_REHYDRATE_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/rehydrate}"
breadcrumb="$REHYDRATE_DIR/$session_id"
case "$source" in
    compact|resume|fork)
        if [[ -f "$breadcrumb" ]]; then
            handoff_path=$(head -n1 "$breadcrumb" 2>/dev/null)
            [[ -z "$handoff_path" ]] && handoff_path=".credo/process/handoffs/HANDOFF.md"
            mode_hint=""
            [[ -z "$mode" ]] && mode_hint=" (No session mode set - if this is attended work, pick one: /credo:session-active or /credo:session-passive.)"
            REHYDRATE="[credo] You secured state with /compact-plus before this compaction. Reload it now before continuing: the handoff file at ${handoff_path}, .credo/RULES.md, the latest .credo/process/requirements/ entry, and .credo/process/resume-after-reset.md if present. Then resume where you left off.${mode_hint}"
            # Handoff rules (#199): precedence, the RULES.md compare and the script check of
            # the handoff's "Rules (temporary)" lines. The wording lives in the script only.
            HANDOFF_RULES_PY="${_scripts_dir:-${CLAUDE_PLUGIN_ROOT:-}/scripts}/credo-handoff-rules.py"
            if [[ -f "$HANDOFF_RULES_PY" ]] && credo_python_ready; then
                rules_md=""
                case "$handoff_path" in
                    *.credo/process/handoffs/*) rules_md="${handoff_path%%process/handoffs/*}RULES.md" ;;
                esac
                _hr="$("$CREDO_PYTHON" "$HANDOFF_RULES_PY" rehydrate "$handoff_path" ${rules_md:+"$rules_md"} 2>/dev/null)" || _hr=""
                [[ -n "$_hr" ]] && REHYDRATE="$REHYDRATE"$'\n'"$_hr"
            fi
            rm -f "$breadcrumb" 2>/dev/null || true
        fi
        ;;
esac

# --- decision logic: assemble the workflow text, then emit once --------------
OUT=""
if [[ "$active" == true ]]; then
    OUT="$KNOWLEDGE"
elif [[ "$decision" == "declined" || "$dir_decision" == "declined" ]]; then
    OUT=""
elif [[ "$mode" != "autonomous" ]]; then
    # open decision: ASK only on a human-present (re)start, never in autonomous work
    case "$source" in
        startup|clear) [[ "$ask_enabled" == true ]] && OUT="$ASK" ;;
    esac
fi

# Append the PRESET block (mechanism 4) in every state, or emit it alone.
if [[ -n "$PRESET_BLOCK" ]]; then
    if [[ -n "$OUT" ]]; then
        OUT="$OUT"$'\n\n'"$PRESET_BLOCK"
    else
        OUT="$PRESET_BLOCK"
    fi
fi

# tmux hint - one short line when credo is active but this session does not run inside
# tmux (the hook inherits the Claude process environment, so TMUX is the session's own).
# Only on startup/resume (a new process), never in autonomous mode, never installs.
# Silent when the user declined it in /credo:setup Step 11 (credo config tmux.hint:
# false, read only when the hint would fire) and in a non-terminal host
# (CLAUDE_CODE_ENTRYPOINT set and not "cli", e.g. an SDK or IDE host).
# Toggle: CREDO_TMUX_HINT (default on).
tmux_hint=false
if [[ "$active" == true && -z "${TMUX:-}" && "$mode" != "autonomous" \
      && "${CREDO_TMUX_HINT:-true}" == "true" ]]; then
    case "${CLAUDE_CODE_ENTRYPOINT:-cli}" in
        cli) tmux_hint=true ;;
    esac
fi
if [[ "$tmux_hint" == true ]]; then
    _hint_cfg="$(CREDO_SESSION_ID="$session_id" "${HOOK_DIR}/../scripts/credo-config.sh" get tmux.hint 2>/dev/null)" || _hint_cfg=""
    [[ "$(printf '%s' "$_hint_cfg" | tr '[:upper:]' '[:lower:]')" == "false" ]] && tmux_hint=false
fi
if [[ "$tmux_hint" == true ]]; then
    case "$source" in
        startup|resume)
            OUT="$OUT"$'\n\n'"[credo] This session does not run inside tmux, so /credo:self-compact, /credo:self-reload and the idle guard of /credo:self-restart are unavailable. Mention once, in one short line, that starting Claude Code inside tmux is strongly recommended and that /credo:setup (Step 11) helps set it up. Never install anything from here."
            ;;
    esac
fi

# Append the rehydrate ACTION (Gap A) to whatever we emit, or emit it alone.
if [[ -n "$REHYDRATE" ]]; then
    if [[ -n "$OUT" ]]; then
        OUT="$OUT"$'\n\n'"$REHYDRATE"
    else
        OUT="$REHYDRATE"
    fi
fi

# Append the post-restart check (mechanism 5) after the rehydrate ACTION, or emit it alone.
if [[ -n "$RUNTIME_NOTE" ]]; then
    if [[ -n "$OUT" ]]; then
        OUT="$OUT"$'\n\n'"$RUNTIME_NOTE"
    else
        OUT="$RUNTIME_NOTE"
    fi
fi

# Append the SHORTHANDS legend (mechanism 3) in every state, or emit it alone.
if [[ -n "$SHORTHANDS" ]]; then
    if [[ -n "$OUT" ]]; then
        OUT="$OUT"$'\n\n'"$SHORTHANDS"
    else
        OUT="$SHORTHANDS"
    fi
fi

[[ -n "$OUT" ]] && emit "$OUT"
exit 0
