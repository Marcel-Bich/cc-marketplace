---
bump: patch
---

### Fixed

- Extern mode: a GO-LIVE History line with a date after the quote,
  `(GO-LIVE: "<owner quote>" 2026-01-02)`, now counts as go-live for `credo-extern.sh go-live`
  and the local-dev guard (also for `GUIDE-FALLBACK` lines); other trailing text still does not
