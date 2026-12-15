---
bump: patch
---

### Changed

- `/credo:self-reload` is harmless and runs without a question in every session mode:
  `run --auto [--update]` is no longer refused outside autonomous mode. Every pane guard
  stays (own pane only, idle, empty input field, no dialog, Ask, permission prompt or menu
  open). `--user-confirmed` is still accepted as the older spelling; `run` without a flag
  is still refused (exit 3).
- The command execution classes (SessionStart knowledge text, `/credo:session-init`,
  README) start with a clear "[A] harmless, no question in any mode" group: session-init,
  project (show only), explain, self-reload, the read-only `check` / `status` of the self
  tools, and the read-only `status` / `check --no-install` / `whoami` / `netinfo` / `pairs`
  of peer-lan and `status` of peer-remote. self-restart, self-compact and every [B] / [C]
  command keep their gates.
