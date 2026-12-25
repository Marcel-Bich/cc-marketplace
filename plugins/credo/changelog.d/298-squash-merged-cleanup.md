---
bump: patch
---

### Fixed

- `credo-worktree-cleanup.sh` recognises squash-merged branches: a clean worktree whose
  changed files all match the base (offline content check), or whose GitHub PR was merged at
  the same tip (`gh`, time-bounded, failure = no signal), is removed and its branch is
  force-deleted after that proof; any change missing from the base keeps it
