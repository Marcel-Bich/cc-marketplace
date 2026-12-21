---
description: credo - Start, end, mute or unmute a Claude Code voice call (/voice call|hangup|mute|unmute typed into a session's own tmux pane), only on the owner's order
arguments:
  - name: action
    description: call | hangup | mute | unmute | status (default call) [session name or id] (default the own session)
    required: false
allowed-tools:
  - Bash(${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py:*)
  - Bash(python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py:*)
---

# Credo Call

Claude Code has `/voice [hold|tap|off|call|hangup|mute|unmute]`; `/voice call` starts a voice
call with the session. An agent cannot run a slash command itself, so this command types it
into the session's own tmux pane, the same way `/credo:self-reload` types its commands.

Helper: `${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py`

## Owner rule

- **Only on the owner's order.** Invoking `/credo:call` is that order. Pass `--owner-order`;
  without it the helper refuses (exit 3, nothing started). An agent never starts a call on
  its own initiative, for example on a blocker instead of an ntfy push.
- Default target is the own session. A second argument names another live session of this
  user (name or id from the session registry); its pane must still belong to it.

## Run

Map the arguments: no argument or `call` -> `call`; `hangup`, `mute`, `unmute`, `status` as
given; a further argument -> `--session <it>`.

```bash
# own session: a detached worker types once the pane is idle - END YOUR TURN right after it
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py call --owner-order

# another session: wait in the foreground and report the result
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py hangup --owner-order --session <name> --foreground

# read-only: is a call running, what did the last run report
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py status [--session <name>]
```

| Action | What it does |
|--------|--------------|
| `call` | Types `/voice call`. Nothing is typed when a call already runs in that pane. |
| `hangup` | Types `/voice hangup`. Nothing is typed when no call runs. |
| `mute` / `unmute` | Types `/voice mute` / `/voice unmute` during a call. |
| `status` | Read-only: the target pane, whether a call runs there (and muted), the last result. |
| `cancel` | Stops the pending worker. |

The worker waits until the pane is idle with an empty input field and no dialog, holds the
pane typing lock (shared with the reminder, self-reload, self-compact, self-restart and
owner-type), types the command, checks it, presses Enter and waits for the result line
(`Started a call with Claude.`, `Ended the call.`, `Muted the microphone.`, `Unmuted the
microphone.`, or Claude Code's error line such as `No microphone found ...`). The marker
`<configdir>/credo/voice-call-<session-id>.json` records `done`, `unconfirmed`, `skipped`
(the call state changed while the worker waited, for example the owner hung up with
`ctrl+x h`; nothing typed) or `failed: ...`; a failure sends one ntfy push.

## While a call runs

Claude Code shows a footer row under the input box, e.g. `✔ Call · listening · ctrl+x m to
mute · ctrl+x h to hang up`. While it is there, the other credo pane writers (periodic
reminder, the `.` wake, self-reload, self-compact, self-restart) hold off and wait, so no
typed text lands in a running call. Only this command types during a call (hangup, mute,
unmute). The owner can also hang up with `ctrl+x h` and mute with `ctrl+x m`.
