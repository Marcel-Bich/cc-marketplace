#!/bin/bash
# Tests for credo-init.sh exclude modes: the default block (.credo/** plus the RULES.md
# re-include), the local-only mode (one root-anchored /.credo/ line, nothing re-included)
# chosen by CREDO_LOCAL_ONLY=1 or kept by the extern block in the project config, and
# toggling between them without touching foreign exclude lines.
# Usage: bash test-credo-init.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/credo-init.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-init-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export CREDO_GLOBAL="$TMP/global.yaml" CREDO_SKIP_ENSURE=1 CREDO_CONFIG_STDLIB_YAML=1
export CREDO_SESSION_PROJECTS_DIR="$TMP/pins"
unset CREDO_SESSION_ID CLAUDE_CODE_SESSION_ID CREDO_PROJECT CREDO_VERSION_TRACKED CREDO_LOCAL_ONLY
: > "$CREDO_GLOBAL"

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}

R="$TMP/repo"
mkdir -p "$R"
git -C "$R" init -q -b main
echo x > "$R/README.md"
git -C "$R" add README.md
git -C "$R" commit -q -m init
printf 'foreign-line\n' >> "$R/.git/info/exclude"

block() { # print the credo managed block lines (without markers)
    awk '/^# >>> credo \(managed/{f=1;next} /^# <<< credo \(managed/{f=0} f' "$R/.git/info/exclude" | tr '\n' ' '
}
init() { (cd "$R" && CREDO_DIR="$R/.credo" "$@" bash "$SUT" >/dev/null 2>&1); }

# default mode
init env
check "default block" ".credo/** !.credo/RULES.md " "$(block)"
echo "rules" > "$R/.credo/RULES.md"
check "default: RULES.md shows as untracked" "?? .credo/RULES.md" "$(git -C "$R" status --porcelain --untracked-files=all)"

# local-only mode via env
init env CREDO_LOCAL_ONLY=1
check "local-only block" "/.credo/ " "$(block)"
check "local-only: nothing of .credo shows" "" "$(git -C "$R" status --porcelain --untracked-files=all)"
check "foreign line kept" 1 "$(grep -c '^foreign-line$' "$R/.git/info/exclude")"
check "one managed block" 1 "$(grep -c '^# >>> credo (managed' "$R/.git/info/exclude")"

# re-run without the env falls back to default while the project is not extern
init env
check "back to default" ".credo/** !.credo/RULES.md " "$(block)"

# the extern block in the project config keeps local-only on every re-run
printf '# >>> credo extern (managed - do not edit)\nextern:\n  enabled: true\n  workflow: local\n  local_dev: true\n# <<< credo extern (managed)\n' >> "$R/.credo/config"
init env
check "extern config keeps local-only" "/.credo/ " "$(block)"
init env CREDO_VERSION_TRACKED=1
check "extern config beats tracked mode" "/.credo/ " "$(block)"
check "extern: still nothing shows" "" "$(git -C "$R" status --porcelain --untracked-files=all)"

# extern disabled -> default again
sed -i 's/  enabled: true/  enabled: false/' "$R/.credo/config"
init env
check "extern disabled -> default" ".credo/** !.credo/RULES.md " "$(block)"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
