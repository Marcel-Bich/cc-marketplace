---
description: credo - Opinionated review of a pull request (core principles, real bugs, real risks; no nitpicking), workflow PRs checked against the public marketplace and dogma sources
arguments:
  - name: pr
    description: The PR to review - a number (current repo), owner/repo#N, or a PR URL. Optional extra text is passed on as review focus.
    required: true
allowed-tools:
  - Read
  - Bash
  - Write
  - Edit
  - Grep
  - Glob
  - Skill
  - AskUserQuestion
  - Task
---

# Credo - PR Review

Run an opinionated review of the given pull request: what matters (core principles, real
bugs, real risks), no nitpicking. Workflow and behaviour PRs are reviewed against the public
reference sources (the marketplace repository and the dogma rules repository, default branch,
latest state, via a local mirror in the global credo cache); product code gets a normal
opinionated review with important findings only.

**Invoke the `pr-review` skill via the Skill tool** and follow it end to end. Pass along the
PR reference and any extra text as review focus. The skill holds the full flow (the optional
`/credo:pr-vetting` gate first, classification, parallel subagents, principle mapping, the
report with options and a ready-to-paste review text), the output location rules and the
guardrails.

Nothing is posted, approved, commented, labelled or changed on the PR without the owner
confirming that exact action. Execution class B: only on the user's explicit request.
