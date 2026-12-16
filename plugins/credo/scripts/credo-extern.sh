#!/bin/bash
# credo-extern - helper behind /credo:setup-for-extern: set up credo as a local,
# non-invasive layer in a project that has its own workflow without credo.
#
# Every subcommand takes the project dir first (any dir inside the repo; default the
# current dir for preflight/status). Nothing here edits .gitignore or a tracked file.
#
# Usage:
#   credo-extern.sh preflight [dir]
#       Read-only report, one "key: value" per line (keys may repeat): repo,
#       remote_org, credo_dir, extern_mode, claude_md (tracked|local|none),
#       tracked_ai_file, tracked_local_target, broad_exclude, dogma, hydra,
#       cloud_signal, cloud_strong, cloud_recommendation, porcelain_entries.
#   credo-extern.sh snapshot <dir> <file>
#       Store `git status --porcelain --untracked-files=all` in <file>.
#   credo-extern.sh verify <dir> <file>
#       Compare with the snapshot: "new: <entry>" lines (exit 1) and "hidden: <entry>"
#       lines for entries that vanished (now excluded, no failure). Exit 0 otherwise.
#   credo-extern.sh excludes <dir> <part>...
#       Write the managed "credo extern" block in .git/info/exclude with one
#       root-anchored line per part (dogma-permissions=/DOGMA-PERMISSIONS.md,
#       claude-dir=/CLAUDE/, guides-dir=/GUIDES/, claude-local=/CLAUDE.local.md,
#       claude-md=/CLAUDE.md). A path the repo tracks is skipped (an exclude would not
#       hide it). The block always holds exactly the given parts. /.credo/ itself is
#       written by credo-init.sh (local-only mode).
#   credo-extern.sh unexclude <dir> <line>...
#       Comment out exactly these foreign exclude lines (outside the managed blocks) as
#       "#credo-extern-removed: <line>" (restore by removing the prefix). All or
#       nothing: exit 3 when one line is not there.
#   credo-extern.sh enable <dir> --workflow cloud-agent|local [--local-dev on|off]
#                                [--mcp-allow <regex>]
#       Write the managed extern block into .credo/config (needs credo-init first).
#   credo-extern.sh disable <dir>       Remove the extern block (back to normal credo).
#   credo-extern.sh status [dir]        Print enabled, workflow, local_dev.
#   credo-extern.sh active <dir> [<id>|--clear]
#       Print, set or clear this session's active item (session id from
#       CREDO_SESSION_ID or CLAUDE_CODE_SESSION_ID). The extern guard uses it for
#       actions that name no CREDO_ITEM=<id>.
#   credo-extern.sh go-live <dir> <id>
#       Exit 0 when the item's History has a (GO-LIVE: "<quote>") line, 1 when not,
#       3 when the item does not exist.
#   credo-extern.sh claude-local <dir> <@import>...
#       Merge the imports into the managed block of CLAUDE.local.md. Own content is
#       kept, an import already present outside the block is not repeated, an import
#       whose file is missing is skipped. A tracked CLAUDE.local.md is refused (exit 5).
#   credo-extern.sh items-draft <dir> <id> <slug>
#       Create .credo/items-draft/<id>-<slug>/{local,draft/build}.
#   credo-extern.sh rules-pack <dir> <part>...
#       Write the chosen parts into .credo/RULES.md as managed blocks (local-dev,
#       clean-output, precedence, items-draft, workflow-cloud-agent | workflow-local).
#       Parts not given are removed; own rules outside the blocks are kept.
#
# Exit codes: 0 ok, 1 verify found new entries / go-live missing, 2 usage error,
# 3 named line or item not found, 4 not a git repo or no .credo yet, 5 refused
# (tracked file, foreign key) - ask the user.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=credo-extern-lib.sh
. "$SCRIPT_DIR/credo-extern-lib.sh"
TEMPLATES="$SCRIPT_DIR/../templates/extern"

die() { # code message
    echo "credo-extern: $2" >&2
    exit "$1"
}

toplevel() { # dir -> repo toplevel or exit 4
    local d="${1:-.}" top
    [ -d "$d" ] || die 4 "no such directory: $d"
    top=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || top=""
    [ -n "$top" ] || die 4 "not inside a git repository: $d"
    printf '%s\n' "$top"
}

exclude_file() { # top -> path of info/exclude (common dir, also from a worktree)
    local p
    p=$(git -C "$1" rev-parse --git-path info/exclude 2>/dev/null) || return 1
    case "$p" in /*) ;; *) p="$1/$p" ;; esac
    printf '%s\n' "$p"
}

is_tracked() { # top path
    [ -n "$(git -C "$1" ls-files -- "$2" 2>/dev/null | head -n 1)" ]
}

# foreign_exclude_lines <file> - non-comment lines outside the credo managed blocks
foreign_exclude_lines() {
    [ -f "$1" ] || return 0
    awk '
        /^# >>> credo / { inb = 1; next }
        /^# <<< credo / { inb = 0; next }
        inb { next }
        /^[[:space:]]*(#|$)/ { next }
        { print }
    ' "$1"
}

TEAM_AI_NAMES=(.claude CLAUDE.md AGENTS.md GEMINI.md .gemini .cursor .cursorrules .windsurfrules .github/copilot-instructions.md .clinerules .continue .codex .aider.conf.yml)

is_broad() { # exclude line -> 0 when it hides a team AI file name
    local norm="$1" name
    case "$norm" in '!'*) return 1 ;; esac
    norm="${norm#/}"
    norm="${norm#\*\*/}"
    norm="${norm%/\*\*}"
    norm="${norm%/}"
    [ -n "$norm" ] || return 1
    for name in "${TEAM_AI_NAMES[@]}"; do
        # shellcheck disable=SC2053
        [[ "$name" == $norm ]] && return 0
    done
    return 1
}

remote_org() { # top -> host/org or none
    local url rest host path
    url=$(git -C "$1" remote get-url origin 2>/dev/null) || url=""
    if [ -z "$url" ]; then
        url=$(git -C "$1" remote 2>/dev/null | head -n 1)
        [ -n "$url" ] && url=$(git -C "$1" remote get-url "$url" 2>/dev/null)
    fi
    [ -n "$url" ] || { echo none; return; }
    case "$url" in
        *://*)
            rest="${url#*://}"
            rest="${rest#*@}"
            host="${rest%%/*}"
            host="${host%%:*}"
            path="${rest#*/}"
            ;;
        *@*:* | *:*)
            rest="${url#*@}"
            host="${rest%%:*}"
            path="${rest#*:}"
            ;;
        *) echo none; return ;;
    esac
    path="${path#/}"
    echo "$host/${path%%/*}"
}

plugin_installed() { # name -> installed|missing
    local json="${CREDO_PLUGINS_JSON:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json}"
    if grep -q "\"$1@" "$json" 2>/dev/null; then echo installed; else echo missing; fi
}

cmd_preflight() {
    local top credo xf n strong=0 p
    top=$(toplevel "${1:-.}") || exit 4
    echo "repo: $top"
    echo "remote_org: $(remote_org "$top")"
    credo="$top/.credo"
    if [ -d "$credo" ]; then echo "credo_dir: present"; else echo "credo_dir: missing"; fi
    if credo_extern_enabled "$credo"; then echo "extern_mode: on"; else echo "extern_mode: off"; fi
    if is_tracked "$top" CLAUDE.md; then
        echo "claude_md: tracked"
    elif [ -f "$top/CLAUDE.md" ]; then
        echo "claude_md: local"
    else
        echo "claude_md: none"
    fi
    for p in "${TEAM_AI_NAMES[@]}" CLAUDE.local.md; do
        is_tracked "$top" "$p" && echo "tracked_ai_file: $p"
    done
    for p in DOGMA-PERMISSIONS.md CLAUDE.local.md CLAUDE GUIDES .credo; do
        is_tracked "$top" "$p" && echo "tracked_local_target: $p"
    done
    xf=$(exclude_file "$top")
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        is_broad "$p" && echo "broad_exclude: $p"
    done < <(foreign_exclude_lines "$xf")
    echo "dogma: $(plugin_installed dogma)"
    echo "hydra: $(plugin_installed hydra)"
    # cloud-agent signals, local data only
    if ls "$top"/.github/workflows/*.y*ml >/dev/null 2>&1 &&
        grep -qE 'anthropics/claude-code-(base-)?action|openai/codex-action|copilot' "$top"/.github/workflows/*.y*ml 2>/dev/null; then
        echo "cloud_signal: workflow"
        strong=$((strong + 1))
    fi
    if git -C "$top" for-each-ref refs/remotes --format='%(refname:short)' 2>/dev/null |
        grep -qE '(^|/)(claude|codex|copilot|cursor|devin|jules)[/_-]'; then
        echo "cloud_signal: agent-branches"
        strong=$((strong + 1))
    fi
    if git -C "$top" log -300 --format='%an %ae%n%b' 2>/dev/null |
        grep -qiE 'claude\[bot\]|Co-Authored-By: Claude|copilot-swe-agent|devin-ai-integration|google-labs-jules|chatgpt-codex'; then
        echo "cloud_signal: agent-commits"
        strong=$((strong + 1))
    fi
    for p in AGENTS.md .github/copilot-instructions.md .devin .jules; do
        if is_tracked "$top" "$p"; then
            echo "cloud_signal: agent-files (weak)"
            break
        fi
    done
    echo "cloud_strong: $strong"
    if [ "$strong" -ge 2 ]; then echo "cloud_recommendation: cloud-agent"; else echo "cloud_recommendation: ask"; fi
    n=$(git -C "$top" status --porcelain --untracked-files=all 2>/dev/null | grep -c .)
    echo "porcelain_entries: $n"
}

cmd_snapshot() {
    local top
    [ $# -eq 2 ] || die 2 "usage: snapshot <dir> <file>"
    top=$(toplevel "$1") || exit 4
    git -C "$top" status --porcelain --untracked-files=all > "$2" || die 1 "cannot write $2"
}

cmd_verify() {
    local top now old new hidden
    [ $# -eq 2 ] || die 2 "usage: verify <dir> <file>"
    [ -f "$2" ] || die 3 "no snapshot: $2"
    top=$(toplevel "$1") || exit 4
    now=$(git -C "$top" status --porcelain --untracked-files=all | LC_ALL=C sort)
    old=$(LC_ALL=C sort "$2")
    new=$(LC_ALL=C comm -13 <(printf '%s\n' "$old") <(printf '%s\n' "$now") | grep .)
    hidden=$(LC_ALL=C comm -23 <(printf '%s\n' "$old") <(printf '%s\n' "$now") | grep .)
    [ -z "$hidden" ] || printf '%s\n' "$hidden" | sed 's/^/hidden: /'
    if [ -n "$new" ]; then
        printf '%s\n' "$new" | sed 's/^/new: /'
        return 1
    fi
    echo "unchanged: no new entries in git status"
}

part_line() { # part -> exclude line
    case "$1" in
        dogma-permissions) echo /DOGMA-PERMISSIONS.md ;;
        claude-dir) echo /CLAUDE/ ;;
        guides-dir) echo /GUIDES/ ;;
        claude-local) echo /CLAUDE.local.md ;;
        claude-md) echo /CLAUDE.md ;;
        *) return 1 ;;
    esac
}

cmd_excludes() {
    local top xf tmp part line lines=()
    [ $# -ge 2 ] || die 2 "usage: excludes <dir> <part>..."
    top=$(toplevel "$1") || exit 4
    shift
    for part in "$@"; do
        line=$(part_line "$part") || die 2 "unknown part: $part (dogma-permissions, claude-dir, guides-dir, claude-local, claude-md)"
        if is_tracked "$top" "${line#/}"; then
            echo "skipped (tracked by the repo): $line"
            continue
        fi
        lines+=("$line")
    done
    xf=$(exclude_file "$top") || die 4 "no git dir"
    mkdir -p "$(dirname "$xf")"
    [ -f "$xf" ] || : > "$xf"
    tmp="$xf.credo-extern.tmp.$$"
    awk -v b="$CREDO_EXTERN_BLOCK_BEGIN" -v e="$CREDO_EXTERN_BLOCK_END" '
        $0 == b { inb = 1; next }
        $0 == e { inb = 0; next }
        inb { next }
        { print }
    ' "$xf" > "$tmp"
    if [ "${#lines[@]}" -gt 0 ]; then
        {
            printf '%s\n' "$CREDO_EXTERN_BLOCK_BEGIN"
            printf '%s\n' "${lines[@]}"
            printf '%s\n' "$CREDO_EXTERN_BLOCK_END"
        } >> "$tmp"
    fi
    mv -f "$tmp" "$xf"
    for line in "${lines[@]}"; do echo "excluded: $line"; done
}

cmd_unexclude() {
    local top xf tmp line foreign
    [ $# -ge 2 ] || die 2 "usage: unexclude <dir> <line>..."
    top=$(toplevel "$1") || exit 4
    shift
    xf=$(exclude_file "$top") || die 4 "no git dir"
    foreign=$(foreign_exclude_lines "$xf")
    for line in "$@"; do
        printf '%s\n' "$foreign" | grep -qxF -- "$line" || die 3 "not a foreign exclude line: $line (nothing changed)"
    done
    tmp="$xf.credo-extern.tmp.$$"
    cp "$xf" "$tmp"
    for line in "$@"; do
        awk -v l="$line" '
            /^# >>> credo / { inb = 1 }
            /^# <<< credo / { inb = 0; print; next }
            !inb && $0 == l { print "#credo-extern-removed: " $0; next }
            { print }
        ' "$tmp" > "$tmp.2" && mv -f "$tmp.2" "$tmp"
        echo "removed: $line"
    done
    mv -f "$tmp" "$xf"
}

strip_extern_block() { # file -> stdout without the managed extern block
    awk -v b="$CREDO_EXTERN_BLOCK_BEGIN" -v e="$CREDO_EXTERN_BLOCK_END" '
        $0 == b { inb = 1; next }
        $0 == e { inb = 0; next }
        inb { next }
        { print }
    ' "$1"
}

cmd_enable() {
    local top cfg workflow="" local_dev=true mcp_allow="" tmp
    [ $# -ge 1 ] || die 2 "usage: enable <dir> --workflow cloud-agent|local [--local-dev on|off] [--mcp-allow <regex>]"
    top=$(toplevel "$1") || exit 4
    shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --workflow) workflow="${2:-}"; shift 2 ;;
            --local-dev)
                case "${2:-}" in on) local_dev=true ;; off) local_dev=false ;; *) die 2 "--local-dev on|off" ;; esac
                shift 2
                ;;
            --mcp-allow) mcp_allow="${2:-}"; shift 2 ;;
            *) die 2 "unknown option: $1" ;;
        esac
    done
    case "$workflow" in cloud-agent | local) ;; *) die 2 "--workflow cloud-agent|local" ;; esac
    cfg="$top/.credo/config"
    [ -f "$cfg" ] || die 4 "no $cfg yet - run credo-init.sh first (CREDO_LOCAL_ONLY=1)"
    if strip_extern_block "$cfg" | grep -q '^extern:'; then
        die 5 "$cfg already has its own extern: key outside the managed block - ask the user"
    fi
    tmp="$cfg.credo-extern.tmp.$$"
    strip_extern_block "$cfg" > "$tmp"
    {
        printf '%s\n' "$CREDO_EXTERN_BLOCK_BEGIN"
        printf 'extern:\n  enabled: true\n  workflow: %s\n  local_dev: %s\n' "$workflow" "$local_dev"
        [ -z "$mcp_allow" ] || printf "  mcp_allow: '%s'\n" "${mcp_allow//\'/\'\'}"
        printf '%s\n' "$CREDO_EXTERN_BLOCK_END"
    } >> "$tmp"
    mv -f "$tmp" "$cfg"
    echo "extern mode on: workflow $workflow, local-dev guard $local_dev ($cfg)"
}

cmd_disable() {
    local top cfg tmp
    top=$(toplevel "${1:-.}") || exit 4
    cfg="$top/.credo/config"
    [ -f "$cfg" ] || { echo "extern mode off (no project config)"; return 0; }
    tmp="$cfg.credo-extern.tmp.$$"
    strip_extern_block "$cfg" > "$tmp"
    mv -f "$tmp" "$cfg"
    echo "extern mode off ($cfg)"
}

cmd_status() {
    local top cfg v
    top=$(toplevel "${1:-.}") || exit 4
    cfg="$top/.credo/config"
    if credo_extern_enabled "$top/.credo"; then echo "enabled: true"; else echo "enabled: false"; fi
    v=$(credo_extern_value "$cfg" workflow); echo "workflow: ${v:-none}"
    v=$(credo_extern_value "$cfg" local_dev); echo "local_dev: ${v:-false}"
    v=$(credo_extern_value "$cfg" mcp_allow); [ -z "$v" ] || echo "mcp_allow: $v"
}

cmd_active() {
    local top sid dir
    [ $# -ge 1 ] || die 2 "usage: active <dir> [<id>|--clear]"
    top=$(toplevel "$1") || exit 4
    dir="$top/.credo"
    sid=$(credo_extern_session_id)
    [ -n "$sid" ] || die 2 "no session id (CREDO_SESSION_ID / CLAUDE_CODE_SESSION_ID)"
    case "${2:-}" in
        '') credo_extern_active_item "$dir" "$sid" ;;
        --clear)
            [ -f "$dir/extern/active/$sid" ] && : > "$dir/extern/active/$sid"
            echo "active item cleared"
            ;;
        *[!0-9]*) die 2 "item id must be a number: $2" ;;
        *)
            mkdir -p "$dir/extern/active"
            printf '%s\n' "$2" > "$dir/extern/active/$sid"
            echo "active item: $2"
            ;;
    esac
}

cmd_golive() {
    local top file
    [ $# -eq 2 ] || die 2 "usage: go-live <dir> <id>"
    top=$(toplevel "$1") || exit 4
    file=$(credo_extern_item_file "$top/.credo" "$2")
    [ -n "$file" ] || { echo "item $2 not found"; return 3; }
    if credo_extern_has_golive "$file"; then echo "go-live: yes ($file)"; return 0; fi
    echo "go-live: no ($file)"
    return 1
}

CL_BEGIN="<!-- >>> credo extern (managed - do not edit) -->"
CL_END="<!-- <<< credo extern (managed) -->"

cmd_claude_local() {
    local top file imp target own kept=() add=() tmp n
    [ $# -ge 2 ] || die 2 "usage: claude-local <dir> <@import>..."
    top=$(toplevel "$1") || exit 4
    shift
    file="$top/CLAUDE.local.md"
    is_tracked "$top" CLAUDE.local.md && die 5 "CLAUDE.local.md is tracked by the repo - never edit a team file; ask the user"
    for imp in "$@"; do
        case "$imp" in @?*) ;; *) die 2 "not an @import: $imp" ;; esac
    done
    own=""
    if [ -f "$file" ]; then
        own=$(awk -v b="$CL_BEGIN" -v e="$CL_END" '$0 == b { inb = 1; next } $0 == e { inb = 0; next } !inb { print }' "$file")
    fi
    for imp in "$@"; do
        if [ -n "$own" ] && printf '%s\n' "$own" | grep -qxF -- "$imp"; then
            kept+=("$imp")
            continue
        fi
        target="${imp#@}"
        # shellcheck disable=SC2088 # a literal "~/" prefix of the import, expanded here
        case "$target" in
            "~/"*) target="$HOME/${target#\~/}" ;;
            /*) ;;
            *) target="$top/$target" ;;
        esac
        if [ ! -f "$target" ]; then
            echo "skipped (file missing): $imp"
            continue
        fi
        add+=("$imp")
    done
    tmp="$file.credo-extern.tmp.$$"
    if [ -n "$own" ]; then
        printf '%s\n' "$own" | awk '{ lines[NR] = $0 } END { n = NR; while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print lines[i] }' > "$tmp"
    else
        printf '# Local agent rules (not versioned)\n' > "$tmp"
    fi
    if [ "${#add[@]}" -gt 0 ]; then
        {
            printf '\n%s\n' "$CL_BEGIN"
            printf '%s\n' "${add[@]}"
            printf '%s\n' "$CL_END"
        } >> "$tmp"
    fi
    mv -f "$tmp" "$file"
    for imp in "${kept[@]}"; do echo "kept (already present): $imp"; done
    for imp in "${add[@]}"; do echo "imported: $imp"; done
    if [ -n "$own" ]; then
        n=$(printf '%s\n' "$own" | grep -c '[^[:space:]]')
        echo "existing content kept: $n lines (review them for conflicts with the imports)"
    fi
}

cmd_items_draft() {
    local top base
    [ $# -eq 3 ] || die 2 "usage: items-draft <dir> <id> <slug>"
    case "$2" in '' | *[!0-9]*) die 2 "id must be a number: $2" ;; esac
    [[ "$3" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die 2 "slug must be lowercase kebab-case: $3"
    top=$(toplevel "$1") || exit 4
    [ -d "$top/.credo" ] || die 4 "no .credo in $top - run credo-init.sh first"
    base="$top/.credo/items-draft/$2-$3"
    mkdir -p "$base/local" "$base/draft/build"
    echo "items-draft: $base/{local,draft,draft/build}"
}

RULE_PARTS=(local-dev clean-output precedence items-draft workflow-cloud-agent workflow-local)

cmd_rules_pack() {
    local top rules tmp part p cloud=0 localwf=0
    [ $# -ge 2 ] || die 2 "usage: rules-pack <dir> <part>..."
    top=$(toplevel "$1") || exit 4
    shift
    for part in "$@"; do
        case " ${RULE_PARTS[*]} " in *" $part "*) ;; *) die 2 "unknown part: $part (${RULE_PARTS[*]})" ;; esac
        [ -f "$TEMPLATES/rules-$part.md" ] || die 1 "template missing: $TEMPLATES/rules-$part.md"
        [ "$part" = workflow-cloud-agent ] && cloud=1
        [ "$part" = workflow-local ] && localwf=1
    done
    [ $((cloud + localwf)) -le 1 ] || die 2 "choose one workflow part, not both"
    [ -d "$top/.credo" ] || die 4 "no .credo in $top - run credo-init.sh first"
    rules="$top/.credo/RULES.md"
    tmp="$rules.credo-extern.tmp.$$"
    if [ -f "$rules" ]; then
        awk '
            /^<!-- >>> credo extern: [a-z-]+ \(managed\) -->$/ { inb = 1; next }
            /^<!-- <<< credo extern: [a-z-]+ -->$/ { inb = 0; next }
            inb { next }
            { lines[++n] = $0 }
            END { while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print lines[i] }
        ' "$rules" > "$tmp"
    else
        printf '# credo project rules (local, extern mode)\n\n<!-- Local only: .credo/ is git-excluded in this project. Own rules go outside the managed blocks. -->\n' > "$tmp"
    fi
    for p in "${RULE_PARTS[@]}"; do
        for part in "$@"; do
            [ "$part" = "$p" ] || continue
            {
                printf '\n<!-- >>> credo extern: %s (managed) -->\n' "$p"
                cat "$TEMPLATES/rules-$p.md"
                printf '<!-- <<< credo extern: %s -->\n' "$p"
            } >> "$tmp"
            echo "rules: $p"
            break
        done
    done
    mv -f "$tmp" "$rules"
}

sub="${1:-}"
[ $# -gt 0 ] && shift
case "$sub" in
    preflight) cmd_preflight "$@" ;;
    snapshot) cmd_snapshot "$@" ;;
    verify) cmd_verify "$@" ;;
    excludes) cmd_excludes "$@" ;;
    unexclude) cmd_unexclude "$@" ;;
    enable) cmd_enable "$@" ;;
    disable) cmd_disable "$@" ;;
    status) cmd_status "$@" ;;
    active) cmd_active "$@" ;;
    go-live) cmd_golive "$@" ;;
    claude-local) cmd_claude_local "$@" ;;
    items-draft) cmd_items_draft "$@" ;;
    rules-pack) cmd_rules_pack "$@" ;;
    *) die 2 "usage: credo-extern.sh preflight|snapshot|verify|excludes|unexclude|enable|disable|status|active|go-live|claude-local|items-draft|rules-pack ..." ;;
esac
