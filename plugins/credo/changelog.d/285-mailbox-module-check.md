---
bump: patch
---

### Fixed

- Remote bridge: a partial scripts copy (for example only the changed files copied to the
  mailbox) no longer starts and then fails every few seconds with a bare
  ModuleNotFoundError. `serve` checks every local credo module it and the scripts it loads
  (credo-peer-lan.py) import, computed from their import statements, and refuses to start
  with the missing file named and the update rule (copy the whole credo/ folder); `start`
  on the PC refuses the same way instead of reporting "on"
- Remote bridge: `status` shows a `modules:` line (ok or the missing files), and log lines
  for a runtime failure caused by a missing credo module name the file and the update rule

### Changed

- The mailbox update docs say to never copy only the changed scripts: a new credo version
  may add modules
