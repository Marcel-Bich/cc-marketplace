#!/bin/bash
# Tests for credo-item-move-guard.sh (PreToolUse hook, Bash): a raw mv, git mv, cp, rm or
# git rm is blocked only when an item file of the status tree (items/<N>_<name>) is a
# source or a destination. Moves of other .credo/ files (e.g. the requirements log) pass,
# also when the Bash working directory sits inside the item tree.
# The hook only reads its JSON payload and never touches the filesystem, so the fixture
# paths below need not exist.
# Usage: bash test-item-move-guard.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/../hooks/credo-item-move-guard.sh"
ROOT="/work/project"
ITEMS_CWD="$ROOT/.credo/items/1_todo/2_go"

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}

verdict() { # tool command cwd -> prints "deny" or "allow"; a non-zero hook exit is printed as such
    local payload out rc
    payload="$(jq -n --arg t "$1" --arg c "$2" --arg d "$3" '{tool_name:$t, tool_input:{command:$c}, cwd:$d}')"
    out="$(printf '%s' "$payload" | bash "$SUT" 2>/dev/null)"; rc=$?
    [ "$rc" = 0 ] || { echo "exit-$rc"; return; }
    [ -n "$out" ] || { echo allow; return; }
    printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"'
}
deny() { check "$1" deny "$(verdict Bash "$2" "$3")"; } # name command cwd
allow() { check "$1" allow "$(verdict Bash "$2" "$3")"; }

# --- allowed: moves that do not touch the item tree -------------------------------
allow "mv into .credo/process (relative, root cwd)" \
    "mv -f /tmp/log-tmp .credo/process/requirements/log.md" "$ROOT"
allow "mv into .credo/process (./ prefix)" \
    "mv -f ./tmp.x ./.credo/process/requirements/log.md" "$ROOT"
allow "temp write then mv into .credo/process (chained)" \
    "printf 'x' > /tmp/log-tmp && mv -f /tmp/log-tmp .credo/process/requirements/log.md" "$ROOT"
allow "mv into .credo/process, absolute destination, cwd inside item tree" \
    "mv -f /tmp/log-tmp $ROOT/.credo/process/requirements/log.md" "$ITEMS_CWD"
allow "mv into .credo/process, relative destination from item cwd" \
    "mv -f /tmp/log-tmp ../../../process/requirements/log.md" "$ITEMS_CWD"
allow "mv of unrelated absolute paths, cwd inside item tree" \
    "mv /tmp/a /tmp/b" "$ITEMS_CWD"
allow "cp of a log file out of .credo/process" \
    "cp .credo/process/requirements/log.md /tmp/backup.md" "$ROOT"
allow "cd elsewhere, then unrelated mv" \
    "cd /tmp && mv /tmp/a /tmp/b" "$ROOT"
allow "helper call alone (no raw move)" \
    "plugins/credo/scripts/credo-item-move.sh 94 done" "$ROOT"
allow "read of an item file (no move)" \
    "cat .credo/items/1_todo/2_go/94-x.md" "$ROOT"
allow "echo quoting a move (not a command word)" \
    "echo \"mv .credo/items/1_todo/2_go/94-x.md .credo/items/2_done/\"" "$ROOT"
check "non-Bash tool is ignored" allow "$(verdict Read "mv .credo/items/1_todo/2_go/94-x.md .credo/items/2_done/" "$ROOT")"

# --- blocked: raw moves of item files between status folders ----------------------
deny "item mv, relative, root cwd" \
    "mv .credo/items/1_todo/2_go/94-x.md .credo/items/2_done/" "$ROOT"
deny "item mv, ./ prefix" \
    "mv ./.credo/items/1_todo/2_go/94-x.md ./.credo/items/2_done/" "$ROOT"
deny "item mv, absolute paths" \
    "mv $ROOT/.credo/items/1_todo/2_go/94-x.md $ROOT/.credo/items/2_done/" "$ROOT"
deny "item mv, relative from item cwd (../../2_done/)" \
    "mv 94-x.md ../../2_done/" "$ITEMS_CWD"
deny "item mv, cd into item folder in the same command" \
    "cd .credo/items/1_todo/2_go && mv 94-x.md ../../2_done/" "$ROOT"
deny "item mv, several sources" \
    "mv .credo/items/1_todo/2_go/94-x.md .credo/items/1_todo/2_go/95-y.md .credo/items/2_done/" "$ROOT"
deny "item mv, -t target form" \
    "mv -t .credo/items/2_done/ .credo/items/1_todo/2_go/94-x.md" "$ROOT"
deny "item mv, -t relative target from item cwd" \
    "mv -t ../../2_done/ 94-x.md" "$ITEMS_CWD"
deny "item mv, --target-directory= form" \
    "mv --target-directory=.credo/items/2_done 94-x.md" "$ROOT"
deny "item git mv" \
    "git mv .credo/items/1_todo/2_go/94-x.md .credo/items/2_done/" "$ROOT"
deny "item rm" \
    "rm .credo/items/1_todo/2_go/94-x.md" "$ROOT"
deny "item cp out of the tree" \
    "cp .credo/items/1_todo/2_go/94-x.md /tmp/backup.md" "$ROOT"
deny "raw item mv chained after the helper call" \
    "plugins/credo/scripts/credo-item-move.sh 94 done && mv .credo/items/1_todo/2_go/94-x.md .credo/items/2_done/" "$ROOT"
deny "item mv in a subshell after cd into the item tree" \
    "(cd .credo/items/1_todo/2_go && mv 94-x.md ../../2_done/)" "$ROOT"
deny "item mv after popd, relative from item cwd" \
    "popd; mv 94-x.md ../../2_done/" "$ITEMS_CWD"
allow "cd to home, then absolute move, cwd inside item tree" \
    "cd ~ && mv /tmp/a /tmp/b" "$ITEMS_CWD"

# --- shell expansion: the operand text does not show the item path ----------------
deny "variable assigned in the command, quoted operand" \
    'D=.credo/items/1_todo/2_go; mv "$D/94-x.md" ../../2_done/' "$ROOT"
deny "variable assigned in the command, unquoted operand moved to /tmp" \
    'D=.credo/items/1_todo/2_go; mv $D/94-x.md /tmp/' "$ROOT"
deny "cp of a variable path, variable assigned in the command" \
    'D=.credo/items/1_todo/2_go; cp "$D/94-x.md" /tmp/b.md' "$ROOT"
deny "export of the variable, then a move through it" \
    'export D=.credo/items/1_todo/2_go; mv $D/94-x.md /tmp/' "$ROOT"
deny "variable path, cwd inside the item tree" \
    'mv "$D/94-x.md" /tmp/' "$ITEMS_CWD"

# --- quoted cd paths and command wrappers the segment parser does not follow ------
deny "quoted cd path with a space (double quotes), then move" \
    'cd "/mnt/c/My Repo/.credo/items/1_todo/2_go" && mv 94-x.md ../../2_done/' "$ROOT"
deny "quoted cd path with a space (single quotes), then move" \
    "cd '/mnt/c/My Repo/.credo/items/1_todo/2_go' && mv 94-x.md ../../2_done/" "$ROOT"
deny "quoted cd path with a space, then rm" \
    'cd "/mnt/c/My Repo/.credo/items/1_todo/2_go" && rm 94-x.md' "$ROOT"
deny "command cd into the item tree, then move" \
    'command cd .credo/items/1_todo/2_go && mv 94-x.md ../../2_done/' "$ROOT"
deny "builtin cd into the item tree, then move" \
    'builtin cd .credo/items/1_todo/2_go && mv 94-x.md ../../2_done/' "$ROOT"
deny "backslash cd into the item tree, then move" \
    '\cd .credo/items/1_todo/2_go && mv 94-x.md ../../2_done/' "$ROOT"
deny "command-wrapped item mv" \
    'command mv .credo/items/1_todo/2_go/94-x.md .credo/items/2_done/' "$ROOT"
deny "wrapped cd, relative move from an item cwd" \
    'command cd ../2_go && mv 94.md ../../2_done/' "$ROOT/.credo/items/1_todo"

# --- allowed: quoted plain paths and wrapped non-item moves still pass ------------
allow "quoted paths into .credo/process, cwd inside the item tree" \
    'mv -f "/tmp/log-tmp" "/work/project/.credo/process/requirements/log.md"' "$ITEMS_CWD"
allow "quoted relative destination into .credo/process from item cwd" \
    'mv -f "/tmp/log-tmp" "../../../process/requirements/log.md"' "$ITEMS_CWD"
allow "command-wrapped move into .credo/process" \
    'command mv -f /tmp/log-tmp .credo/process/requirements/log.md' "$ROOT"

# --- #307: only a command made of listed harmless steps may name an item path ---------------
IT=".credo/items/1_todo/2_go"
ITEM="$IT/94-x.md"
PY="python3 - <<'EOF'
p = '$ITEM'
EOF"
allow "copy with a date in the target, python heredoc names an item path" \
    "cp .credo/process/a.md .credo/process/old/a-\$(date +%F).md
$PY" "$ROOT"
allow "the same after a cd to the repo, on one line with the heredoc start" \
    "cd $ROOT && cp .credo/process/a.md .credo/process/old/a-\$(date +%F).md && $PY" "$ROOT"
allow "text file written by a heredoc names an item path" \
    "cat > /tmp/note.md <<'EOF'
see $ITEM
EOF
rm -f /tmp/old-\$(date +%F)" "$ROOT"
allow "date variable in the target, another step lists the item folder" \
    "set -e; D=\$(date +%Y-%m-%d-%H%M)
mkdir -p .credo/process/old && mv -n .credo/process/a.md \".credo/process/old/a-\$D.md\"
cp $ROOT/.credo/process/b.md .credo/process/old/b-\${D}.md; ls $IT | head -3" "$ROOT"
allow "python heredoc that replaces text in an item file" \
    "cp .credo/process/a.md .credo/process/a-\$(date +%F).md
python3 - <<'EOF'
from pathlib import Path
p = Path('$ITEM')
p.write_text(p.read_text().replace('open', 'built'))
EOF" "$ROOT"
# every one of these moves (or may move) an item file and stays blocked
n=0
while IFS= read -r -d '~' c; do
    n=$((n + 1))
    c="${c#$'\n'}"
    deny "#307 stays blocked ($n): ${c%%$'\n'*}" "$c" "$ROOT"
done <<EOT
while read -r f; do mv "\$f" /tmp/; done <<'EOF'
$ITEM
EOF
~
xargs mv -t /tmp/\$X <<'EOF'
$ITEM
EOF
~
F=\$(cat <<'EOF'
$ITEM
EOF
)
mv "\$F" /tmp/
~
F=\$(python3 - <<'EOF'
print("$ITEM")
EOF
)
mv "\$F" /tmp/
~
bash<<'EOF'
mv $ITEM /tmp/
EOF
~
cat <<'EOF' | bash; echo ok
mv $ITEM /tmp/
EOF
~
(cat <<'EOF' | bash)
mv $ITEM /tmp/
EOF
~
\$SHELL <<'EOF'
mv $ITEM /tmp/
EOF
~
cat > /tmp/run <<'EOF'
mv $ITEM /tmp/
EOF
chmod +x /tmp/run; /tmp/run
~
make -f - <<'EOF'
all:
	mv $ITEM /tmp/
EOF
~
python3 - <<'EOF'
import os; os.system("mv $ITEM /tmp/\$X")
EOF
~
cat > /tmp/n <<'EOF' \\
  && mv $ITEM /tmp/
text
EOF
~
echo "python3 - <<'EOF'"
mv $ITEM /tmp/
EOF
~
# python3 - <<'EOF'
mv $ITEM /tmp/
EOF
~
python3 - <<'EOF'
print(1)
EOF
mv $ITEM /tmp/
~
cd $IT
H=\$(cd $ROOT && git rev-parse HEAD)
mv 94-x.md ../../2_done/
~
if cd $IT; then
mv 94-x.md /tmp/\$X
fi
~
flock -c "cd $IT; mv 94-x.md /tmp/; echo \$X" /tmp/l
~
X=\$(ls $IT); rm -rf .credo
~
X=\$(ls $IT); rm -rf .credo/items
~
X=\$(ls $IT); cd .. && rm -rf project
~
X=\$(ls $IT); rm -rf $ROOT
~
X=\$(ls $IT); rm -rf .
~
D=$IT; cp /tmp/a /tmp/b; mv \$D/94-x.md /tmp/
~
D=$IT; cd "\$D"; mv 94-x.md /tmp/
~
D=../../.credo/items; rm -rf .credo/process/\$D/../../items; ls $IT
~
ls \$PWD/$IT; mv .credo/*/1_todo/2_go/94-x.md /tmp/
~
ls \$PWD/$IT; mv .credo/{items,x}/1_todo /tmp/
~
ls \$PWD/$IT; mv .credo/item{r..t}/1_todo /tmp/
~
ln -s $IT /tmp/l; mv /tmp/l/94-x.md /tmp/\$X
~
ls $IT/* | xargs mv -t /tmp
~
bash -c "cd $IT; mv 94-x.md /tmp/; echo \$X"
~
for f in $IT/*; do mv \$f /tmp/; done
~
find $IT -name '*.md' -exec mv {} /tmp/\$X \;
~
f() { mv "\$1" /tmp/; }; f $ITEM
~
cat > /tmp/list <<'EOF'
$ITEM
EOF
xargs mv -t /tmp < /tmp/list
~
cat > /tmp/list <<'EOF'
$ITEM
EOF
while read -r f; do mv "\$f" /tmp/; done < /tmp/list
~
cat > /tmp/list <<'EOF'
$ITEM
EOF
mv \$(cat /tmp/list) /tmp/
~
cat > /tmp/env <<'EOF'
D=$IT
EOF
. /tmp/env
mv "\$D/94-x.md" /tmp/
~
cp .credo/process/h.md .credo/process/h-\$(date +%F).md
python3 - <<'EOF'
from pathlib import Path
Path('$ITEM').replace('/tmp/x')
EOF
~
cp .credo/process/h.md .credo/process/h-\$(date +%F).md
python3 - <<'EOF'
from os import remove as r
r('$ITEM')
EOF
~
cp .credo/process/h.md .credo/process/h-\$(date +%F).md
cat /tmp/code | python3 - | cat > /tmp/o <<'EOF'
$ITEM
EOF
~
mv /tmp/new-\$(date +%F).md $IT/
~
cp .credo/process/a-\$(date +%F).md $ITEM
~
mv /tmp/a-\$(date +%F).md 2>&1 $ITEM
~
mv /tmp/a-\$(date +%n).md /tmp/b; ls $IT
~
F=$ROOT/$ITEM; mv "\$F" /tmp/x
~
D=\$(date +%F); D=/../$ITEM; mv /tmp/\$D /tmp/y
~
rm \$(ls $IT/*)
~
ls \$X sub/$IT; rm -rf sub
~
ls \$X $IT; rm -rf ../project
~
ls \$X /tmp/wt/$IT; rm -f /tmp/wt
~
cp /tmp/a\$X /tmp/b >(cat) $ITEM
~
echo "
python3 - <<'EOF'
"; mv $ITEM /tmp/\$X
EOF
~
echo a # && python3 - <<'EOF'
mv $ITEM /tmp/\$X
EOF
~
D=$IT; mv "\$D/94-x.md" /tmp/; cat > /tmp/o <<'EOF'$(printf '\r')
EOF
mv "\$D/94-x.md" /tmp/
~
cat > /tmp/o <<'EOF'$(printf '\r')
text
EOF$(printf '\r')
D=$IT; mv "\$D/94-x.md" /tmp/
EOF
~
cat > /tmp/o <<$(printf '\r')'EOF'
$(printf '\r')EOF
D=$IT; mv "\$D/94-x.md" /tmp/
EOF
~
echo $IT; _=\$(date +%F); mv /tmp/\$_ /tmp/x
~
D=\$(date +%F) | true; mv /tmp/\$D /tmp/x; ls $IT
~
EOT
check "#307 all blocked cases ran" 60 "$n"
deny "#307 a repo below /tmp/ gets no exception" "ls $IT; mv /tmp/wt/a-\$(date +%F) /tmp/x" "/tmp/wt"
allow_long="cp $(head -c 60000 /dev/zero | tr '\0' a) /tmp/b"
check "a huge command ends quickly" yes "$(SECONDS=0; verdict Bash "$allow_long; echo \$X $IT" "$ROOT" >/dev/null; [ "$SECONDS" -lt 20 ] && echo yes)"

# --- fail-safe: empty input is allowed silently -----------------------------------
out="$(printf '' | bash "$SUT" 2>&1)"; rc=$?
check "empty stdin: exit" 0 "$rc"
check "empty stdin: no output" "" "$out"

printf 'passed: %s, failed: %s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
