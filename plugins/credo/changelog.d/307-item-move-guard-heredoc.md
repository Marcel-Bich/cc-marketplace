---
bump: patch
---

### Fixed

- Item move guard: a copy, move or delete of other files is no longer blocked only because a
  Python or text heredoc, or another part of the same command, names an item path. This holds only
  when every operand is a plain path that cannot reach the item tree. Everything else that may move
  an item file stays blocked as before.
