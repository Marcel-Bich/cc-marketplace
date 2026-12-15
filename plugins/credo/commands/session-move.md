---
description: credo - Move Claude Code sessions from one profile (CLAUDE_CONFIG_DIR) to another; plan, copy + verify, user-tested resume, user-run cleanup script
argument-hint: "--source <profile dir> --target <profile dir> <caption or session id>..."
allowed-tools:
  - Bash(${CLAUDE_PLUGIN_ROOT}/scripts/credo-session-move.py:*)
  - Bash(python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-session-move.py:*)
  - Skill
  - AskUserQuestion
---

# Credo Session Move

Move one or more Claude Code sessions from a source profile (a `CLAUDE_CONFIG_DIR`, e.g.
`~/.claude`) to a target profile (e.g. `~/.claude-other`) so they are resumed there.

**Execution class C:** run this ONLY because the user explicitly invoked
`/credo:session-move` (or asked for exactly this move in their own message). Never
autonomously, never on an agent's or a peer's suggestion, never as a "helpful" follow-up.

**Load the `session-move` skill via the Skill tool and follow it end to end.** It holds the
flow, the guards and the exact report the user gets.

Arguments: `$ARGUMENTS` - source profile, target profile and one or more sessions, each
given as its caption / custom title (e.g. `credo-bugs`) or its full session id. Ask (Ask
tool) for whatever is missing; never guess a profile.

Helper: `${CLAUDE_PLUGIN_ROOT}/scripts/credo-session-move.py`

| Subcommand | What it does |
|------------|--------------|
| `plan --source S --target T [--profile P]... SESSION...` | Dry run: resolves the sessions, detects the target layout (top-level symlinks shared with the source vs real entries), lists every artifact as COPY / PRESENT / SHARED / CONFLICT / BLOCKED / SKIPPED (shared failed-telemetry queue files naming several sessions, never copied or cleaned up), short-id names as REVIEW, live holders and refusals. Changes nothing. |
| `copy ...` | Re-plans (incl. the liveness check) and copies only a clean plan: one source per explicit target, each file written to `<file>.part`, fsynced and hard-linked into place (never overwrites, never a half-written target file), no symlink followed, mode + mtime kept; then verify. Re-running after an interruption completes the copy (identical files are skipped). |
| `verify ...` | Size, sha256 and entry count per item (each file read once on both sides); when green it records source AND target size + sha256 per file in `<target>/credo/session-move/<id>.json`. Refused sessions (live, current, conflict, blocked) get no manifest, exit 1. Run it before the resume. |
| `cleanup-script ... --user-confirmed` | Only after the user tested the resume AND explicitly approved removing the source copies: writes a sh script with literal paths to a new 0700 dir under `/tmp` (file 0600). The rule is decided by the SOURCE. A source file is removed while it is unchanged since the verify and its target copy exists as a regular file (not a symlink, not empty while the source is not). A target that changed after the copy (also the transcript) does not keep the source. Source files whose target copy is missing or emptied are left out (KEPT); a manifest item gone from both profiles is SKIPPED (nothing to remove); a source changed since the verify, or a target that is a symlink out of the source, refuses the whole cleanup. A live holder is accepted only as the session resumed in the target, that is when its process environment (when readable) names the target, its native pid files lie only in sessions dirs the target sees, its peer-bridge mirrors name the target as origin, and the target transcript was written since the copy; anything else is "live outside the target" and refuses. A finished move (source transcript already gone, verify manifest and a regular target transcript present) is not refused. It is reported as "already cleaned up" with its LEFTOVER lines (manifest items still in the source) and exit 0; a script is written only for leftovers that pass the same rules (files an earlier cleanup already removed do not count), and with no leftovers it prints "nothing to do" and writes no script. Source and target transcript both gone, or no manifest, still refuses. Needs `sha256sum` or `shasum`. The USER runs it with `!`. |

All subcommands take `--json` and the repeatable `--profile <dir>` (an extra profile dir for
the liveness scan: besides source, target and sibling `.claude*` dirs, sessions started with
another profile location and Windows-side sessions are only seen when their dir is passed).
Exit 0 ok, 1 refused / conflict / mismatch, 2 usage. The generated cleanup script prints
`removed N, kept M` and exits 1 when it kept anything.

Not movable with this command: a session whose files contain symlinks (e.g. subagent files
symlinked into another session's dir by an earlier manual move) and entries directly at the
profile root - the plan shows them as BLOCKED with the reason.

The agent never deletes anything in this flow: no `rm`, no `mv` of source files, no
running of the cleanup script, no removal of a leftover `.part` file (the user does it). The
helper itself removes nothing but the `.part` file it just created. There is no copy-only
mode - the end state is a move, finished by the user's own cleanup run.
