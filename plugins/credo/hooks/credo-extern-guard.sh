#!/usr/bin/env bash
# credo-extern-guard.sh - credo plugin (PreToolUse hook, matcher Bash|mcp__.*).
#
# Purpose: the local-dev guard of the extern mode (/credo:setup-for-extern). In a
# project whose .credo/config carries the managed extern block with `enabled: true`
# and `local_dev: true`, an action that leaves an external trace is denied unless
# the credo item it belongs to has a go-live line in its History:
#   - <date> (GO-LIVE: "<owner quote>")
# (a date after the quote is accepted too: (GO-LIVE: "<owner quote>" <YYYY-MM-DD>))
#
# Guarded actions:
#   - Bash: git push (not --dry-run / -n); gh pr create|comment|review|merge|edit|
#     close|reopen|ready|lock|unlock; gh issue create|comment|edit|close|reopen|
#     delete|transfer|lock|unlock|pin|unpin|develop; gh release create|upload|edit|
#     delete; gh repo create|edit|delete|rename|archive|unarchive|fork|sync; gh
#     workflow run|enable|disable; gh run rerun|cancel|delete; gh gist|label|secret|
#     variable create|edit|delete|set; gh api with a non-GET method or with
#     field/input flags (which make gh send a POST; a GraphQL query without
#     "mutation" reads); glab mr|issue create|note|merge|close|reopen|update|approve.
#     Also behind wrappers (env, command, nice, timeout, sudo, ...), shell keywords
#     (if, !, {), `bash -c "..."` and a binary path (/usr/bin/git). Not covered
#     (accident net, not a sandbox): aliases, scripts, npx/curl to an API.
#   - MCP tools (mcp__<server>__<tool>) whose tool name holds a write verb (create,
#     update, delete, comment, merge, ...); read tools (get, list, search, ...) pass.
#     A regex in `extern.mcp_allow` names MCP tools that always pass. Playwright
#     browser_* tools (local browser automation) are not classified.
# Everything else (status, fetch, local commits, read-only gh and MCP reads) passes.
#
# GO-LIVE guide (.credo/go-live-guide.md, optional): when the project's guide names
# write paths for an action, only those pass, before the go-live check:
#   - gh pr review / glab mr approve (review), gh pr|issue comment / glab mr|issue note
#     (comment), gh issue create / glab issue create (issue, idea, bug), gh pr|issue edit
#     / glab mr|issue update with label or project flags (handover; a title or body edit
#     is no guided action) are denied when the action's paths name no CLI (gh, glab,
#     git) - unless the guide's fallback is a CLI and the item's History holds the
#     owner's (GUIDE-FALLBACK: "<quote>") line.
#   - an MCP write tool the guide does not name is denied when its server is one the
#     guide names, or when its name maps to an action whose paths the guide sets
#     (comment, approve and label words only together with a forge noun: issue, pull,
#     merge, ...).
#   MCP tools the guide names pass on to the go-live check. Without a guide nothing
#   changes (default gh/git, no hand-over steps).
#
# Which item: a `CREDO_ITEM=<id>` assignment in the Bash command (a plain env prefix,
# e.g. `CREDO_ITEM=12 git push`; it never leaves the machine), else the session's
# active item (`credo-extern.sh active <repo> <id>`). When neither names an item, the
# action is denied with a message that asks for the item and the owner's go-live.
#
# Which project: the Bash target (`git -C <dir>`, a preceding `cd <dir>`) or the hook
# cwd, resolved to its git toplevel (or the main worktree) with a .credo/config; when
# that dir has no credo project, the session's pinned project (/credo:project).
#
# Scope: ONLY the extern mode. Without the managed extern block in the project config
# (every normal credo project) the guard never acts. Global or profile config never
# switches it on.
#
# Speed: a Bash command without "push", "gh " or "glab " exits before any parsing;
# git and find run only for a guarded-looking action.
#
# I/O follows the PreToolUse contract: deny -> stdout JSON hookSpecificOutput with
# permissionDecision "deny" and a reason, exit 0; otherwise exit 0 with no output.
# Failure-safe: any unexpected problem -> allow (exit 0, no output).

set -uo pipefail

INPUT=$(cat 2>/dev/null) || exit 0
[ -n "$INPUT" ] || exit 0

# Cheap pre-filter on the raw payload before jq.
case "$INPUT" in
    *'"tool_name":"mcp__'* | *'"tool_name": "mcp__'*) ;;
    *push* | *'gh '* | *'glab '*) ;;
    *) exit 0 ;;
esac

command -v jq >/dev/null 2>&1 || exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SCRIPT_DIR/../scripts/credo-extern-lib.sh"
[ -f "$LIB" ] || exit 0
# shellcheck source=../scripts/credo-extern-lib.sh
. "$LIB"

parsed=$(printf '%s' "$INPUT" | jq -r '[.tool_name // "", .cwd // "", .session_id // "", (.tool_input.command // "")] | @json' 2>/dev/null) || exit 0
[ -n "$parsed" ] || exit 0
tool_name=$(printf '%s' "$parsed" | jq -r '.[0]' 2>/dev/null) || exit 0
cwd=$(printf '%s' "$parsed" | jq -r '.[1]' 2>/dev/null) || cwd=""
sid=$(printf '%s' "$parsed" | jq -r '.[2]' 2>/dev/null) || sid=""
cmd=$(printf '%s' "$parsed" | jq -r '.[3]' 2>/dev/null) || cmd=""
[ -n "$cwd" ] && [ -d "$cwd" ] || cwd="$PWD"
case "$sid" in '' | *[!A-Za-z0-9._-]*) sid="$(credo_extern_session_id)" ;; esac

deny() { # reason
    jq -cn --arg r "$1" '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:"deny", permissionDecisionReason:$r}}'
    exit 0
}

# credo_dir_for <dir> - the .credo dir of the project <dir> belongs to (git toplevel,
# else the main worktree); empty when it has none.
credo_dir_for() {
    local d="$1" top common main
    [ -d "$d" ] || return 0
    top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || top=""
    if [ -n "$top" ] && [ -f "$top/.credo/config" ]; then
        printf '%s\n' "$top/.credo"
        return 0
    fi
    common=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    if [ -n "$common" ]; then
        main=$(dirname "$common")
        if [ -f "$main/.credo/config" ]; then
            printf '%s\n' "$main/.credo"
        fi
    fi
}

# pinned_credo_dir - the .credo dir of the session's pinned project, empty when none.
pinned_credo_dir() {
    local pin_root pinned
    [ -n "$sid" ] || return 0
    pin_root="${CREDO_SESSION_PROJECTS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/session-projects}"
    [ -f "$pin_root/$sid" ] || return 0
    pinned=$(sed -n '1p' "$pin_root/$sid" 2>/dev/null | tr -d '\r')
    [ -n "$pinned" ] && [ -f "$pinned/.credo/config" ] || return 0
    printf '%s\n' "$pinned/.credo"
}

resolve_credo_dir() { # target dir
    local c
    c=$(credo_dir_for "$1")
    [ -n "$c" ] || c=$(pinned_credo_dir)
    printf '%s\n' "$c"
}

abs_dir() { # base, path -> absolute path (lexical)
    case "$2" in
        /*) printf '%s\n' "$2" ;;
        *) printf '%s/%s\n' "$1" "$2" ;;
    esac
}

# guide_gate_cli <credo dir> <label> <action> <id> <item file> - with a GO-LIVE guide
# that names write paths for <action> and none of them is a CLI (gh, glab, git), deny the
# CLI command, unless the guide's fallback is a CLI and the item holds the owner's
# fallback words (GUIDE-FALLBACK History line).
guide_gate_cli() {
    local dir="$1" label="$2" action="$3" id="$4" file="$5" g secs paths p fb fbcli=0
    g=$(credo_extern_guide_file "$dir")
    [ -n "$g" ] || return 0
    case "$action" in issue) secs="issue idea bug" ;; *) secs="$action" ;; esac
    # shellcheck disable=SC2086 # secs is a word list
    paths=$(credo_extern_guide_paths "$g" $secs)
    [ -n "$paths" ] || return 0
    while IFS= read -r p; do
        credo_extern_path_is_cli "$p" && return 0
    done <<< "$paths"
    fb=$(credo_extern_guide_paths "$g" fallback)
    while IFS= read -r p; do
        [ -n "$p" ] && credo_extern_path_is_cli "$p" && fbcli=1
    done <<< "$fb"
    if [ "$fbcli" = 1 ] && credo_extern_history_mark "$file" GUIDE-FALLBACK; then
        return 0
    fi
    deny "credo extern mode (GO-LIVE guide): '$label' is not a write path of this project for '$action'. The project's guide ($g) names: $(printf '%s' "$paths" | paste -sd, - | sed 's/,/, /g'). Use that write path and work through the guide's steps (credo's scripts/credo-extern.sh guide-steps <repo> $action). If it is unavailable, follow the guide's fallback section; a CLI fallback is allowed only after the owner said so for item #$id, recorded as a History line - <date> (GUIDE-FALLBACK: \"<owner quote>\")."
}

# guide_gate_mcp <credo dir> - with a GO-LIVE guide, an MCP write tool the guide does not
# name is denied when its server is one the guide names, or when its name maps to an
# action (review, comment, issue, handover) for which the guide names write paths.
guide_gate_mcp() {
    local dir="$1" g tools server t act="" forge=0 secs paths
    g=$(credo_extern_guide_file "$dir")
    [ -n "$g" ] || return 0
    tools=$(credo_extern_guide_mcp_tools "$g")
    if [ -n "$tools" ] && printf '%s\n' "$tools" | grep -qxF -- "$tool_name"; then
        return 0
    fi
    server="${tool_name#mcp__}"
    server="${server%%__*}"
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        t="${t#mcp__}"
        if [ "${t%%__*}" = "$server" ]; then
            deny "credo extern mode (GO-LIVE guide): $tool_name is a write tool of the project MCP server '$server', but the project's guide ($g) does not name it. Use the write path and steps the guide names for this action (credo's scripts/credo-extern.sh guide <repo>); if this tool is a write path of the project, the owner adds it to the guide first (scripts/credo-extern.sh guide-set)."
        fi
    done <<< "$tools"
    # approve, comment and label words map to an action only together with a forge noun
    # (issue, pull, merge, ...): an unrelated server's reply or label_message tool stays a
    # plain write that only needs the go-live.
    case " $words_sp " in
        *' issue '* | *' issues '* | *' pull '* | *' pr '* | *' merge '* | *' mr '* | *' review '* | *' discussion '* | *' commit '* | *' ticket '*) forge=1 ;;
    esac
    case " $words_sp " in
        *' review '*) act=review ;;
        *' approve '*) [ "$forge" = 0 ] || act=review ;;
        *' comment '* | *' reply '* | *' note '*) [ "$forge" = 0 ] || act=comment ;;
        *' issue '* | *' idea '* | *' bug '* | *' ticket '*)
            case " $words_sp " in *' create '* | *' add '* | *' report '* | *' new '* | *' open '*) act=issue ;; esac
            ;;
    esac
    if [ -z "$act" ]; then
        case " $words_sp " in
            *' board '*) act=handover ;;
            *' label '* | *' labels '*) [ "$forge" = 0 ] || act=handover ;;
        esac
    fi
    [ -n "$act" ] || return 0
    case "$act" in issue) secs="issue idea bug" ;; *) secs="$act" ;; esac
    # shellcheck disable=SC2086 # secs is a word list
    paths=$(credo_extern_guide_paths "$g" $secs)
    [ -n "$paths" ] || return 0
    deny "credo extern mode (GO-LIVE guide): $tool_name looks like a '$act' write, and the project's guide ($g) names other write paths for it: $(printf '%s' "$paths" | paste -sd, - | sed 's/,/, /g'). Use that path and work through the guide's steps (credo's scripts/credo-extern.sh guide-steps <repo> $act); if this tool is a write path of the project, the owner adds it to the guide first (scripts/credo-extern.sh guide-set)."
}

# check_item <credo dir> <action label> [guide action] - deny unless the item has a
# go-live (and, with a guide action, unless the command is a write path of the guide).
check_item() {
    local dir="$1" label="$2" action="${3:-}" id="" file
    if [[ "$cmd" =~ (^|[[:space:]\;\&\|\(])CREDO_ITEM=([0-9]+)([[:space:]]|$) ]]; then
        id="${BASH_REMATCH[2]}"
    fi
    [ -n "$id" ] || id=$(credo_extern_active_item "$dir" "$sid")
    if [ -z "$id" ]; then
        deny "credo extern mode (local-dev): '$label' leaves an external trace, and this action names no item. Name the item: prefix the command with CREDO_ITEM=<id> (e.g. CREDO_ITEM=12 git push), or set the session's active item with credo's scripts/credo-extern.sh active <repo> <id>. The item needs the owner's go-live first, recorded as a History line - <date> (GO-LIVE: \"<owner quote>\"). If unsure which item this belongs to, ask the owner."
    fi
    file=$(credo_extern_item_file "$dir" "$id")
    if [ -z "$file" ]; then
        deny "credo extern mode (local-dev): '$label' leaves an external trace, and item #$id was not found in $dir/items. Name an existing item (CREDO_ITEM=<id>) that has the owner's go-live (History line - <date> (GO-LIVE: \"<owner quote>\"))."
    fi
    [ -z "$action" ] || guide_gate_cli "$dir" "$label" "$action" "$id" "$file"
    if ! credo_extern_has_golive "$file"; then
        deny "credo extern mode (local-dev): '$label' leaves an external trace, and item #$id has no go-live. Ask the owner for the go-live of this item, record it verbatim as a History line - <date> (GO-LIVE: \"<owner quote>\") (a date after the quote is accepted too), then retry. Never write that line without the owner's explicit go-live words for this item: a build GO or an earlier approval is no go-live. Read-only actions stay allowed."
    fi
}

# --- MCP tools ------------------------------------------------------------------------
if [[ "$tool_name" == mcp__* ]]; then
    # Local browser automation (Playwright) is not classified: closing a tab or
    # uploading a file into a local page is no remote API write.
    case "$tool_name" in mcp__*playwright*__browser_*) exit 0 ;; esac
    tool="${tool_name##*__}"
    words=$(printf '%s' "$tool" | sed 's/\([a-z0-9]\)\([A-Z]\)/\1_\2/g' | tr '[:upper:]-' '[:lower:]_')
    write=0
    IFS='_' read -ra toks <<< "$words"
    for t in "${toks[@]}"; do
        case "$t" in
            create | add | update | edit | delete | remove | merge | comment | reply | post | send | submit | publish | write | push | upload | transfer | archive | close | reopen | assign | label | approve | forward | trash | move | rename | set | start | apply | insert | patch | put | modify | unpublish | schedule | rollback | revoke | share | invite | resolve | report | save | fork | transition | answer | mark | untrash | upsert | sync | trigger | dispatch | restore | purge | cancel | rerun | respond | reassign | lock | unlock | pin | unpin | accept | reject | request | deploy)
                write=1
                break
                ;;
        esac
    done
    [ "$write" = 1 ] || exit 0
    dir=$(resolve_credo_dir "$cwd")
    [ -n "$dir" ] || exit 0
    credo_extern_guarded "$dir" || exit 0
    mcp_allow=$(credo_extern_value "$dir/config" mcp_allow)
    if [ -n "$mcp_allow" ] && printf '%s\n' "$tool_name" | grep -Eq -- "$mcp_allow" 2>/dev/null; then
        exit 0
    fi
    words_sp="${words//_/ }"
    guide_gate_mcp "$dir"
    check_item "$dir" "$tool_name"
    exit 0
fi

[ "$tool_name" = "Bash" ] || exit 0
[ -n "$cmd" ] || exit 0

# --- Bash: classify each segment ---------------------------------------------------
# Split at ; & | ( ) and newlines. Quoted text is not parsed: a segment's first word
# decides, so `echo "git push"` is no push.
segments=$(printf '%s\n' "$cmd" | tr ';&|()' '\n\n\n\n\n')
curdir="$cwd"
while IFS= read -r seg; do
    read -ra w <<< "$seg"
    # Normalise the command word (an accident net, not a parser): strip env
    # assignments (CREDO_ITEM=12 git push), wrapper words and their options
    # (command, env, exec, time, nice -n 19, nohup, sudo, timeout 30, xargs), shell
    # keywords (if, then, !, {), and unwrap `bash -c "..."`; a path to the binary
    # counts by its name (/usr/bin/git).
    wrapped=0
    while [ "${#w[@]}" -gt 0 ]; do
        first="${w[0]}"
        if [[ "$first" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            w=("${w[@]:1}")
            continue
        fi
        if [ "$wrapped" = 1 ] && [[ "$first" =~ ^(-.*|[0-9][0-9.]*[smhd]?)$ ]]; then
            w=("${w[@]:1}")
            continue
        fi
        wrapped=0
        case "${first##*/}" in
            command | builtin | exec | time | nice | nohup | sudo | env | timeout | xargs | stdbuf | ionice)
                w=("${w[@]:1}")
                wrapped=1
                ;;
            if | then | elif | else | do | while | until | '!' | '{' | '}')
                w=("${w[@]:1}")
                ;;
            bash | sh | zsh | dash | ksh)
                if [[ "${w[1]:-}" =~ ^-[a-z]*c$ ]]; then
                    w=("${w[@]:2}")
                    for k in "${!w[@]}"; do w[k]="${w[k]//[\"\']/}"; done
                else
                    break
                fi
                ;;
            *) break ;;
        esac
    done
    [ "${#w[@]}" -gt 0 ] || continue
    w[0]="${w[0]##*/}"
    label="" gact=""
    target="$curdir"
    case "${w[0]}" in
        cd | pushd)
            p="${w[1]:-}"
            case "$p" in
                '' | *'$'* | *'~'* | *\"* | *\'* | -*) ;;
                *) curdir=$(abs_dir "$curdir" "$p") ;;
            esac
            continue
            ;;
        git)
            i=1
            while [ "$i" -lt "${#w[@]}" ]; do
                case "${w[$i]}" in
                    -C)
                        i=$((i + 1))
                        target=$(abs_dir "$curdir" "${w[$i]:-.}")
                        ;;
                    -c | --git-dir | --work-tree | --namespace | --config-env | --exec-path) i=$((i + 1)) ;;
                    -*) ;;
                    *) break ;;
                esac
                i=$((i + 1))
            done
            [ "${w[$i]:-}" = push ] || continue
            dry=0
            for x in "${w[@]:$((i + 1))}"; do
                case "$x" in --dry-run | -n) dry=1 ;; esac
            done
            [ "$dry" = 0 ] || continue
            label="git push"
            ;;
        gh)
            sub="${w[1]:-}" verb="${w[2]:-}"
            case "$sub" in
                pr)
                    case "$verb" in create | comment | review | merge | edit | close | reopen | ready | lock | unlock) label="gh pr $verb" ;; esac
                    case "$verb" in review) gact=review ;; comment) gact=comment ;; edit) gact=handover ;; esac
                    ;;
                issue)
                    case "$verb" in create | comment | edit | close | reopen | delete | transfer | lock | unlock | pin | unpin | develop) label="gh issue $verb" ;; esac
                    case "$verb" in create) gact=issue ;; comment) gact=comment ;; edit) gact=handover ;; esac
                    ;;
                release)
                    case "$verb" in create | upload | edit | delete) label="gh release $verb" ;; esac
                    ;;
                repo)
                    case "$verb" in create | edit | delete | rename | archive | unarchive | fork | sync) label="gh repo $verb" ;; esac
                    ;;
                workflow)
                    case "$verb" in run | enable | disable) label="gh workflow $verb" ;; esac
                    ;;
                run)
                    case "$verb" in rerun | cancel | delete) label="gh run $verb" ;; esac
                    ;;
                gist | label | secret | variable)
                    case "$verb" in create | edit | delete | set) label="gh $sub $verb" ;; esac
                    ;;
                api)
                    method="" fields=0 input=0 graphql=0 j=2
                    while [ "$j" -lt "${#w[@]}" ]; do
                        case "${w[$j]}" in
                            -X | --method) j=$((j + 1)); method="${w[$j]:-}" ;;
                            -X*) method="${w[$j]#-X}" ;;
                            --method=*) method="${w[$j]#--method=}" ;;
                            --input | --input=*) fields=1 input=1 ;;
                            -f | -F | --field | --raw-field | -f* | -F* | --field=* | --raw-field=*) fields=1 ;;
                            graphql) graphql=1 ;;
                        esac
                        j=$((j + 1))
                    done
                    method=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
                    [[ "$cmd" != *=@* ]] || input=1 # -F query=@file.graphql: body not visible
                    if [ -n "$method" ]; then
                        [ "$method" = GET ] || label="gh api $method"
                    elif [ "$fields" = 1 ]; then
                        # a GraphQL query is sent as POST but reads; only a mutation (or a
                        # body from --input, which is not visible here) counts as a write
                        if [ "$graphql" = 1 ] && [ "$input" = 0 ] && [[ "$cmd" != *mutation* ]]; then
                            :
                        else
                            label="gh api POST"
                        fi
                    fi
                    ;;
            esac
            ;;
        glab)
            sub="${w[1]:-}" verb="${w[2]:-}"
            case "$sub" in
                mr | issue)
                    case "$verb" in create | note | merge | close | reopen | update | approve) label="glab $sub $verb" ;; esac
                    case "$verb" in approve) gact=review ;; note) gact=comment ;; update) gact=handover ;; create) [ "$sub" = issue ] && gact=issue ;; esac
                    ;;
            esac
            ;;
    esac
    # an edit is a hand-over only when it changes labels or the project board; a title or
    # body edit is no guided action (it still needs the go-live)
    if [ "$gact" = handover ]; then
        gact=""
        for x in "${w[@]:3}"; do
            case "$x" in
                --add-label* | --remove-label* | --add-project* | --remove-project* | --label* | --unlabel* | -l | -l?* | -u | -u?*) gact=handover ;;
            esac
        done
    fi
    [ -n "$label" ] || continue
    dir=$(resolve_credo_dir "$target")
    [ -n "$dir" ] || continue
    credo_extern_guarded "$dir" || continue
    check_item "$dir" "$label" "$gact"
done <<< "$segments"

exit 0
