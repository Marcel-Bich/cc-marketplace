#!/bin/bash
# Tests for the optimisation-audit opt-in question that hooks/credo-session-start.sh
# adds to its credo onboarding Ask round: asked while the opt-in is due (never
# answered, or "later" at least optimize.idle_days ago), offers Yes / Later / No,
# and is left out once the answer is yes or no, or "later" is still recent.
# Temp config dirs and a throwaway git repo only; invented session id.
#
# Usage: bash test-credo-session-start-optimize.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$HERE/../hooks/credo-session-start.sh"
STATE="$HERE/credo-optimize-state.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not found"; exit 0; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/csso.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
SID="11111111-2222-3333-4444-555555555555"
export CLAUDE_CONFIG_DIR="$TMP/cfg" CREDO_SESSION_MODES_DIR="$TMP/modes" \
    CREDO_SESSION_DECISIONS_DIR="$TMP/decisions" CREDO_DIR_DECISIONS_DIR="$TMP/dirdec" \
    CREDO_SKIP_ENSURE=1 CREDO_OPTIMIZE_DIR="$TMP/optstore" CREDO_AUTONOMY_DIR="$TMP/autonomy" \
    CREDO_GLOBAL="$TMP/global.yaml" CREDO_PROFILE="$TMP/none-profile" CREDO_PROJECT="$TMP/none-project"
unset CREDO_OPTIMIZE_IDLE_DAYS CREDO_DIR
mkdir -p "$CREDO_SESSION_MODES_DIR" "$CREDO_SESSION_DECISIONS_DIR" "$CLAUDE_CONFIG_DIR"
: > "$CREDO_GLOBAL"

export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$TMP/gitconfig"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n' > "$GIT_CONFIG_GLOBAL"
R="$TMP/repo"
git init -q "$R"

PASS=0
FAIL=0
run() { # [extra var assignments...] -> hook output
    printf '{"session_id": "%s", "source": "startup", "cwd": "%s"}' "$SID" "$R" \
        | ( cd "$R" && env "$@" bash "$HOOK" 2>/dev/null )
}
asks() { # [extra var assignments...] -> "yes" / "no"
    case "$(run "$@")" in *"second question: is an optimisation audit wanted"*) echo yes ;; *) echo no ;; esac
}
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s (want %s, got %s)\n' "$1" "$2" "$3"; fi
}
has() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s (missing %s)\n' "$1" "$2" ;; esac
}

check "never answered -> asked with the onboarding" yes "$(asks)"
out="$(run)"
has "offers yes" "optin yes" "$out"
has "offers later" "optin later" "$out"
has "offers no" "optin no" "$out"

NOW="$(date +%s)"
CREDO_OPTIMIZE_NOW="$NOW" "$STATE" --repo "$R" optin later >/dev/null
check "later, recent -> not asked" no "$(asks)"
check "later, 7 days ago -> asked again" yes "$(asks CREDO_OPTIMIZE_NOW=$((NOW + 7 * 86400)))"
"$STATE" --repo "$R" optin yes >/dev/null
check "yes -> not asked" no "$(asks)"
"$STATE" --repo "$R" optin no >/dev/null
check "no -> not asked" no "$(asks)"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
