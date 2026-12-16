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
#   credo-extern.sh guide-init <dir> [--force]
#       Copy the GO-LIVE guide template to .credo/go-live-guide.md (exit 5 when it
#       exists; --force overwrites).
#   credo-extern.sh guide-set <dir> <section> <key> <value>
#       Set an entry of the guide (sections review, comment, issue, idea, bug, handover,
#       marking, fallback). A key other than step replaces its old value; "step" (or
#       "step [kind,...]") appends a step. Add "(optional, if allowed)" to the value of
#       a step the person may lack the rights for.
#   credo-extern.sh guide-unset <dir> <section> <key>
#       Remove every entry of that key in the section ("step" removes all steps).
#   credo-extern.sh guide [dir]
#       Print the guide's entries ("<section> <key>[ [kinds]]: <value>[ (optional)]");
#       exit 3 with the default note when the project has no guide.
#   credo-extern.sh guide-get <dir> <section> <key>
#       Print one key of a section (path, decisions, format, fields, labels, search,
#       footer, note), for example the issue format or the duplicate-search read tool
#       before the go-live. idea and bug fall back to the issue section when they have
#       none; exit 1 when the key is unset or "none", 3 without a guide.
#   credo-extern.sh guide-sources [dir]
#       List the tracked team docs to read when proposing a guide (agent files, skills,
#       contributing, issue and PR templates).
#   credo-extern.sh guide-steps <dir> <action> [--decision <kind>]
#       The checklist of an action (review, comment, issue, idea, bug, handover) for the
#       item's "## GO-LIVE steps" section: "- [ ] <step id>: <text>".
#   credo-extern.sh guide-check <dir> <id> <action> [--decision <kind>]
#       Check that item <id> ticks every step of the action: "- [x] <step id>" for each
#       step; an optional one may be "- [-] <step id> ... skipped: <note>". Exit 1 when a
#       step is missing, 3 when the item does not exist; no guide -> exit 0 (default).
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
    if [ -f "$credo/go-live-guide.md" ]; then echo "go_live_guide: present"; else echo "go_live_guide: none"; fi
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
    if [ -f "$top/.credo/go-live-guide.md" ]; then echo "go_live_guide: present"; else echo "go_live_guide: none"; fi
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

# --- GO-LIVE guide -----------------------------------------------------------------------
GUIDE_SECTIONS=(review comment issue idea bug handover marking fallback)
GUIDE_ACTIONS=(review comment issue idea bug handover)

guide_of() { # top -> guide path (may not exist)
    printf '%s\n' "$1/.credo/go-live-guide.md"
}

need_section() { # name
    case " ${GUIDE_SECTIONS[*]} " in *" $1 "*) ;; *) die 2 "unknown section: $1 (${GUIDE_SECTIONS[*]})" ;; esac
}

GUIDE_NOTE="no GO-LIVE guide (.credo/go-live-guide.md): default write path gh/git, no hand-over steps"

cmd_guide_init() {
    local top g force=0
    [ $# -ge 1 ] || die 2 "usage: guide-init <dir> [--force]"
    top=$(toplevel "$1") || exit 4
    [ "${2:-}" = --force ] && force=1
    [ -d "$top/.credo" ] || die 4 "no .credo in $top - run credo-init.sh first"
    g=$(guide_of "$top")
    if [ -f "$g" ] && [ "$force" = 0 ]; then
        die 5 "$g exists - edit it with guide-set, or pass --force to start over"
    fi
    cp "$TEMPLATES/go-live-guide.md" "$g" || die 1 "cannot write $g"
    echo "guide: $g"
}

# guide_edit <guide> <section> <key> <value> <mode set|append|unset>
guide_edit() {
    local g="$1" tmp="$1.credo-extern.tmp.$$"
    GE_VAL="$4" awk -v sec="$2" -v key="$3" -v mode="$5" '
        function visible(l,   out, p) {
            out = ""
            while (1) {
                if (cm) { p = index(l, "-->"); if (!p) return out; l = substr(l, p + 3); cm = 0 }
                p = index(l, "<!--"); if (!p) return out l
                out = out substr(l, 1, p - 1); l = substr(l, p + 4); cm = 1
            }
        }
        function entkey(v,   e, c, k) {
            if (v !~ /^[[:space:]]*-[[:space:]]+[a-z][a-z-]*([[:space:]]*\[[^]]*\])?:/) return ""
            e = v; sub(/^[[:space:]]*-[[:space:]]+/, "", e)
            c = index(e, ":"); k = substr(e, 1, c - 1); sub(/[[:space:]]*\[.*$/, "", k)
            return k
        }
        {
            lines[++n] = $0
            v = visible($0)
            if (v ~ /^##[[:space:]]+[A-Za-z]/) {
                s = v; sub(/^##[[:space:]]+/, "", s); sub(/[^A-Za-z-].*$/, "", s)
                cur = tolower(s)
                if (cur == sec && !h) h = n
                next
            }
            if (v ~ /^#[[:space:]]/) { cur = ""; next }
            if (cur != sec) next
            k = entkey(v)
            if (k == "") next
            le = n
            if (k == basekey) hit[n] = 1
        }
        BEGIN { val = ENVIRON["GE_VAL"]; basekey = key; sub(/[[:space:]]*\[.*$/, "", basekey) }
        END {
            newl = "- " key ": " val
            at = le ? le : h
            first = 1
            for (i = 1; i <= n; i++) {
                if (hit[i]) {
                    if (mode == "unset") continue
                    if (mode == "set") { if (first) { print newl; first = 0 }; continue }
                }
                print lines[i]
                if (i == at && mode != "unset" && (mode == "append" || first)) {
                    if (!le) print ""
                    print newl; first = 0
                }
            }
            if (!h && mode != "unset") printf "\n## %s\n\n%s\n", sec, newl
        }
    ' "$g" > "$tmp" && mv -f "$tmp" "$g"
}

cmd_guide_set() {
    local top g sec key val
    [ $# -eq 4 ] || die 2 "usage: guide-set <dir> <section> <key> <value>"
    top=$(toplevel "$1") || exit 4
    sec="$2" key="$3" val="$4"
    need_section "$sec"
    [[ "$key" =~ ^(path|decisions|format|fields|labels|search|footer|note|step([[:space:]]*\[[a-z0-9,_-]+\])?)$ ]] ||
        die 2 "unknown key: $key (path, decisions, format, fields, labels, search, footer, note, step, step [kind,...])"
    case "$val" in '' | *$'\n'*) die 2 "value must be one non-empty line" ;; esac
    g=$(guide_of "$top")
    [ -f "$g" ] || die 4 "no guide yet - run guide-init first"
    case "$key" in
        step*) guide_edit "$g" "$sec" "$key" "$val" append ;;
        *) guide_edit "$g" "$sec" "$key" "$val" set ;;
    esac
    echo "guide: $sec $key: $val"
}

cmd_guide_unset() {
    local top g
    [ $# -eq 3 ] || die 2 "usage: guide-unset <dir> <section> <key>"
    top=$(toplevel "$1") || exit 4
    need_section "$2"
    g=$(guide_of "$top")
    [ -f "$g" ] || die 4 "no guide yet - run guide-init first"
    guide_edit "$g" "$2" "$3" "" unset
    echo "guide: $2 $3 removed"
}

cmd_guide() {
    local top g
    top=$(toplevel "${1:-.}") || exit 4
    g=$(guide_of "$top")
    if [ ! -f "$g" ]; then
        echo "$GUIDE_NOTE"
        return 3
    fi
    credo_extern_guide_entries "$g" | awk -F '\t' '{
        k = $2; if ($3 != "") k = k " [" $3 "]"
        printf "%s %s: %s%s\n", $1, k, $5, ($4 == 1 ? " (optional, if allowed)" : "")
    }'
}

# guide-get <dir> <section> <key> - the value of one key (several entries joined with
# ", "). idea and bug fall back to the issue section when they have no section of their
# own, as guide-steps does. Exit 1 when the key is unset or "none", 3 without a guide.
cmd_guide_get() {
    local top g sec key main
    [ $# -eq 3 ] || die 2 "usage: guide-get <dir> <section> <key>"
    top=$(toplevel "$1") || exit 4
    sec="$2" key="$3"
    need_section "$sec"
    [[ "$key" =~ ^(path|decisions|format|fields|labels|search|footer|note)$ ]] ||
        die 2 "unknown key: $key (path, decisions, format, fields, labels, search, footer, note)"
    g=$(guide_of "$top")
    if [ ! -f "$g" ]; then
        echo "$GUIDE_NOTE" >&2
        return 3
    fi
    main="$sec"
    case "$sec" in
        idea | bug) credo_extern_guide_entries "$g" | cut -f1 | grep -qx "$sec" || main=issue ;;
    esac
    credo_extern_guide_entries "$g" | awk -F '\t' -v sec="$main" -v key="$key" '
        $1 == sec && $2 == key && tolower($5) !~ /^none([[:space:]]|\(|$)/ { v = (v == "" ? $5 : v ", " $5) }
        END { if (v == "") exit 1; print v }
    '
}

cmd_guide_sources() {
    local top
    top=$(toplevel "${1:-.}") || exit 4
    git -C "$top" ls-files 2>/dev/null | grep -E -i '^(CLAUDE\.md|AGENTS\.md|GEMINI\.md|CONTRIBUTING(\.[a-z]+)?|\.github/CONTRIBUTING(\.[a-z]+)?|docs/CONTRIBUTING(\.[a-z]+)?|\.github/copilot-instructions\.md|\.github/(ISSUE_TEMPLATE/.*|PULL_REQUEST_TEMPLATE.*|pull_request_template.*|ISSUE_TEMPLATE\.md)|(\.claude|\.agents|\.codex)/(skills|commands|agents)/.*\.md|docs/.*(issue|review|contribut|workflow|label|triage).*\.md|\.mcp\.json|\.claude/settings\.json)$' |
        sed 's/^/source: /'
}

# guide_steps_tsv <guide> <action> - the steps of an action:
#   <step id> <optional 0|1> <conditions or -> <text>
guide_steps_tsv() {
    local g="$1" action="$2" main="$2"
    case "$action" in
        idea | bug)
            credo_extern_guide_entries "$g" | cut -f1 | grep -qx "$action" || main=issue
            ;;
    esac
    credo_extern_guide_entries "$g" | awk -F '\t' -v OFS='\t' -v action="$action" -v main="$main" '
        { sec[NR] = $1; key[NR] = $2; cond[NR] = $3; opt[NR] = $4; val[NR] = $5; n = NR }
        function emit(id, o, c, t) { print id, o, (c == "" ? "-" : c), t }
        function steps_of(s,   i, k) {
            k = 0
            for (i = 1; i <= n; i++) if (sec[i] == s && key[i] == "step") { k++; emit(s "." k, opt[i], cond[i], val[i]) }
        }
        function first(s, kk,   i) { for (i = 1; i <= n; i++) if (sec[i] == s && key[i] == kk) return val[i]; return "" }
        function used(v) { return v != "" && tolower(v) !~ /^none([[:space:]]|\(|$)/ }
        END {
            p = ""
            for (i = 1; i <= n; i++) if (sec[i] == main && key[i] == "path" && used(val[i])) p = (p == "" ? val[i] : p ", " val[i])
            if (p == "") p = "gh/git (default)"
            emit(main ".path", 0, "", "write through " p)
            if (main == "issue" || main == "idea" || main == "bug") {
                v = first(main, "format"); if (used(v)) emit(main ".format", 0, "", "follow the format of " v)
                v = first(main, "fields"); if (used(v)) emit(main ".fields", 0, "", "fill the mandatory fields: " v)
                v = first(main, "labels"); if (used(v)) emit(main ".labels", 0, "", "set the labels: " v)
            }
            steps_of(main)
            if (action == "review") steps_of("handover")
            if (action != "handover") {
                v = first("marking", "footer"); if (used(v)) emit("marking.footer", 0, "", "add the marking: " v)
            }
        }
    '
}

need_action() { # name
    case " ${GUIDE_ACTIONS[*]} " in *" $1 "*) ;; *) die 2 "unknown action: $1 (${GUIDE_ACTIONS[*]})" ;; esac
}

# check_decision <guide> <decision> - the kind must be one of the review's decisions
# (when the guide lists them).
check_decision() {
    local kinds
    [ -n "$2" ] || return 0
    kinds=$(credo_extern_guide_entries "$1" | awk -F '\t' '$1 == "review" && $2 == "decisions" { print $5; exit }')
    [ -n "$kinds" ] || return 0
    printf '%s\n' "$kinds" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]' | grep -qxF -- "$2" ||
        die 2 "unknown decision kind: $2 (the guide lists: $kinds)"
}

# step_applies <conditions> <decision> - 0 when the step applies to this decision.
step_applies() {
    [ -n "$1" ] || return 0
    [ -n "$2" ] || return 2
    case ",$1," in *",$2,"*) return 0 ;; *) return 1 ;; esac
}

parse_decision() { # args after the action -> DECISION
    DECISION=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --decision) DECISION=$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]'); shift 2 ;;
            *) die 2 "unknown option: $1" ;;
        esac
    done
}

cmd_guide_steps() {
    local top g action id opt cond text rc
    [ $# -ge 2 ] || die 2 "usage: guide-steps <dir> <action> [--decision <kind>]"
    top=$(toplevel "$1") || exit 4
    action="$2"
    need_action "$action"
    shift 2
    parse_decision "$@"
    g=$(guide_of "$top")
    if [ ! -f "$g" ]; then
        echo "# $GUIDE_NOTE"
        return 0
    fi
    check_decision "$g" "$DECISION"
    echo "## GO-LIVE steps"
    echo ""
    echo "<!-- $action${DECISION:+ ($DECISION)}, from .credo/go-live-guide.md; tick [x] when done, an optional step may be [-] with skipped: <note> -->"
    while IFS=$'\t' read -r id opt cond text; do
        [ -n "$id" ] || continue
        [ "$cond" = - ] && cond=""
        step_applies "$cond" "$DECISION"; rc=$?
        [ "$rc" = 1 ] && continue
        [ "$rc" = 2 ] && text="$text (only for: $cond)"
        [ "$opt" = 1 ] && text="$text (optional, if allowed)"
        printf -- '- [ ] %s: %s\n' "$id" "$text"
    done < <(guide_steps_tsv "$g" "$action")
    credo_extern_guide_entries "$g" | awk -F '\t' '
        $1 == "fallback" { printf "<!-- fallback %s: %s -->\n", $2, $5 }
    '
}

cmd_guide_check() {
    local top g file action id opt cond text rc mark missing=0 seen=0
    [ $# -ge 3 ] || die 2 "usage: guide-check <dir> <id> <action> [--decision <kind>]"
    top=$(toplevel "$1") || exit 4
    case "$2" in '' | *[!0-9]*) die 2 "item id must be a number: $2" ;; esac
    action="$3"
    need_action "$action"
    file=$(credo_extern_item_file "$top/.credo" "$2")
    [ -n "$file" ] || { echo "item $2 not found"; return 3; }
    shift 3
    parse_decision "$@"
    g=$(guide_of "$top")
    if [ ! -f "$g" ]; then
        echo "ok: $GUIDE_NOTE"
        return 0
    fi
    check_decision "$g" "$DECISION"
    while IFS=$'\t' read -r id opt cond text; do
        [ -n "$id" ] || continue
        seen=$((seen + 1))
        [ "$cond" = - ] && cond=""
        step_applies "$cond" "$DECISION"; rc=$?
        if [ "$rc" = 1 ]; then continue; fi
        if [ "$rc" = 2 ]; then
            echo "conditional: $id (only for: $cond; pass --decision to check it)"
            continue
        fi
        mark=$(awk -v id="$id" '
            {
                l = $0; sub(/^[[:space:]]*-[[:space:]]+/, "", l)
                m = substr(l, 1, 3)
                if (m != "[x]" && m != "[X]" && m != "[-]") next
                r = substr(l, 4); sub(/^[[:space:]]+/, "", r)
                if (index(r, id) != 1) next
                c = substr(r, length(id) + 1, 1)
                if (c != "" && c != ":" && c != " ") next
                if (m == "[-]") { if (r ~ /skipped:[[:space:]]*[^[:space:]]/) { print "skip"; exit } else { print "skipnote"; exit } }
                print "done"; exit
            }
        ' "$file")
        case "$mark" in
            done) echo "ok: $id" ;;
            skip)
                if [ "$opt" = 1 ]; then echo "skipped: $id (optional)"; else echo "missing: $id: $text (a required step cannot be skipped)"; missing=1; fi
                ;;
            skipnote) echo "missing: $id: $text (skipped without a 'skipped: <note>')"; missing=1 ;;
            *) echo "missing: $id: $text"; missing=1 ;;
        esac
    done < <(guide_steps_tsv "$g" "$action")
    if [ "$seen" = 0 ]; then
        echo "missing: cannot read the steps of $action from $g (awk error?)"
        return 1
    fi
    return "$missing"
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
    guide-init) cmd_guide_init "$@" ;;
    guide-set) cmd_guide_set "$@" ;;
    guide-unset) cmd_guide_unset "$@" ;;
    guide) cmd_guide "$@" ;;
    guide-get) cmd_guide_get "$@" ;;
    guide-sources) cmd_guide_sources "$@" ;;
    guide-steps) cmd_guide_steps "$@" ;;
    guide-check) cmd_guide_check "$@" ;;
    *) die 2 "usage: credo-extern.sh preflight|snapshot|verify|excludes|unexclude|enable|disable|status|active|go-live|claude-local|items-draft|rules-pack|guide-init|guide-set|guide-unset|guide|guide-get|guide-sources|guide-steps|guide-check ..." ;;
esac
