#!/usr/bin/env bash
# credo-extern-guard.sh - credo plugin (PreToolUse hook, matcher Bash|mcp__.*).
#
# Purpose: the local-dev guard of the extern mode (/credo:setup-for-extern). In a
# project whose .credo/config carries the managed extern block with `enabled: true`
# and `local_dev: true`, an action that leaves an external trace is denied unless
# the credo item it belongs to has a go-live line in its History:
#   - <date> (GO-LIVE: "<owner quote>")
#
# Guarded actions:
#   - Bash: git push (not --dry-run / -n); gh pr create|comment|review|merge|edit|
#     close|reopen|ready|lock|unlock; gh issue create|comment|edit|close|reopen|
#     delete|transfer|lock|unlock|pin|unpin|develop; gh release create|upload|edit|
#     delete; gh repo create|edit|delete|rename|archive|fork; gh api with a non-GET
#     method or with field/input flags (which make gh send a POST); glab mr|issue
#     create|note|merge|close|reopen|update|approve.
#   - MCP tools (mcp__<server>__<tool>) whose tool name holds a write verb (create,
#     update, delete, comment, merge, ...); read tools (get, list, search, ...) pass.
#     A regex in `extern.mcp_allow` names MCP tools that always pass.
# Everything else (status, fetch, local commits, read-only gh and MCP reads) passes.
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

# check_item <credo dir> <action label> - deny unless the item has a go-live.
check_item() {
    local dir="$1" label="$2" id="" file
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
    if ! credo_extern_has_golive "$file"; then
        deny "credo extern mode (local-dev): '$label' leaves an external trace, and item #$id has no go-live. Ask the owner for the go-live of this item, record it verbatim as a History line - <date> (GO-LIVE: \"<owner quote>\"), then retry. Read-only actions stay allowed."
    fi
}

# --- MCP tools ------------------------------------------------------------------------
if [[ "$tool_name" == mcp__* ]]; then
    tool="${tool_name##*__}"
    words=$(printf '%s' "$tool" | sed 's/\([a-z0-9]\)\([A-Z]\)/\1_\2/g' | tr '[:upper:]-' '[:lower:]_')
    write=0
    IFS='_' read -ra toks <<< "$words"
    for t in "${toks[@]}"; do
        case "$t" in
            create | add | update | edit | delete | remove | merge | comment | reply | post | send | submit | publish | write | push | upload | transfer | archive | close | reopen | assign | label | approve | forward | trash | move | rename | set | start | apply | insert | patch | put | modify | unpublish | schedule | rollback | revoke | share | invite | resolve)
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
    # strip leading env assignments (CREDO_ITEM=12 git push)
    while [ "${#w[@]}" -gt 0 ] && [[ "${w[0]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
        w=("${w[@]:1}")
    done
    [ "${#w[@]}" -gt 0 ] || continue
    label=""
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
                    -c) i=$((i + 1)) ;;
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
                    ;;
                issue)
                    case "$verb" in create | comment | edit | close | reopen | delete | transfer | lock | unlock | pin | unpin | develop) label="gh issue $verb" ;; esac
                    ;;
                release)
                    case "$verb" in create | upload | edit | delete) label="gh release $verb" ;; esac
                    ;;
                repo)
                    case "$verb" in create | edit | delete | rename | archive | fork) label="gh repo $verb" ;; esac
                    ;;
                api)
                    method="" fields=0 j=2
                    while [ "$j" -lt "${#w[@]}" ]; do
                        case "${w[$j]}" in
                            -X | --method) j=$((j + 1)); method="${w[$j]:-}" ;;
                            -X*) method="${w[$j]#-X}" ;;
                            --method=*) method="${w[$j]#--method=}" ;;
                            -f | -F | --field | --raw-field | --input | -f* | -F* | --field=* | --raw-field=* | --input=*) fields=1 ;;
                        esac
                        j=$((j + 1))
                    done
                    method=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
                    if [ -n "$method" ]; then
                        [ "$method" = GET ] || label="gh api $method"
                    elif [ "$fields" = 1 ]; then
                        label="gh api POST"
                    fi
                    ;;
            esac
            ;;
        glab)
            sub="${w[1]:-}" verb="${w[2]:-}"
            case "$sub" in
                mr | issue)
                    case "$verb" in create | note | merge | close | reopen | update | approve) label="glab $sub $verb" ;; esac
                    ;;
            esac
            ;;
    esac
    [ -n "$label" ] || continue
    dir=$(resolve_credo_dir "$target")
    [ -n "$dir" ] || continue
    credo_extern_guarded "$dir" || continue
    check_item "$dir" "$label"
done <<< "$segments"

exit 0
