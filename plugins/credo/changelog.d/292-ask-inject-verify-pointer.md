---
bump: patch
---

### Fixed

- The `[credo-ask]` text injected at session start and on every prompt now points at the
  credo verify skill for typed codes, the open-codes footer and all verify work, with the
  rule to load the skill first when its text is not in context (e.g. after a compact). It
  also names the veto anchors: the `### ✋✋ Vn · Veto possible: ... ✋✋` heading, the own
  `**✋: Vn**` footer part, and that a V code is never a question. Both hooks share one
  definition (`hooks/credo-ask-text.sh`).
