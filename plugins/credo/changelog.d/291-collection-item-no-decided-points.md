---
bump: patch
---

### Fixed

- Collection items no longer collect points the owner already decided: every writer runs the
  decided-point check first, the subagent brief and the audit disposition carry the rule, and
  audit and compact-plus re-check open entries and remove decided ones with a History line
