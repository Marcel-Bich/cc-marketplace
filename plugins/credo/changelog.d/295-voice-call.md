---
bump: patch
---

### Added

- `/credo:call` and `scripts/credo-voice-call.py`: start, end, mute or unmute a Claude Code
  voice call by typing `/voice call|hangup|mute|unmute` into a session's own tmux pane under
  the shared pane typing lock, only on the owner's order (`--owner-order`), with the result
  line recorded; `status` reads the call state read-only
- `voice-call` skill: a dictated or typed owner order ("start a call", "hang up") runs the
  helper on the own pane; an agent never starts a call on its own initiative

### Changed

- While Claude Code shows its voice call row in the footer, the periodic reminder, the "."
  wake, self-reload, self-compact and self-restart hold off (`credo_pane_guard`
  `block_on_call`), so no typed text lands in a running call
