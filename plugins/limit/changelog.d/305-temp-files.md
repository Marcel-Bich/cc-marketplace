---
bump: patch
---

### Fixed

- Temp files no longer pile up: a scan or state write that is cancelled (the statusline gets
  stopped during a render) removes its own temp files. What a hard kill leaves behind is removed
  once a day by the background scan, only files of this plugin and this user that are older than
  one day.
- The debug log (`CLAUDE_MB_LIMIT_DEBUG`) no longer grows without a limit. Above 10 MB it is cut
  to its newest 5 MB.
