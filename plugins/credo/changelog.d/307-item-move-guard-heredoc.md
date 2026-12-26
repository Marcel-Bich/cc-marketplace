---
bump: patch
---

### Fixed

- Item move guard: archiving a file below `.credo/process/` or `/tmp/` with a date in its name is no
  longer blocked only because a heredoc or a listing in the same command names an item path. This
  holds only when every step of the command is on a short list of harmless steps; everything else
  stays blocked as before.
