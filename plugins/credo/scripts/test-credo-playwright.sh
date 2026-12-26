#!/bin/bash
# Tests for scripts/credo-playwright.py: the browser gate hook (fake process list, fake RAM
# values), status, enable and login-add. Uses a fake HOME and CLAUDE_CONFIG_DIR and a stub
# claude command; starts no browser. Usage: bash test-credo-playwright.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$SCRIPT_DIR/credo-playwright.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/credo-playwright-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

PASS=0
FAIL=0
check() { # name expected actual
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}
contains() { # name needle haystack
    case "$3" in *"$2"*) PASS=$((PASS + 1)) ;; *) FAIL=$((FAIL + 1)); printf 'FAIL %s\n  missing: %s\n  in:      %s\n' "$1" "$2" "$3" ;; esac
}

export HOME="$TMP/home" CLAUDE_CONFIG_DIR="$TMP/home/.claude"
export CREDO_PLAYWRIGHT_LOGIN_DIR="$TMP/login"
export CREDO_PLAYWRIGHT_PS="$TMP/ps" CREDO_PLAYWRIGHT_PID=111
unset PLAYWRIGHT_MCP_ISOLATED PLAYWRIGHT_MCP_IDLE_TIMEOUT CREDO_BROWSER_GATE XDG_DATA_HOME
mkdir -p "$CLAUDE_CONFIG_DIR/sessions" "$CREDO_PLAYWRIGHT_LOGIN_DIR"
printf '{"pid":100,"sessionId":"aaaa1111-x","name":"alice"}' > "$CLAUDE_CONFIG_DIR/sessions/100.json"
printf '{"pid":200,"sessionId":"bbbb2222-x","name":"bob"}' > "$CLAUDE_CONFIG_DIR/sessions/200.json"
printf 'not json' > "$CLAUDE_CONFIG_DIR/sessions/300.json"

FREE='{"ram_used_percent":40,"host_ram_used_percent":50,"max_ram_percent":80}'
FULL='{"ram_used_percent":40,"host_ram_used_percent":91,"max_ram_percent":80}'
NAV=mcp__plugin_playwright_playwright__browser_navigate
LOGIN_NAV=mcp__playwright-login__browser_navigate

# Session 100 (own, the hook runs as pid 111) and 200, each with an idle server.
base() {
    cat <<EOF
1 0 100 10:00 /sbin/init
100 1 300000 01:00:00 /usr/bin/claude -r
110 100 700 00:00 /bin/bash hook
111 110 700 00:00 python3 credo-playwright.py hook
120 100 2000 50:00 npm exec @playwright/mcp@latest
121 120 700 50:00 sh -c playwright-mcp
122 121 60000 50:00 node /home/myuser/.npm/_npx/1/node_modules/.bin/playwright-mcp
200 1 300000 2-01:00:00 /usr/bin/claude -r
222 200 60000 50:00 node /home/myuser/.npm/_npx/1/node_modules/.bin/playwright-mcp
EOF
}
OTHER_BROWSER='230 222 204800 01:05:00 /opt/google/chrome/chrome --user-data-dir=/tmp/x
231 230 102400 01:05:00 /opt/google/chrome/chrome --type=renderer'
OWN_BROWSER='130 122 204800 03:00 /home/myuser/.cache/ms-playwright/chromium-1/chrome --user-data-dir=/tmp/y'

hook() { # tool resources -> "allow" or the deny reason
    local out
    out="$(printf '{"tool_name":"%s","tool_input":{}}' "$1" | CREDO_PLAYWRIGHT_RESOURCES="$2" python3 "$TOOL" hook 2>&1)" || { echo "exit-$?"; return; }
    [ -n "$out" ] || { echo allow; return; }
    printf '%s' "$out" | jq -r '.hookSpecificOutput | select(.permissionDecision == "deny") | .permissionDecisionReason'
}

echo ">>> RAM gate"
base > "$TMP/ps"
check "enough RAM: a new browser may start" allow "$(hook "$NAV" "$FREE")"
r="$(hook "$NAV" "$FULL")"
contains "RAM short: denied with the numbers" "91% used, 9% free" "$r"
contains "RAM short, nothing open" "No other Playwright browser is open" "$r"
{ base; echo "$OTHER_BROWSER"; } > "$TMP/ps"
r="$(hook "$NAV" "$FULL")"
contains "RAM short: names the session with an open browser" "bob (open for 65 min, 300 MB)" "$r"
check "enough RAM: the browser of another session does not matter" allow "$(hook "$NAV" "$FREE")"
{ base; echo "$OWN_BROWSER"; } > "$TMP/ps"
check "the own open browser is never held up" allow "$(hook "$NAV" "$FULL")"
LOGIN_SERVER="125 100 60000 50:00 node /x/node_modules/.bin/playwright-mcp --user-data-dir $CREDO_PLAYWRIGHT_LOGIN_DIR"
echo "$LOGIN_SERVER" >> "$TMP/ps"
contains "the own normal browser does not cover the login one" "RAM is short" "$(hook "$LOGIN_NAV" "$FULL")"
base > "$TMP/ps"
check "browser_close always passes" allow "$(hook mcp__plugin_playwright_playwright__browser_close "$FULL")"
check "other tools are ignored" allow "$(hook Bash "$FULL")"
check "other MCP servers are ignored" allow "$(hook mcp__other__browser_navigate "$FULL")"
check "switched off" allow "$(CREDO_BROWSER_GATE=off hook "$NAV" "$FULL")"

echo ">>> login profile"
sed "s|^222 .*|222 200 60000 50:00 node /x/node_modules/.bin/playwright-mcp --user-data-dir $CREDO_PLAYWRIGHT_LOGIN_DIR|" <(base) > "$TMP/ps"
check "the other login server without a browser holds nothing" allow "$(hook "$LOGIN_NAV" "$FREE")"
echo "$OTHER_BROWSER" >> "$TMP/ps"
r="$(hook "$LOGIN_NAV" "$FREE")"
contains "held by another session: denied with its name" "in use by session bob" "$r"
check "the normal server is not affected by the login lock" allow "$(hook "$NAV" "$FREE")"
contains "status names the holder" "login_holder=bob" "$(python3 "$TOOL" status)"
base > "$TMP/ps"
ln -s "box-1-1" "$CREDO_PLAYWRIGHT_LOGIN_DIR/SingletonLock"
check "a stale lock file with a reused pid does not block" allow "$(hook "$LOGIN_NAV" "$FREE")"
{ base; echo "$LOGIN_SERVER"; echo '230 125 204800 03:00 /opt/google/chrome/chrome'; } > "$TMP/ps"
check "the own login browser is never held up" allow "$(hook "$LOGIN_NAV" "$FULL")"
contains "the own login browser does not cover the normal one" "RAM is short" "$(hook "$NAV" "$FULL")"

echo ">>> servers whose browser cannot be seen: no RAM check"
server() { # the own server line becomes $1
    base | grep -v "^12[012] " > "$TMP/ps"
    printf '122 100 60000 50:00 %s\n' "$1" >> "$TMP/ps"
}
base | grep -v "^12[012] " > "$TMP/ps"
check "no local server process (HTTP server)" allow "$(hook "$NAV" "$FULL")"
for opt in "--cdp-endpoint http://127.0.0.1:9222" "--endpoint x" --extension "--config /tmp/c.json"; do
    server "node /x/node_modules/@playwright/mcp/cli.js $opt"
    check "server with $opt" allow "$(hook "$NAV" "$FULL")"
done
server "node /x/node_modules/@playwright/mcp/cli.js"
check "attached through the env" allow "$(PLAYWRIGHT_MCP_CDP_ENDPOINT=http://x hook "$NAV" "$FULL")"
contains "the same server without it is checked" "RAM is short" "$(hook "$NAV" "$FULL")"
for cmd in "bun /x/node_modules/@playwright/mcp/cli.js" "/opt/my tools/node /x/node_modules/.bin/playwright-mcp" \
'"C:\Program Files\nodejs\node.exe" C:\x\@playwright\mcp\cli.js'; do
    server "$cmd"
    contains "recognised without a browser: ${cmd%% *}" "RAM is short" "$(hook "$NAV" "$FULL")"
    echo "$OWN_BROWSER" >> "$TMP/ps"
    check "own open browser: ${cmd%% *}" allow "$(hook "$NAV" "$FULL")"
done
{ base; echo '130 122 9 03:00 /opt/google/chrome/chrome --user-data-dir=/home/myuser/.cache/ms-playwright-mcp/x'; } > "$TMP/ps"
check "a browser with a profile below ms-playwright-mcp is no server" allow "$(hook "$NAV" "$FULL")"

{ base | grep -v "^12[12] "; echo '121 120 9 1 node ./cli.js'; echo '130 121 9 03:00 /opt/google/chrome/chrome'; } > "$TMP/ps"
check "own open browser below a wrapper that does not name the package" allow "$(hook "$NAV" "$FULL")"
{ base | grep -v "^12[012] "; echo '126 100 9 1 /bin/bash -c grep -r @playwright/mcp .'; echo '127 126 9 1 grep -r @playwright/mcp .'; } > "$TMP/ps"
check "a command that only names the package is no server" allow "$(hook "$NAV" "$FULL")"

echo ">>> fail-safe: the hook allows when something is missing"
base > "$TMP/ps"
check "own session unknown" allow "$(CREDO_PLAYWRIGHT_PID=1 hook "$NAV" "$FULL")"
check "no process list" allow "$(CREDO_PLAYWRIGHT_PS="$TMP/none" hook "$NAV" "$FULL")"
check "broken resource answer" allow "$(hook "$NAV" "{")"
check "RAM not readable" allow "$(hook "$NAV" '{"ram_used_percent":null,"host_ram_used_percent":null}')"
check "broken input" "" "$(echo nonsense | python3 "$TOOL" hook 2>&1)"
check "a parent loop in the process list ends" allow "$(printf '111 112 1 0 a\n112 111 1 0 b\n' > "$TMP/ps"; hook "$NAV" "$FULL")"

echo ">>> enable"
S="$CLAUDE_CONFIG_DIR/settings.json"
base > "$TMP/ps"
contains "status before" "isolated=off" "$(python3 "$TOOL" status)"
printf '{"model":"x","env":{"FOO":"1"},"z":[1]}' > "$S"
out="$(python3 "$TOOL" enable)"
check "enable: exit" 0 "$?"
check "both values set, the rest and the key order kept" \
    '{"model":"x","env":{"FOO":"1","PLAYWRIGHT_MCP_ISOLATED":"true","PLAYWRIGHT_MCP_IDLE_TIMEOUT":"600000"},"z":[1]}' "$(jq -c . "$S")"
b="$(printf '%s\n' "$out" | sed -n 's/^backup=//p')"
check "the backup has the old bytes" '{"model":"x","env":{"FOO":"1"},"z":[1]}' "$(cat "$b")"
st="$(python3 "$TOOL" status)"
contains "status after" "isolated=on" "$st"
contains "status: the running session lacks it" "restart_needed=yes" "$st"
iso() { PLAYWRIGHT_MCP_ISOLATED=true python3 "$TOOL" status; }
contains "status: env is new, but the own server is older than the setting" "restart_needed=yes" "$(iso)"
sed '/^12/s/ 50:00 / 00:00 /' <(base) > "$TMP/ps"
echo "$OTHER_BROWSER" >> "$TMP/ps"
contains "status: own server started after the setting, an old one of another session does not matter" "restart_needed=no" "$(iso)"
command rm -f "$CLAUDE_CONFIG_DIR/credo/playwright-enabled"
base > "$TMP/ps"
contains "status: time of the setting unknown, no browser open" "restart_needed=unknown" "$(iso)"
{ base; echo "$OWN_BROWSER"; } > "$TMP/ps"
contains "status: time unknown, but the open browser has an own profile" "restart_needed=no" "$(iso)"
sed 's|^\(122 .*playwright-mcp\)$|\1 --isolated|' <(base) > "$TMP/ps"
contains "status: a server started with --isolated needs no restart" "restart_needed=no" "$(iso)"
base > "$TMP/ps"
echo '130 122 9 03:00 /opt/google/chrome/chrome --user-data-dir=/home/myuser/.cache/ms-playwright-mcp/mcp-chrome-1234567' >> "$TMP/ps"
contains "status: own browser on the shared profile" "restart_needed=yes" "$(iso)"
contains "status: the shared profile is marked" "alice (open for 3 min) shared-profile" "$(iso)"
base > "$TMP/ps"
contains "second enable changes nothing" "already set" "$(python3 "$TOOL" enable)"
check "no second backup" 1 "$(find "$CLAUDE_CONFIG_DIR" -name 'settings.json.credo-bak.*' | wc -l | tr -d ' ')"
printf '{"env":{"PLAYWRIGHT_MCP_IDLE_TIMEOUT":"5"}}' > "$S"
contains "an own value is kept" "kept PLAYWRIGHT_MCP_IDLE_TIMEOUT=5" "$(python3 "$TOOL" enable)"
check "own value still there" 5 "$(jq -r .env.PLAYWRIGHT_MCP_IDLE_TIMEOUT "$S")"
for bad in '{broken' '[1]' '{"env":[]}'; do
    printf '%s' "$bad" > "$S"
    python3 "$TOOL" enable >/dev/null 2>&1
    check "unusable settings ($bad): exit 2" 2 "$?"
    check "unusable settings ($bad): untouched" "$bad" "$(cat "$S")"
done
command rm -f "$S"
python3 "$TOOL" enable >/dev/null
check "a missing settings.json is created" true "$(jq -r .env.PLAYWRIGHT_MCP_ISOLATED "$S")"

echo ">>> login-add"
mkdir -p "$TMP/bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"\nexit "${STUB_RC:-0}"\n' "$TMP" > "$TMP/bin/claude"
chmod +x "$TMP/bin/claude"
contains "registers the server" "registered playwright-login" "$(PATH="$TMP/bin:$PATH" python3 "$TOOL" login-add)"
check "own env values and the fixed profile are passed" \
    "mcp add -s user playwright-login -e PLAYWRIGHT_MCP_ISOLATED=false -e PLAYWRIGHT_MCP_IDLE_TIMEOUT=0 -- npx @playwright/mcp@latest --user-data-dir $CREDO_PLAYWRIGHT_LOGIN_DIR" \
    "$(tr '\n' ' ' < "$TMP/args" | sed 's/ $//')"
STUB_RC=1 PATH="$TMP/bin:$PATH" python3 "$TOOL" login-add >/dev/null 2>&1
check "a failing claude command: exit 2" 2 "$?"
printf '{"mcpServers":{"playwright-login":{}}}' > "$CLAUDE_CONFIG_DIR/.claude.json"
contains "already registered" "already registered" "$(PATH="$TMP/bin:$PATH" python3 "$TOOL" login-add)"
contains "status shows the server" "login_server=on" "$(python3 "$TOOL" status)"
python3 "$TOOL" nonsense >/dev/null 2>&1
check "bad argument: exit 1" 1 "$?"

echo ">>> wiring"
check "hooks.json runs the hook for Playwright tools" 1 "$(jq '[.hooks.PreToolUse[] | select(.matcher == "mcp__.*playwright.*__browser_.*") | .hooks[] | select(.command | contains("credo-playwright.py\" hook"))] | length' "$SCRIPT_DIR/../hooks/hooks.json")"

printf 'passed: %s, failed: %s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
