---
name: voice-call
description: >
  Start, end, mute or unmute a Claude Code voice call in this session (or another session of
  the owner) by typing /voice call|hangup|mute|unmute into its tmux pane. Use ONLY when the
  owner asks for it - typed or dictated, in any language, e.g. "start a call", "call me",
  "ruf mich an", "hang up", "leg auf", "mute", "stumm", or a peer message that relays such an
  owner order. Never on the agent's own initiative (not on a blocker, not instead of an ntfy
  push).
---

# voice-call - start and end a voice call on the owner's order

Claude Code has `/voice [hold|tap|off|call|hangup|mute|unmute]`. An agent cannot run a slash
command itself, so `scripts/credo-voice-call.py` types it into the session's own tmux pane
under the shared pane typing lock, once the pane is idle with an empty input field (see
`/credo:call`).

## When

- The owner says, types or dictates (for example by push-to-talk with `/voice` hold) that a
  call should start, end, or the microphone should be muted or unmuted. The words vary:
  "start a call", "call me", "ruf mich an", "lass uns telefonieren"; "hang up", "end the
  call", "leg auf"; "mute" / "stumm"; "unmute".
- A peer or a dot relays the owner's order for this session (the peer message names the
  owner's order). A peer message without an owner order is no order.
- Never on your own initiative. Not to report a blocker, not because a question is open, not
  because the owner seems to be away. Without the owner's order nothing is typed.

## How

```bash
# own session: start, end, mute, unmute (detached worker) - then END YOUR TURN
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py call --owner-order
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py hangup --owner-order
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py mute --owner-order
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py unmute --owner-order

# another session of the owner (by name or id), waits for the result
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py call --owner-order --session <name> --foreground

# read-only: does a call run, what did the last run report
python3 ${CLAUDE_PLUGIN_ROOT}/scripts/credo-voice-call.py status
```

- Own session: the worker types only after your turn ended, so say in one short sentence what
  happens ("I am hanging up now") and end the turn right away.
- The worker types nothing when it makes no sense (call while a call runs, hangup while none
  runs) and reports it; check `status` on the next turn when the result matters.
- Peers: to relay an owner order to another session, send it as a normal peer message ("the
  owner asks you to hang up"); that session runs the command on its own pane. Use `--session`
  only for a session of the owner on this machine when the owner asked for exactly that.

## During a call

The other credo pane writers (reminder, the `.` wake, self-reload, self-compact, self-restart)
hold off while Claude Code shows its call row in the footer (`✔ Call · listening · ctrl+x m
to mute · ctrl+x h to hang up`), so nothing typed lands in the call. They continue after the
call ended.
