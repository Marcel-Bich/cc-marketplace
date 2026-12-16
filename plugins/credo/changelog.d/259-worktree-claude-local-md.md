---
bump: patch
---

### Fixed

- `credo-worktree-setup.sh` links `CLAUDE.local.md` into a new worktree by default (built-in
  list and dogma's default list), only when it exists in the main checkout and is ignored;
  absent or versioned, nothing is linked
