---
bump: minor
---

### Added

- WSL: `credo-cleanup.py win-tmp` gives a session its own folder in the Windows temp folder, for files a
  Windows program must read. `own-rm` cleans it like the session TMPDIR, no matter what created the
  content, and the sweep removes it after the session ended. Other files there stay protected.
