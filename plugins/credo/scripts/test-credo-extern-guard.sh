#!/bin/bash
# Tests for hooks/credo-extern-guard.sh (PreToolUse, Bash + MCP): in a project set up
# with /credo:setup-for-extern (extern mode with the local-dev guard on) an action that
# leaves an external trace (git push, gh pr/issue writes, mutating gh api, MCP write
# tools) is denied unless the item it belongs to carries a GO-LIVE History line. Outside
# the extern mode the guard never acts.
# Usage: bash test-credo-extern-guard.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/credo-extern-guard.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-extern-guard-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export CREDO_SESSION_PROJECTS_DIR="$TMP/pins"
unset CREDO_SESSION_ID CLAUDE_CODE_SESSION_ID
mkdir -p "$CREDO_SESSION_PROJECTS_DIR"

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}

make_repo() { # dir -> git repo with one commit
    mkdir -p "$1"
    git -C "$1" init -q -b main
    echo x > "$1/README.md"
    git -C "$1" add README.md
    git -C "$1" commit -q -m init
}
write_item() { # credo dir, id, history line (may be empty), [requirement text]
    mkdir -p "$1/items/1_todo/2_go"
    {
        printf -- '---\nid: %s\n---\n\n## Requirement (verbatim)\n\n%s\n\n## History\n\n- created 2026-01-01\n' "$2" "${4:-text}"
        [ -n "$3" ] && printf '%s\n' "$3"
    } > "$1/items/1_todo/2_go/$2-item.md"
}
extern_block() { # credo dir, local_dev value
    mkdir -p "$1"
    printf '# project config\n# >>> credo extern (managed - do not edit)\nextern:\n  enabled: true\n  workflow: cloud-agent\n  local_dev: %s\n# <<< credo extern (managed)\n' "$2" > "$1/config"
}

# plain repo, no credo at all
PLAIN="$TMP/plain"; make_repo "$PLAIN"
# credo repo without extern mode
NORMAL="$TMP/normal"; make_repo "$NORMAL"; mkdir -p "$NORMAL/.credo"; printf 'preset: balanced\n' > "$NORMAL/.credo/config"
# extern repo with the guard off
OFF="$TMP/off"; make_repo "$OFF"; extern_block "$OFF/.credo" false
# extern repo with the guard on
EXT="$TMP/ext"; make_repo "$EXT"; extern_block "$EXT/.credo" true
write_item "$EXT/.credo" 1 '- 2026-01-02 (GO-LIVE: "ship it")'
write_item "$EXT/.credo" 2 ''
write_item "$EXT/.credo" 3 '' 'quoted elsewhere (GO-LIVE: "not in history")'
write_item "$EXT/.credo" 5 '- (GO-LIVE: "ship it" 2026-01-02)'
write_item "$EXT/.credo" 6 '- 2026-01-02 (GO-LIVE: "ship it" 2026-01-02)'
write_item "$EXT/.credo" 8 '- (GO-LIVE: "ship it" tomorrow)'
write_item "$EXT/.credo" 9 '' 'quoted elsewhere (GO-LIVE: "not in history" 2026-01-02)'
# a hub dir that is no git repo
HUB="$TMP/hub"; mkdir -p "$HUB"

verdict() { # tool, command (or ""), cwd, [session id] -> deny | allow | exit-N
    local payload out rc
    payload="$(jq -n --arg t "$1" --arg c "$2" --arg d "$3" --arg s "${4:-sess-1}" \
        '{tool_name:$t, tool_input:{command:$c}, cwd:$d, session_id:$s}')"
    out="$(printf '%s' "$payload" | bash "$SUT" 2>/dev/null)"; rc=$?
    [ "$rc" = 0 ] || { echo "exit-$rc"; return; }
    [ -n "$out" ] || { echo allow; return; }
    printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"'
}
reason() { # tool, command, cwd -> deny reason text
    local payload
    payload="$(jq -n --arg t "$1" --arg c "$2" --arg d "$3" '{tool_name:$t, tool_input:{command:$c}, cwd:$d, session_id:"sess-none"}')"
    printf '%s' "$payload" | bash "$SUT" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecisionReason // ""'
}
allow() { check "$1" allow "$(verdict "$2" "$3" "$4" "${5:-sess-1}")"; }
deny() { check "$1" deny "$(verdict "$2" "$3" "$4" "${5:-sess-1}")"; }

# --- not extern -> never acts ---------------------------------------------------------
allow "plain repo: git push" Bash "git push origin main" "$PLAIN"
allow "plain repo: gh pr create" Bash "gh pr create --fill" "$PLAIN"
allow "plain repo: mcp write" mcp__github__create_pull_request "" "$PLAIN"
allow "credo repo without extern: git push" Bash "git push" "$NORMAL"
allow "credo repo without extern: mcp write" mcp__github__create_issue "" "$NORMAL"
allow "extern with local_dev false: git push" Bash "git push" "$OFF"
allow "extern with local_dev false: gh issue create" Bash "gh issue create -t x -b y" "$OFF"
allow "hub without pin: mcp write" mcp__github__create_issue "" "$HUB"

# --- extern, read-only or local actions pass ------------------------------------------
allow "status" Bash "git status" "$EXT"
allow "fetch" Bash "git fetch origin" "$EXT"
allow "local commit" Bash "git commit -m x" "$EXT"
allow "push dry-run" Bash "git push --dry-run origin main" "$EXT"
allow "gh pr list" Bash "gh pr list --state all" "$EXT"
allow "gh pr view" Bash "gh pr view 12 --json title" "$EXT"
allow "gh pr diff" Bash "gh pr diff 12" "$EXT"
allow "gh issue view" Bash "gh issue view 3" "$EXT"
allow "gh api GET" Bash "gh api repos/acme/app/pulls" "$EXT"
allow "gh api explicit GET with field" Bash "gh api -X GET search/issues -f q=x" "$EXT"
allow "echo quoting a push" Bash "echo \"git push\"" "$EXT"
allow "mcp read tool" mcp__github__get_issue "" "$EXT"
allow "mcp list tool" mcp__github__list_pull_requests "" "$EXT"
allow "mcp search tool" mcp__acme__searchIssues "" "$EXT"
allow "non-Bash non-MCP tool" Read "git push" "$EXT"

# --- extern, writes without go-live are denied ----------------------------------------
deny "push, no item named" Bash "git push origin main" "$EXT"
deny "push, item without go-live" Bash "CREDO_ITEM=2 git push" "$EXT"
deny "push, go-live outside History does not count" Bash "CREDO_ITEM=3 git push" "$EXT"
allow "push, go-live with a date after the quote" Bash "CREDO_ITEM=5 git push" "$EXT"
allow "push, go-live with dates before and after the quote" Bash "CREDO_ITEM=6 git push" "$EXT"
deny "push, go-live with other text after the quote" Bash "CREDO_ITEM=8 git push" "$EXT"
deny "push, go-live date outside History does not count" Bash "CREDO_ITEM=9 git push" "$EXT"
deny "push, unknown item" Bash "CREDO_ITEM=99 git push" "$EXT"
deny "push with -C option" Bash "git -C . push" "$EXT"
deny "push chained after commit" Bash "git commit -m x && git push" "$EXT"
deny "gh pr create" Bash "gh pr create --fill" "$EXT"
deny "gh pr comment" Bash "gh pr comment 4 -b hi" "$EXT"
deny "gh pr review" Bash "gh pr review 4 --approve" "$EXT"
deny "gh pr merge" Bash "gh pr merge 4" "$EXT"
deny "gh issue create" Bash "gh issue create -t x -b y" "$EXT"
deny "gh issue comment" Bash "gh issue comment 4 -b hi" "$EXT"
deny "gh api POST" Bash "gh api -X POST repos/acme/app/issues -f title=x" "$EXT"
deny "gh api field implies POST" Bash "gh api repos/acme/app/issues -f title=x" "$EXT"
deny "gh api --method PATCH" Bash "gh api --method PATCH repos/acme/app/issues/1" "$EXT"
deny "mcp create tool" mcp__github__create_pull_request "" "$EXT"
deny "mcp camelCase write tool" mcp__acme__createIssue "" "$EXT"
deny "mcp comment tool" mcp__acme__comment_create "" "$EXT"
deny "push via command wrapper" Bash "command git push" "$EXT"
deny "push via env with assignment" Bash "env FOO=1 git push" "$EXT"
deny "push via absolute binary path" Bash "/usr/bin/git push" "$EXT"
deny "push via nice -n 19" Bash "nice -n 19 git push" "$EXT"
deny "push via timeout 30" Bash "timeout 30 git push" "$EXT"
deny "push inside bash -c" Bash "bash -c \"git push origin main\"" "$EXT"
deny "push inside sh -lc" Bash "sh -lc 'git push'" "$EXT"
deny "push in an if condition" Bash "if git push; then echo ok; fi" "$EXT"
deny "push in a brace group" Bash "{ git push; }" "$EXT"
deny "push with --git-dir <dir>" Bash "git --git-dir .git push" "$EXT"
deny "gh workflow run" Bash "gh workflow run ci.yml" "$EXT"
deny "gh run rerun" Bash "gh run rerun 1" "$EXT"
deny "gh label create" Bash "gh label create bug" "$EXT"
deny "gh repo sync" Bash "gh repo sync" "$EXT"
deny "gh api graphql mutation" Bash "gh api graphql -f query='mutation { x }'" "$EXT"
deny "gh api graphql query from a file" Bash "gh api graphql -F query=@q.graphql" "$EXT"
allow "gh api graphql read query" Bash "gh api graphql -f query='query { viewer { login } }'" "$EXT"
allow "nice wrapper around a test run" Bash "nice -n 19 bash test.sh" "$EXT"
allow "commit message mentions a push" Bash "git commit -m \"docs: explain git push; and more\"" "$EXT"
deny "mcp report tool" mcp__acme__bug_report "" "$EXT"
deny "mcp save tool" mcp__linear__save_issue "" "$EXT"
deny "mcp camelCase transition tool" mcp__atlassian__transitionJiraIssue "" "$EXT"
allow "playwright browser_close is local" mcp__plugin_playwright_playwright__browser_close "" "$EXT"
allow "mcp read with set-like word" mcp__acme__get_settings "" "$EXT"
deny "push from a sub dir" Bash "git push" "$EXT/.credo"
deny "push via cd from a hub" Bash "cd $EXT && git push" "$HUB"
deny "push via git -C from a hub" Bash "git -C $EXT push" "$HUB"

# --- extern, writes with go-live pass --------------------------------------------------
allow "push, item with go-live" Bash "CREDO_ITEM=1 git push origin main" "$EXT"
allow "gh pr create, item with go-live" Bash "CREDO_ITEM=1 gh pr create --fill" "$EXT"
mkdir -p "$EXT/.credo/extern/active"
echo 1 > "$EXT/.credo/extern/active/sess-1"
allow "mcp write, active item with go-live" mcp__github__create_pull_request "" "$EXT" sess-1
allow "push, active item with go-live" Bash "git push" "$EXT" sess-1
deny "mcp write, other session without active item" mcp__github__create_pull_request "" "$EXT" sess-2
echo 2 > "$EXT/.credo/extern/active/sess-1"
deny "mcp write, active item without go-live" mcp__github__create_pull_request "" "$EXT" sess-1
deny "explicit CREDO_ITEM wins over the active item" Bash "CREDO_ITEM=2 git push" "$EXT" sess-1
echo 1 > "$EXT/.credo/extern/active/sess-1"
deny "explicit CREDO_ITEM without go-live, active one has it" Bash "CREDO_ITEM=2 git push" "$EXT" sess-1

# --- pin fallback ----------------------------------------------------------------------
printf '%s\n' "$EXT" > "$CREDO_SESSION_PROJECTS_DIR/sess-pin"
deny "hub with pin to extern repo: mcp write" mcp__github__create_issue "" "$HUB" sess-pin
allow "hub with pin to extern repo: mcp read" mcp__github__get_issue "" "$HUB" sess-pin
allow "pinned session, explicit non-extern target" Bash "git -C $NORMAL push" "$HUB" sess-pin

# --- deny messages say what to do -----------------------------------------------------
msg="$(reason Bash "git push" "$EXT")"
case "$msg" in *CREDO_ITEM=*GO-LIVE*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); echo "FAIL unknown-item message: $msg" ;; esac
msg="$(reason Bash "CREDO_ITEM=2 git push" "$EXT")"
case "$msg" in *"#2"*GO-LIVE*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); echo "FAIL no-go-live message: $msg" ;; esac

# --- GO-LIVE guide: only the guide's write paths pass ------------------------------------
GD="$TMP/guided"; make_repo "$GD"; extern_block "$GD/.credo" true
write_item "$GD/.credo" 1 '- 2026-01-02 (GO-LIVE: "ship it")'
write_item "$GD/.credo" 2 ''
write_item "$GD/.credo" 4 '- 2026-01-02 (GO-LIVE: "ship it")
- (GUIDE-FALLBACK: "use gh, the project server is down" 2026-01-03)'
cat > "$GD/.credo/go-live-guide.md" <<'EOF'
# GO-LIVE guide
<!--
## review
- path: gh pr review
-->
## review
- path: `mcp__acme__review_post`
- decisions: approve, request-changes, comment
## comment
- path: gh pr comment, gh issue comment
## issue
- path: mcp__acme__create_issue
## handover
- path: mcp__acme__issue_update
- step: set board field owner=agent with mcp__acme__board_set (optional, if allowed)
- step [request-changes]: start rework with mcp__acme__rework_start
## fallback
- path: none
EOF
deny "guide: gh pr review denied when the guide names an MCP" Bash "CREDO_ITEM=1 gh pr review 4 --approve" "$GD"
deny "guide: gh issue create denied when the guide names an MCP" Bash "CREDO_ITEM=1 gh issue create -t x -b y" "$GD"
deny "guide: gh pr edit (hand-over) denied" Bash "CREDO_ITEM=1 gh pr edit 4 --remove-label x" "$GD"
deny "guide: gh issue edit (hand-over) denied" Bash "CREDO_ITEM=1 gh issue edit 4 --add-label x" "$GD"
deny "guide: glab mr approve denied" Bash "CREDO_ITEM=1 glab mr approve 4" "$GD"
deny "guide: wrapped gh pr review denied" Bash "CREDO_ITEM=1 nice -n 19 gh pr review 4 --approve" "$GD"
allow "guide: gh pr comment passes (the guide names gh)" Bash "CREDO_ITEM=1 gh pr comment 4 -b hi" "$GD"
allow "guide: git push is no guide action" Bash "CREDO_ITEM=1 git push" "$GD"
allow "guide: gh pr merge is no guide action" Bash "CREDO_ITEM=1 gh pr merge 4" "$GD"
deny "guide: gh pr comment still needs the go-live" Bash "CREDO_ITEM=2 gh pr comment 4 -b hi" "$GD"
mkdir -p "$GD/.credo/extern/active"; echo 1 > "$GD/.credo/extern/active/sess-g"
allow "guide: named MCP path passes after go-live" mcp__acme__review_post "" "$GD" sess-g
allow "guide: MCP tool named in a step passes" mcp__acme__board_set "" "$GD" sess-g
allow "guide: MCP tool named in a conditional step passes" mcp__acme__rework_start "" "$GD" sess-g
deny "guide: unnamed write tool of the guide's server denied" mcp__acme__merge_pull "" "$GD" sess-g
deny "guide: other server's review write denied" mcp__github__create_pull_request_review "" "$GD" sess-g
deny "guide: other server's issue create denied" mcp__github__create_issue "" "$GD" sess-g
deny "guide: other server comment denied (the guide names gh for comments)" mcp__github__add_issue_comment "" "$GD" sess-g
allow "guide: unrelated MCP write passes after go-live" mcp__calendar__create_event "" "$GD" sess-g
allow "guide: MCP read of the guide's server passes" mcp__acme__get_issue "" "$GD" sess-g
allow "guide: unrelated server's reply (no forge noun) passes" mcp__mail__reply "" "$GD" sess-g
allow "guide: unrelated server's label_message passes" mcp__mail__label_message "" "$GD" sess-g
allow "guide: unrelated server's update_note passes" mcp__notes__update_note "" "$GD" sess-g
deny "guide: other server's issue label write denied (hand-over)" mcp__github__add_issue_labels "" "$GD" sess-g
deny "guide: other server's merge request approve denied" mcp__gitlab__approve_merge_request "" "$GD" sess-g
allow "guide: gh pr edit of the title is no hand-over" Bash "CREDO_ITEM=1 gh pr edit 4 --title x" "$GD"
allow "guide: gh issue edit of the body is no hand-over" Bash "CREDO_ITEM=1 gh issue edit 4 --body x" "$GD"
deny "guide: gh pr edit with --add-project is a hand-over" Bash "CREDO_ITEM=1 gh pr edit 4 --add-project board" "$GD"
deny "guide: glab mr update --label is a hand-over" Bash "CREDO_ITEM=1 glab mr update 4 --label x" "$GD"
deny "guide: gh pr edit --title still needs the go-live" Bash "CREDO_ITEM=2 gh pr edit 4 --title x" "$GD"
echo 2 > "$GD/.credo/extern/active/sess-g"
deny "guide: named MCP path still needs the go-live" mcp__acme__review_post "" "$GD" sess-g
deny "guide: commented-out gh path does not count" Bash "CREDO_ITEM=1 gh pr review 4 --approve" "$GD"
deny "guide: GUIDE-FALLBACK line without a CLI fallback in the guide" Bash "CREDO_ITEM=4 gh pr review 4 --approve" "$GD"
sed -i 's/^- path: none$/- path: gh/' "$GD/.credo/go-live-guide.md"
allow "guide: CLI fallback with the owner's GUIDE-FALLBACK line" Bash "CREDO_ITEM=4 gh pr review 4 --approve" "$GD"
deny "guide: CLI fallback without a GUIDE-FALLBACK line" Bash "CREDO_ITEM=1 gh pr review 4 --approve" "$GD"
msg="$(reason Bash "CREDO_ITEM=1 gh pr review 4 --approve" "$GD")"
case "$msg" in *"GO-LIVE guide"*mcp__acme__review_post*GUIDE-FALLBACK*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); echo "FAIL guide message: $msg" ;; esac
# a guide with an issue path for bugs only, gh for issues: gh issue create passes
cat > "$GD/.credo/go-live-guide.md" <<'EOF'
## issue
- path: gh issue create
## bug
- path: mcp__acme__bug_report
EOF
allow "guide: gh issue create passes when one issue kind names gh" Bash "CREDO_ITEM=1 gh issue create -t x -b y" "$GD"
# the guard stays inactive outside extern mode and with the guard off, guide or not
cp "$GD/.credo/go-live-guide.md" "$OFF/.credo/go-live-guide.md"
allow "guide in a project with local_dev false: no effect" Bash "gh pr review 4 --approve" "$OFF"
mkdir -p "$NORMAL/.credo"; cp "$GD/.credo/go-live-guide.md" "$NORMAL/.credo/go-live-guide.md"
allow "guide in a normal credo project: no effect" Bash "gh issue create -t x -b y" "$NORMAL"
# no guide -> default (the earlier EXT cases): gh pr review with go-live passes
allow "no guide: gh pr review with go-live passes" Bash "CREDO_ITEM=1 gh pr review 4 --approve" "$EXT"

# --- registration ------------------------------------------------------------------------
check "hooks.json registers the guard for Bash and MCP tools" "Bash|mcp__.*" \
    "$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("credo-extern-guard.sh"))) | .matcher' "$SCRIPT_DIR/../hooks/hooks.json")"

# --- robustness ------------------------------------------------------------------------
check "empty stdin -> allow" allow "$(out="$(printf '' | bash "$SUT" 2>/dev/null)"; [ -z "$out" ] && echo allow || echo deny)"
check "garbage stdin -> allow" allow "$(out="$(printf 'not json' | bash "$SUT" 2>/dev/null)"; [ -z "$out" ] && echo allow || echo deny)"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
