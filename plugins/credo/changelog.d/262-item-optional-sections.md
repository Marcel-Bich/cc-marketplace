---
bump: minor
---

### Added

- Optional item sections in the template and the items skill. `## Abstract` (at most 3
  sentences, directly after the frontmatter), `## Current state` (the baseline, mainly for
  bugs and optimizations) and `## Risks and trade-offs` (trade-offs, risks and a
  `Manual steps after deploy` list), the last two between Requirement (verbatim) and
  Success Criteria (= DoD). They are agent summaries and never binding; the verbatim
  requirement stays authoritative and the success criteria are the only target. There is no
  target-state section.
- Only the main agent decides per item which optional sections make sense and fills them.
  Subagents (builders, auditors, clarify agents) never add them and at most report a strong
  need; the subagent priming and the orchestration brief rules say so. The full-body
  reconciliation sweep covers the optional sections.
- The audit checks that every listed manual step after deploy is documented (README,
  CHANGELOG, release note or the done report; an undocumented one is MAJOR). It never judges
  against Abstract or Current state, and an empty or missing optional section is no finding.
