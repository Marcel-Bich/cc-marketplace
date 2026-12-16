#!/bin/bash
# Tests for credo-extern.sh, the helper behind /credo:setup-for-extern: read-only
# pre-flight (tracked AI files, broad excludes, plugins, cloud-agent signals), the
# porcelain snapshot/verify check, the targeted root-anchored exclude block, removing a
# named foreign exclude line, the extern block in the project config, the active item,
# the go-live check, the CLAUDE.local.md import merge, the items-draft layout and the
# RULES.md pack.
# Usage: bash test-credo-extern.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/credo-extern.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-extern-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export CREDO_PLUGINS_JSON="$TMP/installed_plugins.json"
unset CREDO_SESSION_ID CLAUDE_CODE_SESSION_ID
printf '{"plugins":{"dogma@acme-market":[{}]}}\n' > "$CREDO_PLUGINS_JSON"

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
contains() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}
lacks() { # name needle haystack
    case "$3" in *"$2"*) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  unexpected: %s\n' "$1" "$2" ;; *) PASS=$((PASS + 1)) ;; esac
}
rc_of() { "$@" >/dev/null 2>&1; echo $?; }

# --- fixture: a team repo with cloud-agent traces ------------------------------------
T="$TMP/team"
mkdir -p "$T/.github/workflows"
git -C "$T" init -q -b main
echo team > "$T/CLAUDE.md"
echo agents > "$T/AGENTS.md"
printf 'jobs:\n  a:\n    steps:\n      - uses: anthropics/claude-code-action@v1\n' > "$T/.github/workflows/claude.yml"
git -C "$T" add -A
git -C "$T" commit -q -m init -m "Co-Authored-By: Claude <noreply@example.invalid>"
git -C "$T" update-ref refs/remotes/origin/claude/fix-login HEAD
git -C "$T" remote add origin git@example.invalid:acme/app.git
printf '.claude/\nCLAUDE.md\nCLAUDE.local.md\n.claude/settings.local.json\nfoo.log\n' >> "$T/.git/info/exclude"

# --- fixture: a plain repo -------------------------------------------------------------
P="$TMP/plain"
mkdir -p "$P"
git -C "$P" init -q -b main
echo x > "$P/README.md"
git -C "$P" add README.md
git -C "$P" commit -q -m init

# --- preflight ---------------------------------------------------------------------------
before="$(git -C "$T" status --porcelain --untracked-files=all; cat "$T/.git/info/exclude")"
out="$(bash "$SUT" preflight "$T")"
after="$(git -C "$T" status --porcelain --untracked-files=all; cat "$T/.git/info/exclude")"
check "preflight is read-only" "$before" "$after"
contains "preflight repo" "repo: $T" "$out"
contains "preflight remote org" "remote_org: example.invalid/acme" "$out"
contains "preflight credo missing" "credo_dir: missing" "$out"
contains "preflight extern off" "extern_mode: off" "$out"
contains "preflight tracked CLAUDE.md" "tracked_ai_file: CLAUDE.md" "$out"
contains "preflight tracked AGENTS.md" "tracked_ai_file: AGENTS.md" "$out"
contains "preflight broad .claude/" "broad_exclude: .claude/" "$out"
contains "preflight broad CLAUDE.md" "broad_exclude: CLAUDE.md" "$out"
lacks "preflight: CLAUDE.local.md is not broad" "broad_exclude: CLAUDE.local.md" "$out"
lacks "preflight: settings.local.json is not broad" "broad_exclude: .claude/settings.local.json" "$out"
lacks "preflight: foo.log is not broad" "broad_exclude: foo.log" "$out"
contains "preflight dogma" "dogma: installed" "$out"
contains "preflight hydra" "hydra: missing" "$out"
contains "preflight workflow signal" "cloud_signal: workflow" "$out"
contains "preflight branch signal" "cloud_signal: agent-branches" "$out"
contains "preflight commit signal" "cloud_signal: agent-commits" "$out"
contains "preflight agent files signal" "cloud_signal: agent-files (weak)" "$out"
contains "preflight recommends cloud-agent" "cloud_recommendation: cloud-agent" "$out"
contains "preflight team CLAUDE.md -> local route" "claude_md: tracked" "$out"

out="$(bash "$SUT" preflight "$P")"
contains "plain: no signals -> ask" "cloud_recommendation: ask" "$out"
contains "plain: claude_md none" "claude_md: none" "$out"
lacks "plain: no broad lines" "broad_exclude:" "$out"
check "preflight outside git -> exit 4" 4 "$(rc_of bash "$SUT" preflight "$TMP")"

# --- snapshot / verify ---------------------------------------------------------------
SNAP="$TMP/snap.txt"
bash "$SUT" snapshot "$P" "$SNAP"
check "verify unchanged -> 0" 0 "$(rc_of bash "$SUT" verify "$P" "$SNAP")"
echo new > "$P/new.txt"
check "verify with a new entry -> 1" 1 "$(rc_of bash "$SUT" verify "$P" "$SNAP")"
contains "verify names the new entry" "new: ?? new.txt" "$(bash "$SUT" verify "$P" "$SNAP")"
bash "$SUT" snapshot "$P" "$SNAP"
printf '/new.txt\n' >> "$P/.git/info/exclude"
check "verify: an entry that got hidden is no failure" 0 "$(rc_of bash "$SUT" verify "$P" "$SNAP")"
contains "verify reports hidden entries" "hidden: ?? new.txt" "$(bash "$SUT" verify "$P" "$SNAP")"

# --- excludes ------------------------------------------------------------------------
xblock() { awk '/^# >>> credo extern \(managed/{f=1;next} /^# <<< credo extern \(managed/{f=0} f' "$1/.git/info/exclude" | tr '\n' ' '; }
out="$(bash "$SUT" excludes "$T" dogma-permissions claude-dir guides-dir claude-local claude-md)"
check "excludes block (tracked CLAUDE.md skipped)" "/DOGMA-PERMISSIONS.md /CLAUDE/ /GUIDES/ /CLAUDE.local.md " "$(xblock "$T")"
contains "excludes reports the tracked skip" "skipped (tracked by the repo): /CLAUDE.md" "$out"
bash "$SUT" excludes "$T" dogma-permissions claude-dir guides-dir claude-local >/dev/null
check "excludes idempotent" 1 "$(grep -c '^# >>> credo extern (managed' "$T/.git/info/exclude")"
check "excludes keep foreign lines" 1 "$(grep -c '^foo.log$' "$T/.git/info/exclude")"
bash "$SUT" excludes "$T" claude-local >/dev/null
check "excludes rewrite to the given parts" "/CLAUDE.local.md " "$(xblock "$T")"
check "excludes unknown part -> 2" 2 "$(rc_of bash "$SUT" excludes "$T" everything)"
bash "$SUT" excludes "$P" claude-md >/dev/null
check "excludes own CLAUDE.md when none is tracked" "/CLAUDE.md " "$(xblock "$P")"

# --- unexclude -----------------------------------------------------------------------
bash "$SUT" unexclude "$T" ".claude/" >/dev/null
check "unexclude removes the line" 0 "$(grep -c '^\.claude/$' "$T/.git/info/exclude")"
check "unexclude leaves a restorable note" 1 "$(grep -c '^#credo-extern-removed: \.claude/$' "$T/.git/info/exclude")"
check "unexclude keeps other lines" 1 "$(grep -c '^CLAUDE.md$' "$T/.git/info/exclude")"
check "unexclude of a missing line -> 3" 3 "$(rc_of bash "$SUT" unexclude "$T" "nope/")"
check "unexclude refuses managed lines" 3 "$(rc_of bash "$SUT" unexclude "$T" "/CLAUDE.local.md")"

# --- enable / status / disable -------------------------------------------------------
check "enable without .credo/config -> 4" 4 "$(rc_of bash "$SUT" enable "$P" --workflow local)"
mkdir -p "$P/.credo"; printf 'preset: balanced\n' > "$P/.credo/config"
check "enable bad workflow -> 2" 2 "$(rc_of bash "$SUT" enable "$P" --workflow cloudy)"
bash "$SUT" enable "$P" --workflow cloud-agent >/dev/null
out="$(bash "$SUT" status "$P")"
contains "status enabled" "enabled: true" "$out"
contains "status workflow" "workflow: cloud-agent" "$out"
contains "status local_dev default on" "local_dev: true" "$out"
check "enable keeps other config" 1 "$(grep -c '^preset: balanced$' "$P/.credo/config")"
bash "$SUT" enable "$P" --workflow local --local-dev off >/dev/null
out="$(bash "$SUT" status "$P")"
contains "re-enable replaces the block" "workflow: local" "$out"
contains "local-dev off" "local_dev: false" "$out"
check "one extern block" 1 "$(grep -c '^extern:' "$P/.credo/config")"
printf 'extern:\n  foo: 1\n' > "$TMP/foreign.cfg"
mkdir -p "$TMP/fx/.credo"; cp "$TMP/foreign.cfg" "$TMP/fx/.credo/config"; git -C "$TMP/fx" init -q -b main
check "foreign extern: key -> 5" 5 "$(rc_of bash "$SUT" enable "$TMP/fx" --workflow local)"
bash "$SUT" disable "$P" >/dev/null
check "disable removes the block" 0 "$(grep -c '^extern:' "$P/.credo/config")"
contains "status after disable" "enabled: false" "$(bash "$SUT" status "$P")"
bash "$SUT" enable "$P" --workflow local >/dev/null

# --- active item ------------------------------------------------------------------------
check "active without session id -> 2" 2 "$(rc_of bash "$SUT" active "$P" 5)"
export CREDO_SESSION_ID=sess-a
bash "$SUT" active "$P" 5 >/dev/null
check "active prints the item" 5 "$(bash "$SUT" active "$P")"
check "active rejects a non-number" 2 "$(rc_of bash "$SUT" active "$P" abc)"
bash "$SUT" active "$P" --clear >/dev/null
check "active cleared" "" "$(bash "$SUT" active "$P")"
unset CREDO_SESSION_ID

# --- go-live -----------------------------------------------------------------------------
mkdir -p "$P/.credo/items/1_todo/2_go"
printf -- '---\nid: 7\n---\n\n## History\n\n- created\n- 2026-01-02 (GO-LIVE: "go")\n' > "$P/.credo/items/1_todo/2_go/7-a.md"
printf -- '---\nid: 8\n---\n\n## History\n\n- created\n' > "$P/.credo/items/1_todo/2_go/8-b.md"
check "go-live yes -> 0" 0 "$(rc_of bash "$SUT" go-live "$P" 7)"
check "go-live no -> 1" 1 "$(rc_of bash "$SUT" go-live "$P" 8)"
check "go-live unknown item -> 3" 3 "$(rc_of bash "$SUT" go-live "$P" 9)"
golive_item() { # id, history line
    printf -- '---\nid: %s\n---\n\n## History\n\n- created\n%s\n' "$1" "$2" > "$P/.credo/items/1_todo/2_go/$1-g.md"
}
golive_item 31 '- (GO-LIVE: "go" 2026-01-02)'
golive_item 32 '- 2026-01-02 (GO-LIVE: "go" 2026-01-02)'
golive_item 33 '- (GO-LIVE: "go" later)'
golive_item 34 '- (GO-LIVE: go 2026-01-02)'
golive_item 35 '- (GO-LIVE: "go" 2026-01-02 extra)'
golive_item 36 '- (GO-LIVE: "go" 26-01-02)'
check "go-live with a date after the quote -> 0" 0 "$(rc_of bash "$SUT" go-live "$P" 31)"
check "go-live with dates before and after the quote -> 0" 0 "$(rc_of bash "$SUT" go-live "$P" 32)"
check "go-live with other text after the quote -> 1" 1 "$(rc_of bash "$SUT" go-live "$P" 33)"
check "go-live without a quote -> 1" 1 "$(rc_of bash "$SUT" go-live "$P" 34)"
check "go-live with text after the date -> 1" 1 "$(rc_of bash "$SUT" go-live "$P" 35)"
check "go-live with a short date -> 1" 1 "$(rc_of bash "$SUT" go-live "$P" 36)"

# --- claude-local ----------------------------------------------------------------------
mkdir -p "$P/CLAUDE"
echo git > "$P/CLAUDE/CLAUDE.git.md"; echo lang > "$P/CLAUDE/CLAUDE.language.md"
bash "$SUT" claude-local "$P" @CLAUDE/CLAUDE.git.md @CLAUDE/CLAUDE.language.md @CLAUDE/CLAUDE.missing.md > "$TMP/cl.out"
contains "claude-local creates the import" "@CLAUDE/CLAUDE.git.md" "$(cat "$P/CLAUDE.local.md")"
contains "claude-local reports a missing file" "skipped (file missing): @CLAUDE/CLAUDE.missing.md" "$(cat "$TMP/cl.out")"
lacks "claude-local does not import a missing file" "CLAUDE.missing.md" "$(cat "$P/CLAUDE.local.md")"
printf '# my notes\n\nkeep me\n@CLAUDE/CLAUDE.git.md\n' > "$P/CLAUDE.local.md"
bash "$SUT" claude-local "$P" @CLAUDE/CLAUDE.git.md @CLAUDE/CLAUDE.language.md > "$TMP/cl.out"
contains "claude-local keeps own content" "keep me" "$(cat "$P/CLAUDE.local.md")"
check "claude-local does not duplicate an existing import" 1 "$(grep -c '^@CLAUDE/CLAUDE.git.md$' "$P/CLAUDE.local.md")"
contains "claude-local adds the new import" "@CLAUDE/CLAUDE.language.md" "$(cat "$P/CLAUDE.local.md")"
contains "claude-local reports the kept import" "kept (already present): @CLAUDE/CLAUDE.git.md" "$(cat "$TMP/cl.out")"
contains "claude-local reports own content" "existing content kept:" "$(cat "$TMP/cl.out")"
bash "$SUT" claude-local "$P" @CLAUDE/CLAUDE.git.md @CLAUDE/CLAUDE.language.md >/dev/null
check "claude-local idempotent" 1 "$(grep -c '^@CLAUDE/CLAUDE.language.md$' "$P/CLAUDE.local.md")"
check "claude-local rejects a non-import" 2 "$(rc_of bash "$SUT" claude-local "$P" CLAUDE/x.md)"
echo team-local > "$T/CLAUDE.local.md"; git -C "$T" add -f CLAUDE.local.md; git -C "$T" commit -q -m local
check "claude-local refuses a tracked file -> 5" 5 "$(rc_of bash "$SUT" claude-local "$T" @CLAUDE/CLAUDE.git.md)"

# --- items-draft -------------------------------------------------------------------------
bash "$SUT" items-draft "$P" 12 login-fix >/dev/null
check "items-draft local" dir "$([ -d "$P/.credo/items-draft/12-login-fix/local" ] && echo dir)"
check "items-draft draft/build" dir "$([ -d "$P/.credo/items-draft/12-login-fix/draft/build" ] && echo dir)"
check "items-draft bad slug -> 2" 2 "$(rc_of bash "$SUT" items-draft "$P" 12 'Bad Slug')"
check "items-draft bad id -> 2" 2 "$(rc_of bash "$SUT" items-draft "$P" x1 fine)"

# --- rules-pack ----------------------------------------------------------------------------
bash "$SUT" rules-pack "$P" local-dev clean-output precedence workflow-cloud-agent >/dev/null
R="$P/.credo/RULES.md"
contains "rules-pack local-dev" "GO-LIVE" "$(cat "$R")"
contains "rules-pack clean-output" "credo extern: clean-output" "$(cat "$R")"
contains "rules-pack precedence" "credo extern: precedence" "$(cat "$R")"
contains "rules-pack workflow" "credo extern: workflow-cloud-agent" "$(cat "$R")"
printf '\n## My own rule\n- keep this\n' >> "$R"
bash "$SUT" rules-pack "$P" local-dev workflow-local >/dev/null
lacks "rules-pack drops parts not given" "credo extern: clean-output" "$(cat "$R")"
lacks "rules-pack drops the old workflow" "credo extern: workflow-cloud-agent" "$(cat "$R")"
contains "rules-pack keeps own rules" "keep this" "$(cat "$R")"
check "rules-pack one local-dev block" 1 "$(grep -c '^<!-- >>> credo extern: local-dev ' "$R")"
check "rules-pack unknown part -> 2" 2 "$(rc_of bash "$SUT" rules-pack "$P" nope)"
check "rules-pack both workflows -> 2" 2 "$(rc_of bash "$SUT" rules-pack "$P" workflow-local workflow-cloud-agent)"

# --- GO-LIVE guide -----------------------------------------------------------------------------
G="$P/.credo/go-live-guide.md"
check "guide without a guide -> 3" 3 "$(rc_of bash "$SUT" guide "$P")"
contains "guide without a guide names the default" "default write path gh/git, no hand-over steps" "$(bash "$SUT" guide "$P")"
contains "status: no guide" "go_live_guide: none" "$(bash "$SUT" status "$P")"
contains "guide-steps without a guide -> default note" "no hand-over steps" "$(bash "$SUT" guide-steps "$P" review)"
mkdir -p "$P/.credo/items/1_todo/2_go"
printf -- '---\nid: 17\n---\n\n## History\n\n- created\n' > "$P/.credo/items/1_todo/2_go/17-pr-review.md"
check "guide-check without a guide -> 0 (default)" 0 "$(rc_of bash "$SUT" guide-check "$P" 17 review)"
check "guide-set before guide-init -> 4" 4 "$(rc_of bash "$SUT" guide-set "$P" review path gh)"
bash "$SUT" guide-init "$P" >/dev/null
check "guide-init writes the template" "$(cat "$SCRIPT_DIR/../templates/extern/go-live-guide.md")" "$(cat "$G")"
check "guide-init twice -> 5" 5 "$(rc_of bash "$SUT" guide-init "$P")"
check "guide-init --force -> 0" 0 "$(rc_of bash "$SUT" guide-init "$P" --force)"
contains "status: guide present" "go_live_guide: present" "$(bash "$SUT" status "$P")"
contains "preflight: guide present" "go_live_guide: present" "$(bash "$SUT" preflight "$P")"
out="$(bash "$SUT" guide "$P")"
contains "template default review path is gh" "review path: gh pr review" "$out"
lacks "template comment examples are not parsed" "mcp__acme" "$out"
contains "template default fallback" "fallback note: stop and ask the owner" "$out"
bash "$SUT" guide-set "$P" review path 'mcp__acme__review_post' >/dev/null
bash "$SUT" guide-set "$P" issue format docs/ISSUE-FORMAT.md >/dev/null
bash "$SUT" guide-set "$P" issue labels 'type:feature' >/dev/null
bash "$SUT" guide-set "$P" handover 'step [request-changes]' 'remove label `needs-human` with mcp__acme__issue_update' >/dev/null
bash "$SUT" guide-set "$P" handover step 'set board field owner=agent with mcp__acme__board_set (optional, if allowed)' >/dev/null
bash "$SUT" guide-set "$P" marking footer 'posted for the reviewer' >/dev/null
bash "$SUT" guide-set "$P" bug path mcp__acme__bug_report >/dev/null
out="$(bash "$SUT" guide "$P")"
contains "guide-set replaces a value" "review path: mcp__acme__review_post" "$out"
lacks "guide-set leaves no old value" "review path: gh pr review" "$out"
check "guide-set keeps one path line in review" 1 "$(printf '%s\n' "$out" | grep -c '^review path:')"
contains "guide-set conditional step" "handover step [request-changes]: remove label" "$out"
contains "guide-set optional step" "owner=agent with mcp__acme__board_set (optional, if allowed)" "$out"
contains "guide-set new section" "bug path: mcp__acme__bug_report" "$out"
check "guide-set unknown section -> 2" 2 "$(rc_of bash "$SUT" guide-set "$P" nope path x)"
check "guide-set unknown key -> 2" 2 "$(rc_of bash "$SUT" guide-set "$P" review color x)"
bash "$SUT" guide-set "$P" comment note 'see a\\nb & c' >/dev/null
contains "guide-set keeps backslashes and ampersands" 'comment note: see a\\nb & c' "$(bash "$SUT" guide "$P")"
out="$(bash "$SUT" guide-steps "$P" review)"
contains "steps: write path first" "- [ ] review.path: write through mcp__acme__review_post" "$out"
contains "steps: hand-over steps follow a review" "- [ ] handover.1: remove label" "$out"
contains "steps: conditional step named without a decision" "(only for: request-changes)" "$out"
contains "steps: optional step marked" "- [ ] handover.2: set board field owner=agent with mcp__acme__board_set (optional, if allowed)" "$out"
contains "steps: marking footer" "- [ ] marking.footer: add the marking: posted for the reviewer" "$out"
lacks "steps: approve drops the request-changes step" "handover.1" "$(bash "$SUT" guide-steps "$P" review --decision approve)"
check "steps: unknown decision kind -> 2" 2 "$(rc_of bash "$SUT" guide-steps "$P" review --decision maybe)"
check "steps: unknown action -> 2" 2 "$(rc_of bash "$SUT" guide-steps "$P" deploy)"
out="$(bash "$SUT" guide-steps "$P" issue)"
contains "issue steps: format" "issue.format: follow the format of docs/ISSUE-FORMAT.md" "$out"
contains "issue steps: fields" "issue.fields: fill the mandatory fields: title, body" "$out"
contains "issue steps: labels" "issue.labels: set the labels: type:feature" "$out"
lacks "issue steps: no hand-over steps" "handover." "$out"
contains "bug has its own section" "bug.path: write through mcp__acme__bug_report" "$(bash "$SUT" guide-steps "$P" bug)"
contains "idea falls back to the issue section" "issue.path: write through gh issue create" "$(bash "$SUT" guide-steps "$P" idea)"
lacks "handover action has no marking" "marking." "$(bash "$SUT" guide-steps "$P" handover)"
# guide-check: the item ticks the steps
I17="$P/.credo/items/1_todo/2_go/17-pr-review.md"
check "guide-check, nothing ticked -> 1" 1 "$(rc_of bash "$SUT" guide-check "$P" 17 review --decision request-changes)"
check "guide-check unknown item -> 3" 3 "$(rc_of bash "$SUT" guide-check "$P" 99 review)"
printf '\n## GO-LIVE steps\n\n- [x] review.path: posted\n- [x] handover.1: done\n- [-] handover.2: board (skipped: no board rights)\n- [x] marking.footer: added\n' >> "$I17"
check "guide-check, all ticked, optional skipped with a note -> 0" 0 "$(rc_of bash "$SUT" guide-check "$P" 17 review --decision request-changes)"
contains "guide-check reports the skipped optional step" "skipped: handover.2 (optional)" "$(bash "$SUT" guide-check "$P" 17 review --decision request-changes)"
contains "guide-check without a decision names conditional steps" "conditional: handover.1" "$(bash "$SUT" guide-check "$P" 17 review)"
sed -i 's/^- \[x\] handover.1: done$/- [-] handover.1: (skipped: later)/' "$I17"
check "guide-check, required step skipped -> 1" 1 "$(rc_of bash "$SUT" guide-check "$P" 17 review --decision request-changes)"
sed -i 's/^- \[-\] handover.1: (skipped: later)$/- [x] handover.1: done/; s/^- \[-\] handover.2: board (skipped: no board rights)$/- [-] handover.2: board/' "$I17"
check "guide-check, optional skipped without a note -> 1" 1 "$(rc_of bash "$SUT" guide-check "$P" 17 review --decision request-changes)"
sed -i 's/^- \[x\] review.path: posted$/- [x] review.pathology/' "$I17"
contains "guide-check needs the exact step id" "missing: review.path" "$(bash "$SUT" guide-check "$P" 17 review --decision request-changes)"
bash "$SUT" guide-unset "$P" handover step >/dev/null
lacks "guide-unset removes all steps" "handover step" "$(bash "$SUT" guide "$P")"
contains "guide-unset keeps other keys" "handover path:" "$(bash "$SUT" guide "$P")"
# guide-get: one key of an action, for issue preparation before the go-live (#276)
check "guide-get issue format" "docs/ISSUE-FORMAT.md" "$(bash "$SUT" guide-get "$P" issue format)"
check "guide-get idea falls back to the issue section" "docs/ISSUE-FORMAT.md" "$(bash "$SUT" guide-get "$P" idea format)"
check "guide-get: bug has its own section, no labels there -> 1" 1 "$(rc_of bash "$SUT" guide-get "$P" bug labels)"
check "guide-get: template search none -> 1" 1 "$(rc_of bash "$SUT" guide-get "$P" issue search)"
check "guide-get: unset key -> 1" 1 "$(rc_of bash "$SUT" guide-get "$P" comment format)"
check "guide-get: unknown key -> 2" 2 "$(rc_of bash "$SUT" guide-get "$P" issue color)"
check "guide-get: unknown action -> 2" 2 "$(rc_of bash "$SUT" guide-get "$P" deploy path)"
check "guide-get: missing args -> 2" 2 "$(rc_of bash "$SUT" guide-get "$P" issue)"
check "guide-set accepts the search key" 0 "$(rc_of bash "$SUT" guide-set "$P" issue search 'mcp__acme__issues_search')"
check "guide-get issue search" "mcp__acme__issues_search" "$(bash "$SUT" guide-get "$P" issue search)"
check "guide-get idea search falls back to issue" "mcp__acme__issues_search" "$(bash "$SUT" guide-get "$P" idea search)"
check "guide-get path lists all paths of the section" "mcp__acme__review_post" "$(bash "$SUT" guide-get "$P" review path)"
lacks "search is no go-live step" "issue.search" "$(bash "$SUT" guide-steps "$P" issue)"
P2="$TMP/noguide"
mkdir -p "$P2/.credo"
git -C "$P2" init -q -b main
check "guide-get without a guide -> 3" 3 "$(rc_of bash "$SUT" guide-get "$P2" issue format)"
contains "guide-get without a guide names the default" "default write path gh/git" "$(bash "$SUT" guide-get "$P2" issue format 2>&1)"
# guide-sources lists tracked team docs
out="$(bash "$SUT" guide-sources "$T")"
contains "guide-sources: CLAUDE.md" "source: CLAUDE.md" "$out"
contains "guide-sources: AGENTS.md" "source: AGENTS.md" "$out"
lacks "guide-sources: workflows are no docs" "claude.yml" "$out"

# --- public plugin ships neutral templates -----------------------------------------------
for f in "$SCRIPT_DIR"/../templates/extern/*.md; do
    lacks "template $(basename "$f") has no em dash" "$(printf '\xe2\x80\x94')" "$(cat "$f")"
done

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
