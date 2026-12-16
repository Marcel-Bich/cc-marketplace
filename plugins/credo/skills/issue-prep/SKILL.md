---
name: issue-prep
description: Use when the user wants to prepare an issue, idea or bug report for a project before it goes out - search for duplicates with the project's read tools, write the complete draft locally in the format the project's GO-LIVE guide names (for cloud-agent projects so complete that an agent can implement it without questions), check it for credo traces and personal data, have it audited by a non-builder, and create it only at the item's go-live through the guide's write path (labels, board, marking). Creates nothing outward without the owner's confirmation of that exact action.
---

# Issue Prep

Prepare an issue, idea or bug report locally and publish it only at the item's go-live. The
command `/credo:issue-prep` is a thin wrapper; this skill holds all logic.

This skill states only what is specific to issue preparation. It reuses the `pr-review`
skill for the item-id logic, the two-layer output, the trace grep and the go-live; read
those sections there instead of repeating them. Everything else (orchestration,
prompt-injection awareness, honesty, the item workflow) follows the credo defaults.

Project-specific things (the write path or MCP tool, the read tool for the duplicate search,
the format or template, mandatory fields, labels, board steps, marking) come only from the
project's GO-LIVE guide (`.credo/go-live-guide.md`) and the project's own docs, never from
this skill. Without a guide the default applies: `gh issue list` / `gh search issues` to read,
`gh issue create` to write, no hand-over steps.

## Inputs

- The topic (text, notes, or an item id) and the kind: `issue` (default), `idea` or `bug`.
  The kind is the guide action; `idea` and `bug` use the guide's `issue` section when they
  have none of their own.
- Project state, read first:

  ```bash
  ls -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/plugins/cache/*/credo/*/scripts/credo-extern.sh | sort -V | tail -1
  bash <that path> status <repo>              # enabled, workflow (cloud-agent | local)
  bash <that path> guide <repo>               # exit 3: no guide, the default applies
  bash <that path> guide-get <repo> <kind> format   # format source or template
  bash <that path> guide-get <repo> <kind> fields   # mandatory fields
  bash <that path> guide-get <repo> <kind> labels
  bash <that path> guide-get <repo> <kind> search   # read tool for the duplicate search
  ```

  Resolve the script by glob as shown (never pin a plugin version) and call it with the
  literal path. `guide-get` exits 1 when the key is unset or `none`, 3 without a guide.
- The project's rules that shape the output: CLAUDE.md, `.credo/RULES.md` (clean-output and
  items-draft blocks in extern mode), contributing docs, issue templates
  (`credo-extern.sh guide-sources <repo>` lists them).

## Flow

### Step 1 - Item and output location

Same item-id logic and output resolution as the `pr-review` skill, Step B:

- A matching item exists (same topic, or the item id was given). Ask the owner whether this
  run belongs to it; if not, or when none matches, create a new item (credo `items`), slug
  from the topic (for example `issue-export-timeout`). In an unattended run (no Ask tool)
  create a new item and name the possible match in the report.
- The output location is the project's rule when it defines one. In extern mode that is the
  items-draft layout, created with `credo-extern.sh items-draft <repo> <id> <slug>`:
  `.credo/items-draft/<id>-<slug>/local/` (raw notes) and `.../draft/` (the clean issue).
  Without a rule it is `.issue-prep/<slug>/` (raw notes) and `.issue-prep/<slug>/draft/`, set up
  local-only as `pr-vetting` sets up `.pr-review/` (`.git/info/exclude`, verified with
  `git check-ignore`).
- File names carry the prefix `issue-`. Raw: `issue-00-NOTES.md`, `issue-10-duplicates.md`,
  `issue-20-audit.md`; clean `draft/issue-draft.md`.
- Two layers as in pr-review. The raw notes may mention credo, items and sources; the draft
  is what goes out.

### Step 2 - Duplicate search, then the draft

1. **Duplicates first.** Search with the project's read tools. First choice is the guide's `search` tool
   (an MCP read tool of the project), else `gh issue list --state all --search "<terms>"`
   or `gh search issues`. Search open and closed issues with two or three phrasings. Write
   the hits with their state and why they match or not to `issue-10-duplicates.md`. A
   likely duplicate goes to the owner before any draft (comment on it, reopen, or a new
   issue that links it); in an unattended run note it and keep the link in the draft.
2. **Draft** `draft/issue-draft.md` in the format the guide names (`format`: a doc or
   template; else the project's issue template; else a plain title and body). Fill every
   mandatory field (`fields`). The planned labels (`labels`) go into the raw notes for the
   go-live, never into the draft body.
3. **Completeness.** For a cloud-agent project (`status` says `workflow: cloud-agent`, or the
   project's docs say agents implement issues) the draft must let an agent implement it
   without questions. It holds context and problem, goal, scope and out of scope, acceptance
   criteria that can be checked, the affected areas (paths, modules, endpoints) as far as
   known from reading the code, constraints from the project's rules, how to test or verify,
   and no open question left. For a local project the same where it helps the reader; never
   pad.
4. Read code and docs of the project as needed (read-only); experiments go to `draft/build/`
   (items-draft layout) or the raw folder, never into project commits.

### Step 3 - Cleanliness check, then the audit by a non-builder

1. **Cleanliness.** Run the trace grep of the `pr-review` skill (Step 6) on the draft folder
   and fix every hit; then read the draft for what a grep cannot see. That is item ids, verbatim
   owner quotes, personal data (names of people, emails, account names, customer
   identifiers; use roles instead), local paths and machine names. Follow the project's
   clean-output rules when it has them.
2. **Audit.** Spawn a fresh audit subagent (credo `audit` skill) that did not write the
   draft. Its brief holds the item's requirement, the draft, the guide's format, fields and labels,
   the duplicate notes, and the cloud-agent completeness bar. It checks the requirement is
   met, every mandatory field is filled, the duplicate search was real, the draft is
   implementable without questions (cloud-agent), and the cleanliness rules hold. Findings
   go to `issue-20-audit.md`; fix them and re-audit until no BLOCKER or MAJOR is left.
   NITs stay in the raw folder as in pr-review.
3. Show the owner the final draft, the target (repo, kind), the labels and any board or
   hand-over step the guide names.

### Step 4 - GO-LIVE per item, through the guide

- Nothing goes out before the owner's go-live for exactly this action on this item, recorded
  verbatim as a History line `- <date> (GO-LIVE: "<owner quote>")`. A build GO or an
  earlier yes is no go-live. Never in an unattended run. There the item waits with the
  draft ready.
- Then follow the `pr-review` skill's section "GO-LIVE: work through the guide step by step"
  with the action `issue`, `idea` or `bug`: `guide-steps` into the item's
  `## GO-LIVE steps`, create the issue only through the guide's write path (with labels,
  board field and marking as the guide says), tick each step, `guide-check` exits 0 before
  done. Without a guide: `gh issue create` with the draft body and labels, after the same
  confirmation.
- Record the created issue (number or URL) in the item's History and in the raw notes.
- Handing the issue to an agent or starting an implementation is a separate outward action
  with its own confirmation, through the guide's path for it.

## Guardrails

- Creating, labelling, putting on a board, commenting or handing over happens only after
  the owner confirms that exact action (one confirmation per action; an earlier yes does
  not carry over). In extern mode the guard enforces the go-live line and the guide's write
  paths.
- The draft never carries credo or dogma terms, item ids, `.credo` paths, timestamps,
  verbatim owner quotes or personal data.
- Not meant for triaging existing issues (`issue-triage`) or reviewing a pull request
  (`pr-review`).
