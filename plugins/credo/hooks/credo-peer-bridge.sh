#!/usr/bin/env bash
#
# credo-peer-bridge.sh
#
# Cross-profile peer discovery bridge.
#
# Claude Code discovers local peer sessions (ListAgents / SendMessage) by reading
# session descriptor files under "<CLAUDE_CONFIG_DIR>/sessions/". Sessions started
# under a DIFFERENT profile (a different CLAUDE_CONFIG_DIR, e.g. ~/.claude vs
# ~/.claude-private) register in a different sessions/ dir and are therefore
# invisible to each other - even though the inbox sockets all live in one shared
# runtime dir and the transport works fine across profiles.
#
# This hook makes cross-profile peers discoverable by mirroring the LIVE descriptor
# of every sibling-profile session into the current profile's sessions/ dir as a
# regular file, tagged with an ownership marker. (Symlinks are NOT honored by the
# discovery reader - it only enumerates regular files - so a real copy is required.)
#
# The resume picker is unaffected: /resume reads transcripts under projects/, never
# sessions/, so a mirrored descriptor without a local transcript never appears there.
# Work and private history stay fully separate.
#
# SAFETY (highest priority):
#   - Only ever removes files that carry our ownership marker as a real top-level
#     JSON key ("credoPeerBridge"), plus leftover v1 symlinks that point into a
#     sibling sessions/ dir, plus our own temp files from dead runs. A real local
#     descriptor is a regular file WITHOUT the marker key and is never touched. If
#     the CLI ever reuses a pid and overwrites one of our copies, the marker is gone
#     with it, so we no longer consider that file ours.
#   - Never removes directories, never touches anything outside <config>/sessions/.
#   - Always exits 0 so a failure can never surface as a hook error.
#
# Caveat: the descriptor format is internal to Claude Code and undocumented; a future
# version may change it. This bridge is fail-safe - if that happens, at worst peers
# stop appearing; nothing is corrupted. Disable anytime with CREDO_PEER_BRIDGE=0.

#
# Speed (UserPromptSubmit, PostToolUse and SessionStart all have a 10 s timeout): the
# work runs in ONE Python process (scripts/credo-peer-bridge.py) instead of a shell loop
# that forked grep/basename per descriptor and marker. It has a time budget of
# CREDO_PEER_BRIDGE_BUDGET seconds (default 2.5, at most 5): at the deadline it stops and
# leaves the rest for the next run (fail-open). As a hard backstop the process is killed
# 2-3 s after the budget (coreutils timeout, not on native Windows). No locks, no network.

# Intentionally NO `set -e`: runs on every prompt/tool, must never abort a turn.

case "${CREDO_PEER_BRIDGE:-1}" in
  0|false|no|off) exit 0 ;;
esac

cur_cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
cur_cfg="${cur_cfg%/}"
[ -d "$cur_cfg/sessions" ] || exit 0

hook_dir="$(dirname "${BASH_SOURCE[0]}")"
script="$hook_dir/../scripts/credo-peer-bridge.py"
[ -f "$script" ] || exit 0

# python3 is required to inject/verify the marker as structured JSON; fail-safe if absent
# (or only the Windows Store alias stub, see credo-python-lib.sh).
# shellcheck source-path=SCRIPTDIR source=credo-python-lib.sh
. "$hook_dir/credo-python-lib.sh" 2>/dev/null || exit 0
credo_find_python || exit 0

budget="${CREDO_PEER_BRIDGE_BUDGET:-2.5}"
case "$budget" in
  ''|*[!0-9.]*|*.*.*) budget=2.5 ;;
esac
# backstop in whole seconds: the budget's integer part + 1 (rounding up) + 2 (interpreter start)
# (budget capped at 5 s so budget + backstop stays below the 10 s hook timeout)
whole="${budget%%.*}"
[ "$(( 10#${whole:-0} ))" -ge 5 ] && { budget=5; whole=5; }
hard=$(( 10#${whole:-0} + 3 ))

case "${OSTYPE:-}" in
  msys*|cygwin*) stop=() ;;   # timeout.exe of Windows is no coreutils timeout
  *) if command -v timeout >/dev/null 2>&1; then stop=(timeout -k 1 "$hard"); else stop=(); fi ;;
esac

"${stop[@]}" "$CREDO_PYTHON" "$script" "$cur_cfg" "$HOME" "$budget" </dev/null >/dev/null 2>&1

exit 0
