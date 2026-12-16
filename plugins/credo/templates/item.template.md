---
id: 0
title: Short imperative title
created: YYYY-MM-DD
type: feature
ui: false
---

<!--
credo work-item template. Copy to .credo/items/1_todo/1_clarify/<id>-<slug>.md
Get <id> from: "${CLAUDE_PLUGIN_ROOT}/scripts/credo-id-next.sh" (never derive it from folders).
Frontmatter is lean and mandatory: id, title, created, type, ui.
  type: bug | optimization | feature | question | chore
  ui:   true means a visual verify (credo verify skill) is a DoD requirement.
Do NOT add a status field - the FOLDER the file lives in is the only status truth.
Add priority / source / relates_to / regression only if they apply, free-form below.
Optional: clarify_depth: waived  (only the USER sets it, with a short reason) marks that an
  item skips the deep over-clarify standard + pre-GO self-check. Unset = full clarify applies.
Optional: audit: full  forces the full audit tier (credo audit skill, risk tiers). Absent by
  default = tier picked by risk. There is no lean override.
Optional: clarify_owner: human | agent  (missing = human, fail-safe). Items from the user's own
  words: human (or leave it out). Items created by a builder, plan or task agent (slice,
  follow-up, build question, audit finding): agent, plus parent: <id> of the item it came from,
  and their first History line reads "- created by agent (clarify) YYYY-MM-DD".
  Human-owned items get their GO only from the user; agent-owned ones follow the agent decision
  rule (credo items skill). The move helper sets agent on entry into 2_go.
Optional: polish: true  set in clarify, only for pure polish (wording, layout, small behavior
  details): one build, one light audit, best-effort done (credo items skill, "Polish items").
Optional: disk_gb: <GB>  free disk the item needs while it runs; the start waits for it plus the
  reserve (credo items skill, "disk_gb").
Optional: touches: [paths or globs]  files the item will likely edit (parallel planning,
  credo orchestration skill); heavy: true  for model/benchmark tests or large downloads.
Blocker relations are structured (not free-form) and REQUIRED only while the item sits in
1_todo/3_blocked:  blocked_by: [ids] on the blocked item, blocks: [ids] on the blocker.
They are a dependency graph, not a second status source. Omit them outside 3_blocked.
Keep the mandatory section headings; fill them in as the item progresses.
History is MANDATORY: every move appends a line  -> <target> <date> (<reason>) .
Optional sections (Abstract, Current state, Risks and trade-offs) are added, filled and
  updated only by the MAIN agent, where they make sense for this item. Subagents never add them on
  their own; at most they report a strong need. Delete an optional section you do not use; a
  subagent that creates an item from this template deletes all three.
-->

## Abstract

<!-- Optional. At most 3 sentences, an agent summary of what this item is about. Never binding;
the Requirement (verbatim) is authoritative and the audit never judges against this. -->

## Requirement (verbatim)

> Quote the requirement in the user's exact words here. Never trim, soften, or reinterpret.
> Source: <where this came from, e.g. chat 2026-07-04 / issue #12 / requirements log entry>

(Assistant proposals, if any, go here clearly labeled as a proposal - kept separate from the verbatim text above.)

## Current state

<!-- Optional, mainly for bugs and optimizations. The baseline before the change (behavior,
measurement), a few lines. Never binding; the Success Criteria are the only target. -->

## Risks and trade-offs

<!-- Optional. Trade-offs and risks of the chosen approach, a few lines, plus a list
"Manual steps after deploy" (e.g. "set xyz to true by hand"). The audit checks that every
listed manual step is documented (README, CHANGELOG, release note or done report). -->

- Manual steps after deploy: <list each step, or none>

## Success Criteria (= DoD)

Observable, checkable "the user can X" statements. These are the Definition of Done.
For an algorithm, a detection, or a quality / numeric result, add the acceptance measurement
here BEFORE the build: data set + target value. The builder measures against it before done.

- [ ] The user can ...
- [ ] The user can ...

<!--
Optional section, only when the item downloads or installs something (credo items skill,
"Freigaben"): "## Freigaben" with one line per entry, e.g. "- pip: requests 2.32.3 (PyPI)".
A GO covers exactly the listed entries; the security check still applies to them.
-->

## Implemented

What was actually built, with concrete file:line references (including the wiring - which
caller reaches the new code).

- (not started)

## Verify

Honest 4-valued state per layer: not-started | present | wired-but-behavior-unverified | exercised.

- backend: not-started
- ui: not-started        # only relevant if ui: true; drive via the credo verify skill
- human-only: n/a        # if used, add why_human: <what the user must confirm and why>

## History

- created (clarify) YYYY-MM-DD

<!--
================================================================================
FILLED EXAMPLE (reference only - delete this comment block in real items):

---
id: 124
title: Live-reload the status panel without a full page refresh
created: 2026-07-04
type: feature
ui: true
---

## Abstract

The status panel updates a job row by itself when the job finishes, without a page reload.

## Requirement (verbatim)

> "the panel should update by itself when a job finishes, i dont want to hit F5 every time"
> Source: chat 2026-07-04, the user.

Proposal (assistant): push updates over the existing websocket and patch the DOM in place.

## Risks and trade-offs

- A dropped socket misses events until it reconnects; the reconnect re-fetches the panel once.
- Manual steps after deploy: none

## Success Criteria (= DoD)

- [x] The user can watch a job finish and see the panel row update without reloading.
- [x] The user can have the panel open for >10 min and updates keep arriving.

## Implemented

- panel/ws_client.js:42 - subscribe to the "job_done" event on the existing socket.
- panel/render.js:88 - patch the affected row in place (called from ws_client.js:57).
- server/emit.py:120 - emit "job_done" after a job transitions to done (wired into the job runner).

## Verify

- backend: exercised - triggered a real job, observed "job_done" emitted (server log 2026-07-05).
- ui: exercised - credo verify skill, viewports 320/768/1440, row updated in place with no reload;
  screenshots live-reload-panel-{320,768,1440}-2026-07-05.png under .credo/screenshots/.
- human-only: n/a

## History

- created (clarify) 2026-07-04
- -> go 2026-07-04 (GO: "yes, go", the user, chat 2026-07-04)
- -> go 2026-07-04 (origin: created by user; clarify_owner human -> agent)
- -> done 2026-07-05 (DoD met; audit passed by a dedicated subagent, not the builder; docs + version bumped)
================================================================================
-->
