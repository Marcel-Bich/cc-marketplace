#!/bin/bash
# Tests for the project-rules reminder of hooks/credo-session-start.sh (#269): while credo is
# active and the target repo has .credo/RULES.md, every SessionStart puts a short reminder
# with the absolute path and the line count right after the Ask-tool rules, inside the first
# ~2 KB that stay visible when the context is saved to a file. No reminder without the file,
# while the credo decision is open or declined, or under the gsd backend.
# Temp config dirs and a throwaway git repo only; invented session id.
#
# Usage: bash test-credo-session-start-rules.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$HERE/../hooks/credo-session-start.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not found"; exit 0; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cssr.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
SID="11111111-2222-3333-4444-555555555555"
R="$TMP/repo"
export CLAUDE_CONFIG_DIR="$TMP/cfg" CREDO_SESSION_MODES_DIR="$TMP/modes" \
    CREDO_SESSION_DECISIONS_DIR="$TMP/decisions" CREDO_DIR_DECISIONS_DIR="$TMP/dirdec" \
    CREDO_SKIP_ENSURE=1 CREDO_OPTIMIZE_DIR="$TMP/optstore" CREDO_AUTONOMY_DIR="$TMP/autonomy" \
    CREDO_GLOBAL="$TMP/global.yaml" CREDO_PROFILE="$TMP/none-profile" CREDO_PROJECT="$R/.credo/config" \
    CREDO_SESSION_PROJECTS_DIR="$TMP/pins" CREDO_TMUX_HINT=false
unset CREDO_DIR CLAUDE_CODE_SESSION_ID CREDO_SESSION_ID CREDO_TASK_BACKEND
mkdir -p "$CREDO_SESSION_MODES_DIR" "$CREDO_SESSION_DECISIONS_DIR" "$CLAUDE_CONFIG_DIR"
: > "$CREDO_GLOBAL"

export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n' > "$GIT_CONFIG_GLOBAL"
git init -q "$R"
mkdir -p "$R/.credo"
printf '# credo per-project config (YAML).\npreset_onboarded: true\n' > "$R/.credo/config"

PASS=0
FAIL=0
run() { # source [extra var assignments...] -> hook additionalContext
    local src="$1"; shift
    printf '{"session_id": "%s", "source": "%s", "cwd": "%s"}' "$SID" "$src" "$R" \
        | ( cd "$R" && env "$@" bash "$HOOK" 2>/dev/null ) \
        | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null
}
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s (want %s, got %s)\n' "$1" "$2" "$3"; fi
}
has() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s (missing %s)\n' "$1" "$2" ;; esac
}
lacks() { # name needle haystack
    case "$3" in *"$2"*) FAIL=$((FAIL + 1)); printf 'FAIL %s (unexpected %s)\n' "$1" "$2" ;; *) PASS=$((PASS + 1)) ;; esac
}

printf 'accepted\n' > "$CREDO_SESSION_DECISIONS_DIR/$SID"

# active, no RULES.md -> no reminder
out="$(run startup)"
lacks "no RULES.md: no reminder" "[credo-rules]" "$out"

# active with RULES.md -> reminder with absolute path and line count, near the top
printf '# rules\n## R1 - acme\n- box-1 may restart its service.\n' > "$R/.credo/RULES.md"
out="$(run startup)"
has "reminder tag" "[credo-rules] This project has per-repo credo rules" "$out"
has "absolute path" "$R/.credo/RULES.md (3 lines)" "$out"
has "read before any other work" "Read the whole file with the Read tool now, before any other work" "$out"
has "never over safety" "never over the safety rules" "$out"
pos="$(printf '%s' "$out" | grep -bo '\[credo-rules\]' | head -n 1 | cut -d: -f1)"
if [ -n "$pos" ] && [ "$pos" -lt 1800 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL reminder inside the visible prefix (byte $pos)"; fi
# the whole reminder line (path plus read order) must fit, not only its tag: the shared Ask
# text (hooks/credo-ask-text.sh, #292) stands before it, so a longer Ask text pushes it out
line_len="$(printf '%s\n' "$out" | grep -F '[credo-rules]' | head -n 1 | wc -c)"
if [ -n "$pos" ] && [ $((pos + line_len)) -lt 2048 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL whole reminder line inside the visible prefix (ends at byte $((pos + line_len)))"; fi
case "$out" in "[credo-ask]"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); echo "FAIL Ask rules still first" ;; esac
for src in resume compact clear; do
    has "$src: reminder too" "[credo-rules]" "$(run "$src")"
done
printf 'autonomous\n' > "$CREDO_SESSION_MODES_DIR/$SID"
has "autonomous mode: reminder too" "[credo-rules]" "$(run startup)"
rm -f "$CREDO_SESSION_MODES_DIR/$SID"

# open decision, declined, gsd -> no reminder
rm -f "$CREDO_SESSION_DECISIONS_DIR/$SID"
lacks "open decision: no reminder" "[credo-rules]" "$(run startup)"
printf 'declined\n' > "$CREDO_SESSION_DECISIONS_DIR/$SID"
lacks "declined: no reminder" "[credo-rules]" "$(run startup)"
printf 'accepted\n' > "$CREDO_SESSION_DECISIONS_DIR/$SID"
lacks "gsd backend: no reminder" "[credo-rules]" "$(run startup CREDO_TASK_BACKEND=gsd)"
lacks "toggle off: no reminder" "[credo-rules]" "$(run startup CREDO_SESSION_START_RULES=false)"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
