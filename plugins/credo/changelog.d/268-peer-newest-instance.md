---
bump: patch
---

### Fixed

- Peer messages reach the newest instance of a session name: the LAN relay roster announces only live sessions (newest first), so the mirror row of a restarted session's old instance disappears on every peer, and a message that still reaches the old instance is delivered to its newer instance (same profile and caption, exactly one candidate)
- The cross-profile peer bridge no longer mirrors (and prunes its mirror of) a descriptor whose pid was reused by another process after that session ended or restarted
- A new `[credo-peer]` PostToolUse hint on `SendMessage`: when Claude Code reports a new session under a previously used name, the agent re-sends what went to the old instance since the restart to the new one without asking the user (same name only); the peer etiquette states the newest-instance rule
