#!/bin/bash
# Tests for credo-worktree-cleanup.sh. Builds throwaway git repos with several linked
# worktrees in a temp dir (removed on exit): merged+clean removed (branch deleted,
# symlink targets in the main checkout survive), unmerged kept, dirty kept, fresh
# (never committed) kept, a branch fast-forwarded from main without a commit of its own
# kept while fresh, own commits removed even when fresh, locked kept, the worktree the
# command runs in kept, the main worktree never touched, --dry-run removes nothing, JSON
# output valid. Opt-out: a locked worktree is kept and reported with its lock reason
# (normal, --dry-run, JSON), --keep <path|branch> (repeatable) is a one-off exception,
# --list-locked lists locks, and an unlocked worktree is cleaned up again.
# Rebased branches (patch-equivalent in the base, not an ancestor) are removed, the branch is
# kept because `git branch -d` refuses, and the owner gets the `git branch -D` command. A
# merged worktree with untracked files, a live process inside, or a lock is kept and marked
# "(ask owner)"; ignored scratch does not count as a change.
# Setup links (#141): an untracked symlink that resolves into the main checkout is no change.
# Lossless (#141): a merged worktree whose only changes are .credo/ files whose lines are all
# in the main checkout (a repeated line needs a second copy there) is removed when the owner
# setting "clean up merged worktrees automatically" (DOGMA-PERMISSIONS, stable id 36ch) is [x];
# with [?] or no setting it is listed as a candidate, with [ ] it is kept. --allow-lossless is
# the one-off approval of an owner answer and does not override [ ].
# Squash-merged (#298): content in main, or a merged GitHub PR at the same tip (gh stubbed), removes
# the worktree and force-deletes the branch; an extra unmerged commit, a dirty tree or a moved tip keeps it.
# Usage: bash test-worktree-cleanup.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/credo-worktree-cleanup.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-wt-cleanup-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# the owner setting is read through credo-dogma-mode.sh: isolate it from the real session and profile
export DOGMA_CREDO_CONFIG=none DOGMA_SESSION_DIR="$TMP/session" CLAUDE_CONFIG_DIR="$TMP/cfg"
unset CREDO_SESSION_ID CLAUDE_CODE_SESSION_ID
mkdir -p "$DOGMA_SESSION_DIR" "$CLAUDE_CONFIG_DIR"

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
contains() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
branch_exists() { if git -C "$R" show-ref --verify --quiet "refs/heads/$1"; then echo yes; else echo no; fi; }

R="$TMP/repo"
W="$TMP/repo-worktrees"
mkdir -p "$R"
git -C "$R" init -q -b main
echo base > "$R/file.txt"
git -C "$R" add file.txt
git -C "$R" commit -q -m init
# excluded files in the main checkout that worktrees link to; the setup writes an anchored line
# for a linked directory, because a "dir/" pattern does not match a symlink (the link would show
# as untracked and count as a change)
printf 'CLAUDE.md\n/.credo\n' >> "$R/.git/info/exclude"
echo rules > "$R/CLAUDE.md"
mkdir -p "$R/.credo/items"
echo item > "$R/.credo/items/1-a.md"

commit_in() { # worktree file content
    echo "$3" > "$1/$2"
    git -C "$1" add "$2"
    git -C "$1" commit -q -m "$2"
}

# merged + clean, with setup symlinks (file and dir; excluded, so they are no changes)
git -C "$R" worktree add -q -b wt/merged "$W/merged"
commit_in "$W/merged" merged.txt m
git -C "$R" merge -q --no-ff -m "merge merged" wt/merged
ln -s ../../repo/CLAUDE.md "$W/merged/CLAUDE.md"
ln -s ../../repo/.credo "$W/merged/.credo"

# unmerged
git -C "$R" worktree add -q -b wt/unmerged "$W/unmerged"
commit_in "$W/unmerged" unmerged.txt u

# merged but dirty (tracked change)
git -C "$R" worktree add -q -b wt/dirty "$W/dirty"
commit_in "$W/dirty" dirty.txt d
git -C "$R" merge -q --no-ff -m "merge dirty" wt/dirty
echo changed >> "$W/dirty/dirty.txt"

# fresh: never committed, just created (an agent may be starting in it)
git -C "$R" worktree add -q -b wt/fresh "$W/fresh"
# never committed with untracked work
git -C "$R" worktree add -q -b wt/fresh-work "$W/fresh-work"
echo newfile > "$W/fresh-work/new.txt"

# merged + clean but locked
git -C "$R" worktree add -q -b wt/locked "$W/locked"
commit_in "$W/locked" locked.txt l
git -C "$R" merge -q --no-ff -m "merge locked" wt/locked
git -C "$R" worktree lock --reason "keep: owner" "$W/locked"

# merged + clean, used as the cwd of a run
git -C "$R" worktree add -q -b wt/here "$W/here"
commit_in "$W/here" here.txt h
git -C "$R" merge -q --no-ff -m "merge here" wt/here

# ---------- dry run ----------
out="$("$SUT" --dry-run "$R")"; rc=$?
check "dry-run exit" 0 "$rc"
contains "dry-run base" "base=main" "$out"
contains "dry-run merged candidate" "candidate $W/merged branch=wt/merged reason=merged into main, clean" "$out"
contains "dry-run unmerged kept" "kept $W/unmerged branch=wt/unmerged reason=not merged into main" "$out"
contains "dry-run dirty kept" "kept $W/dirty branch=wt/dirty reason=uncommitted changes to tracked files" "$out"
contains "dry-run fresh kept" "kept $W/fresh branch=wt/fresh reason=no commits yet" "$out"
contains "dry-run locked kept with reason" "kept $W/locked branch=wt/locked reason=locked: keep: owner" "$out"
contains "dry-run merged dirty asks the owner" "kept $W/dirty branch=wt/dirty reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "dry-run merged keep-locked asks nobody" "kept $W/locked branch=wt/locked reason=locked: keep: owner" "$out"
check "dry-run unmerged asks nobody" "" "$(printf '%s\n' "$out" | grep "$W/unmerged" | grep "ask owner" || true)"
check "dry-run main not listed" "" "$(printf '%s\n' "$out" | grep " $R branch=" || true)"
check "dry-run removed nothing" "yes yes yes yes yes" "$(exists "$W/merged") $(exists "$W/unmerged") $(exists "$W/dirty") $(exists "$W/fresh") $(exists "$W/here")"
check "dry-run branch kept" yes "$(branch_exists wt/merged)"

# fresh-hours 0: a never-committed, untouched worktree becomes a candidate
out="$("$SUT" --dry-run --fresh-hours 0 "$R")"
contains "fresh-hours 0: fresh candidate" "candidate $W/fresh branch=wt/fresh reason=never committed" "$out"
contains "fresh-hours 0: untracked work kept" "kept $W/fresh-work branch=wt/fresh-work reason=1 untracked file(s), not committed (ask owner)" "$out"

# JSON
json="$("$SUT" --dry-run --json "$R")"
check "json valid" ok "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("ok" if d["dry_run"] and d["base"]=="main" else "bad")' 2>&1)"
check "json locked reason" "kept|keep: owner" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["path"].endswith("/locked")][0]; print(e["status"]+"|"+e.get("lock_reason",""))' 2>&1)"

# --list-locked: only locked worktrees with their reason, removes nothing
out="$("$SUT" --list-locked "$R")"; rc=$?
check "list-locked exit" 0 "$rc"
check "list-locked output" "locked $W/locked branch=wt/locked reason=keep: owner" "$out"
json="$("$SUT" --list-locked --json "$R")"
check "list-locked json" "1|keep: owner" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(str(len(d["locked"]))+"|"+d["locked"][0]["reason"])' 2>&1)"
check "list-locked removed nothing" yes "$(exists "$W/merged")"

# ---------- real run from inside a merged worktree ----------
out="$(cd "$W/here" && "$SUT")"; rc=$?
check "run exit" 0 "$rc"
contains "run merged removed" "removed $W/merged branch=wt/merged" "$out"
contains "run branch deleted" "branch_deleted=wt/merged" "$out"
contains "run cwd worktree kept" "kept $W/here branch=wt/here reason=this command runs inside it" "$out"
check "merged worktree dir gone" no "$(exists "$W/merged")"
check "merged branch gone" no "$(branch_exists wt/merged)"
check "symlinked file target survives" rules "$(cat "$R/CLAUDE.md")"
check "symlinked dir target survives" item "$(cat "$R/.credo/items/1-a.md")"
check "unmerged kept" "yes yes" "$(exists "$W/unmerged") $(branch_exists wt/unmerged)"
check "dirty kept with its change" "d
changed" "$(cat "$W/dirty/dirty.txt")"
check "fresh kept" yes "$(exists "$W/fresh")"
check "fresh-work kept" yes "$(exists "$W/fresh-work/new.txt")"
contains "run locked reported" "kept $W/locked branch=wt/locked reason=locked: keep: owner" "$out"
check "locked kept" yes "$(exists "$W/locked")"
check "here kept" yes "$(exists "$W/here")"
check "main worktree intact" "base" "$(cat "$R/file.txt")"
check "main worktree clean" "" "$(git -C "$R" status --porcelain)"
check "worktree list lost exactly one" 7 "$(git -C "$R" worktree list | wc -l | tr -d ' ')"

# second run from the main checkout removes "here" too; idempotent otherwise
out="$("$SUT" "$R")"
contains "second run removes here" "removed $W/here branch=wt/here" "$out"
check "second run nothing else removed" 1 "$(printf '%s\n' "$out" | grep -c '^removed' || true)"
out="$("$SUT" "$R")"
check "third run removes nothing" 0 "$(printf '%s\n' "$out" | grep -c '^removed' || true)"

# a manually deleted worktree dir is only pruned from the admin data
git -C "$R" worktree add -q -b wt/gone "$W/gone"
rm -rf -- "$W/gone"
"$SUT" "$R" >/dev/null
check "missing dir pruned" 0 "$(git -C "$R" worktree list --porcelain | grep -c "$W/gone" || true)"

# ---------- fresh worktrees: a fast-forward from main is not an own commit ----------
R5="$TMP/repo5"
W5="$TMP/repo5-worktrees"
mkdir -p "$R5"
git -C "$R5" init -q -b main
echo base > "$R5/f"; git -C "$R5" add f; git -C "$R5" commit -q -m init
# (a) fresh, never committed, no edits: kept
git -C "$R5" worktree add -q -b wt/pristine "$W5/pristine"
# (a2) fresh, fast-forwarded to a moved main (the reflog gets a second entry), no commit of its own
git -C "$R5" worktree add -q -b wt/synced "$W5/synced"
echo advance > "$R5/g"; git -C "$R5" add g; git -C "$R5" commit -q -m advance
git -C "$W5/synced" merge -q --ff-only main
# (b) own commit, fast-forwarded into main: merged and clean, removed even though it is fresh
git -C "$R5" worktree add -q -b wt/ffown "$W5/ffown"
commit_in "$W5/ffown" ff.txt ff
git -C "$R5" merge -q --ff-only wt/ffown
# (b2) own commit, merged with --no-ff: removed even though it is fresh
git -C "$R5" worktree add -q -b wt/nffown "$W5/nffown"
commit_in "$W5/nffown" nff.txt nff
git -C "$R5" merge -q --no-ff -m "merge nff" wt/nffown

out="$("$SUT" --dry-run "$R5")"
contains "fresh pristine kept" "kept $W5/pristine branch=wt/pristine reason=no commits yet (fresh worktree)" "$out"
contains "fresh ff-synced kept" "kept $W5/synced branch=wt/synced reason=no commits yet (fresh worktree)" "$out"
contains "fresh own commit ff-merged is a candidate" "candidate $W5/ffown branch=wt/ffown reason=merged into main, clean" "$out"
contains "fresh own commit no-ff-merged is a candidate" "candidate $W5/nffown branch=wt/nffown reason=merged into main, clean" "$out"
out="$("$SUT" --dry-run --fresh-hours 0 "$R5")"
contains "fresh-hours 0: ff-synced without commits is a candidate" "candidate $W5/synced branch=wt/synced reason=never committed" "$out"
out="$("$SUT" "$R5")"
check "real run: pristine and ff-synced kept" "yes yes" "$(exists "$W5/pristine") $(exists "$W5/synced")"
contains "real run: ff-merged own commit removed" "removed $W5/ffown branch=wt/ffown" "$out"
contains "real run: no-ff-merged own commit removed" "removed $W5/nffown branch=wt/nffown" "$out"

# ---------- wiring: credo-item-move.sh runs the cleanup at item close ----------
MOVE="$SCRIPT_DIR/credo-item-move.sh"
R2="$TMP/repo2"
W2="$TMP/repo2-worktrees"
mkdir -p "$R2"
git -C "$R2" init -q -b main
echo base > "$R2/f"; git -C "$R2" add f; git -C "$R2" commit -q -m init
printf '.credo/\nDOGMA-PERMISSIONS.md\n' >> "$R2/.git/info/exclude"
mkdir -p "$R2/.credo/items/1_todo/2_go" "$R2/.credo/items/2_done"
for i in 1 2 3; do printf -- '---\nid: %s\ntitle: t\n---\n' "$i" > "$R2/.credo/items/1_todo/2_go/$i-t.md"; done
git -C "$R2" worktree add -q -b wt/x "$W2/x"
commit_in "$W2/x" x.txt x
git -C "$R2" merge -q --no-ff -m "merge x" wt/x
set_cleanup() { # state
    printf '<permissions>\n## Workflow Permissions\n\n### Hydra\n- [%s] clean up merged worktrees automatically\n</permissions>\n' "$1" > "$R2/DOGMA-PERMISSIONS.md"
}
set_cleanup ' '
out="$(cd "$R2" && CREDO_DIR="$R2/.credo" "$MOVE" 1 done 2>&1)"
check "move [ ]: no cleanup output" "" "$(printf '%s\n' "$out" | grep 'worktree cleanup' || true)"
check "move [ ]: worktree kept" yes "$(exists "$W2/x")"
set_cleanup '?'
out="$(cd "$R2" && CREDO_DIR="$R2/.credo" "$MOVE" 2 done 2>&1)"
contains "move [?]: candidate listed" "worktree cleanup: candidate $W2/x" "$out"
contains "move [?]: ask hint" "ask the user" "$out"
check "move [?]: worktree kept" yes "$(exists "$W2/x")"
set_cleanup x
out="$(cd "$R2" && CREDO_DIR="$R2/.credo" "$MOVE" 3 done 2>&1)"
contains "move [x]: removed" "worktree cleanup: removed $W2/x" "$out"
check "move [x]: worktree gone" no "$(exists "$W2/x")"
check "move [x]: item moved" yes "$(exists "$R2/.credo/items/2_done/3-t.md")"
# stable id §36ch: reworded line in another subsection wins over a stale text line
printf -- '---\nid: 4\ntitle: t\n---\n' > "$R2/.credo/items/1_todo/2_go/4-t.md"
git -C "$R2" worktree add -q -b wt/y "$W2/y"
commit_in "$W2/y" y.txt y
git -C "$R2" merge -q --no-ff -m "merge y" wt/y
printf '<permissions>\n## Workflow Permissions\n\n### Hydra\n- [ ] clean up merged worktrees automatically\n\n### Aufräumen\n- [x] (§36ch) Gemergte Worktrees ohne Rückfrage entfernen\n</permissions>\n' > "$R2/DOGMA-PERMISSIONS.md"
out="$(cd "$R2" && CREDO_DIR="$R2/.credo" "$MOVE" 4 done 2>&1)"
contains "move id [x] reworded: removed" "worktree cleanup: removed $W2/y" "$out"
check "move id [x] reworded: worktree gone" no "$(exists "$W2/y")"
# [?] lists the owner questions too (kept with "(ask owner)"), not only the candidates
git -C "$R2" worktree add -q -b wt/z "$W2/z"
commit_in "$W2/z" z.txt z
git -C "$R2" merge -q --no-ff -m "merge z" wt/z
echo draft > "$W2/z/draft.txt"
printf -- '---\nid: 5\ntitle: t\n---\n' > "$R2/.credo/items/1_todo/2_go/5-t.md"
set_cleanup '?'
out="$(cd "$R2" && CREDO_DIR="$R2/.credo" "$MOVE" 5 done 2>&1)"
contains "move [?]: owner question listed" "worktree cleanup: kept $W2/z branch=wt/z reason=1 untracked file(s), not committed (ask owner)" "$out"
contains "move [?]: ask hint names the question" "ask the user" "$out"
check "move [?]: untracked worktree kept" yes "$(exists "$W2/z/draft.txt")"

# ---------- opt-out: lock and --keep ----------
R3="$TMP/repo3"
W3="$TMP/repo3-worktrees"
mkdir -p "$R3"
git -C "$R3" init -q -b main
echo base > "$R3/f"; git -C "$R3" add f; git -C "$R3" commit -q -m init
for n in a b c d e g; do
    git -C "$R3" worktree add -q -b "wt/$n" "$W3/$n"
    commit_in "$W3/$n" "$n.txt" "$n"
    git -C "$R3" merge -q --no-ff -m "merge $n" "wt/$n"
done
branch3_exists() { if git -C "$R3" show-ref --verify --quiet "refs/heads/$1"; then echo yes; else echo no; fi; }
git -C "$R3" worktree lock --reason "keep: owner" "$W3/a"
git -C "$R3" worktree lock "$W3/b"   # lock without a reason

out="$("$SUT" --dry-run "$R3")"
contains "lock with reason reported" "kept $W3/a branch=wt/a reason=locked: keep: owner" "$out"
contains "lock without reason reported" "kept $W3/b branch=wt/b reason=locked: no reason given" "$out"
contains "unlocked is a candidate" "candidate $W3/c branch=wt/c" "$out"

# --keep by path and by branch (repeatable), one-off, not persistent
out="$("$SUT" --dry-run --keep "$W3/c" --keep wt/d "$R3")"
contains "keep by path" "kept $W3/c branch=wt/c reason=keep requested (--keep)" "$out"
contains "keep by branch" "kept $W3/d branch=wt/d reason=keep requested (--keep)" "$out"
contains "keep leaves others" "candidate $W3/e branch=wt/e" "$out"
out="$("$SUT" --dry-run --keep "$W3/c/" "$R3")"
contains "keep path with trailing slash" "kept $W3/c branch=wt/c reason=keep requested (--keep)" "$out"
out="$("$SUT" --dry-run --keep nope "$R3" 2>&1 >/dev/null)"
contains "keep without match warns" "--keep matches no worktree: nope" "$out"
out="$("$SUT" --keep "$W3/c" --keep wt/d "$R3")"
contains "real run: keep path kept" "kept $W3/c branch=wt/c reason=keep requested (--keep)" "$out"
check "real run: keep dirs survive" "yes yes yes yes" "$(exists "$W3/c") $(exists "$W3/d") $(branch3_exists wt/c) $(branch3_exists wt/d)"
check "real run: locked survive" "yes yes yes yes" "$(exists "$W3/a") $(exists "$W3/b") $(branch3_exists wt/a) $(branch3_exists wt/b)"
check "real run: unlocked, not kept removed" "no no" "$(exists "$W3/e") $(exists "$W3/g")"
json="$("$SUT" --dry-run --json --keep wt/c "$R3")"
check "json keep status" "kept|keep requested (--keep)" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["branch"]=="wt/c"][0]; print(e["status"]+"|"+e["reason"])' 2>&1)"
out="$("$SUT" --list-locked "$R3")"
contains "list-locked reason" "locked $W3/a branch=wt/a reason=keep: owner" "$out"
contains "list-locked no reason" "locked $W3/b branch=wt/b reason=no reason given" "$out"
check "list-locked excludes unlocked" "" "$(printf '%s\n' "$out" | grep -E 'wt/(c|d)' || true)"

# a locked worktree whose directory is gone is not pruned (the lock protects the admin entry)
git -C "$R3" worktree add -q -b wt/h "$W3/h"
git -C "$R3" worktree lock --reason "keep: owner" "$W3/h"
rm -rf -- "$W3/h"
out="$("$SUT" "$R3")"
contains "locked missing dir reported as locked" "kept $W3/h branch=wt/h reason=locked: keep: owner" "$out"
check "locked missing dir entry survives" 1 "$(git -C "$R3" worktree list --porcelain | grep -c "$W3/h" || true)"
git -C "$R3" worktree unlock "$W3/h"
git -C "$R3" worktree prune

# unlock releases the keep: cleaned up again
git -C "$R3" worktree unlock "$W3/a"
out="$("$SUT" "$R3")"
contains "unlocked removed" "removed $W3/a branch=wt/a" "$out"
check "unlocked gone, still-locked kept" "no yes" "$(exists "$W3/a") $(exists "$W3/b")"

# ---------- --keep edge cases: locked, cwd, symlink, json warning, path vs branch, multi-line lock ----------
R4="$TMP/repo4"
W4="$TMP/repo4-worktrees"
mkdir -p "$R4"
git -C "$R4" init -q -b main
echo base > "$R4/f"; git -C "$R4" add f; git -C "$R4" commit -q -m init
mk4() { # path branch
    git -C "$R4" worktree add -q -b "$2" "$1"
    commit_in "$1" "$(basename "$1").txt" x
    git -C "$R4" merge -q --no-ff -m "merge $2" "$2"
}
mk4 "$W4/lk" wt/lk
mk4 "$W4/cw" wt/cw
mk4 "$W4/sl" wt/sl
mk4 "$W4/pa" wt/pa
mk4 "$W4/pb" pa            # branch named like the directory of another worktree
mk4 "$W4/ml" wt/ml
git -C "$R4" worktree lock --reason "keep: owner" "$W4/lk"
git -C "$R4" worktree lock --reason "$(printf 'first line\nbranch refs/heads/evil\tsecond')" "$W4/ml"

# --keep naming a locked worktree: no false warning, reason stays the lock reason
out="$("$SUT" --dry-run --keep "$W4/lk" "$R4" 2>&1 >/dev/null)"
check "keep locked by path: no warning" "" "$out"
out="$("$SUT" --dry-run --keep wt/lk "$R4" 2>&1 >/dev/null)"
check "keep locked by branch: no warning" "" "$out"
out="$("$SUT" --dry-run --keep "$W4/lk" "$R4" 2>/dev/null)"
contains "keep locked: reason stays the lock" "kept $W4/lk branch=wt/lk reason=locked: keep: owner" "$out"

# --keep naming the worktree the command runs in: no false warning
out="$(cd "$W4/cw" && "$SUT" --dry-run --keep "$W4/cw" 2>&1 >/dev/null)"
check "keep cwd worktree by path: no warning" "" "$out"
out="$(cd "$W4/cw" && "$SUT" --dry-run --keep wt/cw 2>&1 >/dev/null)"
check "keep cwd worktree by branch: no warning" "" "$out"
out="$(cd "$W4/cw" && "$SUT" --dry-run --keep "$W4/cw" 2>/dev/null)"
contains "keep cwd: reported as running inside" "kept $W4/cw branch=wt/cw reason=this command runs inside it" "$out"

# --keep via a symlinked path
ln -s "$W4/sl" "$TMP/link-sl"
out="$("$SUT" --dry-run --keep "$TMP/link-sl" "$R4" 2>&1)"
contains "keep symlinked path: kept" "kept $W4/sl branch=wt/sl reason=keep requested (--keep)" "$out"
check "keep symlinked path: no warning" "" "$(printf '%s\n' "$out" | grep 'matches no worktree' || true)"

# JSON mode: warning still on stderr, stdout stays valid JSON
out="$("$SUT" --dry-run --json --keep nope "$R4" 2>&1 >/dev/null)"
contains "json keep without match warns on stderr" "--keep matches no worktree: nope" "$out"
json="$("$SUT" --dry-run --json --keep nope "$R4" 2>/dev/null)"
check "json keep without match: stdout valid" "ok" "$(printf '%s' "$json" | python3 -c 'import json,sys; json.load(sys.stdin); print("ok")' 2>&1)"

# a --keep that is an existing directory (a worktree path) wins over a branch of the same name
out="$(cd "$W4" && "$SUT" --dry-run --keep pa "$R4" 2>&1)"
contains "keep path wins: path worktree kept" "kept $W4/pa branch=wt/pa reason=keep requested (--keep)" "$out"
contains "keep path wins: same-named branch not kept" "candidate $W4/pb branch=pa" "$out"
out="$("$SUT" --dry-run --keep pa "$R4" 2>&1)"
contains "keep branch when no such dir: kept" "kept $W4/pb branch=pa reason=keep requested (--keep)" "$out"

# multi-line lock reason: one clean line, control chars sanitized, branch not spoofed
out="$("$SUT" --dry-run "$R4")"
check "multi-line lock: exactly one report line" 1 "$(printf '%s\n' "$out" | grep -c "^kept $W4/ml " || true)"
contains "multi-line lock: sanitized reason" "kept $W4/ml branch=wt/ml reason=locked: first line branch refs/heads/evil second" "$out"
out="$("$SUT" --list-locked "$R4")"
contains "multi-line lock: list-locked sanitized" "locked $W4/ml branch=wt/ml reason=first line branch refs/heads/evil second" "$out"
check "multi-line lock: list-locked line count" 2 "$(printf '%s\n' "$out" | grep -c '^locked ' || true)"
json="$("$SUT" --dry-run --json "$R4")"
check "multi-line lock: json lock_reason" "wt/ml|first line branch refs/heads/evil second" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["path"].endswith("/ml")][0]; print(e["branch"]+"|"+e["lock_reason"])' 2>&1)"

# ---------- rebased branches, owner questions, live processes ----------
ref_in() { if git -C "$1" show-ref --verify --quiet "refs/heads/$2"; then echo yes; else echo no; fi; }
# A rebased branch is simulated. Main gets the branch commit again as a new commit (same patch, other parent,
# as a rebase-and-merge does), so the branch tip is no ancestor of main while every commit of the
# branch is patch-equivalent in it. Main moves first: cherry-picking onto the same parent could
# reproduce the identical commit, which would make the branch a real ancestor.
rebased_branch() { # repo worktrees name
    git -C "$1" worktree add -q -b "wt/$3" "$2/$3"
    commit_in "$2/$3" "$3.txt" "$3"
    echo advance > "$1/advance-$3.txt"
    git -C "$1" add "advance-$3.txt"
    git -C "$1" commit -q -m "advance main for $3"
    git -C "$1" cherry-pick "$(git -C "$2/$3" rev-parse HEAD)" >/dev/null
}

R6="$TMP/repo6"
W6="$TMP/repo6-worktrees"
mkdir -p "$R6"
git -C "$R6" init -q -b main
echo base > "$R6/f"; git -C "$R6" add f; git -C "$R6" commit -q -m init
printf 'cache/\n' >> "$R6/.git/info/exclude"
rebased_branch "$R6" "$W6" rb
rebased_branch "$R6" "$W6" rb2
commit_in "$W6/rb2" rb2b.txt extra          # one commit main does not have: not merged
git -C "$R6" worktree add -q -b wt/ignored "$W6/ignored"
commit_in "$W6/ignored" ignored.txt ig
git -C "$R6" merge -q --no-ff -m "merge ignored" wt/ignored
mkdir -p "$W6/ignored/cache"; echo scratch > "$W6/ignored/cache/tmp.bin"   # ignored scratch
git -C "$R6" worktree add -q -b wt/untracked "$W6/untracked"
commit_in "$W6/untracked" untracked.txt ut
git -C "$R6" merge -q --no-ff -m "merge untracked" wt/untracked
echo draft > "$W6/untracked/draft.txt"
git -C "$R6" worktree add -q -b wt/lockedm "$W6/lockedm"
commit_in "$W6/lockedm" lockedm.txt lm
git -C "$R6" merge -q --no-ff -m "merge lockedm" wt/lockedm
git -C "$R6" worktree lock --reason "keep: owner" "$W6/lockedm"
git -C "$R6" worktree add -q -b wt/lockedu "$W6/lockedu"
commit_in "$W6/lockedu" lockedu.txt lu
git -C "$R6" worktree lock --reason "keep: owner" "$W6/lockedu"
git -C "$R6" worktree add -q -b wt/busy "$W6/busy"
commit_in "$W6/busy" busy.txt bz
git -C "$R6" merge -q --no-ff -m "merge busy" wt/busy
out="$("$SUT" --dry-run "$R6")"
contains "rebased is a candidate" "candidate $W6/rb branch=wt/rb reason=merged into main (patch-equivalent after rebase), clean" "$out"
contains "rebased plus a new commit kept" "kept $W6/rb2 branch=wt/rb2 reason=not merged into main" "$out"
contains "ignored scratch goes with it" "candidate $W6/ignored branch=wt/ignored reason=merged into main, clean" "$out"
contains "untracked file kept, owner asked" "kept $W6/untracked branch=wt/untracked reason=1 untracked file(s), not committed (ask owner)" "$out"
contains "merged keep-locked kept, no question" "kept $W6/lockedm branch=wt/lockedm reason=locked: keep: owner" "$out"
contains "unmerged locked kept with reason" "kept $W6/lockedu branch=wt/lockedu reason=locked: keep: owner" "$out"
check "unmerged locked asks nobody" "" "$(printf '%s\n' "$out" | grep "$W6/lockedu" | grep "ask owner" || true)"
# A live process has its working directory in the worktree. It is the cleanup itself, run from inside it
out="$(cd "$W6/busy" && "$SUT" --dry-run "$R6")"
check "live process kept, owner asked" 1 "$(printf '%s\n' "$out" | grep -c "^kept $W6/busy branch=wt/busy reason=live process inside it (pid [0-9]*) (ask owner)$" || true)"
out="$("$SUT" --dry-run "$R6")"
contains "process gone: busy is a candidate" "candidate $W6/busy branch=wt/busy reason=merged into main, clean" "$out"
# Native Windows (uname says MINGW): /proc does not show Windows processes, so the check fails
# closed - a merged clean worktree is kept as an owner question, also on a real run (nothing removed)
WINSTUB="$TMP/stub-win"; mkdir -p "$WINSTUB"
printf '#!/bin/sh\necho MINGW64_NT-10.0-19045\n' > "$WINSTUB/uname"; chmod +x "$WINSTUB/uname"
out="$(env -u BASH_ENV PATH="$WINSTUB:$PATH" "$SUT" "$R6")"
contains "windows: process check fails closed, owner asked" "kept $W6/busy branch=wt/busy reason=live processes cannot be checked on native Windows (no /proc), kept (ask owner)" "$out"
contains "windows: rebased candidate kept too" "kept $W6/rb branch=wt/rb reason=live processes cannot be checked on native Windows" "$out"
check "windows: nothing removed" "yes yes yes" "$(exists "$W6/busy") $(exists "$W6/rb") $(exists "$W6/ignored")"

out="$("$SUT" "$R6")"; rc=$?
check "rebased run exit" 0 "$rc"
contains "rebased removed" "removed $W6/rb branch=wt/rb reason=merged into main (patch-equivalent after rebase), clean" "$out"
contains "rebased branch kept (-d refuses)" "branch_kept=wt/rb" "$out"
contains "rebased owner command" "owner_command=git branch -D wt/rb" "$out"
check "rebased dir gone, branch kept" "no yes" "$(exists "$W6/rb") $(ref_in "$R6" wt/rb)"
contains "ignored scratch removed" "removed $W6/ignored branch=wt/ignored" "$out"
contains "busy removed after its process ended" "removed $W6/busy branch=wt/busy" "$out"
check "owner questions survive" "yes yes yes yes" "$(exists "$W6/rb2") $(exists "$W6/untracked") $(exists "$W6/lockedm") $(exists "$W6/lockedu")"
check "their branches survive" "yes yes" "$(ref_in "$R6" wt/rb2) $(ref_in "$R6" wt/untracked)"
check "rb2 commit intact" extra "$(cat "$W6/rb2/rb2b.txt")"
check "untracked draft intact" draft "$(cat "$W6/untracked/draft.txt")"
check "main clean after rebased run" "" "$(git -C "$R6" status --porcelain)"

# In JSON the rebased branch is removed, its branch is kept, and the owner command is in the output
R7="$TMP/repo7"
W7="$TMP/repo7-worktrees"
mkdir -p "$R7"
git -C "$R7" init -q -b main
echo base > "$R7/f"; git -C "$R7" add f; git -C "$R7" commit -q -m init
rebased_branch "$R7" "$W7" rb
json="$("$SUT" --json "$R7")"
check "json rebased: removed, branch kept, owner command" "removed|False|git branch -D wt/rb" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["branch"]=="wt/rb"][0]; print(e["status"]+"|"+str(e["branch_deleted"])+"|"+e.get("owner_command",""))' 2>&1)"

# long worktree list: git keeps writing after the first porcelain block; reading only the main
# block must not kill git with SIGPIPE (exit 141, silent, under pipefail). A git wrapper writes
# the first block, pauses, then writes the rest, which reproduces the late write reliably.
REAL_GIT="$(command -v git)"
FG="$TMP/fakegit"
mkdir -p "$FG"
cat > "$FG/git" <<EOF
#!/bin/bash
case " \$* " in
  *" worktree list --porcelain "*)
    out="\$("$REAL_GIT" "\$@")" || exit \$?
    printf '%s\n\n' "\${out%%\$'\n\n'*}"
    sleep 0.3
    printf '%s\n' "\${out#*\$'\n\n'}"
    for i in \$(seq 1 2000); do printf 'worktree /none/pad-%s\nHEAD 0\nbranch refs/heads/pad\n\n' "\$i"; done
    ;;
  *) exec "$REAL_GIT" "\$@" ;;
esac
EOF
chmod +x "$FG/git"
R8="$TMP/repo8"
mkdir -p "$R8"
git -C "$R8" init -q -b main
echo base > "$R8/f"; git -C "$R8" add f; git -C "$R8" commit -q -m init
git -C "$R8" worktree add -q -b wt/long "$TMP/repo8-worktrees/long"
PATH="$FG:$PATH" "$SUT" --dry-run "$R8" >/dev/null 2>&1
rc=$?
[ "$rc" -ne 141 ] && rc=ok
check "long worktree list: no SIGPIPE exit 141" ok "$rc"

# ---------- setup links (#141): an untracked symlink into the main checkout is no change ----------
R10="$TMP/repo10"; W10="$TMP/repo10-worktrees"
mkdir -p "$R10" "$TMP/elsewhere"
git -C "$R10" init -q -b main
echo base > "$R10/f"; git -C "$R10" add f; git -C "$R10" commit -q -m init
printf 'node_modules/\n' >> "$R10/.git/info/exclude"   # main ignores its dependencies, the link does not match
mkdir -p "$R10/node_modules/pkg"; echo dep > "$R10/node_modules/pkg/index.js"
mk10() { # name: merged worktree with an own commit
    git -C "$R10" worktree add -q -b "wt/$1" "$W10/$1"
    commit_in "$W10/$1" "$1.txt" "$1"
    git -C "$R10" merge -q --no-ff -m "merge $1" "wt/$1"
}
mk10 nm;     ln -s ../../repo10/node_modules "$W10/nm/node_modules"
mk10 nmelse; ln -s "$TMP/elsewhere" "$W10/nmelse/node_modules"
mk10 nmdang; ln -s ../../repo10/nope "$W10/nmdang/node_modules"
mk10 nmreal; mkdir -p "$W10/nmreal/cache"; echo x > "$W10/nmreal/cache/x"
out="$("$SUT" --dry-run "$R10")"
contains "setup link into main: candidate" "candidate $W10/nm branch=wt/nm reason=merged into main, clean" "$out"
contains "link elsewhere: owner asked" "kept $W10/nmelse branch=wt/nmelse reason=1 untracked file(s), not committed (ask owner)" "$out"
contains "dangling link: owner asked" "kept $W10/nmdang branch=wt/nmdang reason=1 untracked file(s), not committed (ask owner)" "$out"
contains "real untracked file: owner asked" "kept $W10/nmreal branch=wt/nmreal reason=1 untracked file(s), not committed (ask owner)" "$out"
out="$("$SUT" "$R10")"
contains "setup link: removed" "removed $W10/nm branch=wt/nm" "$out"
check "setup link: target survives" dep "$(cat "$R10/node_modules/pkg/index.js")"
check "setup link: the others survive" "yes yes yes" "$(exists "$W10/nmelse") $(exists "$W10/nmdang") $(exists "$W10/nmreal")"

# ---------- lossless .credo changes (#141) ----------
# Each worktree is merged and clean except for one kind of change under .credo/ (or a change
# that must keep it).
R9="$TMP/repo9"; W9="$TMP/repo9-worktrees"
mkdir -p "$R9" "$TMP/elsewhere"
git -C "$R9" init -q -b main
echo base > "$R9/f"; git -C "$R9" add f; git -C "$R9" commit -q -m init
echo DOGMA-PERMISSIONS.md >> "$R9/.git/info/exclude"
mkdir -p "$R9/.credo"
printf 'a\nb\nc\n' > "$R9/.credo/log.md"
printf 'one\ntwo\n' > "$R9/.credo/items.txt"
printf 'x\n' > "$R9/.credo/dup.md"
git -C "$R9" add .credo; git -C "$R9" commit -q -m credo
printf 'a\nb\n' > "$R9/.credo/late.md"          # untracked in main: its lines count for the worktrees
echo file > "$TMP/elsewhere/file"
mk9() { # name: merged worktree with an own commit
    git -C "$R9" worktree add -q -b "wt/$1" "$W9/$1"
    commit_in "$W9/$1" "$1.txt" "$1"
    git -C "$R9" merge -q --no-ff -m "merge $1" "wt/$1"
}
for n in lossless lossnew missing dup deleted newdir outside extlink staged; do mk9 "$n"; done
printf 'c\na\n' > "$W9/lossless/.credo/log.md"        # all lines in main, reordered
printf 'a\n' > "$W9/lossnew/.credo/late.md"           # untracked, its line is in main
printf 'a\nzz\n' > "$W9/missing/.credo/log.md"        # zz is not in main
printf 'x\nx\n' > "$W9/dup/.credo/dup.md"             # main has one x: the second copy is missing
git -C "$W9/deleted" rm -q .credo/items.txt           # deleted tracked .credo file
mkdir -p "$W9/newdir/.credo/newdir"; printf 'n\n' > "$W9/newdir/.credo/newdir/f.md"
printf 'changed\n' >> "$W9/outside/f"; printf 'a\n' > "$W9/outside/.credo/log.md"
ln -s "$TMP/elsewhere/file" "$W9/extlink/.credo/ext.md"
printf 'a\nzz\n' > "$W9/staged/.credo/log.md"; git -C "$W9/staged" add .credo/log.md
printf 'a\n' > "$W9/staged/.credo/log.md"             # disk lossless, the index is not

out="$("$SUT" --dry-run "$R9")"
contains "lossless: candidate, named lossless" "candidate $W9/lossless branch=wt/lossless reason=merged into main, only .credo changes already in main (lossless)" "$out"
contains "lossless untracked file: candidate" "candidate $W9/lossnew branch=wt/lossnew reason=merged into main, only .credo changes already in main (lossless)" "$out"
contains "missing line: owner asked" "kept $W9/missing branch=wt/missing reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "repeated line needs a second copy: owner asked" "kept $W9/dup branch=wt/dup reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "deleted tracked .credo file: owner asked" "kept $W9/deleted branch=wt/deleted reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "new .credo dir without main counterpart: owner asked" "kept $W9/newdir branch=wt/newdir reason=1 untracked file(s), not committed (ask owner)" "$out"
contains "non-.credo change blocks lossless: owner asked" "kept $W9/outside branch=wt/outside reason=uncommitted changes to tracked files (ask owner)" "$out"
contains ".credo symlink to elsewhere: owner asked" "kept $W9/extlink branch=wt/extlink reason=1 untracked file(s), not committed (ask owner)" "$out"
contains "staged index not in main: owner asked" "kept $W9/staged branch=wt/staged reason=uncommitted changes to tracked files (ask owner)" "$out"
json="$("$SUT" --dry-run --json "$R9")"
check "json: lossless candidate flagged" "candidate|True" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["branch"]=="wt/lossless"][0]; print(e["status"]+"|"+str(e.get("lossless")))' 2>&1)"
json="$("$SUT" --dry-run --json "$R9")"
check "json: owner question not flagged lossless" "kept|None" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["branch"]=="wt/missing"][0]; print(e["status"]+"|"+str(e.get("lossless")))' 2>&1)"
out="$("$SUT" "$R9")"
check "no owner setting: lossless kept" "yes yes" "$(exists "$W9/lossless") $(exists "$W9/lossnew")"
check "no owner setting: main .credo intact" "a
b
c" "$(cat "$R9/.credo/log.md")"

# ---------- owner setting (§36ch): [x] removes, [?] and no setting list, [ ] keeps ----------
# --allow-lossless is the one-off approval of an owner answer; it never overrides [ ].
R11="$TMP/repo11"; W11="$TMP/repo11-worktrees"
mkdir -p "$R11"
git -C "$R11" init -q -b main
echo base > "$R11/f"; git -C "$R11" add f; git -C "$R11" commit -q -m init
echo DOGMA-PERMISSIONS.md >> "$R11/.git/info/exclude"
mkdir -p "$R11/.credo"; printf 'a\nb\n' > "$R11/.credo/log.md"
git -C "$R11" add .credo; git -C "$R11" commit -q -m credo
mk11() { # name: merged worktree whose .credo log is a subset of main's
    git -C "$R11" worktree add -q -b "wt/$1" "$W11/$1"
    commit_in "$W11/$1" "$1.txt" "$1"
    git -C "$R11" merge -q --no-ff -m "merge $1" "wt/$1"
    printf 'a\n' > "$W11/$1/.credo/log.md"
}
set11() { # checkbox state
    printf '<permissions>\n## Workflow Permissions\n\n### Hydra\n- [%s] clean up merged worktrees automatically\n</permissions>\n' "$1" > "$R11/DOGMA-PERMISSIONS.md"
}
mk11 lo1; mk11 lo2
set11 ' '
out="$("$SUT" "$R11")"
contains "[ ]: lossless kept with reason" "kept $W11/lo1 branch=wt/lo1 reason=only .credo changes already in main (lossless), not removed: the cleanup setting is off" "$out"
check "[ ]: nothing removed" "yes yes" "$(exists "$W11/lo1") $(exists "$W11/lo2")"
out="$("$SUT" --allow-lossless "$W11/lo1" "$R11")"
check "[ ] with --allow-lossless <path>: still kept" "yes yes" "$(exists "$W11/lo1") $(exists "$W11/lo2")"
set11 '?'
out="$("$SUT" --dry-run "$R11")"
contains "[?]: lossless listed as candidate" "candidate $W11/lo1 branch=wt/lo1 reason=merged into main, only .credo changes already in main (lossless)" "$out"
out="$("$SUT" "$R11")"
check "[?]: listed, not removed" "yes yes" "$(exists "$W11/lo1") $(exists "$W11/lo2")"
contains "[?]: real run lists the candidate" "candidate $W11/lo1 branch=wt/lo1" "$out"
out="$("$SUT" --allow-lossless "$W11/lo1" "$R11")"
contains "[?] with --allow-lossless <path>: removed" "removed $W11/lo1 branch=wt/lo1 reason=merged into main, only .credo changes already in main (lossless)" "$out"
contains "allow: branch deleted" "branch_deleted=wt/lo1" "$out"
check "allow <path>: only the named worktree is removed" "no yes" "$(exists "$W11/lo1") $(exists "$W11/lo2")"
out="$("$SUT" --allow-lossless wt/lo2 "$R11")"
check "allow <branch>: the named worktree is removed" no "$(exists "$W11/lo2")"
contains "allow <branch>: removed" "removed $W11/lo2 branch=wt/lo2" "$out"
out="$("$SUT" --dry-run --allow-lossless nope "$R11" 2>&1 >/dev/null)"
contains "allow without match warns on stderr" "--allow-lossless matches no worktree: nope" "$out"
check "main .credo intact after allow runs" "a
b" "$(cat "$R11/.credo/log.md")"
set11 x
mk11 lo3
out="$("$SUT" "$R11")"
contains "[x]: lossless removed, named lossless" "removed $W11/lo3 branch=wt/lo3 reason=merged into main, only .credo changes already in main (lossless)" "$out"
check "[x]: lossless gone" no "$(exists "$W11/lo3")"
mk11 lo4
json="$("$SUT" --json "$R11")"
check "[x] json: removed, lossless" "removed|True" "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); e=[w for w in d["worktrees"] if w["branch"]=="wt/lo4"][0]; print(e["status"]+"|"+str(e.get("lossless")))' 2>&1)"
check "[x] json: lo4 gone" no "$(exists "$W11/lo4")"
printf '<permissions>\n</permissions>\n' > "$R11/DOGMA-PERMISSIONS.md"      # no checkbox: missing
mk11 lo5
out="$("$SUT" "$R11")"
contains "missing setting: listed as candidate" "candidate $W11/lo5 branch=wt/lo5" "$out"
check "missing setting: not removed" yes "$(exists "$W11/lo5")"

# ---------- item close wiring (#141): the hint names --allow-lossless, [x] removes ----------
R12="$TMP/repo12"; W12="$TMP/repo12-worktrees"
mkdir -p "$R12"
git -C "$R12" init -q -b main
echo base > "$R12/f"; git -C "$R12" add f; git -C "$R12" commit -q -m init
echo DOGMA-PERMISSIONS.md >> "$R12/.git/info/exclude"
mkdir -p "$R12/.credo/items/1_todo/2_go" "$R12/.credo/items/2_done"
for i in 6 7; do printf -- '---\nid: %s\ntitle: t\n---\n' "$i" > "$R12/.credo/items/1_todo/2_go/$i-t.md"; done
printf 'a\nb\n' > "$R12/.credo/log.md"
git -C "$R12" add .credo; git -C "$R12" commit -q -m credo
mk12() { # name: merged worktree whose .credo log is a subset of main's
    git -C "$R12" worktree add -q -b "wt/$1" "$W12/$1"
    commit_in "$W12/$1" "$1.txt" "$1"
    git -C "$R12" merge -q --no-ff -m "merge $1" "wt/$1"
    printf 'a\n' > "$W12/$1/.credo/log.md"
}
set12() {
    printf '<permissions>\n## Workflow Permissions\n\n### Hydra\n- [%s] clean up merged worktrees automatically\n</permissions>\n' "$1" > "$R12/DOGMA-PERMISSIONS.md"
}
mk12 lw; mk12 lw2
set12 '?'
out="$(cd "$R12" && CREDO_DIR="$R12/.credo" "$MOVE" 6 done 2>&1)"
contains "item close [?]: lossless candidate listed" "worktree cleanup: candidate $W12/lw branch=wt/lw reason=merged into main, only .credo changes already in main (lossless)" "$out"
contains "item close [?]: hint names --allow-lossless per lossless candidate" "--allow-lossless wt/lw" "$out"
contains "item close [?]: second lossless candidate has its own flag" "--allow-lossless wt/lw2" "$out"
check "item close [?]: one flag per lossless candidate" 2 "$(printf '%s\n' "$out" | grep -o -- '--allow-lossless' | wc -l | tr -d ' ')"
check "item close [?]: lossless kept" yes "$(exists "$W12/lw")"
set12 x
out="$(cd "$R12" && CREDO_DIR="$R12/.credo" "$MOVE" 7 done 2>&1)"
contains "item close [x]: lossless removed" "worktree cleanup: removed $W12/lw branch=wt/lw" "$out"
check "item close [x]: both lossless gone" "no no" "$(exists "$W12/lw") $(exists "$W12/lw2")"

# ---------- owner setting unreadable: deny, not missing (#141 review) ----------
# A missing helper script or a failing credo-dogma-mode.sh (with or without output) is deny ([ ]).
# "missing" is only a checkbox line that does not exist.
R15="$TMP/repo15"; W15="$TMP/repo15-worktrees"
mkdir -p "$R15"
git -C "$R15" init -q -b main
echo base > "$R15/f"; git -C "$R15" add f; git -C "$R15" commit -q -m init
mkdir -p "$R15/.credo"; printf 'a\nb\n' > "$R15/.credo/log.md"
git -C "$R15" add .credo; git -C "$R15" commit -q -m credo
echo DOGMA-PERMISSIONS.md >> "$R15/.git/info/exclude"
git -C "$R15" worktree add -q -b wt/ld "$W15/ld"
commit_in "$W15/ld" ld.txt ld
git -C "$R15" merge -q --no-ff -m "merge ld" wt/ld
printf 'a\n' > "$W15/ld/.credo/log.md"
mkdir -p "$TMP/lone" "$TMP/failing" "$TMP/empty"
cp "$SUT" "$TMP/lone/credo-worktree-cleanup.sh"          # no credo-dogma-mode.sh next to it
cp "$SUT" "$TMP/failing/credo-worktree-cleanup.sh"
printf '#!/bin/bash\necho ask\nexit 3\n' > "$TMP/failing/credo-dogma-mode.sh"   # prints a mode, then fails
cp "$SUT" "$TMP/empty/credo-worktree-cleanup.sh"
printf '#!/bin/bash\nexit 0\n' > "$TMP/empty/credo-dogma-mode.sh"               # no output at all
DENY_LINE="kept $W15/ld branch=wt/ld reason=only .credo changes already in main (lossless), not removed: the cleanup setting is off"
out="$("$SUT" --dry-run "$R15")"
contains "readable setting, no checkbox: lossless listed (missing)" "candidate $W15/ld branch=wt/ld" "$out"
out="$(bash "$TMP/lone/credo-worktree-cleanup.sh" --dry-run "$R15")"
contains "no credo-dogma-mode.sh: deny, kept" "$DENY_LINE" "$out"
out="$(bash "$TMP/failing/credo-worktree-cleanup.sh" --dry-run "$R15")"
contains "failing credo-dogma-mode.sh: deny, even with output" "$DENY_LINE" "$out"
out="$(bash "$TMP/empty/credo-worktree-cleanup.sh" --dry-run "$R15")"
contains "credo-dogma-mode.sh without output: deny" "$DENY_LINE" "$out"
bash "$TMP/failing/credo-worktree-cleanup.sh" --allow-lossless wt/ld "$R15" >/dev/null 2>&1
check "deny: --allow-lossless does not override a failing setting" yes "$(exists "$W15/ld")"

# ---------- item close with an unreadable owner setting: nothing listed, nothing removed ----------
R20="$TMP/repo20"; W20="$TMP/repo20-worktrees"
mkdir -p "$R20"
git -C "$R20" init -q -b main
echo base > "$R20/f"; git -C "$R20" add f; git -C "$R20" commit -q -m init
mkdir -p "$R20/.credo/items/1_todo/2_go" "$R20/.credo/items/2_done"
printf -- '---\nid: 9\ntitle: t\n---\n' > "$R20/.credo/items/1_todo/2_go/9-t.md"
printf 'a\nb\n' > "$R20/.credo/log.md"
git -C "$R20" add .credo; git -C "$R20" commit -q -m credo
echo DOGMA-PERMISSIONS.md >> "$R20/.git/info/exclude"
git -C "$R20" worktree add -q -b wt/lw20 "$W20/lw20"
commit_in "$W20/lw20" lw20.txt lw20
git -C "$R20" merge -q --no-ff -m "merge lw20" wt/lw20
printf 'a\n' > "$W20/lw20/.credo/log.md"
mkdir -p "$TMP/scripts-fail"
cp -R "$SCRIPT_DIR/." "$TMP/scripts-fail/"
printf '#!/bin/bash\nexit 3\n' > "$TMP/scripts-fail/credo-dogma-mode.sh"
out="$(cd "$R20" && CREDO_DIR="$R20/.credo" bash "$TMP/scripts-fail/credo-item-move.sh" 9 done 2>&1)"
check "item close, failing setting: no cleanup output" "" "$(printf '%s\n' "$out" | grep 'worktree cleanup' || true)"
check "item close, failing setting: worktree kept" yes "$(exists "$W20/lw20")"

# ---------- a live process at removal time: the re-check runs the process check too (#141 review) ----------
R17="$TMP/repo17"; W17="$TMP/repo17-worktrees"
mkdir -p "$R17"
git -C "$R17" init -q -b main
echo base > "$R17/f"; git -C "$R17" add f; git -C "$R17" commit -q -m init
mkdir -p "$R17/.credo"; printf 'a\nb\n' > "$R17/.credo/log.md"
git -C "$R17" add .credo; git -C "$R17" commit -q -m credo
echo DOGMA-PERMISSIONS.md >> "$R17/.git/info/exclude"
git -C "$R17" worktree add -q -b wt/lp "$W17/lp"
commit_in "$W17/lp" lp.txt lp
git -C "$R17" merge -q --no-ff -m "merge lp" wt/lp
printf 'a\n' > "$W17/lp/.credo/log.md"
PG="$TMP/procgit"; mkdir -p "$PG"
# Wrapper git: on the second status call (the re-check before removal) it starts a process whose
# working directory is the candidate. The first check ran before that process existed.
cat > "$PG/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" status --porcelain --untracked-files=all "* ]]; then
    n=$(cat "$PG_DIR/count" 2>/dev/null || echo 0)
    n=$((n + 1))
    echo "$n" > "$PG_DIR/count"
    if [ "$n" -eq 2 ]; then
        ( cd "$PG_WT" && exec sleep 60 ) >/dev/null 2>&1 &
        echo $! > "$PG_DIR/pid"
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
            [ "$(readlink "/proc/$(cat "$PG_DIR/pid")/cwd" 2>/dev/null)" = "$PG_WT" ] && break
            sleep 0.05
        done
    fi
fi
exec "$PG_REAL" "$@"
EOF
chmod +x "$PG/git"
REAL_GIT="$(command -v git)"
out="$(PG_DIR="$PG" PG_WT="$W17/lp" PG_REAL="$REAL_GIT" PATH="$PG:$PATH" "$SUT" --allow-lossless wt/lp "$R17" 2>&1)"
kill "$(cat "$PG/pid" 2>/dev/null)" 2>/dev/null || true
contains "re-check: a process found at removal time keeps the worktree" "failed $W17/lp branch=wt/lp reason=" "$out"
contains "re-check: the live process is named" "live process inside it (pid" "$out"
check "re-check: worktree still there" yes "$(exists "$W17/lp")"

# ---------- ignored real files under .credo/ make a worktree dirty; setup links do not (#141 review) ----------
R18="$TMP/repo18"; W18="$TMP/repo18-worktrees"
mkdir -p "$R18"
git -C "$R18" init -q -b main
echo base > "$R18/f"; git -C "$R18" add f; git -C "$R18" commit -q -m init
# link1 is created before .credo exists in main, so its .credo can be a symlink into main
git -C "$R18" worktree add -q -b wt/link1 "$W18/link1"
commit_in "$W18/link1" link1.txt link1
mkdir -p "$R18/.credo"; printf 'a\nb\n' > "$R18/.credo/log.md"; printf 'main only\n' > "$R18/.credo/cache.bak"
git -C "$R18" add .credo/log.md; git -C "$R18" commit -q -m credo
printf '*.bak\n/.credo\n' >> "$R18/.git/info/exclude"   # main ignores the scratch file and the .credo setup link
git -C "$R18" merge -q --no-ff -m "merge link1" wt/link1
ln -s "$R18/.credo" "$W18/link1/.credo"                 # the setup link: .credo is a symlink into main
mk18() { # name: merged worktree with an own commit
    git -C "$R18" worktree add -q -b "wt/$1" "$W18/$1"
    commit_in "$W18/$1" "$1.txt" "$1"
    git -C "$R18" merge -q --no-ff -m "merge $1" "wt/$1"
}
mk18 ign1; printf 'scratch\n' > "$W18/ign1/.credo/cache.bak"
mk18 ign2; printf 'a\n' > "$W18/ign2/.credo/log.md"; printf 'scratch\n' > "$W18/ign2/.credo/cache.bak"
mk18 ign3; ln -s "$R18/.credo/cache.bak" "$W18/ign3/.credo/cache.bak"   # a setup link for one ignored file
out="$("$SUT" --dry-run "$R18")"
contains "ignored real file under .credo/: owner asked" "kept $W18/ign1 branch=wt/ign1 reason=1 ignored file(s) under .credo/ (ask owner)" "$out"
contains "lossless plus an ignored real file: not lossless, owner asked" "kept $W18/ign2 branch=wt/ign2 reason=uncommitted changes to tracked files, 1 ignored file(s) under .credo/ (ask owner)" "$out"
contains ".credo symlink into main is no change: clean candidate" "candidate $W18/link1 branch=wt/link1 reason=merged into main, clean" "$out"
contains "setup link for an ignored file is no change: clean candidate" "candidate $W18/ign3 branch=wt/ign3 reason=merged into main, clean" "$out"
out="$("$SUT" "$R18")"
check "real run: setup-link worktrees removed, ignored-real ones kept" "no no yes yes" "$(exists "$W18/link1") $(exists "$W18/ign3") $(exists "$W18/ign1") $(exists "$W18/ign2")"
check "real run: link targets in main survive" "main only" "$(cat "$R18/.credo/cache.bak")"

# ---------- a .credo file with a NUL byte is never lossless, whatever awk does with it (#141 review) ----------
R19="$TMP/repo19"; W19="$TMP/repo19-worktrees"
mkdir -p "$R19"
git -C "$R19" init -q -b main
echo base > "$R19/f"; git -C "$R19" add f; git -C "$R19" commit -q -m init
mkdir -p "$R19/.credo"
printf 'x\n' > "$R19/.credo/nul.md"; printf 'y\n\000z\n' > "$R19/.credo/nulm.md"; printf 'x\n' > "$R19/.credo/nuls.md"
git -C "$R19" add .credo; git -C "$R19" commit -q -m credo
echo DOGMA-PERMISSIONS.md >> "$R19/.git/info/exclude"
mk19() { # name: merged worktree with an own commit
    git -C "$R19" worktree add -q -b "wt/$1" "$W19/$1"
    commit_in "$W19/$1" "$1.txt" "$1"
    git -C "$R19" merge -q --no-ff -m "merge $1" "wt/$1"
}
mk19 nulok; : > "$W19/nulok/.credo/nul.md"                       # control: an empty file is lossless
mk19 nulw; printf 'x\000z\n' > "$W19/nulw/.credo/nul.md"        # NUL in the worktree file
mk19 nulm; printf 'y\n' > "$W19/nulm/.credo/nulm.md"            # its line is in main, but main's file has a NUL
mk19 nuls; printf 'x\000z\n' > "$W19/nuls/.credo/nuls.md"
git -C "$W19/nuls" add .credo/nuls.md
printf 'x\n' > "$W19/nuls/.credo/nuls.md"                       # the index keeps the NUL line
out="$("$SUT" --dry-run "$R19")"
contains "control: empty .credo file is lossless" "candidate $W19/nulok branch=wt/nulok reason=merged into main, only .credo changes already in main (lossless)" "$out"
contains "NUL byte in the worktree file: owner asked" "kept $W19/nulw branch=wt/nulw reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "NUL byte in the main file: owner asked" "kept $W19/nulm branch=wt/nulm reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "NUL byte in the index: owner asked" "kept $W19/nuls branch=wt/nuls reason=uncommitted changes to tracked files (ask owner)" "$out"

# ---------- squash-merged branches (#298) ----------
# A squash merge puts the branch content on main as one new commit: the tip is no ancestor and,
# with two commits on the branch, `git cherry` finds no patch-equivalent either. The content
# check (every file the branch changed matches main) proves it merged; then the worktree and the
# branch go (git branch -D, only after that proof). A GitHub PR merged at the same tip is a
# second signal (gh stubbed via PATH, no network).
RSQ="$TMP/repo-squash"
WSQ="$TMP/repo-squash-worktrees"
mkdir -p "$RSQ"
git -C "$RSQ" init -q -b main
echo base > "$RSQ/f"; git -C "$RSQ" add f; git -C "$RSQ" commit -q -m init
git -C "$RSQ" remote add origin https://github.com/acme/demo.git
squash_branch() { # name -> branch with two commits, squash-merged into main after main moved on
    git -C "$RSQ" worktree add -q -b "wt/$1" "$WSQ/$1"
    commit_in "$WSQ/$1" "$1.txt" one
    commit_in "$WSQ/$1" "$1.txt" two
    echo "advance $1" > "$RSQ/adv-$1.txt"; git -C "$RSQ" add "adv-$1.txt"; git -C "$RSQ" commit -q -m "advance $1"
    git -C "$RSQ" merge -q --squash "wt/$1" >/dev/null 2>&1
    git -C "$RSQ" commit -q -m "squash $1"
}
squash_branch sq
squash_branch sqx; commit_in "$WSQ/sqx" extra.txt unmerged      # an extra commit main lacks
squash_branch sqd; echo changed >> "$WSQ/sqd/sqd.txt"           # dirty worktree
squash_branch prb; echo later > "$RSQ/prb.txt"; git -C "$RSQ" commit -q -am "main edits prb.txt"
squash_branch prx; echo later > "$RSQ/prx.txt"; git -C "$RSQ" commit -q -am "main edits prx.txt"
commit_in "$WSQ/prx" more.txt pushed-after-merge                # tip moved on after the PR merged
git -C "$RSQ" worktree add -q -b wt/prs "$WSQ/prs"
commit_in "$WSQ/prs" prs.txt only-on-stage                  # PR merged into stage, not main
git -C "$RSQ" worktree add -q -b wt/reg "$WSQ/reg"
commit_in "$WSQ/reg" reg.txt r
git -C "$RSQ" merge -q --no-ff -m "merge reg" wt/reg
GHSTUB="$TMP/stub-gh"; mkdir -p "$GHSTUB"
printf '#!/bin/sh\ncat "%s/gh-out" 2>/dev/null\n' "$TMP" > "$GHSTUB/gh"; chmod +x "$GHSTUB/gh"
GHFAIL="$TMP/stub-ghfail"; mkdir -p "$GHFAIL"
printf '#!/bin/sh\nexit 1\n' > "$GHFAIL/gh"; chmod +x "$GHFAIL/gh"
{ echo "wt/prb $(git -C "$RSQ" rev-parse wt/prb) main"; echo "wt/prx $(git -C "$RSQ" rev-parse wt/prx~1) main"; echo "wt/prs $(git -C "$RSQ" rev-parse wt/prs) stage"; } > "$TMP/gh-out"
out="$(env -u BASH_ENV PATH="$GHFAIL:$PATH" "$SUT" --dry-run "$RSQ")"
contains "squash: candidate by content" "candidate $WSQ/sq branch=wt/sq reason=merged into main (squash merge: every file the branch changed matches main), clean" "$out"
contains "squash plus an extra commit kept" "kept $WSQ/sqx branch=wt/sqx reason=not merged into main" "$out"
contains "squash but dirty: owner asked" "kept $WSQ/sqd branch=wt/sqd reason=uncommitted changes to tracked files (ask owner)" "$out"
contains "gh fails: no signal, prb kept" "kept $WSQ/prb branch=wt/prb reason=not merged into main" "$out"
contains "regular merge unchanged" "candidate $WSQ/reg branch=wt/reg reason=merged into main, clean" "$out"
out="$(env -u BASH_ENV PATH="$GHSTUB:$PATH" "$SUT" "$RSQ")"
contains "squash removed" "removed $WSQ/sq branch=wt/sq reason=merged into main (squash merge" "$out"
contains "squash branch deleted" "branch_deleted=wt/sq" "$out"
check "squash dir and branch gone" "no no" "$(exists "$WSQ/sq") $(ref_in "$RSQ" wt/sq)"
contains "merged PR at the same tip removed" "removed $WSQ/prb branch=wt/prb reason=merged into main (merged pull request on GitHub, same tip), clean" "$out"
check "PR branch deleted" "no no" "$(exists "$WSQ/prb") $(ref_in "$RSQ" wt/prb)"
contains "PR merged into another base kept" "kept $WSQ/prs branch=wt/prs reason=not merged into main" "$out"
check "stage-merged branch kept" "yes yes" "$(exists "$WSQ/prs") $(ref_in "$RSQ" wt/prs)"
contains "PR merged at an older tip kept" "kept $WSQ/prx branch=wt/prx reason=not merged into main" "$out"
check "extra commit and dirty kept with branches" "yes yes yes yes" "$(exists "$WSQ/sqx") $(ref_in "$RSQ" wt/sqx) $(exists "$WSQ/sqd") $(ref_in "$RSQ" wt/sqd)"
contains "regular merge removed" "removed $WSQ/reg branch=wt/reg reason=merged into main, clean" "$out"
contains "regular merge branch deleted" "branch_deleted=wt/reg" "$out"
check "main clean after squash run" "" "$(git -C "$RSQ" status --porcelain)"

# ---------- argument errors ----------
"$SUT" --bogus >/dev/null 2>&1; check "bad arg exit 1" 1 "$?"
"$SUT" "$R11" --allow-lossless >/dev/null 2>&1; check "bare --allow-lossless (no value): exit 1" 1 "$?"
"$SUT" --allow-lossless --dry-run "$R11" >/dev/null 2>&1; check "--allow-lossless followed by an option: exit 1" 1 "$?"
"$SUT" --keep >/dev/null 2>&1; check "--keep without value exit 1" 1 "$?"
mkdir -p "$TMP/plain"
"$SUT" "$TMP/plain" >/dev/null 2>&1; check "not a repo exit 2" 2 "$?"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
