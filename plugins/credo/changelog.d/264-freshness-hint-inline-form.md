---
bump: patch
---

### Fixed

- The plugin-freshness hint shows the inline call forms the guards accept (`python3 "$(...)scripts/<file>.py"`,
  a `.sh` script run directly) and warns that `bash "$(...)..."` is blocked by CC Safety Net
