---
bump: patch
---

### Fixed

- The cross-profile peer bridge hook no longer runs into its 10 s timeout on
  `UserPromptSubmit`: it does its work in one Python process instead of forking grep and
  basename per descriptor (about 600 processes per run, 2-10 s on a loaded machine; now
  under 0.1 s), skips stale descriptors before reading them, scans a symlinked `sessions/`
  dir once, and stops at a time budget (`CREDO_PEER_BRIDGE_BUDGET`, default 2.5 s,
  at most 5 s, fail-open) with a hard stop 2-3 s later.
