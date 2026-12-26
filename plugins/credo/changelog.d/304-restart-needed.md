---
bump: patch
---

### Fixed

- `credo-playwright.py status` said no restart is needed although the browser server of the session was
  older than the setting and still used the shared profile. It now checks the running server, and
  marks an open browser on the shared profile with `shared-profile`.
