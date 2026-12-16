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
credo_extern_has_golive() {
    local file="$1"
    [ -f "$file" ] || return 1
    awk '
        /^## History[[:space:]]*$/ { inh = 1; next }
        /^## / { inh = 0 }
        inh && /^[[:space:]]*-[[:space:]].*\(GO-LIVE: ".+"\)/ { found = 1; exit }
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
