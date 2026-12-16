---
bump: patch
---

### Fixed

- Typed codes (T, Q, V) no longer run backwards inside one conversation. `credo-code-next.sh`
  resolves its counter as `CREDO_DIR` > session pin > cwd `.credo/` > a git repo without
  `.credo/` (its own counter in `<git common dir>/credo/code-counters`, shared by the repo's
  worktrees, never a versioned file) > the profile counter, now only for hubs and folders
  outside a repo. A repo that gets `.credo/` later continues above its old repo counter.
  A pin on a git repo without `.credo/` uses that repo counter too (no untracked `.credo/`
  is created), and a read-only git dir falls back to the profile counter
- A per-session ledger (`<profile>/credo/code-sessions/<session id>`) remembers the highest code
  per type of the conversation; every draw continues above it, the new `carry` mode raises the
  target counter to it, `/credo:project` runs it right after the pin, and the Stop-hook
  reconcile carries it before it checks the reply (a carried code is no hand-issued code)
