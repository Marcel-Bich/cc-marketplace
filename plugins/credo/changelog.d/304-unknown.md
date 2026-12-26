---
bump: patch
---

### Changed

- `credo-playwright.py status` says `restart_needed=unknown` instead of `no` when it cannot tell whether the
  running browser server is older than the setting (set by hand, or native Windows).
