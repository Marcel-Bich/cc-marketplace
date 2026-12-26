#!/bin/bash
# Tests for credo-item-move.sh: the GO gate by clarify owner (clarify_owner),
# the owner flip on entry into 2_go, and that the other targets stay unaffected.
# Builds a throwaway credo project in a temp dir (removed on exit).
# Usage: bash test-item-move.sh

set -uo pipefail
# the item-close temp cleanup (#174) runs for the session in CLAUDE_CODE_SESSION_ID: never the live one here
unset CLAUDE_CODE_SESSION_ID CREDO_SESSION_ID

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/credo-item-move.sh"
SWEEP="$SCRIPT_DIR/credo-unblock-sweep.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-item-move-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
contains() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}
lacks() { # name needle haystack
    case "$3" in *"$2"*) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  unexpected: %s\n  in:         %s\n' "$1" "$2" "$3" ;; *) PASS=$((PASS + 1)) ;; esac
}

export CREDO_DIR="$TMP/.credo"
I="$CREDO_DIR/items"
mkdir -p "$I/1_todo/1_clarify" "$I/1_todo/2_go" "$I/1_todo/3_blocked" "$I/2_done" "$I/parked/hold"
unset CREDO_VERIFIED_USER_AUTHORIZED

item() { # id folder frontmatter-extra history-lines
    printf -- "---\nid: %s\ntitle: Item %s\ncreated: 2026-01-01\ntype: feature\nui: false\n$3---\n\n## Requirement (verbatim)\n\n> do it\n\n## History\n\n- created (clarify) 2026-01-01\n$4" \
        "$1" "$1" > "$I/$2/$1-item-$1.md"
}
where() { # id -> folder relative to items/
    local f; f="$(find "$I" -type f -name "$1-*.md" | head -n1)"
    f="${f#"$I"/}"; printf '%s' "${f%/*}"
}
file_of() { find "$I" -type f -name "$1-*.md" | head -n1; }
owner_of() { awk 'NR==1&&/^---/{f=1;next} f&&/^---/{exit} f' "$(file_of "$1")" | sed -n 's/^clarify_owner:[[:space:]]*//p' | head -n1; }
last_history() { grep -E '^- ' "$(file_of "$1")" | tail -n1; }

# 1. human-owned (field missing) clarify -> go without any GO line: refused, unchanged
item 1 1_todo/1_clarify '' ''
out="$("$SUT" 1 go 2>&1)"; rc=$?
check "missing owner, no GO: exit" 1 "$rc"
check "missing owner, no GO: stays" "1_todo/1_clarify" "$(where 1)"
contains "missing owner, no GO: message names the owner" "human-owned" "$out"
contains "missing owner, no GO: message names the fix" "--user-authorized" "$out"

# 2. explicit human owner with only an agent GO line: refused
item 2 1_todo/1_clarify 'clarify_owner: human\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, default is clear)\n'
out="$("$SUT" 2 go 2>&1)"; rc=$?
check "human owner, agent GO: exit" 1 "$rc"
check "human owner, agent GO: stays" "1_todo/1_clarify" "$(where 2)"

# 3. human owner with a user GO quote: moved, owner flips to agent, origin kept in History
item 3 1_todo/1_clarify 'clarify_owner: human\n' '- -> go 2026-01-02 (GO: "yes build it", chat)\n'
out="$("$SUT" 3 go 2>&1)"; rc=$?
check "human owner, user GO: exit" 0 "$rc"
check "human owner, user GO: moved" "1_todo/2_go" "$(where 3)"
check "human owner, user GO: owner flipped" "agent" "$(owner_of 3)"
contains "human owner, user GO: origin noted" "created by user" "$(cat "$(file_of 3)")"
contains "human owner, user GO: last History line targets go" "- -> go " "$(last_history 3)"
check "human owner, user GO: exactly one clarify_owner line" "1" "$(grep -c '^clarify_owner:' "$(file_of 3)")"

# 4. missing owner + --user-authorized and no GO line: moved (G1 warning still printed)
item 4 1_todo/1_clarify '' ''
out="$("$SUT" 4 go --user-authorized 2>&1)"; rc=$?
check "user-authorized go: exit" 0 "$rc"
check "user-authorized go: moved" "1_todo/2_go" "$(where 4)"
check "user-authorized go: owner flipped" "agent" "$(owner_of 4)"
contains "user-authorized go: G1 warning" "WARNING" "$out"

# 5. the verified env opt-in does NOT authorize a GO
item 5 1_todo/1_clarify '' ''
out="$(CREDO_VERIFIED_USER_AUTHORIZED=1 "$SUT" 5 go 2>&1)"; rc=$?
check "verified env is not a GO: exit" 1 "$rc"
check "verified env is not a GO: stays" "1_todo/1_clarify" "$(where 5)"

# 6. agent-owned clarify item with an agent SOTA GO line: moved, owner stays agent
item 6 1_todo/1_clarify 'clarify_owner: agent\nparent: 3\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, standard approach, no user taste involved)\n'
out="$("$SUT" 6 go 2>&1)"; rc=$?
check "agent owner, agent GO: exit" 0 "$rc"
check "agent owner, agent GO: moved" "1_todo/2_go" "$(where 6)"
check "agent owner, agent GO: owner" "agent" "$(owner_of 6)"
lacks "agent owner, agent GO: no human origin line" "created by user" "$(cat "$(file_of 6)")"
contains "agent owner, agent GO: parent kept" "parent: 3" "$(cat "$(file_of 6)")"

# 7. agent-owned clarify item without any GO line: refused (the decision must be logged)
item 7 1_todo/1_clarify 'clarify_owner: agent\nparent: 3\n' ''
out="$("$SUT" 7 go 2>&1)"; rc=$?
check "agent owner, no GO: exit" 1 "$rc"
check "agent owner, no GO: stays" "1_todo/1_clarify" "$(where 7)"
contains "agent owner, no GO: message" "(GO: agent decision, <reason>)" "$out"

# 8. a GO line only inside an HTML comment (template example) does not count
item 8 1_todo/1_clarify '' '<!--\n## History\n- -> go 2026-07-04 (GO: the user, chat 2026-07-04)\n-->\n'
out="$("$SUT" 8 go 2>&1)"; rc=$?
check "GO only in comment: exit" 1 "$rc"
check "GO only in comment: stays" "1_todo/1_clarify" "$(where 8)"

# 9. a GO quote outside the History section does not count
printf -- "---\nid: 9\ntitle: t\ncreated: 2026-01-01\ntype: feature\nui: false\n---\n\n## Requirement (verbatim)\n\n> say (GO: yes) later\n\n## History\n\n- created (clarify) 2026-01-01\n" > "$I/1_todo/1_clarify/9-item-9.md"
out="$("$SUT" 9 go 2>&1)"; rc=$?
check "GO outside History: exit" 1 "$rc"

# 10. unknown owner value is treated as human (fail-safe)
item 10 1_todo/1_clarify 'clarify_owner: robot\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 10 go 2>&1)"; rc=$?
check "unknown owner = human: exit" 1 "$rc"

# 11. detour via parked/hold does not bypass the gate
item 11 1_todo/1_clarify '' ''
"$SUT" 11 hold >/dev/null 2>&1; rc=$?
check "clarify -> hold unaffected: exit" 0 "$rc"
out="$("$SUT" 11 go 2>&1)"; rc=$?
check "hold -> go human, no GO: exit" 1 "$rc"
check "hold -> go human, no GO: stays" "parked/hold" "$(where 11)"

# 12. detour via 3_blocked --unblock-to go + auto-unblock sweep does not bypass the gate
item 12 2_done '' '- -> go 2026-01-02 (GO: "ok", chat)\n- -> done 2026-01-03 (audit passed)\n'
item 13 1_todo/1_clarify 'blocked_by: [12]\n' ''
"$SUT" 13 blocked --unblock-to go >/dev/null 2>&1; rc=$?
check "human clarify -> blocked: exit" 0 "$rc"
CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1
check "sweep cannot GO a human item" "1_todo/3_blocked" "$(where 13)"

# 13. legacy GO'd item (no owner field, user GO line) returns from 3_blocked via the sweep
item 14 1_todo/3_blocked 'blocked_by: [12]\nunblock_to: go\n' '- -> go 2026-01-02 (GO: "build it", chat)\n- -> blocked 2026-01-02 (needs #12)\n'
CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1
check "legacy GO'd item unblocks" "1_todo/2_go" "$(where 14)"
check "legacy GO'd item owner flipped" "agent" "$(owner_of 14)"
contains "legacy GO'd item: sweep line is last" "auto-unblock" "$(last_history 14)"

# 14. an item already agent-owned (was in go) goes back to clarify for an agent-internal
# re-clarify (--keep-owner) and returns with an agent GO
"$SUT" 3 clarify --keep-owner >/dev/null 2>&1
check "keep-owner re-clarify: owner stays agent" "agent" "$(owner_of 3)"
printf -- '- -> clarify 2026-01-04 (follow-up question)\n- -> go 2026-01-04 (GO: agent per SOTA rule, safer default)\n' >> "$(file_of 3)"
out="$("$SUT" 3 go 2>&1)"; rc=$?
check "agent-owned re-GO: exit" 0 "$rc"
check "agent-owned re-GO: one origin line only" "1" "$(grep -c 'created by user' "$(file_of 3)")"

# 15. other targets ignore the owner gate
item 15 1_todo/1_clarify '' ''
"$SUT" 15 hold >/dev/null 2>&1; rc=$?
check "non-go target unaffected" 0 "$rc"

# 16. item without frontmatter clarify_owner and without History section, user-authorized
printf -- "---\nid: 16\ntitle: t\ncreated: 2026-01-01\ntype: chore\nui: false\n---\n\nbody\n" > "$I/1_todo/1_clarify/16-item-16.md"
out="$("$SUT" 16 go --user-authorized 2>&1)"; rc=$?
check "no History section: exit" 0 "$rc"
check "no History section: owner flipped" "agent" "$(owner_of 16)"
contains "no History section: History created" "## History" "$(cat "$(file_of 16)")"

# --- slicing bypass: agent-owned children of a not yet GO'd parent -----------------
# 17. human parent still in 1_clarify: an agent GO of its child is refused
item 20 1_todo/1_clarify '' ''
item 21 1_todo/1_clarify 'clarify_owner: agent\nparent: 20\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, slice)\n'
out="$("$SUT" 21 go 2>&1)"; rc=$?
check "child of clarify parent, agent GO: exit" 1 "$rc"
check "child of clarify parent, agent GO: stays" "1_todo/1_clarify" "$(where 21)"
contains "child of clarify parent: message names the parent" "parent #20" "$out"

# 18. parent parked on hold: still refused
"$SUT" 20 hold >/dev/null 2>&1
out="$("$SUT" 21 go 2>&1)"; rc=$?
check "child of parked parent, agent GO: exit" 1 "$rc"

# 19. the user GO'd the child itself: allowed even while the parent is not GO'd
item 22 1_todo/1_clarify 'clarify_owner: agent\nparent: 20\n' '- -> go 2026-01-02 (GO: "build this slice", chat)\n'
out="$("$SUT" 22 go 2>&1)"; rc=$?
check "child with user GO, parent parked: exit" 0 "$rc"

# 20. parent GO'd (in 2_go): the agent GO of the child is allowed
printf -- '- -> go 2026-01-03 (GO: "go", chat)\n' >> "$(file_of 20)"
"$SUT" 20 go >/dev/null 2>&1
check "parent GO'd: in go" "1_todo/2_go" "$(where 20)"
out="$("$SUT" 21 go 2>&1)"; rc=$?
check "child of GO'd parent, agent GO: exit" 0 "$rc"
check "child of GO'd parent, agent GO: moved" "1_todo/2_go" "$(where 21)"

# 21. parent in 3_blocked WITH a GO: allowed; parent in 3_blocked from clarify (no GO): refused
item 23 1_todo/3_blocked 'blocked_by: [12]\nunblock_to: go\n' '- -> go 2026-01-02 (GO: "yes", chat)\n'
item 24 1_todo/1_clarify 'clarify_owner: agent\nparent: 23\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 24 go 2>&1)"; rc=$?
check "child of blocked GO'd parent: exit" 0 "$rc"
item 25 1_todo/3_blocked 'blocked_by: [12]\nunblock_to: clarify\n' ''
item 26 1_todo/1_clarify 'clarify_owner: agent\nparent: 25\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 26 go 2>&1)"; rc=$?
check "child of blocked un-GO'd parent: exit" 1 "$rc"

# 22. parent delivered (2_done): allowed; parent missing or archived: refused
item 27 1_todo/1_clarify 'clarify_owner: agent\nparent: 12\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 27 go 2>&1)"; rc=$?
check "child of done parent: exit" 0 "$rc"
item 28 1_todo/1_clarify 'clarify_owner: agent\nparent: 999\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 28 go 2>&1)"; rc=$?
check "child of missing parent: exit" 1 "$rc"
item 29 1_todo/1_clarify '' ''
"$SUT" 29 archived >/dev/null 2>&1
item 30 1_todo/1_clarify 'clarify_owner: agent\nparent: 29\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 30 go 2>&1)"; rc=$?
check "child of archived parent: exit" 1 "$rc"

# --- hand-edit bypass: clarify_owner: agent without a provable origin --------------
# 23. hand-set agent owner, no parent, no "created by agent", no flip line: treated as human
item 31 1_todo/1_clarify 'clarify_owner: agent\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 31 go 2>&1)"; rc=$?
check "hand-edited agent owner: exit" 1 "$rc"
check "hand-edited agent owner: stays" "1_todo/1_clarify" "$(where 31)"
contains "hand-edited agent owner: message" "treated as human" "$out"

# 24. agent item created as such ("created by agent" in History): allowed
printf -- "---\nid: 32\ntitle: t\ncreated: 2026-01-01\ntype: chore\nui: false\nclarify_owner: agent\n---\n\n## History\n\n- created by agent (clarify) 2026-01-01 (build question)\n- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n" > "$I/1_todo/1_clarify/32-item-32.md"
out="$("$SUT" 32 go 2>&1)"; rc=$?
check "created by agent: exit" 0 "$rc"

# 25. "created by agent" only inside an HTML comment does not count
item 33 1_todo/1_clarify 'clarify_owner: agent\n' '<!--\n- created by agent (clarify) 2026-01-01\n-->\n- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
out="$("$SUT" 33 go 2>&1)"; rc=$?
check "created by agent in comment only: exit" 1 "$rc"

# --- entry into 1_clarify resets the owner to human --------------------------------
# 26. a GO'd item sent back (no --keep-owner) becomes human, logged; a hand-edit back to
# agent does not resurrect the earlier flip
item 34 1_todo/1_clarify '' '- -> go 2026-01-02 (GO: "ok", chat)\n'
"$SUT" 34 go >/dev/null 2>&1
check "reset: GO'd item agent" "agent" "$(owner_of 34)"
out="$("$SUT" 34 clarify 2>&1)"; rc=$?
check "reset: send back exit" 0 "$rc"
check "reset: owner human" "human" "$(owner_of 34)"
contains "reset: logged in History" "clarify_owner agent -> human" "$(cat "$(file_of 34)")"
contains "reset: printed" "clarify_owner" "$out"
sed -i 's/^clarify_owner: human/clarify_owner: agent/' "$(file_of 34)"
printf -- '- -> go 2026-01-05 (GO: agent per SOTA rule, sneaky)\n' >> "$(file_of 34)"
out="$("$SUT" 34 go 2>&1)"; rc=$?
check "reset then hand-edit: exit" 1 "$rc"
check "reset then hand-edit: stays" "1_todo/1_clarify" "$(where 34)"

# 26b. without a hand edit: the user GO given before the send-back does not carry over
item 37 1_todo/1_clarify '' '- -> go 2026-01-02 (GO: "ok", chat)\n'
"$SUT" 37 go >/dev/null 2>&1
"$SUT" 37 clarify >/dev/null 2>&1
out="$("$SUT" 37 go 2>&1)"; rc=$?
check "old user GO after send-back: exit" 1 "$rc"
printf -- '- -> go 2026-01-06 (GO: "decided, go", chat)\n' >> "$(file_of 37)"
out="$("$SUT" 37 go 2>&1)"; rc=$?
check "new user GO after send-back: exit" 0 "$rc"

# 26c. a child the user GO'd while its parent was undecided keeps its agent origin
contains "child user GO: origin names the parent" "origin: created by agent, parent #20" "$(cat "$(file_of 22)")"

# 27. done -> clarify (bug found) also resets to human
item 35 1_todo/1_clarify 'clarify_owner: agent\nparent: 12\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, x)\n'
"$SUT" 35 go >/dev/null 2>&1
"$SUT" 35 done >/dev/null 2>&1
"$SUT" 35 clarify >/dev/null 2>&1
check "done -> clarify: owner human" "human" "$(owner_of 35)"

# 28. --keep-owner only applies to target clarify
out="$("$SUT" 35 hold --keep-owner 2>&1)"; rc=$?
check "keep-owner on non-clarify target: exit" 1 "$rc"
check "keep-owner on non-clarify target: stays" "1_todo/1_clarify" "$(where 35)"

# --- unblock sweep ----------------------------------------------------------------
# 29. all blockers done but the GO gate refuses (item 13 from case 12): visible in pass 2
out="$(CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" 2>&1)"
contains "sweep: refused GO surfaced" "#13 all blockers done, GO gate refused:" "$out"
contains "sweep: reason shown" "human-owned" "$out"

# 30. auto-unblock back to clarify keeps the owner (not a send-back)
item 36 1_todo/3_blocked 'clarify_owner: agent\nparent: 12\nblocked_by: [12]\nunblock_to: clarify\n' ''
CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1
check "sweep -> clarify: moved" "1_todo/1_clarify" "$(where 36)"
check "sweep -> clarify: owner kept" "agent" "$(owner_of 36)"

# 11. neutral agent decision marker (GO: agent decision, <reason>) and the old SOTA marker
item 60 1_todo/1_clarify 'clarify_owner: agent\nparent: 3\n' '- -> go 2026-01-02 (GO: agent decision, standard approach, no user taste involved)\n'
out="$("$SUT" 60 go 2>&1)"; rc=$?
check "neutral marker, agent owner: exit" 0 "$rc"
check "neutral marker, agent owner: moved" "1_todo/2_go" "$(where 60)"
check "neutral marker, agent owner: owner stays agent" "agent" "$(owner_of 60)"

item 61 1_todo/1_clarify 'clarify_owner: human\n' '- -> go 2026-01-02 (GO: agent decision, default is clear)\n'
out="$("$SUT" 61 go 2>&1)"; rc=$?
check "neutral marker, human owner: exit" 1 "$rc"
check "neutral marker, human owner: stays" "1_todo/1_clarify" "$(where 61)"
contains "neutral marker, human owner: message" "does not count for a human-owned item" "$out"

item 62 1_todo/1_clarify 'clarify_owner: agent\nparent: 3\n' '- -> go 2026-01-02 (GO: agent per SOTA rule, old marker still valid)\n'
out="$("$SUT" 62 go 2>&1)"; rc=$?
check "old SOTA marker, agent owner: still accepted" 0 "$rc"
check "old SOTA marker, agent owner: moved" "1_todo/2_go" "$(where 62)"

item 63 1_todo/1_clarify 'clarify_owner: agent\nparent: 3\n' ''
out="$("$SUT" 63 go 2>&1)"; rc=$?
check "agent owner, no marker: refused" 1 "$rc"
contains "agent owner, no marker: names neutral marker" "(GO: agent decision, <reason>)" "$out"

# --- --remove-duplicate (#142 d): one duplicate item file, nothing else ----------
present() { if [ -e "$1" ] || [ -L "$1" ]; then echo yes; else echo no; fi; }
DUP="$I/1_todo/2_go"
mkdir -p "$TMP/outside"

# D12. no owner yes (flag missing): refused, the duplicate stays
item 70 1_todo/2_go '' ''
printf -- '---\nid: 70\ntitle: Typo copy\n---\n\n## History\n\n- created (clarify) 2021-01-02\n' > "$DUP/70-item-typo.md"
out="$("$SUT" --remove-duplicate "$DUP/70-item-typo.md" 2>&1)"; rc=$?
check "remove duplicate, no owner yes: exit" 1 "$rc"
contains "remove duplicate, no owner yes: names the flag" "--user-authorized" "$out"
check "remove duplicate, no owner yes: duplicate kept" "yes" "$(present "$DUP/70-item-typo.md")"

# D13. authorized, untracked duplicate with other content, another #70 file exists: removed, the rest stays
n_before="$(find "$I" -type f | wc -l)"
out="$("$SUT" --remove-duplicate "$DUP/70-item-typo.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, untracked: exit" 0 "$rc"
check "remove duplicate, untracked: duplicate gone" "no" "$(present "$DUP/70-item-typo.md")"
check "remove duplicate, untracked: original kept" "yes" "$(present "$DUP/70-item-70.md")"
check "remove duplicate, untracked: original unchanged" "1" "$(grep -c '^title: Item 70' "$DUP/70-item-70.md")"
check "remove duplicate, untracked: exactly one file fewer" "$((n_before - 1))" "$(find "$I" -type f | wc -l)"
contains "remove duplicate, untracked: names the removed id" "removed duplicate #70" "$out"

# D14. no other file with that id: refused (nothing would be kept)
printf -- '---\nid: 71\ntitle: Lone\n---\n' > "$DUP/71-lone.md"
out="$("$SUT" --remove-duplicate "$DUP/71-lone.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, no other copy: exit" 1 "$rc"
check "remove duplicate, no other copy: file kept" "yes" "$(present "$DUP/71-lone.md")"

# D15. a file outside the items tree: refused, even with the owner yes
printf -- '---\nid: 72\n---\n' > "$TMP/outside/72-copy.md"
item 72 1_todo/2_go '' ''
out="$("$SUT" --remove-duplicate "$TMP/outside/72-copy.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, outside items: exit" 1 "$rc"
check "remove duplicate, outside items: file kept" "yes" "$(present "$TMP/outside/72-copy.md")"

# D16. a symlink is never removed (the link target could be the only copy)
item 73 1_todo/2_go '' ''
ln -s "$DUP/73-item-73.md" "$DUP/73-link.md"
out="$("$SUT" --remove-duplicate "$DUP/73-link.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, symlink: exit" 1 "$rc"
check "remove duplicate, symlink: link kept" "yes" "$(present "$DUP/73-link.md")"
check "remove duplicate, symlink: target kept" "yes" "$(present "$DUP/73-item-73.md")"

# D17. a name that is not <id>-<slug>.md: refused
item 74 1_todo/2_go '' ''
printf 'notes\n' > "$DUP/notes.md"
out="$("$SUT" --remove-duplicate "$DUP/notes.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, no id in name: exit" 1 "$rc"
check "remove duplicate, no id in name: file kept" "yes" "$(present "$DUP/notes.md")"

# D18. a directory is never removed
item 75 1_todo/2_go '' ''
mkdir "$DUP/75-dir.md"
out="$("$SUT" --remove-duplicate "$DUP/75-dir.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, directory: exit" 1 "$rc"
check "remove duplicate, directory: kept" "yes" "$(present "$DUP/75-dir.md")"

# D19. the id match is numeric: 19 has no other copy when only 190 exists
item 190 2_done '' ''
printf -- '---\nid: 19\n---\n' > "$DUP/19-typo.md"
out="$("$SUT" --remove-duplicate "$DUP/19-typo.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, 190 is not 19: exit" 1 "$rc"
check "remove duplicate, 190 is not 19: file kept" "yes" "$(present "$DUP/19-typo.md")"

# D20. an empty path and an unknown extra option: refused
out="$("$SUT" --remove-duplicate "" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, empty path: exit" 1 "$rc"
item 76 1_todo/2_go '' ''
printf -- '---\nid: 76\n---\n' > "$DUP/76-typo.md"
out="$("$SUT" --remove-duplicate "$DUP/76-typo.md" --user-authorized --force 2>&1)"; rc=$?
check "remove duplicate, unknown option: exit" 1 "$rc"
check "remove duplicate, unknown option: file kept" "yes" "$(present "$DUP/76-typo.md")"

# D21. git: a tracked duplicate that differs from the other copy is refused
G="$TMP/gitrepo"
mkdir -p "$G/.credo/items/1_todo/2_go"
git init -q "$G"
printf -- '---\nid: 80\ntitle: Kept\n---\n' > "$G/.credo/items/1_todo/2_go/80-a.md"
printf -- '---\nid: 80\ntitle: Other\n---\n' > "$G/.credo/items/1_todo/2_go/80-b.md"
git -C "$G" add -- .credo
out="$(CREDO_DIR="$G/.credo" "$SUT" --remove-duplicate "$G/.credo/items/1_todo/2_go/80-b.md" --user-authorized 2>&1)"; rc=$?
check "git tracked differing duplicate: exit" 1 "$rc"
check "git tracked differing duplicate: kept" "yes" "$(present "$G/.credo/items/1_todo/2_go/80-b.md")"
contains "git tracked differing duplicate: names the rule" "tracked" "$out"

# D22. git: a tracked duplicate byte-identical to the other copy may go
printf -- '---\nid: 81\ntitle: Same\n---\n' > "$G/.credo/items/1_todo/2_go/81-a.md"
cp "$G/.credo/items/1_todo/2_go/81-a.md" "$G/.credo/items/1_todo/2_go/81-b.md"
git -C "$G" add -- .credo
out="$(CREDO_DIR="$G/.credo" "$SUT" --remove-duplicate "$G/.credo/items/1_todo/2_go/81-b.md" --user-authorized 2>&1)"; rc=$?
check "git tracked identical duplicate: exit" 0 "$rc"
check "git tracked identical duplicate: removed" "no" "$(present "$G/.credo/items/1_todo/2_go/81-b.md")"
check "git tracked identical duplicate: other copy kept" "yes" "$(present "$G/.credo/items/1_todo/2_go/81-a.md")"

# D23. git: an untracked typo duplicate with other content may go (the reported case)
printf -- '---\nid: 82\ntitle: Real\n---\n' > "$G/.credo/items/1_todo/2_go/82-a.md"
git -C "$G" add -- .credo/items/1_todo/2_go/82-a.md
printf -- '---\nid: 82\ntitle: Typo\n---\n' > "$G/.credo/items/1_todo/2_go/82-typo.md"
out="$(CREDO_DIR="$G/.credo" "$SUT" --remove-duplicate "$G/.credo/items/1_todo/2_go/82-typo.md" --user-authorized 2>&1)"; rc=$?
check "git untracked duplicate: exit" 0 "$rc"
check "git untracked duplicate: removed" "no" "$(present "$G/.credo/items/1_todo/2_go/82-typo.md")"
check "git untracked duplicate: tracked copy kept" "yes" "$(present "$G/.credo/items/1_todo/2_go/82-a.md")"

# D24. a duplicate in parked/hold is inside the items tree and may go
item 83 1_todo/2_go '' ''
printf -- '---\nid: 83\n---\n' > "$I/parked/hold/83-copy.md"
out="$("$SUT" --remove-duplicate "$I/parked/hold/83-copy.md" --user-authorized 2>&1)"; rc=$?
check "remove duplicate, parked copy: exit" 0 "$rc"
check "remove duplicate, parked copy: removed" "no" "$(present "$I/parked/hold/83-copy.md")"

# --- blocked behind a parked item (#222) --------------------------------------------
# A fresh tree, so the moves of the sweep only touch these items.
export CREDO_DIR="$TMP/p/.credo"
I="$CREDO_DIR/items"
mkdir -p "$I/1_todo/1_clarify" "$I/1_todo/2_go" "$I/1_todo/3_blocked" "$I/2_done" "$I/parked/hold" "$I/parked/future" "$I/4_archived"
fm_of() { awk 'NR==1&&/^---/{f=1;next} f&&/^---/{exit} f' "$(file_of "$1")"; }

# P1. #66 parked by the owner; #60 waits on it directly, #48 transitively through #60
item 66 parked/hold '' '- -> go 2026-01-02 (GO: "build it", chat)\n- -> hold 2026-01-03 (until a date)\n'
item 60 1_todo/3_blocked 'blocked_by: [66]\nunblock_to: go\n' '- -> go 2026-01-02 (GO: "yes", chat)\n- -> blocked 2026-01-02 (needs #66)\n'
item 48 1_todo/3_blocked 'clarify_owner: agent\nparent: 66\nblocked_by: [60]\nunblock_to: clarify\n' '- -> blocked 2026-01-02 (needs #60)\n'
out="$(CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" 2>&1)"
check "P1 direct dependent parked" "parked/hold" "$(where 60)"
check "P1 transitive dependent parked" "parked/hold" "$(where 48)"
check "P1 owner-parked blocker untouched" "parked/hold" "$(where 66)"
contains "P1 parked_behind direct" "parked_behind: [66]" "$(fm_of 60)"
contains "P1 parked_behind transitive names the direct blocker" "parked_behind: [60]" "$(fm_of 48)"
contains "P1 blocked_by kept" "blocked_by: [60]" "$(fm_of 48)"
contains "P1 unblock_to kept" "unblock_to: clarify" "$(fm_of 48)"
contains "P1 History line" "parked behind #66" "$(last_history 60)"
contains "P1 CLI output" "parked #60 -> parked/hold behind #66" "$out"
lacks "P1 owner-parked blocker gets no marker" "parked_behind" "$(fm_of 66)"

# P2. a re-run is idempotent, and the SessionStart hook reports the parked dependents
out="$(CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" 2>&1)"
check "P2 re-run: still parked" "parked/hold" "$(where 60)"
check "P2 re-run: one parked_behind line" "1" "$(grep -c '^parked_behind:' "$(file_of 60)")"
out="$(printf '{"session_id":"test-sess-1","hook_event_name":"SessionStart"}' | CREDO_DIR="$CREDO_DIR" "$SWEEP" 2>/dev/null)"
contains "P2 hook reports parked dependent" "#60 parked behind #66" "$out"
contains "P2 hook reports transitive dependent" "#48 parked behind #60" "$out"

# P3. the parked blocker comes back to go: both dependents return to 3_blocked, not buildable
out="$("$SUT" 66 go 2>&1)"; rc=$?
check "P3 blocker to go: exit" 0 "$rc"
check "P3 direct dependent back in blocked" "1_todo/3_blocked" "$(where 60)"
check "P3 transitive dependent back in blocked" "1_todo/3_blocked" "$(where 48)"
contains "P3 move prints the return" "unblock sweep: returned #60 -> blocked" "$out"
lacks "P3 parked_behind removed" "parked_behind" "$(fm_of 60)"
lacks "P3 parked_behind removed (transitive)" "parked_behind" "$(fm_of 48)"
contains "P3 blocked_by kept" "blocked_by: [66]" "$(fm_of 60)"
contains "P3 unblock_to go kept" "unblock_to: go" "$(fm_of 60)"
contains "P3 unblock_to clarify kept" "unblock_to: clarify" "$(fm_of 48)"
contains "P3 History line" "left parked" "$(last_history 60)"

# P4. the blocker is delivered: the normal auto-unblock applies, step by step
"$SUT" 66 done >/dev/null 2>&1
check "P4 direct dependent unblocked to go" "1_todo/2_go" "$(where 60)"
check "P4 transitive dependent still blocked" "1_todo/3_blocked" "$(where 48)"
"$SUT" 60 done >/dev/null 2>&1
check "P4 transitive dependent unblocked to clarify" "1_todo/1_clarify" "$(where 48)"

# P5. parking a blocker via the move helper takes its 3_blocked dependents along (transitively)
item 70 1_todo/2_go '' '- -> go 2026-01-02 (GO: "yes", chat)\n'
item 71 1_todo/3_blocked 'blocked_by: [70]\nunblock_to: go\n' '- -> go 2026-01-02 (GO: "yes", chat)\n'
item 72 1_todo/3_blocked 'blocked_by: [71]\nunblock_to: go\n' '- -> go 2026-01-02 (GO: "yes", chat)\n'
out="$("$SUT" 70 future 2>&1)"; rc=$?
check "P5 park blocker: exit" 0 "$rc"
check "P5 direct dependent follows into future" "parked/future" "$(where 71)"
check "P5 transitive dependent follows into future" "parked/future" "$(where 72)"
contains "P5 move prints the follow" "unblock sweep: parked #71 -> parked/future behind #70" "$out"

# P6. an owner-parked item with blocked_by but without parked_behind is never moved
item 80 parked/hold 'blocked_by: [81]\n' '- -> hold 2026-01-02 (owner: later)\n'
item 81 1_todo/2_go '' '- -> go 2026-01-02 (GO: "yes", chat)\n'
CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1
check "P6 owner-parked item stays while blocker in go" "parked/hold" "$(where 80)"
"$SUT" 81 done >/dev/null 2>&1
check "P6 owner-parked item stays after blocker done" "parked/hold" "$(where 80)"

# P7. any move out of parked drops the marker (here: the owner archives a sweep-parked item)
"$SUT" 72 archived >/dev/null 2>&1
check "P7 archived" "4_archived" "$(where 72)"
lacks "P7 parked_behind dropped" "parked_behind" "$(fm_of 72)"
contains "P7 blocked_by kept" "blocked_by: [71]" "$(fm_of 72)"

# P8. a blocker cycle among 3_blocked items ends and moves nothing
item 90 1_todo/3_blocked 'blocked_by: [91]\nunblock_to: go\n' ''
item 91 1_todo/3_blocked 'blocked_by: [90]\nunblock_to: go\n' ''
timeout 30 env CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1; rc=$?
check "P8 cycle: sweep ends" 0 "$rc"
check "P8 cycle: stays blocked" "1_todo/3_blocked" "$(where 90)"

# P9. the dependent goes into the subfolder of its parked blocker (here parked/future)
item 95 parked/future '' '- -> future 2026-01-02 (owner)\n'
item 96 1_todo/3_blocked 'blocked_by: [95]\nunblock_to: go\n' '- -> go 2026-01-02 (GO: "yes", chat)\n'
CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1
check "P9 dependent into the blocker's subfolder" "parked/future" "$(where 96)"

# O1. old agent item without a provenance line (#297): the sweep returns it to go
item 100 2_done '' ''
item 101 1_todo/3_blocked 'clarify_owner: agent\nblocked_by: [100]\nunblock_to: go\n' '- -> blocked 2026-01-02 (needs #100)\n'
item 102 1_todo/3_blocked 'clarify_owner: agent\nblocked_by: [100]\n' ''
# still gated: human owner, missing owner, human ownership in the History, open owner decision
item 103 1_todo/3_blocked 'clarify_owner: human\nblocked_by: [100]\nunblock_to: go\n' ''
item 104 1_todo/3_blocked 'blocked_by: [100]\nunblock_to: go\n' ''
item 105 1_todo/3_blocked 'clarify_owner: agent\nblocked_by: [100]\nunblock_to: go\n' '- created by user (clarify) 2026-01-01\n'
item 106 1_todo/3_blocked 'clarify_owner: agent\nblocked_by: [100]\nunblock_to: go\n' '- -> clarify 2026-01-02 (clarify_owner agent -> human, set on entry into 1_clarify)\n'
item 107 1_todo/3_blocked 'clarify_owner: agent\nblocked_by: [100]\nunblock_to: clarify\n' ''
item 108 1_todo/3_blocked 'clarify_owner: agent\nblocked_by: [100, 109]\nunblock_to: go\n' ''
item 109 1_todo/2_go '' '- -> go 2026-01-02 (GO: "yes", chat)\n'
# by hand (no sweep) the gate stays closed
out="$("$SUT" 101 go 2>&1)"; rc=$?
check "O1 by hand: refused" 1 "$rc"
CREDO_DIR="$CREDO_DIR" "$SWEEP" "$CREDO_DIR" >/dev/null 2>&1
check "O1 old agent item returns to go" "1_todo/2_go" "$(where 101)"
contains "O1 auto-unblock logged" "auto-unblock: #100 done" "$(last_history 101)"
check "O1 legacy item without unblock_to returns to go" "1_todo/2_go" "$(where 102)"
check "O1 human owner stays" "1_todo/3_blocked" "$(where 103)"
check "O1 missing owner stays" "1_todo/3_blocked" "$(where 104)"
check "O1 created by user stays" "1_todo/3_blocked" "$(where 105)"
check "O1 reset to human stays" "1_todo/3_blocked" "$(where 106)"
check "O1 open decision goes to clarify" "1_todo/1_clarify" "$(where 107)"
check "O1 undelivered blocker stays" "1_todo/3_blocked" "$(where 108)"

printf 'passed: %s, failed: %s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
