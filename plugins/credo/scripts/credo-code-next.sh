#!/bin/bash
# credo-code-next - issue the next typed-code number (T, Q or V), never reused.
#
# Typed codes are the numbers the owner answers: tests (T), questions (Q) and
# vetos (V). Every session of one project draws them from ONE locked counter file
# in the project's .credo directory, so two sessions can never issue the same code
# (the "Q382 twice" failure: two questions, one answer). Numbers are per type and
# monotone: none is handed out twice, and nothing resets them.
#
# Counter file <CREDO_DIR>/code-counters: one line per type, "T <n>", "Q <n>",
# "V <n>"; a missing type counts as 0. Each value is the last number given out for
# that type, like id-counter in credo-id-next. Issuance runs under an exclusive
# flock on <CREDO_DIR>/code-counters.lock (credo-counter-lib.sh): read the counters,
# base = max(counter of the type, floor of the type), write base + count back
# atomically, print base+1 .. base+count.
#
# Floor, the safety net against a counter that is behind the project's own text
# (the role the items scan has in credo-id-next). The floor is the highest code of
# the type in these files:
#   <CREDO_DIR>/process/requirements/*.md   (direct files)
#   <CREDO_DIR>/process/handoffs/**/*.md    (recursive, includes handoffs/archive/)
# Only a code in its own heading counts - the form in which a project issues its codes:
# a markdown heading (## to ####), its emoji (one or two), a space, then X<n> followed by
# " <middle dot>" (block format) or ")" (older form), with X = T, Q or V, e.g.
# "### <question emoji> Q382 <dot> topic" or "### <veto emoji x2> V5) Veto possible".
# A mere mention ("answer Q390:", "see the other repo's Q398", a footer "**<emoji>: Q4**")
# never counts, so a code of another project or session quoted in the logs cannot push
# this project's counter. When the floor is above the counter, the counter is reconciled
# up with a warning on stderr; a jump of more than 50 gets a louder warning.
#
# Target resolution (item #261), first match wins:
#   1. CREDO_DIR, 2. the session pin, 3. the cwd project's .credo/ - all three through
#      credo-config.sh resolve-project, the resolver credo-id-next uses;
#   4. a cwd inside a git repo without .credo/: the repo's own counter in its git dir,
#      $(git rev-parse --git-common-dir)/credo/code-counters. It never touches a
#      versioned file, and all linked worktrees of the repo share it (common dir);
#   5. only a hub (hub: true) or a folder outside any git repo: the profile counter
#      ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/code-counters.
# Steps 4 and 5 have no project floor: there are no project logs to scan. For a .credo
# target inside a git repo, the repo's git-dir counter of step 4 is a floor too, so a
# repo that gets its own .credo/ later continues above the codes it issued before.
#
# Session ledger and carry-over (item #261): with a session id (CREDO_SESSION_ID, else
# CLAUDE_CODE_SESSION_ID) every draw and every reconcile records the highest code per
# type of this conversation in ${CREDO_CODE_SESSIONS_DIR:-<profile>/credo/code-sessions}/<id>
# ("T n", "Q n", "V n"). The ledger is a floor of every draw, and "carry" raises the
# resolved target's counter to it: /credo:project runs it right after the pin (inside
# session-project-set.sh) and reconcile does the same before it reads the reply. So a
# conversation that drew Q68-Q70 from the profile counter and then pins a repo goes on
# with Q71 there, never with Q1: numbering never runs backwards inside one conversation.
#
# stdout carries ONLY the numbers, one per line; warnings and errors go to stderr.
#
# Reconcile (item #217): a code an agent writes by hand into a chat reply, without
# drawing it here, is in no project log, so the floor cannot see it and the counter
# would hand it out again. The Stop hook credo-code-reconcile.sh pipes the agent's own
# reply text into "reconcile". It finds the code headings by the floor's heading rule
# (lines inside a fenced code block never count) and, under the same lock, raises each
# type's stored counter to at least the highest code found; it never lowers one. Its stdout:
#   target <dir>                     the resolved .credo (or profile credo) directory
#   code <X> <n><TAB><topic>         every code heading found, in reply order
#   carried <X> <old> <new>          a type raised to the codes this conversation already
#                                    drew (session ledger); no hand-issued code
#   raised <X> <old> <new> <n>...    a type whose counter was below a written code: the
#                                    old and the new counter, then the codes above old
# Without a code heading in the text it prints nothing and touches nothing.
#
# Usage:
#   credo-code-next.sh T|Q|V [count]      issue count numbers of that type (1-1000, default 1)
#   credo-code-next.sh reconcile < text   raise the counters to the codes in a reply text
#   credo-code-next.sh carry              raise the target's counters to this conversation's
#                                         codes ("target" and "carried" lines as in
#                                         reconcile); no ledger: no output, no change
#   CREDO_DIR=/path credo-code-next.sh Q  use an explicit .credo directory
#
# Exit 0 on success, 2 on a usage error, 1 on a hard error.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=credo-counter-lib.sh
. "$SCRIPT_DIR/credo-counter-lib.sh"

TYPE="${1:-}"
COUNT="${2:-1}"
MODE="next"

usage_error() {
    echo "credo-code-next: $1" >&2
    echo "usage: credo-code-next.sh T|Q|V [count] | reconcile < text | carry" >&2
    exit 2
}

DOT=$'\xc2\xb7' # U+00B7 middle dot of the block-format heading "### <emoji> Q12 <dot> topic"
# The heading rule of a code (floor and reconcile): "## " to "#### ", one or two emoji
# (no space, letter or digit), a space, X<n>, then " <dot>" (block format) or ")" (older form).
heading_re() { # allowed type letters, e.g. Q or TQV
    printf '^#{2,4} [^ [:alnum:]]{1,16} [%s][0-9]{1,12}(\\)| +%s)' "$1" "$DOT"
}

case "$TYPE" in
    T|Q|V) ;;
    reconcile)
        MODE="reconcile"
        [ "$#" -le 1 ] || usage_error "reconcile takes no further argument (the text comes on stdin)"
        ;;
    carry)
        MODE="carry"
        [ "$#" -le 1 ] || usage_error "carry takes no further argument"
        ;;
    *) usage_error "type must be T, Q or V (got '$TYPE')" ;;
esac
if [ "$MODE" = "next" ] && { ! [[ "$COUNT" =~ ^[1-9][0-9]{0,3}$ ]] || [ "$COUNT" -gt 1000 ]; }; then
    usage_error "count must be a whole number from 1 to 1000 (got '$COUNT')"
fi

# Reconcile: the code headings of the reply text on stdin, outside fenced code blocks,
# as "X n<TAB>topic" lines. Read before the target is resolved: no heading, no work.
HEADINGS=""
if [ "$MODE" = "reconcile" ]; then
    HEADINGS="$(
        awk '/^[ \t]*(```|~~~)/ { fence = !fence; next } !fence' \
            | grep -E "$(heading_re TQV)" \
            | sed -E "s/^#{2,4} [^ ]+ ([TQV])([0-9]+)(\\)| +${DOT}) *(.*)\$/\\1 \\2\t\\4/"
    )" || true
    [ -n "$HEADINGS" ] || exit 0
fi

# Value of one type in a counter-format file ("T n" lines) as a plain decimal (0 when
# the file or the line is missing or not a number).
value_in() { # file type
    local value=""
    if [ -n "$1" ] && [ -f "$1" ]; then
        value="$(awk -v t="$2" '$1 == t { print $2; exit }' "$1" 2>/dev/null)"
    fi
    case "$value" in
        ''|*[!0-9]*) printf '0' ;;
        *) printf '%d' "$((10#$value))" ;;
    esac
}

# Absolute git common dir of the repo that holds directory $1 (shared by all linked
# worktrees); returns 1 outside a git repo.
git_common_dir() {
    local gcd
    gcd="$(cd -- "$1" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null)" || return 1
    [ -n "$gcd" ] || return 1
    case "$gcd" in
        /*) ;;
        *) gcd="$(cd -- "$1" && cd -- "$gcd" 2>/dev/null && pwd)" || return 1 ;;
    esac
    printf '%s\n' "$gcd"
}

# --- the session ledger (codes of this conversation) --------------------------
SESSION_ID="${CREDO_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-}}"
case "$SESSION_ID" in ""|.|..|*[!A-Za-z0-9._-]*) SESSION_ID="" ;; esac
LEDGER_DIR="${CREDO_CODE_SESSIONS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/credo/code-sessions}"
LEDGER=""
[ -n "$SESSION_ID" ] && LEDGER="${LEDGER_DIR%/}/$SESSION_ID"

# Carry without a ledger has nothing to do: no output, and no target dir is created.
if [ "$MODE" = "carry" ] && { [ -z "$LEDGER" ] || [ ! -s "$LEDGER" ]; }; then
    exit 0
fi

# --- locate the target (shared resolver) -------------------------------------
set +e
RESOLVED="$("$SCRIPT_DIR/credo-config.sh" resolve-project 2>/dev/null)"
RESOLVE_RC=$?
set -e

REQ_DIR=""
HANDOFF_DIR=""
REPO_COUNTER=""
# A usable repo counter dir in git common dir $1 (created if missing); fails on a
# read-only git dir, so the caller falls back instead of failing the draw.
repo_counter_dir() {
    mkdir -p -- "$1/credo" 2>/dev/null && [ -w "$1/credo" ]
}
if [ "$RESOLVE_RC" -eq 0 ] && [ -n "$RESOLVED" ] && [ -z "${CREDO_DIR:-}" ] && [ ! -d "$RESOLVED" ] \
    && gcd="$(git_common_dir "$(dirname -- "$RESOLVED")")" && repo_counter_dir "$gcd"; then
    # A session pin on a git repo without .credo/: the repo's own counter (step 4), so the
    # pin never creates an untracked .credo/ in that repo's working tree.
    TARGET_DIR="$gcd/credo"
    echo "credo-code-next: pinned git repo without .credo/, using the repo counter in $TARGET_DIR" >&2
elif [ "$RESOLVE_RC" -eq 0 ] && [ -n "$RESOLVED" ]; then
    TARGET_DIR="$RESOLVED"
    REQ_DIR="$TARGET_DIR/process/requirements"
    HANDOFF_DIR="$TARGET_DIR/process/handoffs"
    # the repo's own counter from before it had .credo/ is a floor (step 4 -> step 3)
    if gcd="$(git_common_dir "$(dirname -- "$TARGET_DIR")")"; then
        REPO_COUNTER="$gcd/credo/code-counters"
    fi
elif [ "$RESOLVE_RC" -eq 4 ]; then
    # Exit 4 without CREDO_DIR and pin: the cwd is a hub or has no .credo/. A git repo
    # whose top level has no .credo/ is no hub (a hub carries hub: true in .credo/config).
    top="$(git rev-parse --show-toplevel 2>/dev/null)" || top=""
    if [ -n "$top" ] && [ ! -d "$top/.credo" ] && gcd="$(git_common_dir "$top")" \
        && repo_counter_dir "$gcd"; then
        TARGET_DIR="$gcd/credo"
        echo "credo-code-next: git repo without .credo/, using the repo counter in $TARGET_DIR" >&2
    else
        PROFILE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
        TARGET_DIR="${PROFILE_DIR%/}/credo"
        echo "credo-code-next: no project target (hub, no git repo or read-only git dir), using the profile counter in $TARGET_DIR" >&2
    fi
else
    echo "credo-code-next: could not resolve a target .credo directory" >&2
    exit 1
fi

COUNTER_FILE="$TARGET_DIR/code-counters"
LOCK_FILE="$TARGET_DIR/code-counters.lock"
[ "$REPO_COUNTER" = "$COUNTER_FILE" ] && REPO_COUNTER=""
mkdir -p "$TARGET_DIR"

stored_counter() { value_in "$COUNTER_FILE" "$1"; }

# Raise the session ledger to the given "X n" pairs (never lower it), under its own lock.
# Best effort: a ledger that cannot be written never fails a draw.
ledger_raise() { # X n [X n ...]
    [ -n "$LEDGER" ] || return 0
    mkdir -p -- "$LEDGER_DIR" 2>/dev/null || return 0
    credo_counter_lock "${LEDGER_DIR%/}/code-sessions.lock" || return 0
    local -A L=()
    local t changed=""
    for t in T Q V; do L[$t]="$(value_in "$LEDGER" "$t")"; done
    while [ "$#" -ge 2 ]; do
        if [ "$2" -gt "${L[$1]}" ]; then L[$1]="$2"; changed=1; fi
        shift 2
    done
    if [ -n "$changed" ]; then
        printf 'T %s\nQ %s\nV %s\n' "${L[T]}" "${L[Q]}" "${L[V]}" | credo_counter_write "$LEDGER" 2>/dev/null || true
    fi
    credo_counter_unlock
}

# Highest code of one type this conversation already has, or that the repo counter of
# step 4 holds (0 without either).
carry_of() {
    local a b
    a="$(value_in "$LEDGER" "$1")"
    b="$(value_in "$REPO_COUNTER" "$1")"
    [ "$a" -ge "$b" ] && printf '%s' "$a" || printf '%s' "$b"
}

# Highest code of one type in the project's text logs (0 when there is none).
floor_of() {
    local type="$1" found=""
    found="$(
        {
            if [ -d "$REQ_DIR" ]; then
                find "$REQ_DIR" -maxdepth 1 -type f -name '*.md' -print0
            fi
            if [ -d "$HANDOFF_DIR" ]; then
                find "$HANDOFF_DIR" -type f -name '*.md' -print0
            fi
        } | xargs -0 -r grep -ohE "$(heading_re "$type")" 2>/dev/null \
            | sed -E "s/.* ${type}([0-9]+)(\\)| +${DOT})\$/\\1/" | sort -n | tail -n 1
    )" || true
    printf '%d' "$((10#${found:-0}))"
}

# --- atomic issuance under flock ---------------------------------------------
credo_counter_lock "$LOCK_FILE"

declare -A COUNTER=()
for t in T Q V; do
    COUNTER[$t]="$(stored_counter "$t")"
done

if [ "$MODE" = "carry" ] || [ "$MODE" = "reconcile" ]; then
    # First carry this conversation's codes (and the repo counter of step 4) into the
    # target, so a code drawn before a pin is never reported as hand-issued below.
    printf 'target %s\n' "$TARGET_DIR"
    carried=""
    for t in T Q V; do
        c="$(carry_of "$t")"
        if [ "$c" -gt "${COUNTER[$t]}" ]; then
            carried="${carried}carried $t ${COUNTER[$t]} $c"$'\n'
            COUNTER[$t]="$c"
        fi
    done
fi

if [ "$MODE" = "carry" ]; then
    if [ -n "$carried" ]; then
        printf 'T %s\nQ %s\nV %s\n' "${COUNTER[T]}" "${COUNTER[Q]}" "${COUNTER[V]}" | credo_counter_write "$COUNTER_FILE"
    fi
    credo_counter_unlock
    printf '%s' "$carried"
    exit 0
fi

if [ "$MODE" = "reconcile" ]; then
    # Raise each type to the highest code written in the reply, never lower it. The
    # floor is not applied here: the next draw applies it anyway.
    raised=""
    seen=()
    for t in T Q V; do
        top=0
        above=""
        while IFS=' ' read -r ht hn; do
            [ "$ht" = "$t" ] || continue
            hn="$((10#${hn%%$'\t'*}))"
            [ "$hn" -gt "$top" ] && top="$hn"
            if [ "$hn" -gt "${COUNTER[$t]}" ]; then
                case " $above " in *" $hn "*) ;; *) above="${above:+$above }$hn" ;; esac
            fi
        done <<< "$HEADINGS"
        [ "$top" -gt 0 ] && seen+=("$t" "$top")
        if [ "$top" -gt "${COUNTER[$t]}" ]; then
            raised="${raised}raised $t ${COUNTER[$t]} $top $above"$'\n'
            COUNTER[$t]="$top"
        fi
    done
    if [ -n "$raised$carried" ]; then
        printf 'T %s\nQ %s\nV %s\n' "${COUNTER[T]}" "${COUNTER[Q]}" "${COUNTER[V]}" | credo_counter_write "$COUNTER_FILE"
    fi
    credo_counter_unlock
    [ "${#seen[@]}" -gt 0 ] && ledger_raise "${seen[@]}"
    while IFS= read -r line; do
        [ -n "$line" ] && printf 'code %s\n' "$line"
    done <<< "$HEADINGS"
    printf '%s%s' "$carried" "$raised"
    exit 0
fi

counter="${COUNTER[$TYPE]}"
floor="$(floor_of "$TYPE")"
base="$counter"
if [ "$floor" -gt "$base" ]; then
    printf 'credo-code-next: counter (%s) for %s was behind existing codes (max %s); reconciled to %s.\n' \
        "$counter" "$TYPE" "$floor" "$((floor + 1))" >&2
    if [ $((floor - counter)) -gt 50 ]; then
        printf 'credo-code-next: WARNING: that is a jump of %s numbers - check the %s headings in .credo/process (requirements, handoffs) for a code that is not this project'"'"'s own.\n' \
            "$((floor - counter))" "$TYPE" >&2
    fi
    base="$floor"
fi
carry="$(carry_of "$TYPE")"
if [ "$carry" -gt "$base" ]; then
    printf 'credo-code-next: %s continues above %s%s, already issued in this conversation or in this repo before its .credo/.\n' \
        "$TYPE" "$TYPE" "$carry" >&2
    base="$carry"
fi

COUNTER[$TYPE]=$((base + COUNT))
printf 'T %s\nQ %s\nV %s\n' "${COUNTER[T]}" "${COUNTER[Q]}" "${COUNTER[V]}" | credo_counter_write "$COUNTER_FILE"

credo_counter_unlock
ledger_raise "$TYPE" "$((base + COUNT))"

for ((i = 1; i <= COUNT; i++)); do
    printf '%s\n' "$((base + i))"
done
