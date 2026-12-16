---
bump: minor
---

### Added

- GO-LIVE guide for extern projects: a local `.credo/go-live-guide.md` (template
  `templates/extern/go-live-guide.md`) says per outward action (review with decision kinds,
  comment, issue/idea/bug with format source, mandatory fields and labels, hand-over after a
  decision, marking, fallback) which write path and which steps the project wants; steps can
  be limited to decision kinds and marked "optional, if allowed"
- `/credo:setup-for-extern` Step 7 proposes the guide from the team docs and the connected
  project MCP tool names, the owner confirms; without a guide the default stays `gh`/`git`
  with no hand-over steps
- `credo-extern.sh` subcommands `guide-init`, `guide-set`, `guide-unset`, `guide`,
  `guide-sources`, `guide-steps` and `guide-check`; `status` and `preflight` report the guide
- The local-dev guard enforces the guide after go-live: `gh pr review`, `gh pr|issue comment`,
  `gh issue create`, label/project `gh pr|issue edit` (and `glab` equivalents) are denied when the guide
  names an MCP tool and no CLI for the action; MCP write tools of the guide's server pass only
  when the guide names them; a CLI fallback needs a `(GUIDE-FALLBACK: "<owner quote>")`
  History line
- `pr-review` and `pr-vetting` work through the guide step by step at go-live; the audit and
  the done gate check every required step with `guide-check`
