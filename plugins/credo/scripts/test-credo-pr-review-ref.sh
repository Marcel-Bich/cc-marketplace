#!/bin/bash
# Tests for credo-pr-review-ref.py: the local mirror of the two public reference repos for
# /credo:pr-review. Fake remotes are local bare repos (no network): the first run clones,
# an unchanged remote SHA does not fetch, a changed SHA fetches, an unreachable remote falls
# back to the existing clone or, without one, to the installed plugins (marketplace) or
# unavailable (dogma); the digest path is keyed by both SHAs; sources lists only the
# principle-defining docs. Everything lives in a temp dir (removed on exit).
# Usage: bash test-credo-pr-review-ref.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/credo-pr-review-ref.py"
PY="$(command -v python3 || command -v python)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-pr-review-ref-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
has() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}
lacks() { # name needle haystack
    case "$3" in *"$2"*) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  unexpected: %s\n' "$1" "$2" ;; *) PASS=$((PASS + 1)) ;; esac
}
val() { # key output
    printf '%s\n' "$2" | sed -n "s/^$1=//p"
}

export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com
export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --file "$TMP/gitconfig" init.defaultBranch main
git config --file "$TMP/gitconfig" protocol.file.allow always

# --- fake remotes -------------------------------------------------------------------
make_remote() { # name
    git init -q --bare "$TMP/remotes/$1.git"
    git init -q "$TMP/work/$1"
}
commit_to() { # name file content
    mkdir -p "$(dirname "$TMP/work/$1/$2")"
    printf '%s\n' "$3" > "$TMP/work/$1/$2"
    git -C "$TMP/work/$1" add -A
    git -C "$TMP/work/$1" commit -q -m "change $2"
    git -C "$TMP/work/$1" push -q "$TMP/remotes/$1.git" HEAD:main
    git -C "$TMP/work/$1" rev-parse HEAD
}
make_remote marketplace
make_remote dogma
commit_to marketplace plugins/credo/skills/items/SKILL.md "items skill" >/dev/null
commit_to marketplace plugins/credo/README.md "credo readme" >/dev/null
commit_to marketplace plugins/credo/scripts/x.py "not a principle doc" >/dev/null
commit_to marketplace plugins/dogma/commands/sync.md "dogma command" >/dev/null
M1="$(commit_to marketplace plugins/dogma/skills/sync/SKILL.md "dogma skill")"
commit_to dogma CLAUDE/CLAUDE.git.md "git rules" >/dev/null
commit_to dogma DOGMA-PERMISSIONS.md "template" >/dev/null
commit_to dogma NOTICES.md "broadcasts" >/dev/null
D1="$(commit_to dogma CHANGELOG.md "changes")"

export CLAUDE_CONFIG_DIR="$TMP/profile"
export CREDO_PR_REVIEW_MARKETPLACE_URL="$TMP/remotes/marketplace.git"
export CREDO_PR_REVIEW_DOGMA_URL="$TMP/remotes/dogma.git"
REF="$TMP/profile/credo/pr-review-ref"
run() { "$PY" "$SUT" "$@" --timeout 5; }

# --- 1: first run clones ------------------------------------------------------------
out="$(run sync)"; rc=$?
check "first: exit" 0 "$rc"
check "first: marketplace cloned" cloned "$(val marketplace_status "$out")"
check "first: dogma cloned" cloned "$(val dogma_status "$out")"
check "first: marketplace sha" "$M1" "$(val marketplace_sha "$out")"
check "first: dogma sha" "$D1" "$(val dogma_sha "$out")"
check "first: fetched" yes "$(val marketplace_fetched "$out")"
check "first: clone under the global credo cache" "$REF/marketplace" "$(val marketplace_path "$out")"
check "first: no fallback" no "$(val offline_fallback_used "$out")"
check "first: digest keyed by both SHAs" "$REF/digest/${M1:0:12}-${D1:0:12}.md" "$(val digest "$out")"
check "first: digest to build" rebuild "$(val digest_status "$out")"
check "first: clone content" "items skill" "$(cat "$REF/marketplace/plugins/credo/skills/items/SKILL.md")"

# --- 2: unchanged SHA does not fetch ------------------------------------------------
mkdir -p "$REF/digest"
printf 'digest\n' > "$(val digest "$out")"
touch -d '2001-01-01' "$REF/marketplace/.git/FETCH_HEAD" 2>/dev/null || touch "$REF/marketplace/.git/FETCH_HEAD"
before="$(stat -c %Y "$REF/marketplace/.git/FETCH_HEAD")"
out="$(run sync)"; rc=$?
check "unchanged: exit" 0 "$rc"
check "unchanged: marketplace" unchanged "$(val marketplace_status "$out")"
check "unchanged: dogma" unchanged "$(val dogma_status "$out")"
check "unchanged: not fetched" no "$(val marketplace_fetched "$out")"
check "unchanged: FETCH_HEAD untouched" "$before" "$(stat -c %Y "$REF/marketplace/.git/FETCH_HEAD")"
check "unchanged: digest reused" fresh "$(val digest_status "$out")"

# --- 3: changed SHA fetches ---------------------------------------------------------
M2="$(commit_to marketplace plugins/credo/skills/items/SKILL.md "items skill v2")"
out="$(run sync)"; rc=$?
check "changed: exit" 0 "$rc"
check "changed: marketplace updated" updated "$(val marketplace_status "$out")"
check "changed: fetched" yes "$(val marketplace_fetched "$out")"
check "changed: new sha" "$M2" "$(val marketplace_sha "$out")"
check "changed: dogma still unchanged" unchanged "$(val dogma_status "$out")"
check "changed: content updated" "items skill v2" "$(cat "$REF/marketplace/plugins/credo/skills/items/SKILL.md")"
check "changed: new digest key" "$REF/digest/${M2:0:12}-${D1:0:12}.md" "$(val digest "$out")"
check "changed: digest rebuild" rebuild "$(val digest_status "$out")"

# --- 4: status and sources (no network) ---------------------------------------------
out="$(run status)"
check "status: last sha" "$M2" "$(val marketplace_sha "$out")"
src="$(run sources)"
has "sources: plugin skill" "$REF/marketplace/plugins/credo/skills/items/SKILL.md" "$src"
has "sources: plugin readme" "$REF/marketplace/plugins/credo/README.md" "$src"
has "sources: dogma rules" "$REF/dogma/CLAUDE/CLAUDE.git.md" "$src"
lacks "sources: no scripts" "x.py" "$src"
lacks "sources: no changelog" "CHANGELOG.md" "$src"
has "sources: plugin command" "$REF/marketplace/plugins/dogma/commands/sync.md" "$src"
has "sources: permissions template" "$REF/dogma/DOGMA-PERMISSIONS.md" "$src"
lacks "sources: no notices" "NOTICES.md" "$src"
json="$(run sync --json)"
has "json: sources object" '"sources"' "$json"

# --- 5: offline with an existing clone -> offline-cached ----------------------------
export CREDO_PR_REVIEW_MARKETPLACE_URL="$TMP/remotes/missing.git"
out="$(run sync)"; rc=$?
check "offline cached: exit" 0 "$rc"
check "offline cached: status" offline-cached "$(val marketplace_status "$out")"
check "offline cached: keeps last sha" "$M2" "$(val marketplace_sha "$out")"
check "offline cached: fallback flagged" yes "$(val offline_fallback_used "$out")"

# --- 6: offline without a clone -> installed plugins / unavailable ------------------
mkdir -p "$TMP/profile/plugins/cache/marcel-bich-claude-marketplace/credo/0.9.0/skills/items" \
         "$TMP/profile/plugins/cache/marcel-bich-claude-marketplace/credo/0.10.0/skills/items"
printf 'old\n' > "$TMP/profile/plugins/cache/marcel-bich-claude-marketplace/credo/0.9.0/skills/items/SKILL.md"
printf 'new\n' > "$TMP/profile/plugins/cache/marcel-bich-claude-marketplace/credo/0.10.0/skills/items/SKILL.md"
export CREDO_PR_REVIEW_REF_DIR="$TMP/fresh-ref"
export CREDO_PR_REVIEW_DOGMA_URL="$TMP/remotes/missing.git"
out="$(run sync)"; rc=$?
check "offline installed: exit" 0 "$rc"
check "offline installed: marketplace" offline-installed "$(val marketplace_status "$out")"
check "offline installed: dogma" unavailable "$(val dogma_status "$out")"
check "offline installed: fallback flagged" yes "$(val offline_fallback_used "$out")"
has "offline installed: key" "inst-" "$(val marketplace_sha "$out")"
src="$(run sources)"
has "offline installed: newest version used" "credo/0.10.0/skills/items/SKILL.md" "$src"
lacks "offline installed: older version skipped" "credo/0.9.0" "$src"
json="$(run sync --json)"
has "offline installed: plugin map in json" '"credo":' "$json"

# --- 7: --offline forces the fallback without any network call ----------------------
export CREDO_PR_REVIEW_REF_DIR="$REF"
export CREDO_PR_REVIEW_MARKETPLACE_URL="$TMP/remotes/marketplace.git"
out="$(run sync --offline)"
check "forced offline: cached" offline-cached "$(val marketplace_status "$out")"

# --- 8: nothing at all -> exit 3 ----------------------------------------------------
export CREDO_PR_REVIEW_REF_DIR="$TMP/empty-ref"
export CREDO_PR_REVIEW_PLUGIN_CACHE="$TMP/no-cache"
export CREDO_PR_REVIEW_MARKETPLACE_URL="$TMP/remotes/missing.git"
run sync >/dev/null; rc=$?
check "nothing: exit 3" 3 "$rc"

# --- 9: bad arguments ---------------------------------------------------------------
"$PY" "$SUT" bogus >/dev/null 2>&1; rc=$?
check "bad command: exit 1" 1 "$rc"
"$PY" "$SUT" sync --timeout x >/dev/null 2>&1; rc=$?
check "bad timeout: exit 1" 1 "$rc"

printf 'credo-pr-review-ref: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
