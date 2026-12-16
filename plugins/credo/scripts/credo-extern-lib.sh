#!/bin/bash
# credo-extern-lib.sh - shared helpers for the extern mode (/credo:setup-for-extern).
#
# Sourced by scripts/credo-extern.sh and hooks/credo-extern-guard.sh. Pure bash + awk +
# find, no python, so the guard stays fast.
#
# The extern mode lives ONLY in the project config (<repo>/.credo/config), inside the
# managed block written by `credo-extern.sh enable`:
#
#   # >>> credo extern (managed - do not edit)
#   extern:
#     enabled: true
#     workflow: cloud-agent      # cloud-agent | local
#     local_dev: true            # the local-dev guard is on
#   # <<< credo extern (managed)
#
# A global or profile config never switches it on: the guard reads the project file
# only, so default credo behaviour is never affected.

# shellcheck disable=SC2034 # used by the sourcing scripts
CREDO_EXTERN_BLOCK_BEGIN="# >>> credo extern (managed - do not edit)"
# shellcheck disable=SC2034
CREDO_EXTERN_BLOCK_END="# <<< credo extern (managed)"

# credo_extern_value <config file> <key> - print the value of extern.<key> (quotes and
# trailing comments stripped); empty when the file, the extern: block or the key is
# missing.
credo_extern_value() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 0
    awk -v k="$key" '
        /^extern:[[:space:]]*(#.*)?$/ { inb = 1; next }
        inb && /^[^[:space:]#]/ { inb = 0 }
        inb {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (index(line, k ":") != 1) next
            val = substr(line, length(k) + 2)
            sub(/[[:space:]]+#.*$/, "", val)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
            gsub(/^["\047]|["\047]$/, "", val)
            print val
            exit
        }
    ' "$file" 2>/dev/null
}

# credo_extern_is_true <value> - true for true/yes/on/1 (case-insensitive).
credo_extern_is_true() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        true | yes | on | 1) return 0 ;;
        *) return 1 ;;
    esac
}

# credo_extern_enabled <credo dir> - extern mode is on for this project.
credo_extern_enabled() {
    credo_extern_is_true "$(credo_extern_value "$1/config" enabled)"
}

# credo_extern_guarded <credo dir> - extern mode AND the local-dev guard are on.
credo_extern_guarded() {
    credo_extern_enabled "$1" || return 1
    credo_extern_is_true "$(credo_extern_value "$1/config" local_dev)"
}

# credo_extern_item_file <credo dir> <id> - print the item file for <id> (first match in
# the status tree, any status folder); empty when none.
credo_extern_item_file() {
    local dir="$1" id="$2"
    case "$id" in '' | *[!0-9]*) return 0 ;; esac
    [ -d "$dir/items" ] || return 0
    find "$dir/items" -maxdepth 4 -type f -name "${id}-*.md" 2>/dev/null | head -n 1
}

# credo_extern_has_golive <item file> - the item's History holds a go-live line:
#   - <date or time> ... (GO-LIVE: "<owner quote>")
# A date right after the quote is accepted too: (GO-LIVE: "<owner quote>" 2026-01-02).
credo_extern_has_golive() {
    local file="$1"
    [ -f "$file" ] || return 1
    awk '
        /^## History[[:space:]]*$/ { inh = 1; next }
        /^## / { inh = 0 }
        inh && /^[[:space:]]*-[[:space:]].*\(GO-LIVE: ".+"([[:space:]]+[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])?\)/ { found = 1; exit }
        END { exit(found ? 0 : 1) }
    ' "$file" 2>/dev/null
}

# credo_extern_session_id - the session id for the per-session active item, or empty.
credo_extern_session_id() {
    local sid="${CREDO_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}"
    case "$sid" in '' | *[!A-Za-z0-9._-]*) return 0 ;; esac
    printf '%s\n' "$sid"
}

# credo_extern_active_item <credo dir> <session id> - print the active item id of this
# session (set with `credo-extern.sh active`), empty when none.
credo_extern_active_item() {
    local dir="$1" sid="$2" id
    case "$sid" in '' | *[!A-Za-z0-9._-]*) return 0 ;; esac
    [ -f "$dir/extern/active/$sid" ] || return 0
    id="$(sed -n '1p' "$dir/extern/active/$sid" 2>/dev/null | tr -d '\r[:space:]')"
    case "$id" in '' | *[!0-9]*) return 0 ;; esac
    printf '%s\n' "$id"
}

# --- GO-LIVE guide ---------------------------------------------------------------------
# The project's GO-LIVE guide is the local file <repo>/.credo/go-live-guide.md (inside
# the git-excluded .credo/, written by `credo-extern.sh guide-init` / `guide-set`). It
# says through which write path and with which steps every outward action of the
# project runs. Format (template: templates/extern/go-live-guide.md):
#
#   ## review                          one section per action: review, comment, issue,
#   - path: mcp__acme__review_post     idea, bug, handover, marking, fallback
#   - decisions: approve, request-changes, comment
#   - step: tell the author in the team chat (optional, if allowed)
#   - step [request-changes]: start rework with mcp__acme__rework_start
#
# HTML comments and fenced code blocks are ignored; "(optional...)" in a value marks the
# step as optional; "[kind, ...]" after the key limits a step to those decision kinds.

# credo_extern_guide_file <credo dir> - print the guide path when it exists.
credo_extern_guide_file() {
    [ -f "$1/go-live-guide.md" ] && printf '%s\n' "$1/go-live-guide.md"
    return 0
}

# credo_extern_guide_entries <guide file> - one TSV line per entry:
#   <section> <key> <conditions> <optional 0|1> <value>
credo_extern_guide_entries() {
    [ -f "$1" ] || return 0
    awk '
        BEGIN { OFS = "\t" }
        /^[[:space:]]*```/ { fence = !fence; next }
        fence { next }
        {
            line = $0; out = ""
            while (1) {
                if (cm) {
                    p = index(line, "-->")
                    if (!p) { line = ""; break }
                    line = substr(line, p + 3); cm = 0
                }
                p = index(line, "<!--")
                if (!p) { out = out line; break }
                out = out substr(line, 1, p - 1); line = substr(line, p + 4); cm = 1
            }
        }
        out ~ /^##[[:space:]]+[A-Za-z]/ {
            s = out; sub(/^##[[:space:]]+/, "", s); sub(/[^A-Za-z-].*$/, "", s)
            sec = tolower(s); next
        }
        out ~ /^#[[:space:]]/ { sec = ""; next }
        sec == "" { next }
        out ~ /^[[:space:]]*-[[:space:]]+[a-z][a-z-]*([[:space:]]*\[[^]]*\])?:/ {
            e = out; sub(/^[[:space:]]*-[[:space:]]+/, "", e)
            c = index(e, ":"); k = substr(e, 1, c - 1); v = substr(e, c + 1)
            cond = ""
            b = index(k, "[")
            if (b) {
                cond = substr(k, b + 1); sub(/\].*$/, "", cond)
                gsub(/[[:space:]]/, "", cond); cond = tolower(cond)
                k = substr(k, 1, b - 1)
            }
            gsub(/[[:space:]]+$/, "", k)
            opt = 0
            lv = tolower(v)
            if (match(lv, /\(optional[^)]*\)/)) {
                opt = 1
                v = substr(v, 1, RSTART - 1) substr(v, RSTART + RLENGTH)
            }
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            gsub(/\t/, " ", v)
            if (v == "") next
            print sec, k, cond, opt, v
        }
    ' "$1" 2>/dev/null
}

# credo_extern_guide_paths <guide file> <section>... - the write paths of these sections,
# one per line (a path value is a comma-separated list; backticks are stripped).
credo_extern_guide_paths() {
    local file="$1"
    shift
    credo_extern_guide_entries "$file" | awk -F '\t' -v secs=" $* " '
        $2 == "path" && index(secs, " " $1 " ") {
            n = split($5, parts, ",")
            for (i = 1; i <= n; i++) {
                p = parts[i]; gsub(/`/, "", p); gsub(/^[[:space:]]+|[[:space:]]+$/, "", p)
                if (p != "" && tolower(p) != "none") print p
            }
        }
    '
}

# credo_extern_guide_mcp_tools <guide file> - every MCP tool name the guide mentions
# (paths, steps, fallback), sorted, one per line.
credo_extern_guide_mcp_tools() {
    credo_extern_guide_entries "$1" | cut -f5 | grep -oE 'mcp__[A-Za-z0-9_.-]+' | sed 's/[.-]*$//' | LC_ALL=C sort -u
}

# credo_extern_path_is_cli <path> - the path is a CLI write path (gh, glab, git).
credo_extern_path_is_cli() {
    case "${1%% *}" in gh | glab | git) return 0 ;; *) return 1 ;; esac
}

# credo_extern_history_mark <item file> <MARK> - the History holds a line with
# (<MARK>: "<quote>") or (<MARK>: "<quote>" <YYYY-MM-DD>), e.g. GO-LIVE or GUIDE-FALLBACK.
credo_extern_history_mark() {
    local file="$1" mark="$2"
    [ -f "$file" ] || return 1
    awk -v m="($mark: \"" '
        /^## History[[:space:]]*$/ { inh = 1; next }
        /^## / { inh = 0 }
        inh && /^[[:space:]]*-[[:space:]]/ {
            p = index($0, m)
            if (p && substr($0, p + length(m)) ~ /^.+"([[:space:]]+[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])?\)/) { found = 1; exit }
        }
        END { exit(found ? 0 : 1) }
    ' "$file" 2>/dev/null
}
