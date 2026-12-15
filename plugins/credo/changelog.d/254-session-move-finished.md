---
bump: patch
---

### Changed

- session-move `cleanup-script` reports a finished move (source transcript already removed, verify manifest and target transcript present) as "already cleaned up" with its leftovers and exit 0 instead of REFUSED
  (a script is written only for leftovers that pass the same rules; no leftovers prints "nothing to do"; source and target transcript both gone still refuses)
