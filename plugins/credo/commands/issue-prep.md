---
description: credo - Prepare an issue, idea or bug report locally (duplicate search, clean draft in the project's format, audit) and publish it only at the item's GO-LIVE, through the project's GO-LIVE guide
arguments:
  - name: topic
    description: What the issue is about - a short description, an item id, or notes. Optional "idea" or "bug" selects that kind (default issue).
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

# Credo - Issue Prep

Prepare an issue (or an idea or bug report) for a project locally, so complete that the
reader (a person or, in a cloud-agent project, an agent) can act on it without questions,
and publish it only at the item's go-live.

**Invoke the `issue-prep` skill via the Skill tool** and follow it end to end. Pass along the
topic and any extra text. The skill holds the full flow (item, duplicate search, the draft in
the format the project's GO-LIVE guide names, the cleanliness check, the audit by a
non-builder, the go-live through the guide's write path), the output location rules and the
guardrails.

Nothing is created, labelled, put on a board or handed to an agent without the owner
confirming that exact action. Execution class B (only on the user's explicit request).
