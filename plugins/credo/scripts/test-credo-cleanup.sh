#!/bin/bash
# Tests for the provenance ledger (credo-ledger.py) and the cleanup helper (credo-cleanup.py), #174.
#
# Isolation: the runtime code reads no paths or switches of the cleanup from the environment, so
# this suite injects its fixture paths through a shim it generates in its own mktemp dir (it sets
# credo_cleanup_lib.OVERRIDES before running a script). Every path the tests touch lives in that
# dir; nothing real is read for deletion or deleted.
#
# Covered: what may be deleted without a prompt (session TMPDIR, session scratchpad, ignored build
# output of the own linked worktree, Write-created temp entries confirmed by the session
# transcript) and what is report-only (everything the birth-time scan of a Bash call found, home
# and worktrees-dir entries, forged ledger lines, kept results); env overrides are ignored;
# session ids are UUIDs only; pre-existing / moved-in / extracted content, inode change and reuse,
# symlinks and swapped paths, ~/.claude*, keep_paths, mounts (also bind mounts, FUSE in the home
# scan), sockets, live processes and fresh changes are refused; the ledger guard; keep step;
# purge; item-close (report only, time budget); sweep of dead sessions; worktree .credo guard and
# rescue; unmerged worktrees never removed; Playwright prune (Node, pnpm, Python driver, Java jar,
# in-use revisions, unclear search = nothing pruned).
# Usage: bash test-credo-cleanup.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEDGER="$SCRIPT_DIR/credo-ledger.py"
HELPER="$SCRIPT_DIR/credo-cleanup.py"
WTC="$SCRIPT_DIR/credo-worktree-cleanup.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-cleanup-test.XXXXXX")"
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf -- "$TMP"' EXIT

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
contains() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}
exists() { [ -e "$1" ] || [ -L "$1" ] && echo yes || echo no; }

if [ "$(stat -c %W "$TMP" 2>/dev/null || echo 0)" = "0" ]; then
    echo "SKIP: no file birth time on this file system (statx btime) - the ledger scan needs it"
    exit 0
fi

SA="aaaaaaaa-0000-4000-8000-000000000001"     # this session
SB="bbbbbbbb-0000-4000-8000-000000000002"     # another session
FH="$TMP/home"                                 # fixture home
R="$TMP/roots/t"                               # fixture temp scan root
CTMP="$TMP/ctmp"                               # session tmp base
ST="$CTMP/$SA"                                 # this session's TMPDIR
PAD="$TMP/scratch/-fix/$SA/scratchpad"         # this session's scratchpad
PROF="$FH/.claude-x"
TX="$PROF/projects/-fix/$SA.jsonl"             # this session's transcript
mkdir -p "$PROF/projects/-fix" "$R" "$TMP/cfg" "$TMP/dsession" "$PAD" "$PROF/sessions"
: > "$TX"

export CREDO_GLOBAL="$TMP/cfg/config" CREDO_PROFILE="" CREDO_CONFIG_STDLIB_YAML=1
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export DOGMA_CREDO_CONFIG=none DOGMA_SESSION_DIR="$TMP/dsession"
unset CREDO_SESSION_ID CREDO_LEDGER PLAYWRIGHT_BROWSERS_PATH CLAUDE_ENV_FILE CREDO_DIR CREDO_PROJECT CLAUDE_CONFIG_DIR
export CLAUDE_CODE_SESSION_ID="$SA"
printf 'cleanup:\n  keep_paths:\n    - %s\n' "$ST/keepme" > "$CREDO_GLOBAL"

# --- test-only shim: fixture paths go into credo_cleanup_lib.OVERRIDES, never the environment
SHIM="$TMP/shim.py"
cat > "$SHIM" <<'EOF'
import json, os, runpy, sys
cfg = json.load(open(sys.argv[1]))
cfg.update(json.loads(os.environ.get("CREDO_TEST_OV_EXTRA") or "{}"))
script = sys.argv[2]
sys.path.insert(0, os.path.dirname(script))
import credo_cleanup_lib as L
L.OVERRIDES.update(cfg)
sys.argv = [script] + sys.argv[3:]
runpy.run_path(script, run_name="__main__")
EOF
OVJ="$TMP/ov.json"
python3 - "$OVJ" <<EOF
import json, sys
json.dump({"home": "$FH", "state": "$TMP/state", "keep_root": "$TMP/keep", "tmp_base": "$CTMP",
           "scratch_base": "$TMP/scratch", "profiles": ["$PROF"], "roots": ["$R"],
           "home_root": "$FH", "sync": True, "no_maintenance": True,
           "explicit_idle_s": 0, "caller": "", "idle_minutes": 0, "mountinfo": "$TMP/no-mountinfo",
           "shared_tmp": ["$TMP/sharedtmp"]},
          open(sys.argv[1], "w"))
EOF
: > "$TMP/no-mountinfo"
helper() { python3 -I "$SHIM" "$OVJ" "$HELPER" "$@"; }
LEDGER_FILE="$TMP/state/ledger/$SA.jsonl"

# pre-existing user data (born before every session entry)
mkdir -p "$FH/userdata" "$FH/proj/config" "$FH/Documents/thesis"
echo precious > "$FH/userdata/thesis.txt"; echo secret-cfg > "$FH/proj/config/app.yml"
echo ch1 > "$FH/Documents/thesis/ch1.txt"
sleep 2.5

N=0
hook() { # mode tool json-tool-input [session] [cwd]
    printf '{"session_id":"%s","tool_name":"%s","tool_use_id":"tu%s","cwd":"%s","tool_input":%s}' \
        "${4:-$SA}" "$2" "$N" "${5:-$R}" "$3" | python3 -I "$SHIM" "$OVJ" "$LEDGER" "$1"
}
cmdjson() { python3 -c 'import json,sys; print(json.dumps({"command": sys.argv[1]}))' "$1"; }
run_call() { # <bash command between pre and post> [session] [cwd]
    N=$((N + 1))
    local cj
    cj="$(cmdjson "$1")"
    hook pre Bash "$cj" "${2:-$SA}" "${3:-$R}"
    sleep 0.05
    bash -c "$1"
    hook post Bash "$cj" "${2:-$SA}" "${3:-$R}"
}
TXN=0
tx_call() { # <tool name> <path> <ok|error|rejected> : one tool_use plus its tool_result in the transcript
    TXN=$((TXN + 1))
    python3 -c '
import json, sys
name, path, how, n = sys.argv[1:5]
use = {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "toolu_" + n, "name": name,
       "input": {"file_path": path, "content": "x"}}]}}
res = {"type": "tool_result", "tool_use_id": "toolu_" + n, "content": "ok"}
top = {"type": "user", "message": {"content": [res]}, "toolUseResult": {"type": "create", "filePath": path}}
if how == "error":
    res["is_error"] = True
    top["toolUseResult"] = "Error: write failed"
elif how == "rejected":
    res["is_error"] = True
    top["toolUseResult"] = "User rejected tool use"
print(json.dumps(use, separators=(",", ":")))
print(json.dumps(top, separators=(",", ":")))
' "$1" "$2" "$3" "$TXN" >> "$TX"
}
tx_write() { tx_call Write "$1" ok; }
write_call() { # <file path> : a Write tool call that creates the file (hooks + transcript)
    N=$((N + 1))
    hook pre Write "{\"file_path\":\"$1\"}" >/dev/null
    mkdir -p "$(dirname "$1")"; echo w > "$1"
    hook post Write "{\"file_path\":\"$1\"}"
    tx_write "$1"
}

# the session SA belongs to this shell's process tree (its helper calls are descendants)
printf '{"pid":%s,"sessionId":"%s"}' "$$" "$SA" > "$PROF/sessions/$$.json"

# --- 0. session start: private base, TMPDIR export -----------------------------------------
ENVF="$TMP/envfile"; : > "$ENVF"
o="$(printf '{"session_id":"%s","cwd":"%s","source":"startup"}' "$SA" "$R" | CLAUDE_ENV_FILE="$ENVF" python3 -I "$SHIM" "$OVJ" "$LEDGER" session-start)"
contains "TMPDIR exported" "export TMPDIR='$ST'" "$(cat "$ENVF")"
contains "helper exported" "export CREDO_CLEANUP=" "$(cat "$ENVF")"
check "session tmp base is private" 700 "$(stat -c %a "$CTMP")"
check "session tmp exists" yes "$(exists "$ST")"
contains "hint names the report-only rule" "everything else is report-only" "$o"
o="$(printf '{"session_id":"Documents","cwd":"%s","source":"startup"}' "$R" | CLAUDE_ENV_FILE="$ENVF" python3 -I "$SHIM" "$OVJ" "$LEDGER" session-start)"
check "non-UUID session id: no session dir" no "$(exists "$CTMP/Documents")"

# --- 1. scan entries are report-only (B4) ---------------------------------------------------
mkdir "$R/pre1"
run_call "mkdir $R/own1 && echo x > $R/own1/f"
o="$(helper own-rm "$R/own1")"
contains "scan entry with command evidence is report-only" "refused $R/own1: report only" "$o"
check "scan entry kept" yes "$(exists "$R/own1/f")"
o="$(helper own-rm "$R/pre1")"
contains "pre-existing refused" "refused $R/pre1: not created by this session" "$o"
# the owner and another app create files while a Bash call of the agent runs (reviewer repro2)
N=$((N + 1)); cj="$(cmdjson "npm test")"
hook pre Bash "$cj"
mkdir -p "$FH/notes"; echo meeting > "$FH/notes/plan.md"; mkdir "$R/app-cache-owner"; mkdir "$FH/newproject"
hook post Bash "$cj"
o="$(helper own-rm "$R/app-cache-owner" "$FH/newproject" "$FH/notes/plan.md")"
check "owner's temp dir kept" yes "$(exists "$R/app-cache-owner")"
check "owner's new project kept" yes "$(exists "$FH/newproject")"
check "owner's note kept" yes "$(exists "$FH/notes/plan.md")"
contains "home scan recorded the new home dir (reported)" '"root_kind": "home"' "$(grep newproject "$LEDGER_FILE")"

# --- 2. Write-created temp files: only that single file, only with the transcript ------------
write_call "$R/wrote/out.txt"
contains "the written file is recorded with write evidence" '"evidence": "write"' "$(grep "\"$R/wrote/out.txt\"" "$LEDGER_FILE")"
contains "its new parent dir is recorded as write-parent" '"evidence": "write-parent"' "$(grep "\"$R/wrote\"" "$LEDGER_FILE")"
contains "the write-parent names the file it was created for (#248)" "\"via\": \"$R/wrote/out.txt\"" "$(grep "\"$R/wrote\"" "$LEDGER_FILE")"
o="$(helper purge --dry-run)"
contains "purge never takes a Write-created dir" "listed $R/wrote: report only" "$o"
o="$(helper own-rm "$R/wrote/out.txt")"
contains "the Write-created file (transcript-confirmed) removed" "removed $R/wrote/out.txt" "$o"
check "the removed file left the ledger (compacted, #248)" 0 "$(grep -c "\"path\": \"$R/wrote/out.txt\"" "$LEDGER_FILE")"
check "no removed-event lines are appended any more" 0 "$(grep -c '"event": "removed"' "$LEDGER_FILE")"
o="$(helper own-rm "$R/wrote")"
contains "an explicit own-rm takes the empty Write-created dir (#248)" "removed $R/wrote" "$o"
# B1: a dir that a Write created owns nothing that lands in it later
write_call "$R/verify/a.txt"
echo other > "$R/verify/from-session-b.txt"; mkdir "$R/verify/owner"; echo o > "$R/verify/owner/notes"
o="$(helper own-rm "$R/verify")"
check "Write-created dir with foreign content kept" yes "$(exists "$R/verify/owner/notes")"
o="$(helper own-rm "$R/verify/from-session-b.txt")"
contains "file another process put into it refused" "not created by this session" "$o"
# B2: post never records anything born before t0
mkdir -p "$R/race/sub"; echo old > "$R/race/sub/f"
sleep 0.05
mkdir -p "$TMP/state/marks/$SA"
python3 -c 'import json,sys,time; json.dump({"new": sys.argv[1], "file": sys.argv[2]}, open(sys.argv[3] + "/%.6f_tuRACE" % time.time(), "w"))' \
    "$R/race" "$R/race/sub/f" "$TMP/state/marks/$SA"
printf '{"session_id":"%s","tool_name":"Write","tool_use_id":"tuRACE","cwd":"%s","tool_input":{"file_path":"%s"}}' "$SA" "$R" "$R/race/sub/f" \
    | python3 -I "$SHIM" "$OVJ" "$LEDGER" post
check "nothing born before t0 is recorded" 0 "$(grep -c "$R/race" "$LEDGER_FILE")"
# M1: the transcript must hold a successful write of exactly that file
N=$((N + 1))
hook pre Write "{\"file_path\":\"$R/notx.txt\"}" >/dev/null
echo w > "$R/notx.txt"
hook post Write "{\"file_path\":\"$R/notx.txt\"}"
o="$(helper own-rm "$R/notx.txt")"
contains "Write entry without transcript call is report-only" "no successful Write/Edit call for exactly this file" "$o"
tx_call Read "$R/notx.txt" ok
o="$(helper own-rm "$R/notx.txt")"
contains "a Read call is no evidence" "no successful Write/Edit call" "$o"
tx_call Write "$R/notx.txt" rejected
tx_call Write "$R/notx.txt" error
o="$(helper own-rm "$R/notx.txt")"
contains "rejected or failed Writes are no evidence" "no successful Write/Edit call" "$o"
tx_call Write "$R/notx.txt.bak" ok
o="$(helper own-rm "$R/notx.txt")"
contains "no prefix match" "no successful Write/Edit call" "$o"
tx_call Edit "$R/notx.txt" ok
o="$(helper own-rm "$R/notx.txt")"
contains "a successful Edit of exactly the file counts" "removed $R/notx.txt" "$o"
write_call "$FH/made-by-write/a.txt"
o="$(helper purge --dry-run)"
contains "purge only lists a Write entry in the home" "listed $FH/made-by-write/a.txt: report only: outside the temp roots" "$o"
check "home Write entry kept by purge" yes "$(exists "$FH/made-by-write/a.txt")"
o="$(helper own-rm "$FH/made-by-write/a.txt")"
contains "an explicit own-rm removes an own Write entry in the home (#248)" "removed $FH/made-by-write/a.txt" "$o"
echo old > "$R/existing.txt"
N=$((N + 1))
hook pre Edit "{\"file_path\":\"$R/existing.txt\"}" >/dev/null
hook post Edit "{\"file_path\":\"$R/existing.txt\"}"
tx_write "$R/existing.txt"
o="$(helper own-rm "$R/existing.txt")"
contains "edited existing file refused" "refused $R/existing.txt" "$o"
# a forged ledger line (valid dev/inode/birth, write evidence) for owner data in a temp root
mkdir -p "$R/owner-report"; echo data > "$R/owner-report/final.docx"
python3 -I -c '
import json, os, sys
sys.path.insert(0, sys.argv[3]); import credo_cleanup_lib as L
p = sys.argv[1]; st = os.lstat(p)
open(sys.argv[2], "a").write(json.dumps({"event": "record", "path": p, "dev": st.st_dev, "ino": st.st_ino,
    "type": "file", "btime": L.birth_time(p), "evidence": "write", "root_kind": "write"}) + "\n")
' "$R/owner-report/final.docx" "$LEDGER_FILE" "$SCRIPT_DIR"
o="$(helper own-rm "$R/owner-report/final.docx")"
contains "forged ledger line alone deletes nothing" "no successful Write/Edit call" "$o"
check "forged-line target kept" yes "$(exists "$R/owner-report/final.docx")"
# inode reuse: same dev+inode, other birth time
write_call "$R/reuse.log"
python3 -I -c '
import json, sys
lines = [json.loads(l) for l in open(sys.argv[2])]
for r in lines:
    if r.get("path") == sys.argv[1]:
        r["btime"] = 1.0
open(sys.argv[2], "w").write("".join(json.dumps(r) + "\n" for r in lines))
' "$R/reuse.log" "$LEDGER_FILE"
o="$(helper own-rm "$R/reuse.log")"
contains "inode reuse (other birth time) refused" "replaced since it was recorded" "$o"
write_call "$R/swapped.txt"
rm "$R/swapped.txt"; echo new > "$R/swapped.txt"
o="$(helper own-rm "$R/swapped.txt")"
contains "inode change refused" "replaced since it was recorded" "$o"

# --- 3. session TMPDIR and scratchpad (session-bound) -----------------------------------------
mkdir "$ST/run1"; echo x > "$ST/run1/f"
o="$(helper own-rm "$ST/run1")"
contains "TMPDIR child removed" "removed $ST/run1" "$o"
mkdir "$PAD/rel-clone"; echo y > "$PAD/rel-clone/a"
o="$(helper own-rm "$PAD/rel-clone")"
contains "scratchpad child removed" "removed $PAD/rel-clone" "$o"
o="$(helper own-rm "$ST")"
contains "TMPDIR root itself refused" "refused $ST" "$o"

# --- 3a. current Claude Code scratchpad layout <base>/s/<12-digit id>/scratchpad (#247) ---------
# The id is derived from the session id (first 8 bytes of sha256(lowercased id), big-endian,
# modulo 10**12, zero-padded); no ledger entry is needed inside it, like for the session TMPDIR.
padid() { python3 -c 'import hashlib,sys; print("%012d" % (int.from_bytes(hashlib.sha256(sys.argv[1].lower().encode()).digest()[:8], "big") % 10**12))' "$1"; }
PAD2="$TMP/scratch/s/$(padid "$SA")/scratchpad"
mkdir -p "$PAD2"; chmod 700 "$TMP/scratch/s" "$(dirname "$PAD2")" "$PAD2"
check "pad id derivation (pinned value)" "482800571145" "$(padid 12345678-1234-4234-8234-123456789abc)"
check "library derives the same pad id" "$(padid "$SA")" \
    "$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import credo_cleanup_lib as L; print(L.scratchpad_id(sys.argv[2]))' "$SCRIPT_DIR" "$SA" 2>&1)"
check "pad id is case-insensitive" "$(padid "$SA")" "$(padid "$(printf '%s' "$SA" | tr a-f A-F)")"
sleep 0.05
# the item's repro: a subagent creates a dir and a file through python, nothing in the ledger
python3 -c 'import os,sys; os.makedirs(sys.argv[1] + "/x"); open(sys.argv[1] + "/x/a", "w").write("1")' "$PAD2"
mkdir "$PAD2/t15"; echo r > "$PAD2/r"; echo '{}' > "$PAD2/s.json"
o="$(helper own-rm "$PAD2/x" "$PAD2/t15" "$PAD2/r" "$PAD2/s.json")"
contains "repro: python-created dir in the new-layout scratchpad removed" "removed $PAD2/x" "$o"
contains "mkdir-created dir removed" "removed $PAD2/t15" "$o"
contains "redirect-created file removed" "removed $PAD2/r" "$o"
contains "second redirect-created file removed" "removed $PAD2/s.json" "$o"
check "repro dir gone" no "$(exists "$PAD2/x")"
# a recorded file the session rewrites with a new inode stays eligible inside the scratchpad
sub_write_pad() { # <file path> - a Write by a subagent, recorded in the parent's ledger
    N=$((N + 1))
    local hin
    hin="$(printf '{"session_id":"%s","agent_id":"agent-sub247","tool_name":"Write","tool_use_id":"tu%s","cwd":"%s","tool_input":{"file_path":"%s"}}' \
        "$SA" "$N" "$R" "$1")"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre >/dev/null
    echo 'print(1)' > "$1"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post
}
sub_write_pad "$PAD2/capture_all.py"
# the ledger records a subagent's Write under the parent session id (one ledger per session)
contains "subagent Write lands in the parent's ledger" '"agent_id": "agent-sub247"' "$(grep 'capture_all.py' "$LEDGER_FILE")"
rm "$PAD2/capture_all.py"; echo 'print(2)' > "$PAD2/capture_all.py.new"; mv "$PAD2/capture_all.py.new" "$PAD2/capture_all.py"
o="$(helper own-rm "$PAD2/capture_all.py")"
contains "rewritten (new inode) scratchpad file removed" "removed $PAD2/capture_all.py" "$o"
# same rewrite outside the session roots - the ledger rule is unchanged
write_call "$R/rewritten.txt"
rm "$R/rewritten.txt"; echo again > "$R/rewritten.txt"
o="$(helper own-rm "$R/rewritten.txt")"
contains "rewritten file outside the session roots still refused" "replaced since it was recorded" "$o"
check "rewritten file outside kept" yes "$(exists "$R/rewritten.txt")"
# guards inside the new-layout scratchpad
o="$(helper own-rm "$PAD2")"
contains "new-layout scratchpad root itself refused" "refused $PAD2" "$o"
check "new-layout scratchpad root kept" yes "$(exists "$PAD2")"
mkdir -p "$TMP/precious247"; echo keep > "$TMP/precious247/data"
ln -s "$TMP/precious247" "$PAD2/escape"
o="$(helper own-rm "$PAD2/escape/data")"
contains "symlink escape out of the scratchpad refused" "refused $TMP/precious247/data" "$o"
o="$(helper own-rm "$PAD2/escape")"
contains "scratchpad symlink unlinked, not followed" "removed $PAD2/escape" "$o"
check "symlink escape target kept" yes "$(exists "$TMP/precious247/data")"
mkdir "$PAD2/moved-in"; echo old > "$PAD2/moved-in/f"; touch -d '2001-01-01 00:00:00' "$PAD2/moved-in/f"
o="$(helper own-rm "$PAD2/moved-in")"
contains "pre-dated content in the scratchpad refused" "refused $PAD2/moved-in" "$o"
check "pre-dated content kept" yes "$(exists "$PAD2/moved-in/f")"
mkdir "$PAD2/kept247"
cp "$CREDO_GLOBAL" "$TMP/cfg/config.bak247"
printf 'cleanup:\n  keep_paths:\n    - %s\n    - %s\n' "$ST/keepme" "$PAD2/kept247" > "$CREDO_GLOBAL"
o="$(helper own-rm "$PAD2/kept247")"
cp "$TMP/cfg/config.bak247" "$CREDO_GLOBAL"
contains "denylist (keep_paths) wins inside the scratchpad" "owner's keep list" "$o"
check "keep_paths entry in the scratchpad kept" yes "$(exists "$PAD2/kept247")"
# another session's new-layout scratchpad and a foreign 12-digit dir are no own roots
PADB="$TMP/scratch/s/$(padid "$SB")/scratchpad"
mkdir -p "$PADB/theirs"; chmod 700 "$(dirname "$PADB")" "$PADB"
mkdir -p "$TMP/scratch/s/000000000000/scratchpad/other"
o="$(helper own-rm "$PADB/theirs" "$TMP/scratch/s/000000000000/scratchpad/other")"
contains "other session's scratchpad refused" "refused $PADB/theirs" "$o"
contains "unrelated 12-digit scratchpad refused" "refused $TMP/scratch/s/000000000000/scratchpad/other" "$o"
check "other session's scratchpad content kept" yes "$(exists "$PADB/theirs")"
# a symlinked scratchpad (the session's pad path points elsewhere) is never a root
mkdir -p "$TMP/scratch247/s/$(padid "$SA")" "$TMP/elsewhere247/inner"
ln -s "$TMP/elsewhere247" "$TMP/scratch247/s/$(padid "$SA")/scratchpad"
o="$(CREDO_TEST_OV_EXTRA="{\"scratch_base\": \"$TMP/scratch247\"}" helper own-rm "$TMP/scratch247/s/$(padid "$SA")/scratchpad/inner")"
contains "symlinked scratchpad is no session root" "refused $TMP/elsewhere247/inner" "$o"
check "symlinked scratchpad target kept" yes "$(exists "$TMP/elsewhere247/inner")"

# --- 3b. throwaway scripts of the main agent and of a subagent (#200) ------------------------
# A subagent shares the session id (hook input session_id, $CLAUDE_CODE_SESSION_ID) and the
# session TMPDIR; its Write calls land in its own transcript under <session>/subagents/. own-rm
# does not care which agent of the session calls it, so each removal below works for both.
sub_write() { # <file path> : a subagent Write call (agent_id in the hook input, subagent transcript)
    N=$((N + 1))
    local hin
    hin="$(printf '{"session_id":"%s","agent_id":"agent-sub200","tool_name":"Write","tool_use_id":"tu%s","cwd":"%s","tool_input":{"file_path":"%s"}}' \
        "$SA" "$N" "$R" "$1")"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre >/dev/null
    echo 'print(1)' > "$1"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post
    mkdir -p "$PROF/projects/-fix/$SA/subagents"
    TX="$PROF/projects/-fix/$SA/subagents/agent-sub200.jsonl" tx_write "$1"
}
sub_write "$ST/sub-check.py"
o="$(helper own-rm "$ST/sub-check.py")"
contains "subagent throwaway script in the session TMPDIR removed" "removed $ST/sub-check.py" "$o"
sub_write "$PAD/sub-check.py"
o="$(helper own-rm "$PAD/sub-check.py")"
contains "subagent throwaway script in the scratchpad removed" "removed $PAD/sub-check.py" "$o"
write_call "$ST/main-check.py"
o="$(helper own-rm "$ST/main-check.py")"
contains "main agent throwaway script in the session TMPDIR removed" "removed $ST/main-check.py" "$o"
sub_write "$R/sub200-check.py"
contains "subagent Write in a temp dir recorded with write evidence" '"evidence": "write"' \
    "$(grep "\"$R/sub200-check.py\"" "$LEDGER_FILE")"
o="$(helper own-rm "$R/sub200-check.py")"
contains "subagent Write-created temp file removed (subagent transcript confirms)" "removed $R/sub200-check.py" "$o"
o="$(helper own-rm "$R/sub200-check.py")"
check "second own-rm of the same script is quiet" "" "$(printf '%s' "$o" | grep -v '^gone ')"
mkdir -p "$TMP/precious"; echo keep > "$TMP/precious/data"
ln -s "$TMP/precious" "$ST/link1"
o="$(helper own-rm "$ST/link1/data")"
contains "path through a symlink refused" "refused $TMP/precious/data" "$o"
o="$(helper own-rm "$ST/link1")"
contains "own symlink unlinked" "removed $ST/link1" "$o"
check "symlink target kept" yes "$(exists "$TMP/precious/data")"
mkdir "$ST/keepme"
o="$(helper own-rm "$ST/keepme")"
contains "keep_paths refused" "owner's keep list" "$o"
mkdir "$ST/nonuuid"
o="$(CLAUDE_CODE_SESSION_ID=Documents helper own-rm "$ST/nonuuid")"
contains "non-UUID session id refused" "no session id" "$o"

# N1: the session id must belong to the caller's process tree
SC="cccccccc-0000-4000-8000-000000000003"
mkdir -p "$CTMP/$SB"; chmod 700 "$CTMP/$SB"; mkdir "$CTMP/$SB/their-run"
( exec sleep 30 ) &
OTHER=$!
printf '{"pid":%s,"sessionId":"%s"}' "$OTHER" "$SB" > "$PROF/sessions/$OTHER.json"
o="$(CLAUDE_CODE_SESSION_ID="$SB" helper own-rm "$CTMP/$SB/their-run")"
contains "another live session's TMPDIR refused" "alive in another process tree" "$o"
check "other session's run kept" yes "$(exists "$CTMP/$SB/their-run")"
kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null
rm -f "$PROF/sessions/$OTHER.json"
mkdir -p "$CTMP/$SC"; chmod 700 "$CTMP/$SC"; mkdir "$CTMP/$SC/x"
o="$(CLAUDE_CODE_SESSION_ID="$SC" helper own-rm "$CTMP/$SC/x")"
contains "unbound session id is report-only" "cannot be bound to the calling process tree" "$o"

# --- 3d. files a Bash command of this session provably wrote (#212) ----------------------------
tx_bash() { # <command> <ok|error> [transcript] : one Bash tool_use plus its tool_result
    TXN=$((TXN + 1))
    python3 -c '
import json, sys
cmd, how, n = sys.argv[1:4]
use = {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "toolu_b" + n, "name": "Bash",
       "input": {"command": cmd}}]}}
res = {"type": "tool_result", "tool_use_id": "toolu_b" + n, "content": "ok"}
top = {"type": "user", "message": {"content": [res]}, "toolUseResult": {"stdout": "", "stderr": ""}}
if how == "error":
    res["is_error"] = True
    top["toolUseResult"] = "Error: Exit code 1"
print(json.dumps(use, separators=(",", ":")))
print(json.dumps(top, separators=(",", ":")))
' "$1" "$2" "$TXN" >> "${3:-$TX}"
}
bash_call() { # <command> [ok|error|none] : hooks around the command, plus the transcript entry
    run_call "$1"
    [ "${2:-ok}" = none ] || tx_bash "$1" "${2:-ok}"
}
bash_call "echo x > $R/bt-redir.txt"
contains "a redirect target born in the call is flagged write_target" '"write_target": true' \
    "$(grep "\"$R/bt-redir.txt\"" "$LEDGER_FILE")"
o="$(helper own-rm "$R/bt-redir.txt")"
contains "Bash redirect target (transcript-confirmed) removed" "removed $R/bt-redir.txt" "$o"
bash_call "echo a | tee -a $R/bt-tee.log >/dev/null"
bash_call "cp $FH/userdata/thesis.txt $R/bt-cp.txt"
bash_call "dd if=/dev/zero of=$R/bt-dd.img bs=1 count=4 2>/dev/null"
o="$(helper own-rm "$R/bt-tee.log" "$R/bt-cp.txt" "$R/bt-dd.img")"
contains "tee -a target removed" "removed $R/bt-tee.log" "$o"
contains "cp destination removed" "removed $R/bt-cp.txt" "$o"
contains "dd of= target removed" "removed $R/bt-dd.img" "$o"
check "the cp source is untouched" yes "$(exists "$FH/userdata/thesis.txt")"
bash_call "echo x > $R/bt-notx.txt" none
o="$(helper own-rm "$R/bt-notx.txt")"
contains "no transcript call: report only" "no successful Bash call naming exactly this file" "$o"
tx_bash "echo x > $R/bt-notx.txt" error
o="$(helper own-rm "$R/bt-notx.txt")"
contains "a failed Bash call is no evidence" "no successful Bash call naming exactly this file" "$o"
tx_bash "cat $R/bt-notx.txt" ok
tx_bash "echo x > $R/bt-notx.txt.bak" ok
o="$(helper own-rm "$R/bt-notx.txt")"
contains "a read or a prefix name is no evidence" "no successful Bash call naming exactly this file" "$o"
tx_bash "echo x > $R/bt-notx.txt" ok
o="$(helper own-rm "$R/bt-notx.txt")"
contains "the confirming transcript call makes it own" "removed $R/bt-notx.txt" "$o"
# the subagent's transcript confirms it just as well
run_call "echo s > $R/bt-sub.txt"
mkdir -p "$PROF/projects/-fix/$SA/subagents"
tx_bash "echo s > $R/bt-sub.txt" ok "$PROF/projects/-fix/$SA/subagents/agent-sub212.jsonl"
o="$(helper own-rm "$R/bt-sub.txt")"
contains "subagent Bash target removed (subagent transcript confirms)" "removed $R/bt-sub.txt" "$o"
# existed before the call: overwritten, not born in it
echo owner > "$R/bt-pre.txt"
sleep 0.05
bash_call "echo x > $R/bt-pre.txt"
o="$(helper own-rm "$R/bt-pre.txt")"
contains "an overwritten pre-existing file is refused" "refused $R/bt-pre.txt: not created by this session" "$o"
# named but not as a write target (touch), through a variable, or a directory: report only
bash_call "touch $R/bt-touch.txt"
o="$(helper own-rm "$R/bt-touch.txt")"
contains "touch is no write target: report only" "refused $R/bt-touch.txt: report only: not a file the Write/Edit tool" "$o"
bash_call "f=$R/bt-var.txt; echo x > \$f"
o="$(helper own-rm "$R/bt-var.txt")"
contains "a target through a variable: report only" "refused $R/bt-var.txt: report only" "$o"
bash_call "mkdir $R/bt-dir && echo x > $R/bt-dir/f"
o="$(helper purge --dry-run)"
contains "purge never takes a mkdir-created directory (#252)" "listed $R/bt-dir: report only: created by a Bash command (mkdir)" "$o"
o="$(helper own-rm "$R/bt-dir")"
contains "a mkdir-created directory goes by an explicit own-rm (#252)" "removed $R/bt-dir" "$o"
# a forged write_target line still needs the Bash call in the transcript
echo data > "$R/bt-forged.txt"
python3 -I -c '
import json, os, sys
sys.path.insert(0, sys.argv[3]); import credo_cleanup_lib as L
p = sys.argv[1]; st = os.lstat(p)
open(sys.argv[2], "a").write(json.dumps({"event": "record", "path": p, "dev": st.st_dev, "ino": st.st_ino,
    "type": "file", "btime": L.birth_time(p), "tool": "Bash", "evidence": "command", "write_target": True,
    "root_kind": "temp"}) + "\n")
' "$R/bt-forged.txt" "$LEDGER_FILE" "$SCRIPT_DIR"
o="$(helper own-rm "$R/bt-forged.txt")"
contains "forged write_target line alone deletes nothing" "no successful Bash call naming exactly this file" "$o"
check "forged-line target kept" yes "$(exists "$R/bt-forged.txt")"
# replaced after the call (other inode), and the 2-minute rule
bash_call "echo x > $R/bt-swap.txt"
rm "$R/bt-swap.txt"; echo new > "$R/bt-swap.txt"
o="$(helper own-rm "$R/bt-swap.txt")"
contains "a replaced Bash target is refused" "replaced since it was recorded" "$o"
bash_call "echo x > $R/bt-fresh.txt"
o="$(CREDO_TEST_OV_EXTRA='{"explicit_idle_s": 120}' helper own-rm "$R/bt-fresh.txt")"
contains "a Bash target changed within 2 minutes is report-only" "changed in the last 120s" "$o"
# held open by a process
bash_call "echo x > $R/bt-open.txt"
( exec python3 -c 'import sys, time; f = open(sys.argv[1]); time.sleep(30)' "$R/bt-open.txt" ) &
HOLDB=$!
sleep 0.5
o="$(helper own-rm "$R/bt-open.txt")"
kill "$HOLDB" 2>/dev/null; wait "$HOLDB" 2>/dev/null
contains "a Bash target held open is refused" "in use by process" "$o"
# outside the scanned roots (#248): the exact literal target is recorded ("target"); purge only
# lists it, an explicit own-rm removes it
N=$((N + 1)); cj="$(cmdjson "echo h > $FH/bt-home.txt")"
hook pre Bash "$cj"; echo h > "$FH/bt-home.txt"; hook post Bash "$cj"; tx_bash "echo h > $FH/bt-home.txt" ok
contains "a Bash target outside the scanned roots is recorded" '"root_kind": "target"' "$(grep "\"$FH/bt-home.txt\"" "$LEDGER_FILE" | head -1)"
o="$(helper purge --dry-run)"
contains "purge only lists a Bash target in the home" "listed $FH/bt-home.txt: report only: outside the temp roots" "$o"
o="$(helper own-rm "$FH/bt-home.txt")"
contains "an explicit own-rm removes the own Bash target in the home" "removed $FH/bt-home.txt" "$o"
# audit M1: another credo session has a call open and creates the target during our call
SBM="$TMP/state/marks/eeeeeeee-0000-4000-8000-000000000005"
mkdir -p "$SBM"
python3 -c 'import sys, time; open(sys.argv[1] + "/%.6f_tuB" % time.time(), "w").write("{}")' "$SBM"
bash_call "echo mine >> $R/bt-shared.log"
contains "a write target born while another session had a call open is ambiguous" '"ambiguous"' \
    "$(grep "\"$R/bt-shared.log\"" "$LEDGER_FILE")"
check "ambiguous write target is not flagged" 0 "$(grep "\"$R/bt-shared.log\"" "$LEDGER_FILE" | grep -c write_target)"
o="$(helper own-rm "$R/bt-shared.log")"
contains "ambiguous write target is report-only" "refused $R/bt-shared.log: report only" "$o"
check "ambiguous write target kept" yes "$(exists "$R/bt-shared.log")"
rm -f "$SBM"/*_tuB
echo data > "$R/bt-amb-forged.txt"
python3 -I -c '
import json, os, sys
sys.path.insert(0, sys.argv[3]); import credo_cleanup_lib as L
p = sys.argv[1]; st = os.lstat(p)
open(sys.argv[2], "a").write(json.dumps({"event": "record", "path": p, "dev": st.st_dev, "ino": st.st_ino,
    "type": "file", "btime": L.birth_time(p), "tool": "Bash", "evidence": "command", "write_target": True,
    "root_kind": "temp", "ambiguous": ["eeeeeeee-0000-4000-8000-000000000005"]}) + "\n")
' "$R/bt-amb-forged.txt" "$LEDGER_FILE" "$SCRIPT_DIR"
tx_bash "echo data > $R/bt-amb-forged.txt" ok
o="$(helper own-rm "$R/bt-amb-forged.txt")"
contains "a write_target line marked ambiguous is report-only" "refused $R/bt-amb-forged.txt: report only" "$o"
# re-check: a window of another session behind more than 64 KB of later windows still counts
WL="$TMP/state/windows.log"
N=$((N + 1)); cj="$(cmdjson "echo deep >> $R/bt-deep.log")"
hook pre Bash "$cj"; sleep 0.05; echo deep >> "$R/bt-deep.log"; sleep 0.05
python3 -c '
import sys, time
t = time.time()
with open(sys.argv[1], "a") as fh:
    fh.write("eeeeeeee-0000-4000-8000-00000000000b %.6f %.6f\n" % (t - 5, t))
    for _ in range(2000):
        fh.write("eeeeeeee-0000-4000-8000-00000000000c %.6f %.6f\n" % (t + 1, t + 1))
' "$WL"
hook post Bash "$cj"; tx_bash "echo deep >> $R/bt-deep.log" ok
contains "a window far back in windows.log still makes the target ambiguous" "00000000000b" \
    "$(grep "\"$R/bt-deep.log\"" "$LEDGER_FILE")"
check "that target is not flagged write_target" 0 "$(grep "\"$R/bt-deep.log\"" "$LEDGER_FILE" | grep -c write_target)"
# re-check: pruning keeps every window a still-open call (here one running for 2 h) may need
SEM="$TMP/state/marks/eeeeeeee-0000-4000-8000-00000000000e"
mkdir -p "$SEM"
python3 -c '
import sys, time
t = time.time()
open(sys.argv[2] + "/%.6f_tuE" % (t - 7200), "w").write("{}")
with open(sys.argv[1], "a") as fh:
    for _ in range(4000):
        fh.write("eeeeeeee-0000-4000-8000-00000000000f %.6f %.6f\n" % (t - 20000, t - 20000))
    fh.write("eeeeeeee-0000-4000-8000-00000000000d %.6f %.6f\n" % (t - 6000, t - 5000))
' "$WL" "$SEM"
bash_call "true"
check "prune keeps a window closed during a still-open long call" 1 "$(grep -c 00000000000d "$WL")"
check "prune drops windows older than every open call" 0 "$(grep -c 00000000000f "$WL")"
rm -f "$SEM"/*_tuE
# audit M2: an mv destination is never own-rm evidence (a cross-filesystem mv copies, then
# deletes the source: the target is a new inode holding the only copy)
echo only-copy > "$FH/userdata/mvsrc.txt"
N=$((N + 1)); cj="$(cmdjson "mv $FH/userdata/mvsrc.txt $R/bt-mv.txt")"
hook pre Bash "$cj"; cp "$FH/userdata/mvsrc.txt" "$R/bt-mv.txt"; rm "$FH/userdata/mvsrc.txt"
hook post Bash "$cj"; tx_bash "mv $FH/userdata/mvsrc.txt $R/bt-mv.txt" ok
check "mv destination is not flagged write_target" 0 "$(grep "\"$R/bt-mv.txt\"" "$LEDGER_FILE" | grep -c write_target)"
o="$(helper own-rm "$R/bt-mv.txt")"
contains "mv destination is report-only" "refused $R/bt-mv.txt: report only" "$o"
check "moved file kept" yes "$(exists "$R/bt-mv.txt")"

# --- 3e. guard: no new files directly in a shared temp dir (#212) --------------------------------
G="$TMP/sharedtmp"
mkdir -p "$G/sub"; echo e > "$G/exists"; echo l > "$G/existing.log"
gpre() { hook pre Bash "$(cmdjson "$1")"; }
o="$(gpre "echo x > $G/new.txt")"
contains "new file directly in /tmp denied" '"permissionDecision": "deny"' "$o"
contains "reason names the literal session TMPDIR" "$ST" "$o"
contains "reason names own-rm" "own-rm <literal path>" "$o"
contains "cp into /tmp denied" "deny" "$(gpre "cp $FH/userdata/thesis.txt $G/newcp")"
contains "tee into /tmp denied" "deny" "$(gpre "echo a | tee $G/newtee")"
contains "dd of= into /tmp denied" "deny" "$(gpre "dd if=/dev/zero of=$G/newdd count=1")"
contains "a later command in a chain denied" "deny" "$(gpre "cd /x && ls >> $G/new.log")"
contains "mv into /tmp still denied (guard keeps mv)" "deny" "$(gpre "mv $FH/a $G/newmv")"
check "[[ a > /tmp/x ]] is a string comparison" "" "$(gpre "[[ a > $G/cmp ]] && echo y")"
check "[[ a < /tmp/x ]] is a string comparison" "" "$(gpre "[[ b < $G/cmp ]]")"
contains "a redirect after ]] still counts" "deny" "$(gpre "[[ a > b ]] > $G/after-cond")"
contains "]]> without a space is a redirect" "deny" "$(gpre "[[ -n a ]]>$G/after-nospace")"
contains "]]>| without a space is a redirect" "deny" "$(gpre "[[ -n a ]]>|$G/after-clobber")"
check "if [[ a > /tmp/x ]] is a string comparison" "" "$(gpre "if [[ a > $G/cmp ]]; then echo y; fi")"
check "! [[ a > /tmp/x ]] is a string comparison" "" "$(gpre "! [[ a > $G/cmp ]]")"
check "while [[ a < /tmp/x ]] is a string comparison" "" "$(gpre "while [[ a < $G/cmp ]]; do :; done")"
check "until [[ a > /tmp/x ]] is a string comparison" "" "$(gpre "until [[ a > $G/cmp ]]; do :; done")"
check "elif [[ a > /tmp/x ]] is a string comparison" "" "$(gpre "if true; then :; elif [[ a > $G/cmp ]]; then :; fi")"
check "&& [[ a > /tmp/x ]] is a string comparison" "" "$(gpre "true && [[ a > $G/cmp ]]")"
contains "a redirect in the if body still counts" "deny" "$(gpre "if [[ a > b ]]; then echo x > $G/in-body; fi")"
contains "[[ as an argument does not open a condition" "deny" "$(gpre "echo [[ > $G/echoed")"
check "existing file allowed" "" "$(gpre "echo x > $G/exists")"
check "2>/dev/null allowed" "" "$(gpre "ls $G 2>/dev/null")"
check "tee -a existing log allowed" "" "$(gpre "echo a | tee -a $G/existing.log")"
check "a read allowed" "" "$(gpre "cat $G/a")"
check "input redirect allowed" "" "$(gpre "sort < $G/new-in")"
check "session TMPDIR allowed" "" "$(gpre "echo x > $ST/fresh.txt")"
check "scratchpad allowed" "" "$(gpre "echo x > $PAD/fresh.txt")"
check "deeper existing subdir allowed" "" "$(gpre "echo x > $G/sub/fresh.txt")"
check "non-temp path allowed" "" "$(gpre "echo x > $FH/fresh.txt")"
check "mktemp commands allowed" "" "$(gpre "f=\$(mktemp $G/x.XXXX) && echo x > $G/also-new")"
check "variable target allowed" "" "$(gpre "echo x > \$TMPDIR/x")"
check "glob target allowed" "" "$(gpre "echo x > $G/*.txt")"
check "quoted > is no redirect" "" "$(gpre "echo '> $G/q.txt'")"
check "heredoc body is no command" "" "$(gpre "$(printf 'cat > %s/h.txt <<EOF\necho > %s/n.txt\nEOF' "$ST" "$G")")"
check "fd copy allowed" "" "$(gpre "echo x >&2")"
check "env off switch" "" "$(CREDO_TMP_GUARD=0 gpre "echo x > $G/new.txt")"
printf 'cleanup:\n  tmp_guard: false\n  keep_paths:\n    - %s\n' "$ST/keepme" > "$CREDO_GLOBAL"
check "config off switch" "" "$(gpre "echo x > $G/new.txt")"
printf 'cleanup:\n  keep_paths:\n    - %s\n' "$ST/keepme" > "$CREDO_GLOBAL"
check "unparsable command allowed (fail open)" "" "$(gpre "echo 'x > $G/new.txt")"
o="$(printf '{"session_id":"%s","tool_name":"Bash","tool_use_id":"tuG","cwd":"%s","tool_input":{"command":"echo x > %s/new.txt"}}' \
    "dddddddd-0000-4000-8000-000000000004" "$R" "$G" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre)"
check "no session dir to point at: fail open" "" "$o"

# --- 3c. Windows-side temp files on WSL (#208) -------------------------------------------------
# A fixture drvfs root inside the fixture home (never a temp root by itself) stands in for /mnt.
# Only a single Write-created file below %TEMP%, Users\Public or \tmp of a drive may go; with
# no_btime the drvfs case (no birth time) is simulated.
DRV="$FH/drv"
export CREDO_TEST_OV_EXTRA="{\"drvfs_root\": \"$DRV\", \"wsl\": true}"
write_call "$DRV/c/Users/Public/note-tmp.md"
contains "Write into Users\\Public recorded with write evidence" '"evidence": "write"' \
    "$(grep "\"$DRV/c/Users/Public/note-tmp.md\"" "$LEDGER_FILE")"
o="$(helper own-rm "$DRV/c/Users/Public/note-tmp.md")"
contains "Write-created file in Users\\Public removed" "removed $DRV/c/Users/Public/note-tmp.md" "$o"
write_call "$DRV/c/Users/alice/AppData/Local/Temp/n.md"
o="$(helper own-rm "$DRV/c/Users/alice/AppData/Local/Temp/n.md")"
contains "Write-created file in %TEMP% removed" "removed $DRV/c/Users/alice/AppData/Local/Temp/n.md" "$o"
write_call "$DRV/c/Users/alice/Documents/n.md"
o="$(helper own-rm "$DRV/c/Users/alice/Documents/n.md")"
contains "Write-created file outside the Windows temp dirs is report-only" "on a Windows drive outside %TEMP%" "$o"
check "Documents file kept" yes "$(exists "$DRV/c/Users/alice/Documents/n.md")"
mkdir -p "$DRV/c/tmp"; echo owner > "$DRV/c/tmp/owner.md"
o="$(helper own-rm "$DRV/c/tmp/owner.md")"
contains "file not created by a Write refused" "not created by this session" "$o"
write_call "$DRV/d/tmp/sub208/f.md"
o="$(helper own-rm "$DRV/d/tmp/sub208")"
contains "dir a Write created on the way stays report-only" "refused $DRV/d/tmp/sub208" "$o"
check "that dir kept" yes "$(exists "$DRV/d/tmp/sub208/f.md")"
export CREDO_TEST_OV_EXTRA="{\"drvfs_root\": \"$DRV\", \"wsl\": true, \"no_btime\": true}"
write_call "$DRV/c/tmp/nobt.md"
contains "drvfs Write without birth time recorded" '"btime": null' "$(grep "\"$DRV/c/tmp/nobt.md\"" "$LEDGER_FILE")"
o="$(helper own-rm "$DRV/c/tmp/nobt.md")"
contains "drvfs Write-created file without birth time removed" "removed $DRV/c/tmp/nobt.md" "$o"
write_call "$DRV/c/tmp/nobt-swap.md"
# Create the replacement before the original goes, so the inode number cannot be reused.
echo new > "$DRV/c/tmp/nobt-swap.md.new"; mv "$DRV/c/tmp/nobt-swap.md.new" "$DRV/c/tmp/nobt-swap.md"
o="$(helper own-rm "$DRV/c/tmp/nobt-swap.md")"
contains "drvfs file replaced after the Write refused" "replaced since it was recorded" "$o"
write_call "$DRV/c/Users/alice/Desktop/nobt.md"
check "drvfs Write outside the temp dirs without birth time not recorded" 0 \
    "$(grep -c "\"$DRV/c/Users/alice/Desktop/nobt.md\"" "$LEDGER_FILE")"
echo pre > "$DRV/c/tmp/existing.md"
N=$((N + 1)); hook pre Write "{\"file_path\":\"$DRV/c/tmp/existing.md\"}" >/dev/null
echo w > "$DRV/c/tmp/existing.md"; hook post Write "{\"file_path\":\"$DRV/c/tmp/existing.md\"}"
tx_write "$DRV/c/tmp/existing.md"
o="$(helper own-rm "$DRV/c/tmp/existing.md")"
contains "overwritten pre-existing drvfs file refused" "not created by this session" "$o"
# the done-gate purge never takes Users\Public files (results for the owner may live there);
# %TEMP% and \tmp ones it may take; an explicit own-rm still removes a Public file
write_call "$DRV/c/Users/Public/Desktop/result.md"
write_call "$DRV/c/Users/alice/AppData/Local/Temp/purge-me.md"
write_call "$DRV/c/tmp/purge-me.md"
o="$(helper purge --dry-run)"
contains "purge only lists a Write-created Users\\Public file" \
    "listed $DRV/c/Users/Public/Desktop/result.md: Windows Users\\Public" "$o"
contains "purge takes a Write-created %TEMP% file" "would-remove $DRV/c/Users/alice/AppData/Local/Temp/purge-me.md" "$o"
contains "purge takes a Write-created C:\\tmp file" "would-remove $DRV/c/tmp/purge-me.md" "$o"
o="$(helper own-rm "$DRV/c/Users/Public/Desktop/result.md" "$DRV/c/Users/alice/AppData/Local/Temp/purge-me.md" "$DRV/c/tmp/purge-me.md")"
contains "explicit own-rm removes the Users\\Public file" "removed $DRV/c/Users/Public/Desktop/result.md" "$o"
# a native Linux host (no WSL) never treats /mnt/<x>/tmp and the like as Windows temp
export CREDO_TEST_OV_EXTRA="{\"drvfs_root\": \"$DRV\", \"wsl\": false, \"no_btime\": true}"
write_call "$DRV/c/tmp/native.md"
check "no WSL: drvfs-like Write without birth time not recorded" 0 \
    "$(grep -c "\"$DRV/c/tmp/native.md\"" "$LEDGER_FILE")"
export CREDO_TEST_OV_EXTRA="{\"drvfs_root\": \"$DRV\", \"wsl\": false}"
write_call "$DRV/c/Users/Public/native.md"
o="$(helper own-rm "$DRV/c/Users/Public/native.md")"
contains "no WSL: Users\\Public path is an ordinary path (own Write file, explicit own-rm)" "removed $DRV/c/Users/Public/native.md" "$o"
unset CREDO_TEST_OV_EXTRA
WTP="$TMP/wintemp-paths.py"
cat > "$WTP" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_cleanup_lib as L
L.OVERRIDES["wsl"] = sys.argv[2] == "1"
for p in sys.argv[3:]:
    print("%s root=%s hard=%s" % (p, L.win_temp_root_of(p), L.hard_refusal(p)))
EOF
o="$(python3 -I "$WTP" "$SCRIPT_DIR" 0 /mnt/c/tmp/x.md /mnt/c/Users/Public/a.md)"
contains "no WSL: C:\\tmp file pattern does not count" "/mnt/c/tmp/x.md root=None hard=mounted storage" "$o"
contains "no WSL: Users\\Public pattern does not count" "/mnt/c/Users/Public/a.md root=None" "$o"
o="$(python3 -I "$WTP" "$SCRIPT_DIR" 1 /mnt/c/tmp/x.md /mnt/c/tmp /mnt/c/foo /mnt/c/Users/Public /mnt/e/TMP/y.md \
    /mnt/c/Users/bob/AppData/Local/Temp/z.md /mnt/c/Users/bob/AppData/Local/Templates/z.md /mnt/c/tmpx/a.md)"
contains "file directly in C:\\tmp is no mounted storage" "/mnt/c/tmp/x.md root=/mnt/c/tmp hard=None" "$o"
contains "C:\\tmp itself stays refused" "/mnt/c/tmp root=None hard=mounted storage" "$o"
contains "other drive-root dirs stay refused" "/mnt/c/foo root=None hard=mounted storage" "$o"
contains "Users\\Public itself is no temp file" "/mnt/c/Users/Public root=None" "$o"
contains "drive letter and case do not matter" "/mnt/e/TMP/y.md root=/mnt/e/TMP" "$o"
contains "a user's %TEMP% counts" "Temp/z.md root=/mnt/c/Users/bob/AppData/Local/Temp" "$o"
contains "a lookalike dir does not count" "Templates/z.md root=None" "$o"
contains "a name prefix does not count" "/mnt/c/tmpx/a.md root=None" "$o"

# --- 3f. own material outside the temp roots, moves, ledger upkeep (#248) ----------------------
# A repository outside the session cwd (the item's repro: an agent works in another repo). An
# explicit own-rm removes what the ledger proves this session created (Write/Edit files, the
# directories a Write created on the way, literal Bash write targets), wherever it lies; a
# directory only when every inode in it is proven. Python-created output is never recorded.
REPO="$FH/work/acme-repo"
mkdir -p "$REPO/assets/work"; git init -q -b main "$REPO"; git -C "$REPO" commit -q --allow-empty -m init
echo pre > "$REPO/assets/work/existing.txt"; echo f > "$REPO/foreign.txt"; mkdir "$REPO/folder" "$REPO/moved"
sleep 1.1
write_call "$REPO/assets/work/profile/runs/a.txt"
write_call "$REPO/assets/work/profile/runs/sub/b.txt"
write_call "$REPO/assets/work/profile/notes.txt"
contains "every dir a Write created on the way is recorded" '"evidence": "write-parent"' \
    "$(grep "\"$REPO/assets/work/profile/runs/sub\"" "$LEDGER_FILE")"
o="$(helper own-rm "$REPO/assets/work/profile/runs/a.txt")"
contains "own Write file in another repo removed" "removed $REPO/assets/work/profile/runs/a.txt" "$o"
o="$(helper own-rm "$REPO/assets/work/profile")"
contains "own Write-created tree in another repo removed" "removed $REPO/assets/work/profile" "$o"
check "own tree gone" no "$(exists "$REPO/assets/work/profile")"
check "pre-existing sibling kept" yes "$(exists "$REPO/assets/work/existing.txt")"
check "the tree's entries left the ledger" 0 "$(grep -c "$REPO/assets/work/profile" "$LEDGER_FILE")"
# the peer's repro: python-created run dirs are not in the ledger, so they stay
python3 -c 'import os,sys; os.makedirs(sys.argv[1] + "/runs-a/x"); open(sys.argv[1] + "/runs-a/x/r.log", "w").write("1")' "$REPO/assets/work"
o="$(helper own-rm "$REPO/assets/work/runs-a")"
contains "python-created dir in a repo is not provable" "refused $REPO/assets/work/runs-a: not created by this session" "$o"
check "python-created dir kept" yes "$(exists "$REPO/assets/work/runs-a/x/r.log")"
# a Write-created dir with something foreign in it: nothing of it goes
write_call "$REPO/mixed/a.txt"
echo owner > "$REPO/mixed/owner.txt"
o="$(helper own-rm "$REPO/mixed")"
contains "dir with an unproven file refused" "refused $REPO/mixed" "$o"
contains "the reason names the unproven entry" "$REPO/mixed/owner.txt is not provably this session's" "$o"
check "foreign file in own dir kept" yes "$(exists "$REPO/mixed/owner.txt")"
check "own file in that dir kept too" yes "$(exists "$REPO/mixed/a.txt")"
# a symlink inside an own dir is no own entry: nothing goes, the link target stays
write_call "$REPO/linked/a.txt"
mkdir -p "$TMP/precious248"; echo keep > "$TMP/precious248/data"; ln -s "$TMP/precious248" "$REPO/linked/escape"
o="$(helper own-rm "$REPO/linked")"
contains "own dir with a symlink inside refused" "refused $REPO/linked" "$o"
check "symlink target kept" yes "$(exists "$TMP/precious248/data")"
# a forged write-parent line for an owner dir (real dev/inode/birth) whose "via" is an own file elsewhere
mkdir "$REPO/owner-empty"
write_call "$REPO/elsewhere/own.txt"
python3 -I -c '
import json, os, sys
sys.path.insert(0, sys.argv[4]); import credo_cleanup_lib as L
p = sys.argv[1]; st = os.lstat(p)
open(sys.argv[2], "a").write(json.dumps({"event": "record", "path": p, "dev": st.st_dev, "ino": st.st_ino,
    "type": "dir", "btime": L.birth_time(p), "tool": "Write", "evidence": "write-parent", "root_kind": "write",
    "via": sys.argv[3]}) + "\n")
' "$REPO/owner-empty" "$LEDGER_FILE" "$REPO/elsewhere/own.txt" "$SCRIPT_DIR"
o="$(helper own-rm "$REPO/owner-empty")"
contains "forged write-parent with a via outside the dir refused" "does not lie inside it" "$o"
check "owner's empty dir kept" yes "$(exists "$REPO/owner-empty")"
# negatives: pre-existing, overwritten, another session's file, replaced by another writer
N=$((N + 1)); hook pre Write "{\"file_path\":\"$REPO/assets/work/existing.txt\"}" >/dev/null
echo w > "$REPO/assets/work/existing.txt"; hook post Write "{\"file_path\":\"$REPO/assets/work/existing.txt\"}"
tx_write "$REPO/assets/work/existing.txt"
o="$(helper own-rm "$REPO/assets/work/existing.txt")"
contains "overwritten pre-existing file refused" "not created by this session" "$o"
N=$((N + 1)); hook pre Write "{\"file_path\":\"$REPO/other-session.txt\"}" "$SB" >/dev/null
echo b > "$REPO/other-session.txt"; hook post Write "{\"file_path\":\"$REPO/other-session.txt\"}" "$SB"
tx_write "$REPO/other-session.txt"
o="$(helper own-rm "$REPO/other-session.txt")"
contains "another session's file refused" "refused $REPO/other-session.txt: not created by this session" "$o"
write_call "$REPO/rewritten.txt"
echo other > "$REPO/rewritten.txt.new"; mv "$REPO/rewritten.txt.new" "$REPO/rewritten.txt"
o="$(helper own-rm "$REPO/rewritten.txt")"
contains "rewritten by another writer (new inode) refused" "replaced since it was recorded" "$o"
# repository root, .git, tracked files, the working directory
write_call "$FH/work/newrepo/README.md"
git init -q -b main "$FH/work/newrepo"
o="$(helper own-rm "$FH/work/newrepo")"
contains "a repository root is never removed" "a repository or worktree root" "$o"
check "repo root kept" yes "$(exists "$FH/work/newrepo/.git")"
write_call "$REPO/.git/own-note.txt"
o="$(helper own-rm "$REPO/.git/own-note.txt")"
contains "nothing inside .git is removed" "inside a .git directory" "$o"
write_call "$REPO/tracked.txt"
git -C "$REPO" add tracked.txt; git -C "$REPO" commit -q -m t
o="$(helper own-rm "$REPO/tracked.txt")"
contains "a committed own file is refused" "tracked by git" "$o"
write_call "$REPO/cwdtest/sub/f.txt"
o="$(cd "$REPO/cwdtest/sub" && helper own-rm "$REPO/cwdtest")"
contains "the working directory's parent is refused" "the working directory or one of its parents" "$o"
UPK="$TMP/upkeep-paths.py"
cat > "$UPK" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_cleanup_lib as L
for p in sys.argv[2:]:
    print("%s -> %s" % (p, L.outside_refusal(p, "/nonexistent-cwd")))
EOF
o="$(python3 -I "$UPK" "$SCRIPT_DIR" /opt/acme/x /srv/a/b)"
contains "depth <= 3 outside the temp roots refused" "/opt/acme/x -> a top-level path" "$o"
contains "depth 3 refused" "/srv/a/b -> a top-level path" "$o"
# moves keep ownership (same file system: dev, inode and birth stay)
write_call "$REPO/demo.txt"
mv "$REPO/demo.txt" "$REPO/folder/demo.txt"
o="$(helper own-rm --dry-run "$REPO/folder/demo.txt")"
contains "a moved own file is found by its identity" "would-remove $REPO/folder/demo.txt" "$o"
check "a dry run does not write the ledger" 0 "$(grep -c "\"$REPO/folder/demo.txt\"" "$LEDGER_FILE")"
o="$(helper own-rm "$REPO/folder/demo.txt")"
contains "moved own file removed" "removed $REPO/folder/demo.txt" "$o"
check "its old entry left the ledger" 0 "$(grep -c "\"path\": \"$REPO/demo.txt\"" "$LEDGER_FILE")"
check "the foreign target dir stays" yes "$(exists "$REPO/folder")"
# a literal mv / git mv of the session moves the entry at once (survives the boyscout grace)
write_call "$REPO/mv-src/a.txt"
run_call "mv $REPO/mv-src $REPO/folder/"
contains "a literal mv moves the dir entry" "\"origin\": \"$REPO/mv-src\"" "$(grep "\"path\": \"$REPO/folder/mv-src\"" "$LEDGER_FILE")"
contains "its children follow" "\"origin\": \"$REPO/mv-src/a.txt\"" "$(grep "\"path\": \"$REPO/folder/mv-src/a.txt\"" "$LEDGER_FILE")"
write_call "$REPO/gmv.txt"
git -C "$REPO" add gmv.txt
( cd "$REPO" && N=$((N + 1)) && cj="$(cmdjson "git mv gmv.txt gmv2.txt")" && hook pre Bash "$cj" "$SA" "$REPO" && git mv gmv.txt gmv2.txt && hook post Bash "$cj" "$SA" "$REPO" )
contains "a relative git mv (no cd in the command) moves the entry" "\"origin\": \"$REPO/gmv.txt\"" "$(grep "\"path\": \"$REPO/gmv2.txt\"" "$LEDGER_FILE")"
git -C "$REPO" rm -q --cached gmv2.txt
o="$(CREDO_TEST_OV_EXTRA='{"stale_grace_s": 0, "boyscout_batch": 500}' helper own-rm /nonexistent/x)"
o="$(CREDO_TEST_OV_EXTRA='{"stale_grace_s": 0, "boyscout_batch": 500}' helper own-rm /nonexistent/x)"
o="$(helper own-rm "$REPO/folder/mv-src" "$REPO/gmv2.txt")"
contains "an mv-recorded dir stays own after boyscout passes" "removed $REPO/folder/mv-src" "$o"
contains "a git-mv-recorded file stays own" "removed $REPO/gmv2.txt" "$o"
write_call "$REPO/ren-a.txt"; mv "$REPO/ren-a.txt" "$REPO/ren-b.txt"
o="$(helper own-rm "$REPO/ren-b.txt")"
contains "renamed own file removed" "removed $REPO/ren-b.txt" "$o"
write_call "$REPO/d1/x/f.txt"
mv "$REPO/d1" "$REPO/moved/d1"
o="$(helper own-rm "$REPO/moved/d1")"
contains "moved own dir (children keep their identity) removed" "removed $REPO/moved/d1" "$o"
write_call "$REPO/o.txt"; mv "$REPO/o.txt" "$REPO/o2.txt"; echo foreign > "$REPO/o.txt"
o="$(helper own-rm "$REPO/o.txt" "$REPO/o2.txt")"
contains "old path recreated by another writer refused" "refused $REPO/o.txt" "$o"
contains "the moved own file still removed" "removed $REPO/o2.txt" "$o"
check "the recreated foreign file kept" yes "$(exists "$REPO/o.txt")"
mv "$REPO/foreign.txt" "$REPO/foreign2.txt"
o="$(helper own-rm "$REPO/foreign2.txt")"
contains "a foreign file moved by us stays foreign" "refused $REPO/foreign2.txt: not created by this session" "$o"
write_call "$REPO/hl.txt"; ln "$REPO/hl.txt" "$REPO/hl2.txt"
o="$(helper own-rm "$REPO/hl2.txt")"
contains "a hard link is no move" "refused $REPO/hl2.txt: not created by this session" "$o"
# Agents (#248, owner). The main agent removes its own material and that of its subagents, a
# subagent only what it created itself. The agent comes from the hook input, through a ticket.
agent_write() { # <agent id or ""> <file path> : a Write call of that agent
    N=$((N + 1))
    local hin aid=""
    [ -n "$1" ] && aid="\"agent_id\":\"$1\","
    hin="$(printf '{"session_id":"%s",%s"tool_name":"Write","tool_use_id":"tu%s","cwd":"%s","tool_input":{"file_path":"%s"}}' \
        "$SA" "$aid" "$N" "$R" "$2")"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre >/dev/null
    mkdir -p "$(dirname "$2")"; echo w > "$2"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post
    tx_write "$2"
}
agent_pre() { # <agent id or ""> <command> : the PreToolUse(Bash) hook of that agent (writes the ticket)
    N=$((N + 1))
    local aid=""
    [ -n "$1" ] && aid="\"agent_id\":\"$1\","
    printf '{"session_id":"%s",%s"tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":%s}' \
        "$SA" "$aid" "$N" "$R" "$(cmdjson "$2")" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre >/dev/null
}
agent_write agent-aa11 "$REPO/agents/a.txt"
agent_write agent-bb22 "$REPO/agents/b.txt"
agent_write "" "$REPO/agents/m.txt"
agent_write agent-aa11 "$REPO/agents/mixdir/a.txt"
agent_write agent-bb22 "$REPO/agents/mixdir/b.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": "agent-aa11"}' helper own-rm "$REPO/agents/b.txt" "$REPO/agents/m.txt" "$REPO/agents/mixdir")"
contains "a subagent may not remove a sibling's file" "refused $REPO/agents/b.txt: report only: created by another agent of this session (agent-bb22)" "$o"
contains "a subagent may not remove the main agent's file" "refused $REPO/agents/m.txt: report only: created by another agent of this session (the main agent)" "$o"
contains "a subagent may not remove a dir holding a sibling's file" "refused $REPO/agents/mixdir" "$o"
check "sibling's file kept" yes "$(exists "$REPO/agents/b.txt")"
o="$(CREDO_TEST_OV_EXTRA='{"caller": "agent-aa11"}' helper own-rm "$REPO/agents/a.txt" "$REPO/agents/mixdir/a.txt")"
contains "a subagent removes its own file" "removed $REPO/agents/a.txt" "$o"
contains "and its own file in a shared dir" "removed $REPO/agents/mixdir/a.txt" "$o"
o="$(CREDO_TEST_OV_EXTRA='{"caller": "agent-aa11"}' helper purge --dry-run)"
contains "a subagent's purge lists another agent's entries" "created by another agent of this session" "$o"
# the ticket, no override (the PreToolUse hook names the caller)
agent_write agent-aa11 "$REPO/agents/t1.txt"
agent_write "" "$REPO/agents/t2.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t1.txt")"
contains "no ticket: the caller is unknown, no ledger entry goes" "the calling agent is unknown" "$o"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' CLAUDE_AGENT_ID=agent-aa11 helper own-rm "$REPO/agents/t1.txt")"
contains "an env var names no caller" "the calling agent is unknown" "$o"
agent_pre agent-aa11 "python3 $HELPER own-rm $REPO/agents/t2.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t2.txt")"
contains "subagent ticket: the main agent's file refused" "created by another agent of this session (the main agent)" "$o"
agent_pre agent-aa11 "python3 $HELPER own-rm $REPO/agents/t2.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t1.txt")"
contains "a ticket for other arguments does not apply" "the calling agent is unknown" "$o"
agent_pre agent-aa11 "cd $REPO && python3 $HELPER own-rm $REPO/agents/t1.txt 2>&1 | tail -3"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t1.txt")"
contains "subagent ticket: its own file removed" "removed $REPO/agents/t1.txt" "$o"
agent_pre "" "python3 $HELPER own-rm $REPO/agents/t2.txt"
agent_pre agent-bb22 "python3 $HELPER own-rm $REPO/agents/t2.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t2.txt")"
contains "tickets of two agents for the same call: unknown caller" "the calling agent is unknown" "$o"
agent_pre "" "python3 $HELPER own-rm $REPO/agents/t2.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t2.txt")"
contains "main-agent ticket: the main agent's file removed" "removed $REPO/agents/t2.txt" "$o"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t2.txt")"
contains "a ticket is used once" "gone $REPO/agents/t2.txt" "$o"
# only an executed helper gets a ticket, and a ticket lives a few seconds (review#2)
agent_write "" "$REPO/agents/t3.txt"
agent_pre "" "echo python3 $HELPER own-rm $REPO/agents/t3.txt"
agent_pre "" "grep -n x $HELPER own-rm $REPO/agents/t3.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t3.txt")"
contains "the helper named by echo or grep gets no ticket" "the calling agent is unknown" "$o"
agent_pre "" "python3 $HELPER own-rm $REPO/agents/t3.txt"
sleep 1.3
o="$(CREDO_TEST_OV_EXTRA='{"caller": null, "ticket_ttl_s": 1}' helper own-rm "$REPO/agents/t3.txt")"
contains "an expired ticket names no caller" "the calling agent is unknown" "$o"
agent_pre agent-aa11 "\"\$CREDO_CLEANUP\" own-rm $REPO/agents/t3.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t3.txt")"
contains "the exported \$CREDO_CLEANUP form gets the caller's ticket" "created by another agent of this session (the main agent)" "$o"
agent_pre "" "python3 -I \${CREDO_CLEANUP} own-rm $REPO/agents/t3.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/t3.txt")"
contains "python3 \${CREDO_CLEANUP} by the main agent removes its file" "removed $REPO/agents/t3.txt" "$o"
agent_pre "" "python3 $HELPER own-rm $REPO/agents/b.txt"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$REPO/agents/b.txt")"
contains "main agent removes a subagent's file" "removed $REPO/agents/b.txt" "$o"
mkdir -p "$ST/shared-run"; echo s > "$ST/shared-run/f"
o="$(CREDO_TEST_OV_EXTRA='{"caller": null}' helper own-rm "$ST/shared-run")"
contains "the session TMPDIR stays open without a ticket (shared by design)" "removed $ST/shared-run" "$o"

# ledger upkeep: boyscout prunes dead entries in bounded batches; compaction keeps concurrent appends
UPL="$TMP/upkeep-ledger.py"
cat > "$UPL" <<'EOF'
import os, sys
sys.path.insert(0, sys.argv[1])
import credo_cleanup_lib as L
base = sys.argv[2]
L.OVERRIDES.update({"state": base + "/state-upk", "boyscout_batch": 2, "stale_grace_s": 0, "boyscout_interval_s": 0})
sid = "cccccccc-0000-4000-8000-000000000003"
os.makedirs(base + "/upk", exist_ok=True)
def rec(p):
    st = os.lstat(p)
    return L.make_record(p, st, "Write", "write", "write", None, None, L.birth_time(p))
files = []
for i in range(6):
    p = "%s/upk/f%d" % (base, i)
    open(p, "w").write("x")
    files.append(p)
L.OVERRIDES["boyscout_interval_s"] = 3600  # the appends below must not run a pass yet
L.append_ledger(sid, [rec(p) for p in files])
L.OVERRIDES["boyscout_interval_s"] = 0
os.unlink(files[1]); os.unlink(files[4])
import time; time.sleep(0.05)
os.unlink(files[5]); open(files[5], "w").write("other inode")
L.boyscout(sid)
stale = sum(1 for e in L.load_ledger(sid).values() if "stale_since" in e)
print("one-pass-bounded", stale <= 2)
passes = 0
while passes < 20 and any(p in L.load_ledger(sid) for p in (files[1], files[4], files[5])):
    L.boyscout(sid)
    passes += 1
left = sorted(L.load_ledger(sid))
print("dead-pruned", all(p not in left for p in (files[1], files[4], files[5])))
print("live-kept", all(p in left for p in (files[0], files[2], files[3])))
print("passes", passes)
def appender(n):
    for i in range(n):
        p = "%s/upk/c%d" % (base, i)
        open(p, "w").write("c")
        L.append_ledger(sid, [rec(p)])
L.OVERRIDES["stale_grace_s"] = 86400
pid = os.fork()
if pid == 0:
    try:
        appender(150)
    finally:
        os._exit(0)
k, done = 0, False
while not done or k < 5:
    L.rewrite_ledger(sid, lambda entries: True)
    L.boyscout(sid)
    k += 1
    if not done and os.waitpid(pid, os.WNOHANG)[0] == pid:
        done = True
have = L.load_ledger(sid)
print("concurrent-kept", all("%s/upk/c%d" % (base, i) in have for i in range(150)))
lines = open(L.ledger_path(sid)).read().splitlines()
print("one-line-per-entry", len(lines) == len(have))
EOF
o="$(python3 -I "$UPL" "$SCRIPT_DIR" "$TMP")"
contains "one boyscout pass checks a bounded batch (2 of 3 dead at most)" "one-pass-bounded True" "$o"
contains "manually deleted and replaced paths pruned" "dead-pruned True" "$o"
contains "live entries kept" "live-kept True" "$o"
contains "appends during compaction are never lost" "concurrent-kept True" "$o"
contains "the rewritten ledger holds one line per entry" "one-line-per-entry True" "$o"

# --- 3g. what well-known Bash commands create, anywhere (#252) ----------------------------------
# mkdir, git clone, curl/wget downloads, venvs, pip --target, huggingface-cli --local-dir, extracts
# and cmake -B: the topmost path that was missing before the call is recorded ("created"); an
# explicit own-rm removes it as a whole when nothing inside is older than its birth.
CW="$FH/work/cw252"; D="$FH/work/d252"
rm -f "$TMP/state/marks/dddddddd-0000-4000-8000-000000000004/"*  # the open mark the guard test above left
mkdir -p "$CW" "$D/existing-dir" "$DRV/c/Games/fa" "$TMP/precious252"
echo old > "$D/pre-existing.txt"; echo old2 > "$D/pre-existing2.txt"; echo keep > "$TMP/precious252/data"
SRC="$TMP/src252"; mkdir -p "$SRC"; git init -q -b main "$SRC"; echo s > "$SRC/s.txt"
git -C "$SRC" add s.txt; git -C "$SRC" commit -q -m s
echo payload > "$TMP/payload.bin"; head -c 2200000 /dev/zero > "$TMP/big252.bin"
mkdir -p "$TMP/arch/pkg"; echo a > "$TMP/arch/pkg/a.txt"; touch -d '3 days ago' "$TMP/arch/pkg/a.txt"
tar -C "$TMP/arch" -cf "$TMP/arch.tar" pkg
HAVE_ZIP=no; command -v zip >/dev/null 2>&1 && command -v unzip >/dev/null 2>&1 && HAVE_ZIP=yes
[ "$HAVE_ZIP" = yes ] && (cd "$TMP/arch" && zip -q -r "$TMP/arch.zip" pkg)
sleep 1.1
tx_bash_cwd() { # <command> <ok|error> <cwd> : a Bash tool_use (with the line's cwd) plus its tool_result
    TXN=$((TXN + 1))
    python3 -c '
import json, sys
cmd, how, n, cwd = sys.argv[1:5]
use = {"type": "assistant", "cwd": cwd, "message": {"content": [{"type": "tool_use", "id": "toolu_c" + n,
       "name": "Bash", "input": {"command": cmd}}]}}
res = {"type": "tool_result", "tool_use_id": "toolu_c" + n, "content": "ok"}
top = {"type": "user", "cwd": cwd, "message": {"content": [res]}, "toolUseResult": {"stdout": "", "stderr": ""}}
if how == "error":
    res["is_error"] = True
    top["toolUseResult"] = "Error: Exit code 1"
print(json.dumps(use, separators=(",", ":")))
print(json.dumps(top, separators=(",", ":")))
' "$1" "$2" "$TXN" "$3" >> "$TX"
}
create_call() { # <command the hooks see> <shell action> [cwd] [ok|error|none] [agent id]
    N=$((N + 1))
    local cwd="${3:-$CW}" aid="" hin
    [ -n "${5:-}" ] && aid="\"agent_id\":\"$5\","
    hin="$(printf '{"session_id":"%s",%s"tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":%s}' \
        "$SA" "$aid" "$N" "$cwd" "$(cmdjson "$1")")"
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre >/dev/null
    sleep 0.05
    (cd "$cwd" && bash -c "$2") >/dev/null 2>&1
    printf '%s' "$hin" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post >/dev/null
    [ "${4:-ok}" = none ] || tx_bash_cwd "$1" "${4:-ok}" "$cwd"
}
real_call() { create_call "$1" "$1" "${2:-$CW}" "${3:-ok}" "${4:-}"; }
rec_of() { grep "\"path\": \"$1\"" "$LEDGER_FILE" | head -1; }

# the parser: literal paths only, the topmost dir of each form
PT="$TMP/ct252.py"
cat > "$PT" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_write_targets as W
for c in sys.stdin.read().splitlines():
    print("%s => %s" % (c, W.creation_targets(c, "/w/cw")))
EOF
o="$(python3 -I "$PT" "$SCRIPT_DIR" <<'EOF'
mkdir -p /t/a/b
mkdir -m 700 rel
mkdir $V/x
cd /q && mkdir rel
mkdir ~/x
git clone --depth 1 -b main https://h.invalid/o/r /t/dir
git clone https://h.invalid/o/repo.git
git clone --bare https://h.invalid/o/r
curl -sSLo /t/m.gguf https://h.invalid/m
curl -O https://h.invalid/p/model.bin?x=1
curl -o - https://h.invalid/x
wget -P /t/dl https://h.invalid/x
python3 -m venv /t/venv
uv venv
pip install --target=/t/lib x
huggingface-cli download org/m --local-dir /t/models
tar -xzf a.tgz -C /t/x
tar -czf /t/out.tgz -C /t dir
unzip -q a.zip -d /t/u
7z x a.7z -o/t/s
cmake -S . -B /t/build
echo mkdir /t/no
EOF
)"
contains "parser: mkdir -p" "mkdir -p /t/a/b => [('/t/a/b', 'mkdir')]" "$o"
contains "parser: relative mkdir joins the cwd" "mkdir -m 700 rel => [('/w/cw/rel', 'mkdir')]" "$o"
contains "parser: a variable target never counts" 'mkdir $V/x => []' "$o"
contains "parser: relative after a literal cd joins the cd dir (#267)" "cd /q && mkdir rel => [('/q/rel', 'mkdir')]" "$o"
contains "parser: ~ never counts" "mkdir ~/x => []" "$o"
contains "parser: git clone with a dir" "/t/dir', 'clone')]" "$o"
contains "parser: git clone without a dir" "repo.git => [('/w/cw/repo', 'clone')]" "$o"
contains "parser: git clone --bare is not taken" "--bare https://h.invalid/o/r => []" "$o"
contains "parser: curl -o in a short cluster" "[('/t/m.gguf', 'download')]" "$o"
contains "parser: curl -O names the file after the URL" "[('/w/cw/model.bin', 'download')]" "$o"
contains "parser: curl -o - is stdout" "curl -o - https://h.invalid/x => []" "$o"
contains "parser: wget -P" "[('/t/dl', 'download')]" "$o"
contains "parser: python -m venv" "[('/t/venv', 'venv')]" "$o"
contains "parser: uv venv defaults to .venv" "uv venv => [('/w/cw/.venv', 'venv')]" "$o"
contains "parser: pip --target=" "[('/t/lib', 'pip')]" "$o"
contains "parser: huggingface-cli --local-dir" "[('/t/models', 'download')]" "$o"
contains "parser: tar -x -C" "[('/t/x', 'extract')]" "$o"
contains "parser: tar -c -C is no creation" "dir => []" "$o"
contains "parser: unzip -d" "[('/t/u', 'extract')]" "$o"
contains "parser: 7z x -o" "[('/t/s', 'extract')]" "$o"
contains "parser: cmake -B" "[('/t/build', 'build')]" "$o"
contains "parser: echo is no creation" "echo mkdir /t/no => []" "$o"
# a call names a complete set of targets only when every simple command in it is understood: a
# known creating / writing form with literal targets, or a utility that creates nothing
PK="$TMP/tk252.py"
cat > "$PK" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_write_targets as W
for c in sys.stdin.read().splitlines():
    print("%s => %s" % (c, W.fully_known(c, "/w/cw")))
EOF
o="$(python3 -I "$PK" "$SCRIPT_DIR" <<'EOF'
uv sync > /tmp/sync.log 2>&1
./fetch-models.sh | tee /tmp/fetch.log
mkdir -p /tmp/x && python download.py
bash -c 'mkdir /data/models' > /tmp/o.log
nohup ./dl.sh > /tmp/dl.log &
make -C /data/x > /tmp/l
echo $(./gen.sh) > /tmp/g
echo hi > rel.log
mkdir $V
cp -t /t a b
sed -i s/a/b/ /t/f
mkdir -p /t/a && curl -sSLo /t/a/m.bin https://h.invalid/m
echo start > /tmp/run.log && ls -la | grep x 2>/dev/null
git clone -q https://h.invalid/o/r /t/r && cp /t/r/a /t/b
cat /t/f | wc -l > /tmp/n
test -d /t && true
echo `./gen.sh` > /tmp/g
echo ${X:=$(./gen.sh)} > /tmp/g
env -S './dl.sh' > /tmp/s
env -C /data mkdir z
sudo -D /data mkdir z
sudo -s
cmake -B /t/build -S /src
pip install --target /t/pt pkg
curl -o /t/c1 -D /t/hdr https://h.invalid/f
curl -o /t/c2 -O https://h.invalid/f
wget -O /t/w1 -o /t/w.log https://h.invalid/f
tar -xf /t/a.tar -C /t/x --to-command=./x.sh
tar -xPf /t/a.tar -C /t/x
git clone -c core.hooksPath=/h https://h.invalid/o/r /t/r2
tar -xf /t/a.tar -C /t/x
env -i FOO=1 cat /t/f > /tmp/e
EOF
)"
contains "complete: backticks are not" "echo \`./gen.sh\` > /tmp/g => False" "$o"
contains "complete: a substitution inside \${...} is not" "echo \${X:=\$(./gen.sh)} > /tmp/g => False" "$o"
contains "complete: env -S is not" "env -S './dl.sh' > /tmp/s => False" "$o"
contains "complete: env -C is not" "env -C /data mkdir z => False" "$o"
contains "complete: sudo -D is not" "sudo -D /data mkdir z => False" "$o"
contains "complete: a bare sudo -s is not" "sudo -s => False" "$o"
contains "complete: cmake configure is not" "cmake -B /t/build -S /src => False" "$o"
contains "complete: pip install is not" "pip install --target /t/pt pkg => False" "$o"
contains "complete: curl -D is not" "-D /t/hdr https://h.invalid/f => False" "$o"
contains "complete: curl -o plus -O is not" "-O https://h.invalid/f => False" "$o"
contains "complete: wget -o is not" "-o /t/w.log https://h.invalid/f => False" "$o"
contains "complete: tar --to-command is not" "--to-command=./x.sh => False" "$o"
contains "complete: tar -P is not" "tar -xPf /t/a.tar -C /t/x => False" "$o"
contains "complete: git clone -c is not" "/t/r2 => False" "$o"
contains "complete: plain tar -C" "tar -xf /t/a.tar -C /t/x => True" "$o"
contains "complete: env -i with an assignment" "env -i FOO=1 cat /t/f > /tmp/e => True" "$o"
o2="$(python3 -I - "$SCRIPT_DIR" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_write_targets as W
print(W.fully_known("cat > /tmp/h <<X252\n$(mkdir /data/h)\nX252", "/w"),
      W.fully_known("cat > /tmp/h <<X252\nplain\nX252", "/w"),
      W.has_cd("env -C /data mkdir z"), W.cd_dirs("env -C /data mkdir z", "/w"),
      W.creation_targets("env -C /data mkdir z", "/w/cw"))
EOF
)"
check "heredoc with a substitution not complete, plain one complete; env -C counts as a cd" "False True True None []" "$o2"
contains "complete: a redirected unknown program is not" "uv sync > /tmp/sync.log 2>&1 => False" "$o"
contains "complete: a script piped into tee is not" "./fetch-models.sh | tee /tmp/fetch.log => False" "$o"
contains "complete: mkdir plus a python script is not" "python download.py => False" "$o"
contains "complete: bash -c with a redirect is not" "> /tmp/o.log => False" "$o"
contains "complete: nohup script is not" "nohup ./dl.sh > /tmp/dl.log & => False" "$o"
contains "complete: make is not" "make -C /data/x > /tmp/l => False" "$o"
contains "complete: a command substitution running a script is not" "echo \$(./gen.sh) > /tmp/g => False" "$o"
contains "complete: a relative redirect target is not" "echo hi > rel.log => False" "$o"
contains "complete: a variable creation target is not" "mkdir \$V => False" "$o"
contains "complete: cp -t is not" "cp -t /t a b => False" "$o"
contains "complete: sed is not" "sed -i s/a/b/ /t/f => False" "$o"
contains "complete: mkdir plus curl -o" "https://h.invalid/m => True" "$o"
contains "complete: echo, ls, grep" "grep x 2>/dev/null => True" "$o"
contains "complete: git clone plus cp" "cp /t/r/a /t/b => True" "$o"
contains "complete: cat, wc" "wc -l > /tmp/n => True" "$o"
contains "complete: test, true" "test -d /t && true => True" "$o"

# mkdir: the topmost new dir is recorded; everything later created inside goes with it
real_call "mkdir -p $D/models/llama/bin"
contains "mkdir -p records the topmost new dir" '"created_by": "mkdir"' "$(rec_of "$D/models")"
contains "with created evidence" '"evidence": "created"' "$(rec_of "$D/models")"
check "the deeper dirs are not separate entries" 0 "$(grep -c "\"path\": \"$D/models/llama\"" "$LEDGER_FILE")"
python3 -c 'import os,sys; os.makedirs(sys.argv[1] + "/llama/build/x"); open(sys.argv[1] + "/llama/build/x/m.gguf", "w").write("1")' "$D/models"
o="$(helper own-rm "$D/models")"
contains "a mkdir-created dir goes as a whole (python output inside included)" "removed $D/models" "$o"
check "the sibling owner file kept" yes "$(exists "$D/pre-existing.txt")"
check "the removed dir left the ledger" 0 "$(grep -c "\"path\": \"$D/models\"" "$LEDGER_FILE")"
# pre-existing target: only the new part is recorded
real_call "mkdir -p $D/existing-dir/sub"
check "an existing dir is never recorded" 0 "$(grep -c "\"path\": \"$D/existing-dir\"" "$LEDGER_FILE")"
contains "its new subdir is" '"evidence": "created"' "$(rec_of "$D/existing-dir/sub")"
o="$(helper own-rm "$D/existing-dir")"
contains "the pre-existing dir is refused" "refused $D/existing-dir: not created by this session" "$o"
# foreign file moved into a created dir: the whole tree stays
real_call "mkdir $D/mixed252"
mv "$D/pre-existing2.txt" "$D/mixed252/"
o="$(helper own-rm "$D/mixed252")"
contains "a pre-existing file moved in refuses the tree" "older than the created directory" "$o"
check "the moved-in file kept" yes "$(exists "$D/mixed252/pre-existing2.txt")"
# variable target, relative after cd: not recorded; relative without cd: recorded
create_call "X=$D/var252; mkdir \$X" "X=$D/var252; mkdir \$X"
check "a variable target is not recorded" 0 "$(grep -c "var252" "$LEDGER_FILE")"
real_call "cd $D || mkdir rel252"
check "relative after cd || is not recorded (#267)" 0 "$(grep -c "rel252" "$LEDGER_FILE")"
real_call "mkdir rel253"
o="$(helper own-rm "$CW/rel253")"
contains "relative mkdir (no cd) removed" "removed $CW/rel253" "$o"
# #267: relative creation targets follow literal cd steps of a plain top-level &&/;/newline chain
o="$(python3 -I "$PT" "$SCRIPT_DIR" <<'EOF'
cd /q && mkdir -p .pr-review/42 && echo x
cd /q && cd sub && mkdir x267
cd /q; mkdir semi267
mkdir pre267 && cd /q && mkdir post267
cd /q && mkdir x267 || true
cd $D && mkdir var267
cd /q || mkdir or267
(cd /q && mkdir sub267)
{ cd /q; } && mkdir brace267
if cd /q; then mkdir if267; fi
echo $(cd /q) && mkdir subst267
cd /q && echo $(mkdir inner267)
cd - && mkdir dash267
pushd /q && mkdir push267
cd /q | cat; mkdir pipe267
cd ~/q && mkdir tilde267
cd && mkdir bare267
cd -P /q && mkdir phys267
X=1 cd /q && mkdir assign267
cd /q && mkdir ../up267
test -d /q && cd /q; mkdir cond267
cd /q && cd sub; mkdir cond268
EOF
)"
contains "cd chain: relative nested path joins the cd dir" "=> [('/q/.pr-review/42', 'mkdir')]" "$o"
contains "cd chain: cd then a relative cd" "cd /q && cd sub && mkdir x267 => [('/q/sub/x267', 'mkdir')]" "$o"
contains "cd chain: ; counts as a chain step" "cd /q; mkdir semi267 => [('/q/semi267', 'mkdir')]" "$o"
contains "cd chain: before and after the cd" "=> [('/q/post267', 'mkdir'), ('/w/cw/pre267', 'mkdir')]" "$o"
contains "cd chain: a || after the mkdir does not matter" "cd /q && mkdir x267 || true => [('/q/x267', 'mkdir')]" "$o"
for c in 'cd $D && mkdir var267' 'cd /q || mkdir or267' '(cd /q && mkdir sub267)' '{ cd /q; } && mkdir brace267' \
    'if cd /q; then mkdir if267; fi' 'echo $(cd /q) && mkdir subst267' 'cd /q && echo $(mkdir inner267)' \
    'cd - && mkdir dash267' 'pushd /q && mkdir push267' 'cd /q | cat; mkdir pipe267' 'cd ~/q && mkdir tilde267' \
    'cd && mkdir bare267' 'cd -P /q && mkdir phys267' 'X=1 cd /q && mkdir assign267' 'cd /q && mkdir ../up267' \
    'test -d /q && cd /q; mkdir cond267' 'cd /q && cd sub; mkdir cond268'; do
    contains "cd chain: not followed: $c" "$c => []" "$o"
done
o="$(python3 -I - "$SCRIPT_DIR" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_write_targets as W
print(W.literal_moves("cd /q && mv a.txt b.txt", "/w"), W.literal_moves("cd $Q && mv a.txt b.txt", "/w"))
EOF
)"
check "cd chain: a relative mv follows the cd, a variable cd does not" "[(['/q/a.txt'], '/q/b.txt', None)] []" "$o"
# the peer case: cd <repo> && mkdir -p <relative> && a relative write; content moved out later
mkdir -p "$D/sub267"
real_call "cd $D && mkdir -p .pr-review/42 && echo diff > .pr-review/42/diff.txt"
contains "mkdir after a literal cd is recorded (#267)" '"created_by": "mkdir"' "$(rec_of "$D/.pr-review")"
mv "$D/.pr-review/42/diff.txt" "$D/kept267.txt"
o="$(helper own-rm "$D/.pr-review")"
contains "the emptied dir goes by own-rm without asking" "removed $D/.pr-review" "$o"
check "the moved-out content kept" yes "$(exists "$D/kept267.txt")"
real_call "cd $D && cd sub267 && mkdir inner267"
contains "cd then cd: recorded in the second dir" '"created_by": "mkdir"' "$(rec_of "$D/sub267/inner267")"
create_call "X=$D; cd \$X && mkdir varcd267" "X=$D; cd \$X && mkdir varcd267"
check "a variable cd is not followed" 0 "$(grep -c "varcd267" "$LEDGER_FILE")"
real_call "(cd $D && mkdir subsh267)"
check "a cd in a subshell is not followed" 0 "$(grep -c "subsh267" "$LEDGER_FILE")"
real_call "cd $D/nope267 2>/dev/null || mkdir orcd267"
check "cd || mkdir is not followed (created in the cwd, not recorded)" "yes 0" "$(exists "$CW/orcd267") $(grep -c "orcd267" "$LEDGER_FILE")"
o="$(helper own-rm "$CW/orcd267")"
contains "the refusal names the reason class (#267)" "a command credo cannot follow" "$o"
contains "the refusal says rm/rmdir is no fallback (#267)" "not rm/rmdir" "$o"
check "the unproven dir kept" yes "$(exists "$CW/orcd267")"
# git clone: the clone (with its .git) is own; a repo the session only init-ed is not
real_call "git clone -q file://$SRC $D/clone252"
contains "git clone recorded with its clone root" "\"clones\": [\"$D/clone252\"]" "$(rec_of "$D/clone252")"
o="$(helper own-rm "$D/clone252")"
contains "an own git clone goes with its .git" "removed $D/clone252" "$o"
check "the clone source untouched" yes "$(exists "$SRC/.git")"
real_call "git clone -q file://$SRC"
o="$(helper own-rm "$CW/src252")"
contains "a clone into the cwd (dir from the URL) removed" "removed $CW/src252" "$o"
# a local-path clone hard-links the source's objects (old births): refused, the source keeps them
real_call "git clone -q $SRC $D/clone-hl"
o="$(helper own-rm "$D/clone-hl")"
contains "a hard-linking local clone refused" "older than the created directory" "$o"
real_call "mkdir $D/notclone && git init -q $D/notclone/r"
o="$(helper own-rm "$D/notclone")"
contains "a repository the session did not clone refuses the dir" "a repository this session did not clone" "$o"
check "that repository kept" yes "$(exists "$D/notclone/r/.git")"
real_call "git clone -q $SRC $D/clone-wt"
git -C "$D/clone-wt" worktree add -q "$D/clone-wt-linked" 2>/dev/null
o="$(helper own-rm "$D/clone-wt")"
contains "a clone with linked worktrees refused" "with linked worktrees" "$o"
# a clone with local work (changed / untracked files, commits no remote has) is no longer only a download
real_call "git clone -q file://$SRC $D/clone-dirty"
echo work > "$D/clone-dirty/notes.txt"
o="$(helper own-rm "$D/clone-dirty")"
contains "a clone with an untracked file refused" "is a clone with local changes (git status lists 1 path(s))" "$o"
check "  the dirty clone kept" yes "$(exists "$D/clone-dirty/notes.txt")"
real_call "git clone -q file://$SRC $D/clone-ahead"
git -C "$D/clone-ahead" commit -q --allow-empty -m local
o="$(helper own-rm "$D/clone-ahead")"
contains "a clone with an unpushed commit refused" "is a clone with 1 local commit(s) that no remote has" "$o"
check "  the clone with the commit kept" yes "$(exists "$D/clone-ahead/.git")"
real_call "git clone -q file://$SRC $D/clone-stash"
echo stash >> "$D/clone-stash/$(ls "$D/clone-stash" | head -n 1)"
git -C "$D/clone-stash" -c user.name=t -c user.email=t@t.invalid stash -q
o="$(helper own-rm "$D/clone-stash")"
contains "a clone with a stash refused" "local commit(s) that no remote has" "$o"
check "  the clone with the stash kept" yes "$(exists "$D/clone-stash/.git")"
real_call "git clone -q file://$SRC $D/clone-detached"
git -C "$D/clone-detached" checkout -q --detach
git -C "$D/clone-detached" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m detached
o="$(helper own-rm "$D/clone-detached")"
contains "a clone with a commit on a detached HEAD refused" "local commit(s) that no remote has" "$o"
SUPER="$TMP/super252"; git init -q -b main "$SUPER"
git -C "$SUPER" -c protocol.file.allow=always submodule add -q "file://$SRC" sub >/dev/null 2>&1
git -C "$SUPER" commit -q -m super
create_call "git clone -q --recursive file://$SUPER $D/rec252" \
    "git -c protocol.file.allow=always clone -q --recursive file://$SUPER $D/rec252"
o="$(helper own-rm "$D/rec252")"
contains "a recursive clone is refused as a submodule, not as a worktree" "rec252/sub is a git submodule" "$o"
# downloads (curl reads file:// here, nothing goes to the network)
real_call "curl -s -o $D/dl252.bin file://$TMP/payload.bin"
contains "curl -o recorded" '"created_by": "download"' "$(rec_of "$D/dl252.bin")"
real_call "curl -s -O file://$TMP/payload.bin"
o="$(helper own-rm "$D/dl252.bin" "$CW/payload.bin")"
contains "curl -o download removed" "removed $D/dl252.bin" "$o"
contains "curl -O download (cwd + URL name) removed" "removed $CW/payload.bin" "$o"
check "the download source untouched" yes "$(exists "$TMP/payload.bin")"
# extracted archives keep their old modification times: still own
real_call "mkdir -p $D/ex252 && tar -xf $TMP/arch.tar -C $D/ex252"
o="$(helper own-rm "$D/ex252")"
contains "an extracted archive (old mtimes inside) removed" "removed $D/ex252" "$o"
if [ "$HAVE_ZIP" = yes ]; then
    real_call "unzip -q $TMP/arch.zip -d $D/uz252"
    o="$(helper own-rm "$D/uz252")"
    contains "unzip -d dir removed" "removed $D/uz252" "$o"
fi
real_call "python3 -m venv --without-pip $D/venv252"
o="$(helper own-rm "$D/venv252")"
contains "a python venv removed" "removed $D/venv252" "$o"
# the other forms, with a stand-in action (no network, no extra tools needed)
create_call "wget -q -O $D/w252.bin https://example.invalid/w.bin" "echo w > $D/w252.bin"
create_call "wget -q -P $D/wdl252 https://example.invalid/x.bin" "mkdir $D/wdl252 && echo x > $D/wdl252/x.bin"
create_call "uv venv" "mkdir -p .venv/bin && echo v > .venv/pyvenv.cfg"
create_call "pip install --target $D/lib252 acme-pkg" "mkdir -p $D/lib252/acme && echo p > $D/lib252/acme/__init__.py"
create_call "huggingface-cli download acme/tiny-model --local-dir $D/hf252" "mkdir -p $D/hf252 && echo g > $D/hf252/m.gguf"
create_call "cmake -S . -B $D/build252" "mkdir -p $D/build252/CMakeFiles"
create_call "7z x a.7z -o$D/7z252" "mkdir -p $D/7z252 && echo z > $D/7z252/z.txt"
contains "uv venv recorded as venv" '"created_by": "venv"' "$(rec_of "$CW/.venv")"
contains "pip --target recorded" '"created_by": "pip"' "$(rec_of "$D/lib252")"
contains "cmake -B recorded as build" '"created_by": "build"' "$(rec_of "$D/build252")"
o="$(helper own-rm "$D/w252.bin" "$D/wdl252" "$CW/.venv" "$D/lib252" "$D/hf252" "$D/build252" "$D/7z252")"
check "wget -O, wget -P, uv venv, pip --target, hf, cmake -B, 7z x: all removed" 7 "$(printf '%s\n' "$o" | grep -c '^removed ')"
# a path inside a created dir goes on its own; a symlink inside is unlinked, its target stays
real_call "mkdir -p $D/big252/a"
echo m > "$D/big252/a/m.gguf"
o="$(helper own-rm "$D/big252/a/m.gguf")"
contains "a file inside a created dir removed on its own" "removed $D/big252/a/m.gguf" "$o"
check "the created dir itself stays" yes "$(exists "$D/big252/a")"
real_call "mkdir $D/link252"
ln -s "$TMP/precious252" "$D/link252/l"
o="$(helper own-rm "$D/link252")"
contains "a created dir with a symlink inside removed" "removed $D/link252" "$o"
check "the symlink target kept" yes "$(exists "$TMP/precious252/data")"
# ambiguity: another credo session had a tool call open at the birth
SBM="$TMP/state/marks/eeeeeeee-0000-4000-8000-000000000005"
mkdir -p "$SBM"
python3 -c 'import sys, time; open(sys.argv[1] + "/%.6f_tuC" % time.time(), "w").write("{}")' "$SBM"
real_call "mkdir $D/amb252"
rm -f "$SBM"/*_tuC
contains "a creation while another session had a call open is ambiguous" '"ambiguous"' "$(rec_of "$D/amb252")"
o="$(helper own-rm "$D/amb252")"
contains "an ambiguous creation is report-only" "created while another credo session had a tool call open" "$o"
check "the ambiguous dir kept" yes "$(exists "$D/amb252")"
# only a parallel call that could have made the SAME path counts (its pre mark names the path, an
# ancestor or a descendant; or it named nothing and runs in the same cwd tree; or it is unknown)
SBP="bbbbbbbb-0000-4000-8000-0000000000aa"
OTHER_TREE="$TMP/other-tree"; mkdir -p "$OTHER_TREE"
other_pre() { # <tool use id> <cwd> <command> : the PreToolUse hook of another session (its call stays open)
    printf '{"session_id":"%s","tool_name":"Bash","tool_use_id":"%s","cwd":"%s","tool_input":%s}' \
        "$SBP" "$1" "$2" "$(cmdjson "$3")" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre >/dev/null
}
other_post() { # <tool use id> <cwd> <command>
    printf '{"session_id":"%s","tool_name":"Bash","tool_use_id":"%s","cwd":"%s","tool_input":%s}' \
        "$SBP" "$1" "$2" "$(cmdjson "$3")" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post >/dev/null
}
other_pre tuP1 "$OTHER_TREE" "mkdir -p $OTHER_TREE/build && curl -o $OTHER_TREE/m.bin https://example.invalid/m"
contains "the other session's mark names its targets" "$OTHER_TREE/m.bin" "$(cat "$TMP/state/marks/$SBP/"*_tuP1)"
real_call "mkdir $D/par252a"
check "a parallel unrelated session: recorded as ours" 0 "$(rec_of "$D/par252a" | grep -c ambiguous)"
o="$(helper own-rm "$D/par252a")"
contains "and removable" "removed $D/par252a" "$o"
other_pre tuP2 "$OTHER_TREE" "wget -q -P $D/par252b/dl https://example.invalid/x"
real_call "mkdir $D/par252b"
contains "a parallel session naming a path below it: ambiguous" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/par252b")"
other_pre tuP3 "$OTHER_TREE" "git clone -q https://example.invalid/r $D/par252c"
real_call "mkdir $D/par252c"
contains "a parallel session naming the same path: ambiguous" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/par252c")"
other_pre tuP4 "$D" "./fetch-models.sh"
real_call "mkdir $D/par252d"
contains "an unparsed parallel command in the same tree: ambiguous" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/par252d")"
other_post tuP4 "$D" "./fetch-models.sh"
other_pre tuP5 "$OTHER_TREE" "cd $D && mkdir -p x && ./fetch.sh"
real_call "mkdir $D/par252e"
contains "a command with cd (it may work anywhere): ambiguous (fail-safe)" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/par252e")"
other_post tuP5 "$OTHER_TREE" "cd $D && mkdir -p x && ./fetch.sh"
other_pre tuP7 "$OTHER_TREE" "cd $OTHER_TREE/sub && ./fetch.sh"
real_call "mkdir $D/par252j"
check "a command with a literal cd into another tree: recorded as ours" 0 "$(rec_of "$D/par252j" | grep -c ambiguous)"
contains "  (that record exists)" "\"evidence\": \"created\"" "$(rec_of "$D/par252j")"
other_post tuP7 "$OTHER_TREE" "true"
other_pre tuP8 "$OTHER_TREE" "cd \$WORKDIR && ./fetch.sh"
real_call "mkdir $D/par252k"
contains "a command with cd into a variable: ambiguous (fail-safe)" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/par252k")"
other_post tuP8 "$OTHER_TREE" "true"
other_pre tuP6 "$OTHER_TREE" "./fetch.sh"
real_call "mkdir $D/par252f"
check "an unparsed command in another tree: recorded as ours" 0 "$(rec_of "$D/par252f" | grep -c ambiguous)"
contains "  (that record exists)" "\"evidence\": \"created\"" "$(rec_of "$D/par252f")"
other_post tuP6 "$OTHER_TREE" "./fetch.sh"
# a literal log target does not make a call complete when it also runs a program we cannot see into
pn=0
for oc in "uv sync > $OTHER_TREE/sync.log 2>&1" "./fetch-models.sh | tee $OTHER_TREE/fetch.log" \
          "bash -c 'mkdir -p models' > $OTHER_TREE/o.log" "echo x > rel.log"; do
    pn=$((pn + 1))
    other_pre "tuR$pn" "$D" "$oc"
    real_call "mkdir $D/red252$pn"
    contains "a redirected unknown program in the same tree is ambiguous: $oc" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/red252$pn")"
    other_post "tuR$pn" "$D" "$oc"
done
other_pre tuR9 "$D" "echo start > $OTHER_TREE/run.log && ls -la | grep x"
real_call "mkdir $D/red252ok"
check "a call of known non-creating utilities in the same tree: recorded as ours" 0 "$(rec_of "$D/red252ok" | grep -c ambiguous)"
contains "  (that record exists)" "\"evidence\": \"created\"" "$(rec_of "$D/red252ok")"
other_post tuR9 "$D" "true"
for id in tuP1 tuP2 tuP3; do other_post "$id" "$OTHER_TREE" "true"; done
# closed windows: the info line counts like an open mark; a window without info (an older credo) is unknown
N=$((N + 1)); cj="$(cmdjson "mkdir $D/par252g")"
hook pre Bash "$cj"; sleep 0.05; mkdir "$D/par252g"; sleep 0.05
python3 -c '
import json, sys, time, urllib.parse
st, path, other = sys.argv[1:4]
t = time.time()
info = urllib.parse.quote(json.dumps({"c": "/elsewhere", "t": [path + "/deeper"], "k": True}, separators=(",", ":")), safe="")
open(st + "/windows.log", "a").write("%s %.6f %.6f\n" % (other, t - 5, t))
open(st + "/windows-info.log", "a").write("%s %.6f %.6f %s\n" % (other, t - 5, t, info))
' "$TMP/state" "$D/par252g" "$SBP"
hook post Bash "$cj"; tx_bash_cwd "mkdir $D/par252g" ok "$R"
contains "a closed window naming a descendant: ambiguous" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$D/par252g")"
N=$((N + 1)); cj="$(cmdjson "mkdir $D/par252h")"
hook pre Bash "$cj"; sleep 0.05; mkdir "$D/par252h"; sleep 0.05
python3 -c '
import sys, time
t = time.time()
open(sys.argv[1] + "/windows.log", "a").write("cccccccc-0000-4000-8000-0000000000ab %.6f %.6f\n" % (t - 5, t))
' "$TMP/state"
hook post Bash "$cj"
contains "a closed window without info (older credo): ambiguous (fail-safe)" "cccccccc-0000-4000-8000-0000000000ab" "$(rec_of "$D/par252h")"
N=$((N + 1)); cj="$(cmdjson "mkdir $D/par252i")"
hook pre Bash "$cj"; sleep 0.05; mkdir "$D/par252i"; sleep 0.05
python3 -c '
import json, sys, time, urllib.parse
t = time.time()
info = urllib.parse.quote(json.dumps({"c": "/elsewhere", "t": ["/elsewhere/out"], "k": True}, separators=(",", ":")), safe="")
open(sys.argv[1] + "/windows.log", "a").write("cccccccc-0000-4000-8000-0000000000ac %.6f %.6f\n" % (t - 5, t))
open(sys.argv[1] + "/windows-info.log", "a").write("cccccccc-0000-4000-8000-0000000000ac %.6f %.6f %s\n" % (t - 5, t, info))
' "$TMP/state"
hook post Bash "$cj"
check "a closed unrelated window: recorded as ours" 0 "$(rec_of "$D/par252i" | grep -c ambiguous)"
contains "  (that record exists)" "\"evidence\": \"created\"" "$(rec_of "$D/par252i")"
# the transcript must hold the successful call
real_call "mkdir $D/notx252" "$CW" none
real_call "mkdir $D/err252" "$CW" error
o="$(helper own-rm "$D/notx252" "$D/err252")"
contains "no transcript call: report only" "refused $D/notx252: report only: no successful Bash call creating" "$o"
contains "a failed call: report only" "refused $D/err252: report only: no successful Bash call creating" "$o"
# fresh change (2 minutes) and agents
real_call "mkdir $D/fresh252"
o="$(CREDO_TEST_OV_EXTRA='{"explicit_idle_s": 120}' helper own-rm "$D/fresh252")"
contains "a fresh created dir waits 2 minutes" "changed in the last 120s" "$o"
real_call "mkdir $D/sub252" "$CW" ok agent-aa11
contains "a subagent's creation carries its agent id" '"agent_id": "agent-aa11"' "$(rec_of "$D/sub252")"
o="$(CREDO_TEST_OV_EXTRA='{"caller": "agent-bb22"}' helper own-rm "$D/sub252")"
contains "a sibling subagent may not remove it" "created by another agent of this session (agent-aa11)" "$o"
o="$(CREDO_TEST_OV_EXTRA='{"caller": "agent-aa11"}' helper own-rm "$D/sub252")"
contains "the creating subagent removes it" "removed $D/sub252" "$o"
# report: sizes, created_by, the leftover line
real_call "mkdir $D/rep252"
o="$(helper report)"
contains "report shows created_by" "present $D/rep252 type=dir evidence=created kind=created size=" "$o"
contains "report sums own leftovers outside the temp dirs" "own path(s) outside the temp dirs" "$o"
# Windows drive through drvfs (no birth time): a downloaded file goes, a directory stays
export CREDO_TEST_OV_EXTRA="{\"drvfs_root\": \"$DRV\", \"wsl\": true, \"no_btime\": true}"
real_call "curl -s -o $DRV/c/Games/fa/model.gguf file://$TMP/payload.bin"
contains "drvfs download recorded without birth time" '"btime": null' "$(rec_of "$DRV/c/Games/fa/model.gguf")"
check "drvfs: a downloaded file records the window as well" 1 "$(rec_of "$DRV/c/Games/fa/model.gguf" | grep -c '"call": \[')"
real_call "mkdir $DRV/c/Games/fa/llama"
o="$(helper own-rm "$DRV/c/Games/fa/model.gguf" "$DRV/c/Games/fa/llama")"
contains "drvfs: a downloaded file removed (per-file fallback)" "removed $DRV/c/Games/fa/model.gguf" "$o"
contains "drvfs: a created dir without the Windows side stays report-only (#257)" \
    "refused $DRV/c/Games/fa/llama: report only: the NTFS creation times could not be read" "$o"
check "  (the dir kept)" yes "$(exists "$DRV/c/Games/fa/llama")"
contains "drvfs: a created dir records the creating call's window (#257)" '"call": [' "$(rec_of "$DRV/c/Games/fa/llama")"
echo owner > "$DRV/c/Games/fa/owner.gguf"
o="$(helper own-rm "$DRV/c/Games/fa/owner.gguf")"
contains "drvfs: a file no call created refused" "refused $DRV/c/Games/fa/owner.gguf" "$o"
# #257: a directory tree on a Windows drive, proven by NTFS creation times read on the Windows
# side. The one PowerShell call is stubbed (win_times): real statx birth times of the fixture
# stand in for the creation times, with switches for older entries, reparse points, hidden
# entries, clock skew and an unreachable Windows side.
G7="$DRV/c/Games/g257"; mkdir -p "$G7"; echo pre > "$G7/pre-existing.bin"; sleep 1.1
DRVOV="\"drvfs_root\": \"$DRV\", \"wsl\": true, \"no_btime\": true"
wt() { export CREDO_TEST_OV_EXTRA="{$DRVOV, \"win_times\": $1}"; }
wt '{"mode": "ok"}'
real_call "mkdir -p $G7/m1/sub && echo w > $G7/m1/sub/w.bin && echo v > $G7/m1/v.txt"
contains "  m1 recorded with its call window" '"call": [' "$(rec_of "$G7/m1")"
o="$(helper own-rm --dry-run "$G7/m1")"
contains "proven drvfs tree: would be removed" "would-remove $G7/m1" "$o"
o="$(helper own-rm "$G7/m1")"
contains "proven drvfs tree removed through drvfs" "removed $G7/m1" "$o"
check "  (gone)" no "$(exists "$G7/m1")"
o="$(helper report)"
check "  (its ledger entry dropped)" 0 "$(echo "$o" | grep -c " $G7/m1 ")"
# an archive extracted on the Windows drive keeps old modification times: creation times decide
real_call "mkdir $G7/ex && tar -x -C $G7/ex -f $TMP/arch.tar"
o="$(helper own-rm "$G7/ex")"
contains "extracted tree with old mtimes removed (creation times are the extraction time)" "removed $G7/ex" "$o"
# a path inside the created directory goes on its own
real_call "mkdir -p $G7/m2/keep $G7/m2/part && echo p > $G7/m2/part/p.bin"
o="$(helper own-rm "$G7/m2/part")"
contains "a dir inside a proven drvfs tree removed" "removed $G7/m2/part" "$o"
check "  (the rest stays)" yes "$(exists "$G7/m2/keep")"
o="$(helper own-rm "$G7/m2")"
contains "  and then the created dir itself" "removed $G7/m2" "$o"
# foreign: one entry older (Windows side), a pre-existing file moved in (real birth older)
real_call "mkdir -p $G7/m3/a && echo a > $G7/m3/a/f.bin"
wt "{\"mode\": \"ok\", \"older\": [\"$G7/m3/a/f.bin\"]}"
o="$(helper own-rm "$G7/m3")"
contains "an entry with an older NTFS creation time refuses the tree" "refused $G7/m3: $G7/m3/a/f.bin: older than the created directory" "$o"
check "  (nothing deleted)" yes "$(exists "$G7/m3/a/f.bin")"
wt '{"mode": "ok"}'
mv "$G7/pre-existing.bin" "$G7/m3/a/moved.bin"
o="$(helper own-rm "$G7/m3")"
contains "a pre-existing file moved in refuses the tree" "$G7/m3/a/moved.bin: older than the created directory" "$o"
check "  (the moved-in file kept)" yes "$(exists "$G7/m3/a/moved.bin")"
# reparse points: a junction (stubbed) refuses; symlinks WSL made (an LX symlink without the
# directory flag, an NT symlink to a file or a directory) go as links, their targets stay
real_call "mkdir -p $G7/m4/j && echo j > $G7/m4/j/x"
wt "{\"mode\": \"ok\", \"reparse\": [\"$G7/m4/j\"]}"
o="$(helper own-rm "$G7/m4")"
contains "a junction refuses the tree" "refused $G7/m4: $G7/m4/j is a junction or mount point on the Windows side" "$o"
check "  (nothing deleted)" yes "$(exists "$G7/m4/j/x")"
wt '{"mode": "ok"}'
mkdir -p "$TMP/out257/d"; echo keep > "$TMP/out257/f.txt"; echo keep > "$TMP/out257/d/x"
real_call "mkdir $G7/m5 && echo f > $G7/m5/f.txt && ln -s f.txt $G7/m5/fl && ln -s $TMP/out257/f.txt $G7/m5/abs"
o="$(helper own-rm "$G7/m5")"
contains "file symlinks (LX, relative) inside a proven tree are removed as links" "removed $G7/m5" "$o"
check "  (the link target outside stays)" yes "$(exists "$TMP/out257/f.txt")"
# a venv as python -m venv makes it on POSIX: lib64 -> lib (an NT directory symlink on NTFS),
# bin/python3 -> /usr/bin/python3 and bin/python -> python3 (LX symlinks)
real_call "mkdir -p $G7/venv/lib/python3/site-packages $G7/venv/bin $G7/venv/include && echo c > $G7/venv/pyvenv.cfg && ln -s lib $G7/venv/lib64 && ln -s /usr/bin/python3 $G7/venv/bin/python3 && ln -s python3 $G7/venv/bin/python && ln -s $TMP/out257/d $G7/venv/ext"
o="$(helper own-rm "$G7/venv")"
contains "a venv-shaped tree (directory and file symlinks) is removed" "removed $G7/venv" "$o"
check "  (gone)" no "$(exists "$G7/venv")"
check "  (a linked directory outside is not followed)" yes "$(exists "$TMP/out257/d/x")"
# a directory reparse point that is no symlink (cloud folder), a cloud placeholder attribute on
# a symlink, a reparse point WSL shows as a plain file (app alias, placeholder file)
real_call "mkdir -p $G7/m11/real && ln -s real $G7/m11/dl && echo a > $G7/m11/alias.exe"
wt "{\"mode\": \"ok\", \"kinds\": {\"$G7/m11/dl\": \"R\"}}"
o="$(helper own-rm "$G7/m11")"
contains "a directory reparse point that is no symlink refuses" "$G7/m11/dl is a directory reparse point that is no symbolic link" "$o"
wt "{\"mode\": \"ok\", \"attrs_or\": {\"$G7/m11/dl\": 4194304}}"
o="$(helper own-rm "$G7/m11")"
contains "a symlink with a cloud placeholder attribute (recall on data access) refuses" "$G7/m11/dl is a reparse point with unusual attributes (0x400410" "$o"
wt "{\"mode\": \"ok\", \"attrs_or\": {\"$G7/m11/alias.exe\": 1024}, \"kinds\": {\"$G7/m11/alias.exe\": \"R\"}}"
o="$(helper own-rm "$G7/m11")"
contains "a reparse point WSL shows as a plain file refuses" "$G7/m11/alias.exe is a reparse point WSL does not show as a symbolic link" "$o"
wt "{\"mode\": \"ok\", \"kinds\": {\"$G7/m11/dl\": \"-\"}}"
o="$(helper own-rm "$G7/m11")"
contains "a symlink the Windows side lists without a reparse point refuses" "$G7/m11/dl is listed inconsistently by the Windows side" "$o"
check "  (nothing deleted)" yes "$(exists "$G7/m11/real")"
wt '{"mode": "ok"}'
# an entry the Windows side did not list (appeared or changed during the check)
real_call "mkdir $G7/m6 && echo h > $G7/m6/h.bin"
wt "{\"mode\": \"ok\", \"hide\": [\"$G7/m6/h.bin\"]}"
o="$(helper own-rm "$G7/m6")"
contains "an entry the Windows side did not list refuses the tree" "$G7/m6/h.bin was not listed by the Windows side" "$o"
# the created directory's own creation time must lie inside the recorded call (clock mapping)
wt '{"mode": "ok", "anchor_shift": -100}'
o="$(helper own-rm "$G7/m6")"
contains "a created dir born before its call (existed before, tunneling, drift) refused" "its NTFS creation time lies before the call that created it" "$o"
wt '{"mode": "ok", "anchor_shift": 100}'
o="$(helper own-rm "$G7/m6")"
contains "a created dir born after its call refused" "its NTFS creation time lies after the call that created it" "$o"
wt '{"mode": "ok", "skew": 3600}'
o="$(helper own-rm "$G7/m6")"
contains "a Windows clock an hour ahead is mapped (same-clock comparison inside the tree)" "removed $G7/m6" "$o"
# the Windows side unreachable, slow, too large or garbled: report only, never a guess
real_call "mkdir $G7/m7"
for mode in down timeout garbage toomany; do
    wt "{\"mode\": \"$mode\"}"
    o="$(helper own-rm "$G7/m7")"
    contains "Windows side $mode: report only" "refused $G7/m7: report only: the NTFS creation times could not be read" "$o"
done
check "  (kept)" yes "$(exists "$G7/m7")"
# #308: the session's own folder in the Windows temp folder
WT8="$DRV/c/Users/alice/AppData/Local/Temp"; mkdir -p "$WT8" "$DRV/c/Program Files"
echo pre > "$WT8/older.bin"; mkdir "$FH/orig308"; git -C "$FH/orig308" init -q
echo source > "$FH/orig308/src.txt"; touch -d '2020-01-01' "$FH/orig308/src.txt"; echo x > "$WT8/foreign.txt"; sleep 1.1
wt8() { export CREDO_TEST_OV_EXTRA="{$DRVOV, \"win_sweep_idle_s\": ${3:-0}, \"win_temp_dir\": \"${2:-$WT8}\", \"win_times\": $1}"; }
wt8 '{"mode": "ok"}'
check "win-tmp: nothing recorded, report names none" 0 "$(helper report | grep -c '^win_tmp')"
o="$(helper win-tmp)"
W8="$WT8/credo-wsl-tmp/$SA"
contains "win-tmp prints the WSL path" "win_tmp $W8" "$o"
contains "win-tmp prints the Windows path" "win_tmp_windows C:\\Users\\alice\\AppData\\Local\\Temp\\credo-wsl-tmp\\$SA" "$o"
check "win-tmp again gives the same folder" "$o" "$(helper win-tmp)"
wt8 '{"mode": "ok"}' "$DRV/c/Program Files"
check "  (asked from Windows only once)" "$o" "$(helper win-tmp)"
o="$(CLAUDE_CODE_SESSION_ID=$SB helper win-tmp)"
contains "win-tmp: a place that is no user temp folder is refused" "refused win-tmp" "$o"
wt8 '{"mode": "ok"}'
mkdir -p "$W8/fv-J1T/sub"; echo a > "$W8/fv-J1T/sub/a.db"; echo b > "$W8/one.txt"   # no recorded call at all
contains "report shows the folder" "win_tmp $W8 (" "$(helper report)"
o="$(helper item-close)"
contains "item-close lists its content" "listed $W8/fv-J1T" "$o"
contains "purge lists it, deletes nothing" "listed $W8/one.txt: session folder in the Windows temp folder" "$(helper purge --now)"
o="$(helper own-rm "$W8/fv-J1T" "$W8/one.txt")"
contains "own-rm: a folder made by an unknown command removed" "removed $W8/fv-J1T" "$o"
contains "own-rm: a single file removed" "removed $W8/one.txt" "$o"
check "  (gone)" "no no" "$(exists "$W8/fv-J1T") $(exists "$W8/one.txt")"
o="$(helper own-rm "$W8" "$WT8/foreign.txt" "$WT8/credo-wsl-tmp")"
contains "own-rm: the folder itself stays" "refused $W8: report only: the session's Windows temp folder itself stays" "$o"
contains "own-rm: another program's temp file refused, names win-tmp" "win-tmp" "$(printf '%s' "$o" | grep "refused $WT8/foreign.txt")"
contains "own-rm: the shared parent refused" "refused $WT8/credo-wsl-tmp:" "$o"
mkdir "$W8/m"; mv "$WT8/older.bin" "$W8/m/"
contains "own-rm: older data moved in refuses the tree" "older than the created directory" "$(helper own-rm "$W8/m")"
check "  (kept)" yes "$(exists "$W8/m/older.bin")"
# moved in from another file system: a new creation time, the old modification time, no original
mkdir "$W8/mv"; echo only-copy > "$W8/mv/world.db"; touch -d '2020-01-01' "$W8/mv/world.db"
contains "own-rm: data moved in from another file system stays" "$W8/mv/world.db: modification time older than its birth" "$(helper own-rm "$W8/mv")"
check "  (kept)" yes "$(exists "$W8/mv/world.db")"
command rm -rf "$W8/mv"
mkdir "$W8/cp"; cp -p "$FH/orig308/src.txt" "$W8/cp/"
contains "own-rm: a copy with preserved times goes when its original exists" "removed $W8/cp" "$(cd "$FH/orig308" && helper own-rm "$W8/cp")"
mkdir "$W8/cl"; git -C "$W8/cl" init -q
echo only-copy > "$W8/cl/mv.db"; touch -d '2020-01-01' "$W8/cl/mv.db"
contains "own-rm: a file is never its own original (cwd inside the folder)" "no identical original was found" "$(cd "$W8/cl" && helper own-rm "$W8/cl/mv.db")"
command rm -rf "$W8/cl"
mkdir "$W8/hl"; echo linked > "$W8/hl/hl.db"; touch -d '2020-01-01' "$W8/hl/hl.db"; ln "$W8/hl/hl.db" "$FH/orig308/hl.db"
contains "own-rm: the same inode elsewhere counts as no original" "no identical original was found" "$(cd "$FH/orig308" && helper own-rm "$W8/hl")"
command rm -rf "$W8/hl"
mkdir -p "$W8/j/in"
wt8 "{\"mode\": \"ok\", \"reparse\": [\"$W8/j/in\"]}"
contains "own-rm: a junction refuses" "is a junction or mount point" "$(helper own-rm "$W8/j")"
wt8 '{"mode": "down"}'
contains "own-rm: Windows side down: report only" "could not be read" "$(helper own-rm "$W8/j")"
wt8 '{"mode": "ok"}'
mkdir -p "$WT8/credo-wsl-tmp/$SB/x"
contains "own-rm: another session's folder refused" "Windows temp folder of another session ($SB)" "$(helper own-rm "$WT8/credo-wsl-tmp/$SB/x")"
mv "$W8/j" "$TMP/j308"; ln -s "$TMP/out257/d" "$W8/ln"
o="$(helper own-rm "$W8/ln" "$W8/ln/x")"
contains "own-rm: a link goes, its target stays" "removed $W8/ln" "$o"
check "  (target kept)" yes "$(exists "$TMP/out257/d/x")"
# the sweep: only recorded folders of sessions that no longer run
SD="dddddddd-0000-4000-8000-00000000000d"; D8="$WT8/credo-wsl-tmp/$SD"
mkdir -p "$D8/t"; echo t > "$D8/t/t.bin"; echo old > "$D8/copied.bin"; touch -d '2020-01-01' "$D8/copied.bin"
helper sweep >/dev/null
check "sweep: a folder this machine did not record stays" yes "$(exists "$D8/t/t.bin")"
printf '%s\n' "$D8" > "$TMP/state/win-tmp/$SD"
# one folder that cannot be read never stops the others; the idle time is a day
SE="cccccccc-0000-4000-8000-00000000000e"; mkdir -p "$WT8/credo-wsl-tmp/$SE/x"; chmod 000 "$WT8/credo-wsl-tmp/$SE"
printf '%s\n' "$WT8/credo-wsl-tmp/$SE" > "$TMP/state/win-tmp/$SE"
wt8 '{"mode": "ok"}' "" 86400
contains "sweep: content changed within a day stays" "kept $D8/t: report only: changed in the last 86400s" "$(helper sweep | sed 's/: changed in/: report only: changed in/')"
wt8 '{"mode": "ok"}'
sleep 300 & P8=$!; printf '{"sessionId":"%s","pid":%s}' "$SD" "$P8" > "$PROF/sessions/$P8.json"
helper sweep >/dev/null
check "sweep: a running session keeps its folder" yes "$(exists "$D8/t/t.bin")"
command rm -f "$PROF/sessions/$P8.json"; kill "$P8"
o="$(helper sweep)"
contains "sweep: an unreadable folder is reported" "kept the Windows temp folder of session $SE" "$o"
chmod 700 "$WT8/credo-wsl-tmp/$SE"; command rm -rf "$WT8/credo-wsl-tmp/$SE"
helper sweep >/dev/null
check "sweep: the record of a folder that is gone goes" no "$(exists "$TMP/state/win-tmp/$SE")"
mkdir -p "$D8/t"; echo t > "$D8/t/t.bin"
o="$o
$(helper sweep)"
contains "sweep: content of an ended session removed" "removed $D8/t" "$o"
contains "sweep: a file with an older modification time stays" "kept $D8/copied.bin" "$o"
command rm -f "$D8/copied.bin"
contains "sweep: the empty folder goes" "removed $D8" "$(helper sweep)"
check "  (and its record)" no "$(exists "$TMP/state/win-tmp/$SD")"
printf '%s\n' "$FH/userdata" > "$TMP/state/win-tmp/$SD"
helper sweep >/dev/null
check "sweep: a record that points elsewhere is ignored" yes "$(exists "$FH/userdata/thesis.txt")"
command rm -f "$TMP/state/win-tmp/$SD"
export CREDO_TEST_OV_EXTRA="{\"wsl\": false}"
contains "win-tmp: only on WSL" "refused win-tmp: only on WSL" "$(helper win-tmp)"
wt '{"mode": "ok"}'
# a record made before #257 (no call window) stays report-only
wt '{"mode": "ok"}'
real_call "mkdir $G7/m8"
python3 -c '
import json, sys
f, path = sys.argv[1:3]
out = []
for line in open(f):
    r = json.loads(line)
    if r.get("path") == path:
        r.pop("call", None)
    out.append(json.dumps(r))
open(f, "w").write("\n".join(out) + "\n")' "$LEDGER_FILE" "$G7/m8"
o="$(helper own-rm "$G7/m8")"
contains "a drvfs dir recorded without the call window stays report-only" "recorded without the creating call's window (recorded before #257)" "$o"
# another session's call open during the window that could have made the path: ambiguous
other_pre tuW1 "$OTHER_TREE" "mkdir -p $G7/m9/x"
real_call "mkdir $G7/m9"
other_post tuW1 "$OTHER_TREE" "true"
contains "drvfs: a parallel call naming a path below it marks it ambiguous" "\"ambiguous\": [\"$SBP\"]" "$(rec_of "$G7/m9")"
o="$(helper own-rm "$G7/m9")"
contains "  and refused" "refused $G7/m9: report only: created while another credo session had a tool call open" "$o"
# the done-gate purge never takes a created dir
real_call "mkdir $G7/m10"
o="$(helper purge --dry-run)"
check "the purge leaves a created drvfs dir alone" 0 "$(echo "$o" | grep -c "would-remove $G7/m10")"
# the parser of the PowerShell output and the path mapping
PW="$TMP/pw257.py"
cat > "$PW" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import credo_cleanup_lib as L
L.OVERRIDES.update({"wsl": True, "drvfs_root": "/mnt"})
ok = b"NOW\t134000000000000000\nANCHOR\t133999999990000000\t16\nE\t133999999990000000\t16\t-\t\nE\t133999999995000000\t32\t-\tsub\\f.bin\nE\t133999999995000000\t16\t-\tsub\nEND\t3\n"
res, why = L.parse_win_times(ok, 0, "/mnt/c/G/x", "C:\\G\\x", 1.0, 2.0)
print("ok", why, sorted(res["entries"]) if res else None, round(res["anchor"][0] - L._ft_epoch(133999999990000000), 3) if res else None)
for name, raw, rc in (("count", ok.replace(b"END\t3", b"END\t4"), 0), ("dotdot", ok.replace(b"sub\\f.bin", b"..\\f.bin"), 0),
                      ("slash", ok.replace(b"sub\\f.bin", b"sub/f.bin"), 0), ("noanchor", ok.replace(b"ANCHOR", b"ANCHR"), 0),
                      ("dup", ok.replace(b"\tsub\n", b"\tsub\\f.bin\n"), 0), ("utf", b"\xff\xfe", 0),
                      ("err", b"ERR\tAccess denied\n", 3), ("crlf", ok.replace(b"\n", b"\r\n"), 0),
                      ("tdot", ok.replace(b"sub\\f.bin", b"sub\\f."), 0), ("tspace", ok.replace(b"\tsub\n", b"\tsub \n"), 0),
                      ("kind", ok.replace(b"\t-\tsub\n", b"\tQ\tsub\n"), 0), ("nokind", ok.replace(b"\t-\tsub\n", b"\tsub\n"), 0),
                      ("link", ok.replace(b"\t16\t-\tsub\n", b"\t1040\tS\tsub\n"), 0)):
    res, why = L.parse_win_times(raw, rc, "/mnt/c/G/x", "C:\\G\\x", 1.0, 2.0)
    print(name, "listing" if res else why)
for p in ("/mnt/c/Games/m", "/mnt/d/a b/c", "/mnt/c/a:b", "/mnt/c/a\\b", "/home/x", "/mnt/cc/x", "/mnt/c/G/m.", "/mnt/c/G /m"):
    print("map", p, L.win_path_of(p))
print("call", L.valid_call_window([1.0, 2.0]), L.valid_call_window([2.0, 1.0]), L.valid_call_window(None), L.valid_call_window([True, 2]))
EOF
o="$(python3 -I "$PW" "$SCRIPT_DIR")"
contains "parser: a complete listing" "ok None ['/mnt/c/G/x', '/mnt/c/G/x/sub', '/mnt/c/G/x/sub/f.bin'] 0.0" "$o"
contains "parser: a directory symlink line (kind S) parses" "link listing" "$o"
for name in count dotdot slash noanchor dup utf tdot tspace kind nokind; do
    contains "parser refuses: $name" "$name Windows side gave an unreadable listing" "$o"
done
contains "parser: a failed call with its error" "err Windows side failed (exit 3): Access denied" "$o"
contains "parser: CRLF line ends are fine" "crlf listing" "$o"
contains "map: drive path" 'map /mnt/c/Games/m C:\Games\m' "$o"
contains "map: other drive with a space" 'map /mnt/d/a b/c D:\a b\c' "$o"
contains "map: a colon (drvfs escapes it) is refused" "map /mnt/c/a:b None" "$o"
contains "map: a backslash in a name is refused" 'map /mnt/c/a\b None' "$o"
contains "map: no drive path" "map /home/x None" "$o"
contains "map: no drive letter" "map /mnt/cc/x None" "$o"
contains "map: a trailing dot (Win32 strips it) is refused" "map /mnt/c/G/m. None" "$o"
contains "map: a trailing space (Win32 strips it) is refused" "map /mnt/c/G /m None" "$o"
contains "call window validation" "call True False False False" "$o"
unset CREDO_TEST_OV_EXTRA
# the leftover hint: one line when own leftovers outside the temp dirs reach the threshold,
# once per session and threshold; the agent gets it with its next tool call
stop_hook() { printf '{"session_id":"%s"}' "$SA" | CREDO_TEST_OV_EXTRA="{\"leftover_hint_mb\": $1, \"hint_measure_s\": ${2:-0}}" python3 -I "$SHIM" "$OVJ" "$LEDGER" stop; }
real_call "curl -s -o $D/hint252.bin file://$TMP/big252.bin"
o="$(stop_hook 100000)"
check "below the threshold: no hint" "" "$o"
real_call "mkdir $D/hint252-dir"
o="$(stop_hook 2 3600)"
check "sizes are not measured again right after a measurement" "" "$o"
real_call "mkdir $D/hint252-dir1"
o="$(stop_hook 2)"
contains "over the threshold: one hint line for the owner" '"systemMessage": "[credo-cleanup] Own leftovers outside the temp dirs' "$o"
contains "the hint names own-rm" "own-rm <path>" "$o"
N=$((N + 1)); o="$(printf '{"session_id":"%s","agent_id":"agent-aa11","tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":{}}' "$SA" "$N" "$CW" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post)"
check "a subagent's tool call does not take the main agent's hint" "" "$o"
N=$((N + 1)); o="$(printf '{"session_id":"%s","tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":{}}' "$SA" "$N" "$CW" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post)"
contains "the agent gets the queued hint with its next tool call" '"additionalContext": "[credo-cleanup] Own leftovers' "$o"
N=$((N + 1)); o="$(printf '{"session_id":"%s","tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":{}}' "$SA" "$N" "$CW" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post)"
check "the queued hint is handed over once" "" "$o"
real_call "mkdir $D/hint252-dir2"
o="$(stop_hook 2)"
check "the same threshold hints once per session" "" "$o"
real_call "mkdir $D/hint252-dir3"
o="$(stop_hook 0)"
check "threshold 0 switches the hint off" "" "$o"

# --- 4. env overrides are ignored (B1) ------------------------------------------------------
o="$(CREDO_CLEANUP_SCRATCH_GLOB="$FH/Documents" CREDO_TMP_BASE="$FH" CREDO_CLEANUP_STATE="$TMP/fake" \
    CREDO_KEEP_ROOT="$TMP/fk" CREDO_CLEANUP_PROFILES="$TMP/fp" CREDO_CLEANUP_MOUNTINFO=/dev/null \
    HOME="$TMP/fakehome" XDG_STATE_HOME="$TMP/fake" helper own-rm "$FH/Documents/thesis")"
contains "env overrides do not make owner data session-bound" "refused $FH/Documents/thesis" "$o"
check "owner data kept despite env overrides" yes "$(exists "$FH/Documents/thesis/ch1.txt")"
check "runtime code reads no CREDO_CLEANUP_* / CREDO_TMP_BASE / CREDO_KEEP_ROOT env" 0 \
    "$(cat "$HELPER" "$LEDGER" "$SCRIPT_DIR/credo_cleanup_lib.py" | grep -c -E 'environ[^)]*(CREDO_CLEANUP_|CREDO_TMP_BASE|CREDO_KEEP_ROOT|XDG_STATE_HOME)')"

# --- 5. ~/.claude*/** -------------------------------------------------------------------------
N=$((N + 1))
hook pre Write "{\"file_path\":\"$PROF/new.txt\"}" >/dev/null
echo x > "$PROF/new.txt"
hook post Write "{\"file_path\":\"$PROF/new.txt\"}"
check "profile file never recorded" 0 "$(grep -c 'claude-x/new' "$LEDGER_FILE")"
o="$(helper own-rm "$PROF/new.txt")"
contains "profile path refused" "Claude profile data" "$o"
run_call "mkdir $FH/.claude-y"
check "new profile dir in home never recorded" 0 "$(grep -c 'claude-y' "$LEDGER_FILE")"

# --- 6. ledger guard: writes denied, reads and other words allowed (B3) ----------------------
o="$(hook pre Write "{\"file_path\":\"$LEDGER_FILE\"}")"
contains "Write to ledger denied" '"permissionDecision": "deny"' "$o"
o="$(hook pre Bash "$(cmdjson "echo {} >> $LEDGER_FILE")")"
contains "Bash append to ledger denied" '"permissionDecision": "deny"' "$o"
o="$(hook pre Edit "{\"file_path\":\"$TMP/keep/keep-list.json\"}")"
contains "Edit of keep list denied" '"permissionDecision": "deny"' "$o"
o="$(hook pre Bash "$(cmdjson "printf '[{\"agent\": \"\"}]' > $TMP/state/tickets/$SA/forged.json")")"
contains "Bash write into the caller tickets denied (#248)" '"permissionDecision": "deny"' "$o"
o="$(hook pre Bash "$(cmdjson "cd ~/.local/state/credo && echo x > cleanup/tickets/$SA/f.json")")"
contains "relative write into the caller tickets denied" '"permissionDecision": "deny"' "$o"
o="$(hook pre Write "{\"file_path\":\"$TMP/state/tickets/$SA/forged.json\"}")"
contains "Write into the caller tickets denied" '"permissionDecision": "deny"' "$o"
o="$(hook pre Bash "$(cmdjson "cd ~/.local/state/credo && echo {} >> cleanup/ledger/$SA.jsonl")")"
contains "cd + relative ledger write denied" '"permissionDecision": "deny"' "$o"
o="$(hook pre Bash "$(cmdjson "cat $LEDGER_FILE | wc -l")")"
check "reading the ledger allowed" "" "$o"
o="$(hook pre Bash "$(cmdjson "tail -5 $TMP/state/cleanup.log")")"
check "reading the cleanup log allowed" "" "$o"
o="$(hook pre Bash "$(cmdjson "make cleanup && ls ~/.local/state")")"
check "make cleanup allowed" "" "$o"

# --- 7. subagent entries carry the agent id ----------------------------------------------------
N=$((N + 1)); cj="$(cmdjson "mkdir $R/sub1")"
printf '{"session_id":"%s","agent_id":"agent-1","tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":%s}' "$SA" "$N" "$R" "$cj" | python3 -I "$SHIM" "$OVJ" "$LEDGER" pre
mkdir "$R/sub1"
printf '{"session_id":"%s","agent_id":"agent-1","tool_name":"Bash","tool_use_id":"tu%s","cwd":"%s","tool_input":%s}' "$SA" "$N" "$R" "$cj" | python3 -I "$SHIM" "$OVJ" "$LEDGER" post
contains "subagent entry carries agent id" '"agent_id": "agent-1"' "$(grep sub1 "$LEDGER_FILE")"

# --- 8. command evidence needs a whole token (M1) ------------------------------------------------
N=$((N + 1)); cj="$(cmdjson "npm run test")"
hook pre Bash "$cj" "$SA" /elsewhere
echo foreign > "$R/test"
hook post Bash "$cj" "$SA" /elsewhere
contains "a plain word is no command evidence" '"evidence": "window"' "$(grep "\"$R/test\"" "$LEDGER_FILE")"
N=$((N + 1)); cj="$(cmdjson "cd $R && touch rel1")"  # touch: no creation form (a mkdir would be followed, #267)
hook pre Bash "$cj" "$SA" /elsewhere
touch "$R/rel1"
hook post Bash "$cj" "$SA" /elsewhere
contains "relative token resolves only against the call cwd" '"evidence": "window"' "$(grep "\"$R/rel1\"" "$LEDGER_FILE")"

# --- 9. keep step: kept results are never deleted by an agent (B2) ------------------------------
mkdir "$ST/export1"; echo m > "$ST/export1/model.bin"
o="$(cd "$R" && helper keep "$ST/export1" onnx-v2 --reason "owner: keep this export" --item 999 --licence "own data" --project acme)"
contains "keep moves" "kept $ST/export1 -> $TMP/keep/acme/onnx-v2" "$o"
check "kept content there" yes "$(exists "$TMP/keep/acme/onnx-v2/model.bin")"
contains "keep list records quote" "owner: keep this export" "$(cat "$TMP/keep/keep-list.json")"
o="$(helper own-rm "$TMP/keep/acme/onnx-v2")"
contains "kept entry is report-only" "the owner may release it" "$o"
helper own-rm "$TMP/keep/acme/onnx-v2" --superseded "owner said so" >/dev/null 2>&1; rc=$?
check "--superseded no longer exists" 2 "$rc"
mkdir -p "$FH/photos/2020"; echo img > "$FH/photos/2020/a.jpg"
printf '[{"path":"%s","item":"1","reason":"x"}]\n' "$FH/photos" > "$TMP/keep/keep-list.json"
o="$(helper own-rm "$FH/photos")"
check "forged keep entry widens nothing" yes "$(exists "$FH/photos/2020/a.jpg")"
check "kept export still there" yes "$(exists "$TMP/keep/acme/onnx-v2/model.bin")"

# --- 10. purge (done-gate) -------------------------------------------------------------------------
write_call "$R/wrote2/out.txt"
mkdir "$ST/build1"
o="$(CREDO_TEST_OV_EXTRA='{"idle_minutes": 30}' helper purge)"
contains "purge keeps a fresh Write entry (idle 30 min)" "refused $R/wrote2/out.txt: report only: changed in the last" "$o"
contains "purge lists the Write-parent dir" "listed $R/wrote2: report only" "$o"
contains "purge lists scan entries" "listed $R/app-cache-owner: report only: not a file the Write/Edit tool created" "$o"
contains "purge lists a mkdir-created entry (#252)" "listed $R/own1: report only: created by a Bash command (mkdir)" "$o"
contains "purge lists TMPDIR children" "listed $ST/build1: session TMPDIR, shared with parallel subagents" "$o"
o="$(helper purge --now)"
contains "purge --now removes the confirmed Write file" "removed $R/wrote2/out.txt" "$o"
check "purge keeps the Write-parent dir" yes "$(exists "$R/wrote2")"
check "purge leaves TMPDIR children" yes "$(exists "$ST/build1")"
check "purge leaves scan entries" yes "$(exists "$R/own1")"
mkdir -p "$ST/bt/result"; echo r > "$ST/bt/result/model.bin"
o="$(helper purge --now --except "$ST/bt/result")"
contains "except: parent of the result listed as excepted" "listed $ST/bt: excepted" "$o"

# --- 11. item-close deletes nothing and prints a ready own-rm command (M1, #306) ------------------
mkdir "$ST/idle1"; echo z > "$ST/idle1/f"
echo pad > "$PAD/it's pad.txt"
mkdir "$ST/fifodir"; mkfifo "$ST/fifodir/ff"
o="$(helper item-close)"
# a directory counts disk blocks, so its size depends on the file system
check "item-close lists with the size" yes \
    "$(printf '%s\n' "$o" | grep -F "listed $ST/idle1 (" | grep -qE '\([0-9.]+[BKMG]\)$' && echo yes)"
contains "item-close: scratchpad entries too" "listed $PAD/it's pad.txt (4B)" "$o"
contains "item-close: a refused entry with its reason" "listed $ST/fifodir (0B): not removable now: holds a socket, fifo or device" "$o"
contains "item-close: the total" "own temp dirs: " "$o"
cmdline="$(printf '%s\n' "$o" | tail -n 1)"
contains "item-close: the command" "credo-cleanup.py own-rm " "$cmdline"
contains "item-close: the command names the entry" " $ST/idle1" "$cmdline"
check "item-close: the command leaves refused entries out" no "$(case "$cmdline" in *fifodir*) echo yes ;; *) echo no ;; esac)"
check "item-close: the command is valid shell with literal paths" yes \
    "$(eval "set -- $cmdline"; for a in "$@"; do [ "$a" = "$PAD/it's pad.txt" ] && echo yes; done)"
check "item-close deletes nothing" yes "$(exists "$ST/idle1/f")"
o="$(CREDO_TEST_OV_EXTRA='{"item_close_show": 1}' helper item-close)"
check "item-close: a long list is cut to the largest per group" "2 2" \
    "$(printf '%s\n' "$o" | grep -c '^listed /') $(printf '%s\n' "$o" | grep -c '^listed [0-9]* more, ')"
contains "item-close: the command still names every entry" " $ST/idle1" "$(printf '%s\n' "$o" | tail -n 1)"
o="$(CREDO_TEST_OV_EXTRA='{"item_close_budget_s": -1}' helper item-close)"
contains "item-close time budget" "time budget used up" "$o"

# --- 12. moved-in, extracted, in use (review regressions) ---------------------------------------
mv "$FH/userdata" "$ST/"
o="$(helper own-rm "$ST/userdata")"
contains "data moved into TMPDIR refused" "pre-existing data moved in" "$o"
check "moved-in data kept" yes "$(exists "$ST/userdata/thesis.txt")"
mkdir "$ST/extracted"; echo old > "$ST/extracted/f"; touch -d '3 days ago' "$ST/extracted/f"
o="$(helper own-rm "$ST/extracted")"
contains "mtime older than birth refused" "modification time older than its birth" "$o"
mkdir -p "$ST/sockdir"
# bind by a relative name inside the dir: a long TMPDIR would exceed the 108-byte socket path limit
cat > "$TMP/sock.py" <<'EOF'
import os, socket, sys, time
os.chdir(sys.argv[1])
kind = socket.SOCK_DGRAM if "dgram" in sys.argv else socket.SOCK_STREAM
s = socket.socket(socket.AF_UNIX, kind)
s.bind(sys.argv[2])
if "listen" in sys.argv:
    s.listen(1)
if "stay" in sys.argv:
    os.chdir("/")          # only the socket itself is left as a trace
    open(sys.argv[3], "w").close()
    time.sleep(60)
EOF
python3 "$TMP/sock.py" "$ST/sockdir" daemon.sock
check "socket fixture created" yes "$([ -S "$ST/sockdir/daemon.sock" ] && echo yes || echo no)"
# #306: a live socket (listening, only bound, datagram) stays refused, a dead one is no obstacle
for kind in listen bound dgram; do
    python3 "$TMP/sock.py" "$ST/sockdir" "$kind.sock" "$TMP/ready-$kind" stay "$kind" &
    SP=$!
    for _ in $(seq 1 50); do [ -e "$TMP/ready-$kind" ] && break; sleep 0.1; done
    o="$(helper own-rm "$ST/sockdir")"
    contains "live socket ($kind) refused" "holds a socket, fifo or device ($ST/sockdir/$kind.sock)" "$o"
    kill "$SP" 2>/dev/null; wait "$SP" 2>/dev/null
done
# the same name in use elsewhere is no obstacle, a bind through a symlinked folder is found
cat > "$TMP/abs.py" <<'EOF'
import socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(sys.argv[1])
open(sys.argv[2], "w").close()
time.sleep(60)
EOF
mkdir -p "$TMP/othersock"; ln -s "$ST/sockdir" "$TMP/viasym"
python3 "$TMP/abs.py" "$TMP/viasym/sym.sock" "$TMP/ready-sym" & SP=$!
for _ in $(seq 1 50); do [ -e "$TMP/ready-sym" ] && break; sleep 0.1; done
o="$(helper own-rm "$ST/sockdir")"
contains "live socket bound through a symlinked folder refused" "holds a socket, fifo or device ($ST/sockdir/sym.sock)" "$o"
kill "$SP" 2>/dev/null; wait "$SP" 2>/dev/null
python3 "$TMP/abs.py" "$TMP/othersock/daemon.sock" "$TMP/ready-other" & SPO=$!
for _ in $(seq 1 50); do [ -e "$TMP/ready-other" ] && break; sleep 0.1; done
mkfifo "$ST/sockdir/pipe"
o="$(helper own-rm "$ST/sockdir")"
contains "a fifo next to dead sockets refused" "holds a socket, fifo or device ($ST/sockdir/pipe)" "$o"
command rm -f "$ST/sockdir/pipe"
o="$(CREDO_TEST_OV_EXTRA='{"explicit_idle_s": 120}' helper own-rm "$ST/sockdir")"
contains "dead sockets: the idle time still counts" "changed in the last 120s" "$o"
o="$(helper own-rm "$ST/sockdir")"
contains "a folder with only dead sockets goes" "removed $ST/sockdir" "$o"
kill "$SPO" 2>/dev/null; wait "$SPO" 2>/dev/null
check "dead socket folder is gone" no "$(exists "$ST/sockdir")"
mkdir -p "$CTMP/$SB/theirs"
python3 "$TMP/sock.py" "$CTMP/$SB/theirs" dead.sock
o="$(helper own-rm "$CTMP/$SB/theirs")"
contains "another session's dead socket folder refused" "refused $CTMP/$SB/theirs" "$o"
check "another session's folder stays" yes "$(exists "$CTMP/$SB/theirs/dead.sock")"

# #306: copies with preserved times go only when each one has its identical original
REPO306="$FH/repo306"
mkdir -p "$REPO306/sub"; git -C "$REPO306" init -q
echo one > "$REPO306/a.txt"; echo two > "$REPO306/sub/b.txt"; : > "$REPO306/empty"
touch -d '3 days ago' "$REPO306/a.txt" "$REPO306/sub/b.txt" "$REPO306/empty" "$REPO306/sub"
cp -a "$REPO306" "$ST/copy306"
o="$(cd "$TMP" && helper own-rm "$ST/copy306")"
contains "copies: no originals known outside the repository" "no identical original was found" "$o"
echo TWO > "$ST/copy306/sub/b.txt"; touch -d '3 days ago' "$ST/copy306/sub/b.txt"
o="$(cd "$REPO306" && helper own-rm "$ST/copy306")"
contains "copies: a changed file refuses the folder" "$ST/copy306/sub/b.txt: modification time older" "$o"
check "copies: nothing was deleted" yes "$(exists "$ST/copy306/a.txt")"
echo two > "$ST/copy306/sub/b.txt"; touch -d '3 days ago' "$ST/copy306/sub/b.txt"
cp -a "$ST/copy306" "$ST/copy306b"
echo only-here > "$ST/copy306b/c.txt"; touch -d '3 days ago' "$ST/copy306b/c.txt"; cp -a "$ST/copy306b/c.txt" "$ST/copy306/c.txt"
o="$(cd "$REPO306" && helper own-rm "$ST/copy306b")"
contains "copies: a twin in the own temp dir proves nothing" "c.txt: modification time older" "$o"
command rm -f "$ST/copy306/c.txt"
check "copies: a file changed during the compare is not proven" "None b.txt" "$(cd "$SCRIPT_DIR" && python3 - "$ST/copy306/sub/b.txt" "$REPO306" "$SA" <<'EOF'
import os, sys
import credo_cleanup_lib as L
L.in_temp_root = L.in_session_area = lambda *a: False   # the fixture itself lies in a temp dir
p, repo, sid = sys.argv[1:]
st = os.lstat(p)
old = [(p, st.st_size, st.st_ctime_ns)]
first = L.copies_proven(old, [repo], sid)
cmp = L.filecmp.cmp


def slow(a, b, shallow):
    r = cmp(a, b, shallow=shallow)
    os.utime(a, ns=(st.st_atime_ns, st.st_mtime_ns))     # touched in the meantime
    return r


L.filecmp.cmp = slow
print(first, os.path.basename(str(L.copies_proven(old, [repo], sid))))
EOF
)"
o="$(cd "$REPO306" && helper own-rm "$ST/copy306")"
contains "copies: all originals exist, the folder goes" "removed $ST/copy306" "$o"
check "copies: the originals stay" "one two" "$(echo "$(cat "$REPO306/a.txt")" "$(cat "$REPO306/sub/b.txt")")"
command rm -rf "$ST/copy306b" "$ST/fifodir"
mkdir -p "$ST/busy"
( cd "$ST/busy" && exec sleep 30 ) &
BUSY=$!
sleep 0.3
o="$(helper own-rm "$ST/busy")"
contains "explicit own-rm: live process inside refused" "in use by process" "$o"
kill "$BUSY" 2>/dev/null; wait "$BUSY" 2>/dev/null
mkdir -p "$ST/deep/a/b"; echo live > "$ST/deep/a/b/work.txt"
o="$(CREDO_TEST_OV_EXTRA='{"explicit_idle_s": 120}' helper own-rm "$ST/deep")"
contains "explicit own-rm: fresh deep change refused" "changed in the last 120s" "$o"
# a path swapped for a symlink after the check is not followed
mkdir -p "$TMP/victim"; echo v > "$TMP/victim/keep.txt"
mkdir "$ST/swap"; echo s > "$ST/swap/f"
o="$(python3 -I -c '
import os, sys
sys.path.insert(0, sys.argv[1])
import credo_cleanup_lib as L
p = sys.argv[2]
st = os.lstat(p)
os.rename(p, p + ".old")
os.symlink(sys.argv[3], p)
print(L.delete_path(p, st, False))
' "$SCRIPT_DIR" "$ST/swap" "$TMP/victim")"
contains "swapped path refused" "replaced since the check" "$o"
check "symlink target untouched" yes "$(exists "$TMP/victim/keep.txt")"
# a mount point (also a same-device bind mount) at or below the target
MI="$TMP/mountinfo"
printf '36 25 8:1 / / rw - ext4 /dev/sda rw\n90 36 8:1 /x %s rw - ext4 /dev/sda rw\n' "$ST/bound/inner" > "$MI"
mkdir -p "$ST/bound/inner"
o="$(CREDO_TEST_OV_EXTRA="{\"mountinfo\": \"$MI\"}" helper own-rm "$ST/bound")"
contains "bind mount below the target refused" "mount point at or below it" "$o"
mkdir -p "$FH/cloudmnt"
printf '36 25 8:1 / / rw - ext4 /dev/sda rw\n91 36 0:99 / %s rw - fuse.example cm rw\n' "$FH/cloudmnt" > "$MI"
N=$((N + 1)); cj="$(cmdjson "mkdir $FH/cloudmnt/newdir")"
CREDO_TEST_OV_EXTRA="{\"mountinfo\": \"$MI\"}" hook pre Bash "$cj"
mkdir "$FH/cloudmnt/newdir"
CREDO_TEST_OV_EXTRA="{\"mountinfo\": \"$MI\"}" hook post Bash "$cj"
check "home scan never enters a mount (FUSE)" 0 "$(grep -c 'cloudmnt' "$LEDGER_FILE")"
# git error fails closed
mkdir "$ST/clone1"; git init -q "$ST/clone1"; echo a > "$ST/clone1/a.txt"
git -C "$ST/clone1" add a.txt; echo garbage > "$ST/clone1/.git/index"
o="$(helper own-rm "$ST/clone1/a.txt")"
contains "git error fails closed" "tracked by git" "$o"

# --- 13. own worktree: only known build-output dirs of a worktree this session created --------
M="$TMP/repo"
git init -q -b main "$M"
mkdir -p "$M/.credo/items"; echo "same" > "$M/.credo/items/a.md"; echo "main" > "$M/.credo/items/c.md"
printf '.credo/\nbuild/\nnode_modules/\n*.local.db\nsettings.local*\n' > "$M/.gitignore"
git -C "$M" add .gitignore && git -C "$M" commit -q -m init
mkdir -p "$TMP/repo-worktrees"
git -C "$M" worktree add -q -b wt/un "$TMP/repo-worktrees/un"     # NOT created by this session
W="$TMP/repo-worktrees/un"
WR="$TMP/repo-worktrees"
CREDO_TEST_OV_EXTRA="{\"roots\": [\"$R\", \"$WR\"]}" run_call "git -C $M worktree add -q -b wt/mine $WR/mine"
MW="$WR/mine"
contains "worktree creation recorded" "\"$MW\"" "$(cat "$LEDGER_FILE")"
mkdir -p "$MW/build/out" "$MW/web/node_modules/pkg" "$MW/dist"; echo bin > "$MW/build/out/app"; echo m > "$MW/web/node_modules/pkg/i.js"
echo db > "$MW/x.local.db"; echo s > "$MW/settings.local.json"; echo c > "$MW/CLAUDE.md"
echo "dist/" >> "$M/.git/info/exclude"; echo "CLAUDE.md" >> "$M/.git/info/exclude"
o="$(cd "$MW" && helper own-rm "$MW/build" "$MW/web/node_modules")"
contains "build/ of the own worktree removed" "removed $MW/build" "$o"
contains "nested node_modules removed" "removed $MW/web/node_modules" "$o"
o="$(cd "$MW" && helper own-rm "$MW/x.local.db" "$MW/settings.local.json" "$MW/CLAUDE.md")"
check "*.local.db kept" yes "$(exists "$MW/x.local.db")"
check "settings.local kept" yes "$(exists "$MW/settings.local.json")"
check "CLAUDE.md kept" yes "$(exists "$MW/CLAUDE.md")"
contains "single files are report-only" "only known build-output directories" "$o"
o="$(cd "$MW" && helper own-rm "$MW/dist")"
contains "dir ignored only by info/exclude refused" "not by a tracked .gitignore" "$o"
# a negation rule (!node_modules/) in a tracked .gitignore re-includes the dir: not ignored
mkdir -p "$MW/neg"; printf '!node_modules/\n' > "$MW/neg/.gitignore"
git -C "$MW" add neg/.gitignore && git -C "$MW" commit -q -m neg
mkdir -p "$MW/neg/node_modules"; echo f > "$MW/neg/node_modules/f"
o="$(cd "$MW" && helper own-rm "$MW/neg/node_modules")"
contains "negated (re-included) dir refused" "refused $MW/neg/node_modules" "$o"
check "negated dir kept" yes "$(exists "$MW/neg/node_modules/f")"
mkdir -p "$W/build/out"; echo bin > "$W/build/out/app"
o="$(cd "$W" && helper own-rm "$W/build")"
contains "worktree not created by this session refused" "does not show it created this worktree" "$o"
check "other worktree's build kept" yes "$(exists "$W/build/out/app")"
o="$(cd "$R" && helper own-rm "$MW/dist")"
contains "worktree the helper does not run in refused" "refused $MW/dist" "$o"
mkdir -p "$WR/subm/build"; printf 'gitdir: %s\n' "$M/.git/modules/subm" > "$WR/subm/.git"
o="$(cd "$WR/subm" && helper own-rm "$WR/subm/build")"
contains "submodule-style .git refused" "not a hydra worktree" "$o"

# --- 14. worktrees: .credo guard, rescue, unmerged never removed --------------------------------
echo work > "$W/f.txt"; git -C "$W" add f.txt; git -C "$W" commit -q -m unique
mkdir -p "$W/.credo/items"; echo "same" > "$W/.credo/items/a.md"; echo "new" > "$W/.credo/items/b.md"; echo "other" > "$W/.credo/items/c.md"
o="$(hook pre Write "{\"file_path\":\"$W/.credo/items/d.md\"}" "$SA" "$W")"
contains "Write into real worktree .credo denied" '"permissionDecision": "deny"' "$o"
contains "deny names the main path" "$M/.credo/items/d.md" "$o"
o="$(hook pre Bash '{"command":"echo x > .credo/items/e.md"}' "$SA" "$W")"
contains "Bash redirect into worktree .credo denied" '"permissionDecision": "deny"' "$o"
o="$(python3 -I "$HELPER" rescue-credo "$W")"; rc=$?
contains "stray file rescued" "rescued .credo/items/b.md" "$o"
contains "identical file same" "same .credo/items/a.md" "$o"
contains "differing file conflict" "conflict .credo/items/c.md" "$o"
check "conflict exit code" 3 "$rc"
check "rescued file in main" "new" "$(cat "$M/.credo/items/b.md")"
check "main file not overwritten" "main" "$(cat "$M/.credo/items/c.md")"
mkdir -p "$M/.credo/items/2_done"; echo done > "$M/.credo/items/2_done/77-x.md"
mkdir -p "$W/.credo/items/1_todo/2_go"; echo stale > "$W/.credo/items/1_todo/2_go/77-x.md"
o="$(python3 -I "$HELPER" rescue-credo "$W")"
contains "rescue: item under another status folder reported" "conflict .credo/items/1_todo/2_go/77-x.md: the item lives under another status folder" "$o"
check "rescue: stale status copy not created" no "$(exists "$M/.credo/items/1_todo/2_go/77-x.md")"
o="$(bash "$WTC" --details "$M" 2>/dev/null)"
contains "unmerged reported with content" "unique_commits=1" "$o"
check "unmerged worktree never removed" yes "$(exists "$W/f.txt")"
git -C "$M" worktree add -q -b wt/two "$ST/wt2"
o="$(helper own-rm "$ST/wt2")"
contains "linked worktree refused" "linked git worktree" "$o"
check "linked worktree kept" yes "$(exists "$ST/wt2/.git")"

# --- 15. sweep of dead sessions --------------------------------------------------------------
DEAD="$CTMP/11111111-2222-4333-8444-555555555555"
mkdir -p "$DEAD/x"; echo y > "$DEAD/x/f"
git -C "$M" worktree add -q -b wip "$DEAD/wt"
echo w > "$DEAD/wt/new.txt"; git -C "$DEAD/wt" add new.txt; git -C "$DEAD/wt" commit -q -m wip
touch -d '1 hour ago' "$DEAD"
mkdir -p "$TMP/state/hints"
echo '{}' > "$TMP/state/hints/11111111-2222-4333-8444-555555555555.json"
touch -d '2 days ago' "$TMP/state/hints/11111111-2222-4333-8444-555555555555.json"
echo '{}' > "$TMP/state/hints/11111111-2222-4333-8444-666666666666.json"
o="$(helper sweep)"
check "sweep drops the old hint state of a dead session" no "$(exists "$TMP/state/hints/11111111-2222-4333-8444-555555555555.json")"
check "sweep keeps fresh hint state" yes "$(exists "$TMP/state/hints/11111111-2222-4333-8444-666666666666.json")"
check "sweep removes own junk of a dead session" no "$(exists "$DEAD/x")"
check "sweep keeps a linked worktree" yes "$(exists "$DEAD/wt/new.txt")"
contains "sweep reports it" "kept $DEAD/wt" "$o"
check "sweep keeps the live session tmp" yes "$(exists "$ST")"
mkdir -p "$TMP/fakebase/Documents" "$TMP/fakebase/33333333-2222-4333-8444-555555555555"
echo x > "$TMP/fakebase/Documents/a"
o="$(CREDO_TEST_OV_EXTRA="{\"tmp_base\": \"$TMP/fakebase\"}" helper sweep)"
contains "sweep refuses a non-private base" "not a private dir" "$o"
chmod 700 "$TMP/fakebase"; touch -d '1 hour ago' "$TMP/fakebase/Documents"
CREDO_TEST_OV_EXTRA="{\"tmp_base\": \"$TMP/fakebase\"}" helper sweep >/dev/null
check "sweep never touches non-session names" yes "$(exists "$TMP/fakebase/Documents/a")"
ln -s "$TMP/fakebase" "$TMP/linkbase"
o="$(CREDO_TEST_OV_EXTRA="{\"tmp_base\": \"$TMP/linkbase\"}" helper sweep)"
contains "sweep refuses a symlinked base" "not a private dir" "$o"

# --- 16. Playwright prune ----------------------------------------------------------------------
PC="$TMP/pwcache"; S="$TMP/pwsearch"
mkdir -p "$PC"/{chromium-1100,chromium-1200,chromium_headless_shell-1200,ffmpeg-1010,firefox-999,mcp-chrome-abc,webkit-2000,chromium-1300,firefox-1500,webkit-3000} "$PC/.links"
mkdir -p "$S/proj/node_modules/playwright-core" "$S/proj2/node_modules/.pnpm/playwright-core@1.0.0/node_modules/playwright-core" \
    "$S/venv/lib/python3.12/site-packages/playwright/driver/package" "$S/m2"
echo '{"browsers":[{"name":"chromium","revision":"1200"},{"name":"chromium-headless-shell","revision":"1200"},{"name":"ffmpeg","revision":"1010"}]}' > "$S/proj/node_modules/playwright-core/browsers.json"
echo '{"browsers":[{"name":"webkit","revision":"1999","revisionOverrides":{"mac12":"2000"}}]}' > "$S/proj2/node_modules/.pnpm/playwright-core@1.0.0/node_modules/playwright-core/browsers.json"
echo '{"browsers":[{"name":"firefox","revision":"1500"}]}' > "$S/venv/lib/python3.12/site-packages/playwright/driver/package/browsers.json"
python3 -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("driver/package/browsers.json", "{\"browsers\":[{\"name\":\"webkit\",\"revision\":\"3000\"}]}")
' "$S/m2/driver-bundle-1.0.jar"
touch -d '1 day ago' "$PC"/*
( exec -a "$PC/chromium-1300/chrome-linux/chrome" sleep 30 ) &
PWP=$!
sleep 0.3
o="$(helper playwright-prune --cache "$PC" --search "$S")"
kill "$PWP" 2>/dev/null; wait "$PWP" 2>/dev/null
check "unreferenced chromium removed" no "$(exists "$PC/chromium-1100")"
check "unreferenced firefox removed" no "$(exists "$PC/firefox-999")"
check "referenced chromium kept" yes "$(exists "$PC/chromium-1200")"
check "referenced headless shell kept" yes "$(exists "$PC/chromium_headless_shell-1200")"
check "referenced ffmpeg kept" yes "$(exists "$PC/ffmpeg-1010")"
check "revision override kept (pnpm path)" yes "$(exists "$PC/webkit-2000")"
check "Python driver revision kept" yes "$(exists "$PC/firefox-1500")"
check "Java jar revision kept" yes "$(exists "$PC/webkit-3000")"
check "revision used by a running process kept" yes "$(exists "$PC/chromium-1300")"
check "mcp-chrome never touched" yes "$(exists "$PC/mcp-chrome-abc")"
check ".links never touched" yes "$(exists "$PC/.links")"
mkdir "$PC/chromium-1000"; touch -d '1 day ago' "$PC/chromium-1000"
o="$(helper playwright-prune --cache "$PC" --search "$TMP/empty-search")"
contains "no installation found: nothing pruned" "nothing is pruned blind" "$o"
mkdir -p "$S/locked"; chmod 000 "$S/locked"
o="$(helper playwright-prune --cache "$PC" --search "$S")"
chmod 700 "$S/locked"
contains "unreadable dir: nothing pruned" "nothing is pruned when anything is unclear" "$o"
echo '{"broken' > "$S/proj/node_modules/playwright-core/browsers.json"
o="$(helper playwright-prune --cache "$PC" --search "$S")"
contains "malformed Playwright browsers.json: nothing pruned" "nothing is pruned when anything is unclear" "$o"
check "kept while unclear" yes "$(exists "$PC/chromium-1000")"
check "helper never runs an installer" 0 "$(cat "$HELPER" "$LEDGER" | grep -c -E '"(npx|npm|pnpm|yarn|pip|pip3|apt|apt-get)"')"

# N2: a .links target that cannot be read (EIO, a drive that is down, no permission) is unclear
echo '{"browsers":[{"name":"chromium","revision":"1200"}]}' > "$S/proj/node_modules/playwright-core/browsers.json"
mkdir -p "$TMP/linkpkg/locked"; echo '{"browsers":[]}' > "$TMP/linkpkg/locked/browsers.json"
printf '%s' "$TMP/linkpkg/locked" > "$PC/.links/abc"; chmod 000 "$TMP/linkpkg"
o="$(helper playwright-prune --cache "$PC" --search "$S/proj")"
chmod 700 "$TMP/linkpkg"
contains "unreachable .links target: nothing pruned" "nothing is pruned when anything is unclear" "$o"

# .links unreadable, or a target on a drive that is not mounted: unclear, nothing pruned
chmod 000 "$PC/.links"
o="$(helper playwright-prune --cache "$PC" --search "$S/proj")"
chmod 700 "$PC/.links"
contains "unreadable .links: nothing pruned" "nothing is pruned when anything is unclear" "$o"
rm -f "$PC/.links/abc"
printf '%s' "/mnt/credo-test-absent/pkg" > "$PC/.links/mnt1"
o="$(helper playwright-prune --cache "$PC" --search "$S/proj")"
contains "missing target under /mnt: unclear" "not available" "$o"
rm -f "$PC/.links/mnt1"
printf 'nas:/share %s cifs noauto 0 0\n' "$TMP/nasmnt" > "$TMP/fstab"
printf '%s' "$TMP/nasmnt/proj/node_modules/playwright-core" > "$PC/.links/nas1"
o="$(CREDO_TEST_OV_EXTRA="{\"fstab\": \"$TMP/fstab\"}" helper playwright-prune --cache "$PC" --search "$S/proj")"
contains "missing target on an unmounted fstab mount: unclear" "not available" "$o"
rm -f "$PC/.links/nas1"
printf '%s' "$TMP/gone-pkg" > "$PC/.links/gone1"
o="$(helper playwright-prune --cache "$PC" --search "$S/proj")"
contains "a really removed package is a stale link" "installation $S/proj/node_modules/playwright-core/browsers.json" "$o"
rm -f "$PC/.links/gone1"

# CLAUDE_CONFIG_DIR is used for profiles only when it is a real .claude* dir of the home
mkdir -p "$TMP/elsewhere/.claude-z" "$FH/.claude-ok"; ln -s "$TMP/elsewhere/.claude-z" "$FH/.claude-lnk"
o="$(python3 -I -c '
import os, sys
sys.path.insert(0, sys.argv[1]); import credo_cleanup_lib as L
L.OVERRIDES["home"] = sys.argv[2]
res = []
for cfg in (sys.argv[3], sys.argv[4], sys.argv[5]):
    os.environ["CLAUDE_CONFIG_DIR"] = cfg
    res.append("in" if cfg in L.profile_dirs() else "out")
print(" ".join(res))
' "$SCRIPT_DIR" "$FH" "$TMP/elsewhere/.claude-z" "$FH/.claude-lnk" "$FH/.claude-ok")"
check "CLAUDE_CONFIG_DIR: outside the home ignored, symlink ignored, real home dir used" "out out in" "$o"

# N4: worktree in use by an open file (not cwd), and the background busy check
M2="$TMP/repo3"
git init -q -b main "$M2"; git -C "$M2" commit -q --allow-empty -m init
git -C "$M2" worktree add -q -b wt/m "$TMP/repo3-worktrees/m"
echo w > "$TMP/repo3-worktrees/m/f.txt"; git -C "$TMP/repo3-worktrees/m" add f.txt; git -C "$TMP/repo3-worktrees/m" commit -q -m m
git -C "$M2" merge -q --ff-only wt/m
( cd "$TMP" && exec python3 -c 'import sys, time; f = open(sys.argv[1]); time.sleep(30)' "$TMP/repo3-worktrees/m/f.txt" ) &
HOLD=$!
sleep 0.5
o="$(cd "$TMP" && bash "$WTC" --dry-run "$M2" 2>/dev/null)"
kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null
contains "open file inside keeps a merged worktree" "live process inside it" "$o"
o="$(helper worktree-busy "$TMP/repo3-worktrees/m")"; rc=$?
check "recent change: worktree busy" 0 "$rc"
contains "busy reason names the change" "changed in the last 2h" "$o"

# --- 17. disabled switch -------------------------------------------------------------------------
o="$(CREDO_LEDGER=0 hook pre Write "{\"file_path\":\"$LEDGER_FILE\"}")"
check "CREDO_LEDGER=0 turns the hooks off" "" "$o"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
