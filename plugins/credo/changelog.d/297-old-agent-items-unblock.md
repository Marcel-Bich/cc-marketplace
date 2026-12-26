---
bump: patch
---

### Fixed

- Unblock sweep: an old agent-created item (`clarify_owner: agent` without a provenance line in
  its History) returns from `3_blocked` to `2_go` when all its blockers are done, without an owner
  GO. Before, the move was refused and everything behind it stalled. Items with a sign of human
  ownership, and moves by hand, keep the GO gate.
