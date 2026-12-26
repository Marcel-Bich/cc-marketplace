---
bump: patch
---

### Fixed

- Temp dir cleanup: a dead socket no longer keeps its folder only because another program uses a
  socket of the same name in a different place.
