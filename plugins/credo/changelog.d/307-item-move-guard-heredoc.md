---
bump: patch
---

### Fixed

- Item move guard: a move, copy or delete of other files is no longer blocked only because a
  heredoc text or another part of the same command names an item path. Raw moves of item files stay
  blocked, also inside a heredoc that a shell runs.
