# GO-LIVE guide (local, extern mode)

<!--
How this project writes to the outside. Local only: this file lives in the git-excluded
.credo/ and is read by credo's skills, the extern guard and the audit.

At GO-LIVE every outward action runs through the write path and the steps of its section,
step by step. The guard allows only the write paths named here: when a section names an
MCP tool, the matching direct gh/glab command is denied for that action; an MCP write
tool of a server named here passes only when this guide names it.

Format, one entry per line:
  - <key>: <value>
  - step: <what to do>                          a step of the action
  - step [request-changes]: <what to do>        only for these decision kinds
  - step: <what to do> (optional, if allowed)   may be skipped with a note (for example
                                                when the person lacks the right for it)
Write MCP tools with their full name (mcp__<server>__<tool>), as the agent lists them.
"none" means: not used. A missing section or a missing guide means the default: gh/git,
no hand-over steps.

Fictive example of a filled guide:
  ## review
  - path: mcp__acme__review_post
  - decisions: approve, request-changes, comment
  ## issue
  - path: mcp__acme__create_issue
  - search: mcp__acme__issues_search
  - format: docs/ISSUE-FORMAT.md
  - fields: title, problem, acceptance criteria
  - labels: type:feature
  ## handover
  - path: mcp__acme__issue_update
  - step [request-changes]: remove label `needs-human` with mcp__acme__issue_update
  - step: set board field owner=agent with mcp__acme__board_set (optional, if allowed)
  - step [request-changes]: start rework with mcp__acme__rework_start
  ## marking
  - footer: none (the project MCP appends its own marking)
  ## fallback
  - path: gh
  - note: only with the owner's words, recorded as (GUIDE-FALLBACK: "<quote>")
-->

## review

<!-- Post a pull request review: write path and the decision kinds the project uses. -->
- path: gh pr review
- decisions: approve, request-changes, comment

## comment

<!-- A comment on a pull request or issue. -->
- path: gh pr comment, gh issue comment

## issue

<!-- Create an issue: write path, template or format source, mandatory fields, labels,
     and the read tool that searches for duplicates before the draft (search).
     Sections "## idea" and "## bug" take the same keys; when they are missing, ideas and
     bugs follow this section. -->
- path: gh issue create
- format: none
- fields: title, body
- labels: none
- search: none

## handover

<!-- What happens after a decision (review or vetting): set or remove a label, set a
     board field, trigger rework. Its path is the write path for these changes. -->
- path: gh pr edit, gh issue edit

## marking

<!-- A footer or marking every outward text carries; "none" when the write path adds
     its own marking or the project wants none. -->
- footer: none

## fallback

<!-- What to do when the write path is unavailable. A CLI fallback (gh, glab) is
     allowed by the guard only for an item whose History holds the owner's words:
     - <date> (GUIDE-FALLBACK: "<owner quote>") -->
- path: none
- note: stop and ask the owner
