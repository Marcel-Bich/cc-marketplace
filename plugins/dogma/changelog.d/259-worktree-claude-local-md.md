---
bump: patch
---

### Fixed

- The default "Worktree files" list (`worktree-files.sh`) now also links `CLAUDE.local.md`,
  so the private rules of a repo whose `CLAUDE.md` is a versioned team file reach new
  worktrees; as for every entry, only when it exists in the main checkout and is ignored
