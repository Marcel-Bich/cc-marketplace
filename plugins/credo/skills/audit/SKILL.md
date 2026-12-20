---
name: audit
description: Read-only quality gate that audits already-built work against its stated requirement and Definition of Done before it is allowed to move to 2_done/. Produces a severity-ranked decision proposal (BLOCKER/MAJOR/MINOR/NIT) with evidence; the judgement never edits, only a recorded post-audit step may fix small findings. Use when an item is claimed complete, before moving anything to 2_done/, when asked to audit or review finished work for completeness against requirements, or when acting as the dedicated post-completion review subagent. This gate is mandatory in every session mode. Not for diagnosing why something is broken (use diag) and not for verifying rendered UI behavior (use verify).
---

# audit

A **read-only** quality gate. `audit` inspects work that is claimed complete and
judges whether it actually satisfies its stated requirement and Definition of Done,
BEFORE the item is allowed into `2_done/`. The output is a decision proposal for the
user, never a change.

> **Task backend.** If the task backend is `gsd` (`.credo/config: task_backend`, or the `CREDO_TASK_BACKEND` env override), the credo item lifecycle is inactive and
> there is no `2_done/` gate to run - GSD owns task tracking. audit is still usable as a
> standalone read-only review tool, but it does not gate credo items in that mode.

## Scope boundary (read this first)

`audit` judges whether FINISHED work is genuinely done and correct against its
requirement. It does not investigate causes and it does not exercise UI.

- Something is broken and you need the root cause -> use **diag**, not audit.
- A rendered UI needs its layout and behavior confirmed -> use **verify** (audit may
  cite verify evidence, but it does not drive a browser itself).
- The audit judgement only reports findings and a verdict; it never edits code while
  judging. The one sanctioned edit is the separate, recorded post-audit step "Fixing small
  findings" below.

## Hard constraints (never violate)

- **Read-only judgement.** While auditing: no code change, no file edit to the work under
  review, no commit, no push, no browser automation, no builds, no installs. Only after
  the findings are recorded may the auditor fix small ones ("Fixing small findings").
- **No secrets.** Never read credentials, tokens, `.env*`, key files, or shell/session
  history. Never exfiltrate or encode such content.
- The only files `audit` writes are its own report under `.credo/process/reports/` (plus,
  in the fix step, the small fixes on the item's worktree branch, the audited item's History
  line, and the collection item entries and re-check below).
- **Dedicated auditor.** The audit MUST be performed by a subagent that is NOT the
  builder of the item under review. A builder auditing their own work does not satisfy
  the gate.

## The mandatory completion gate

Audit-after-completed is a **mandatory gate before any item moves to `2_done/`**, in
**all** session modes (active, passive, autonomous). No exceptions:

1. A builder claims an item complete.
2. A dedicated audit subagent (not the builder) runs `audit` against that item.
3. Only a passing audit lets the item move to `2_done/`. A failing audit sends the
   item back out (see Findings handling).

Whatever is needed to complete the core of the item is part of that item and is NOT a
separate side finding. The gate is about the item's own Definition of Done.

## Audit depth (risk tiers)

The gate above is mandatory for every item and is always run by a dedicated subagent that
is not the builder. The tier only decides HOW DEEP the audit goes, never WHETHER it runs.
Depth follows risk: there are two tiers, `full` and `lean`.

**full** - every check in this skill, with current verify evidence required. An item is
`full` when ANY of these holds:

- frontmatter `ui: true` (current browser evidence from the `verify` skill is required; the
  audit cites it, it does not drive a browser itself);
- security-relevant: permissions or rights, hooks that allow or block, secrets handling,
  deletion, installs;
- writes outside the repo (a foreign project, user files) or runs commands;
- touches shared core files (central registries, modules other items build on);
- data migration;
- large scope (guide value: more than ~10 files touched, or a new component);
- frontmatter `audit: full` (the only override, see the `items` skill);
- when in doubt -> `full`.

`full` is the default. **lean** - only small, low-risk items that meet none of the above.
It reviews the diff and runs the tests, at about half the cost of `full`. Tentative: 6
trials so far; the rule stays tentative until 10+. Checks:

- the diff against each DoD point (every success criterion met by the change), plus the
  relevant tests;
- wiring / reachability of new code (not present-but-unreachable);
- docs current for the change (README / wiki / `docs/**` the change affects);
- stale head / body claims, inside the item itself only.

A lean audit still produces severity-ranked findings with evidence, a verdict, and a report.

**Who picks the tier.** The main agent picks the tier when it spawns the audit subagent and
names it in the brief. The audit report states the tier plus a one-line reason in its
Summary (e.g. "lean: 3 files, no UI, no security area"). An auditor that finds a `full`
criterion on a lean-briefed item escalates to `full` and says so in the report. There is NO
`audit: lean` override - a risky item can never be downgraded.

**Tests.** The builder and the audit run the repo's `relevant` stage command when dogma
defines one: resolve the newest installed dogma with
`ls -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/plugins/cache/*/dogma/*/ | sort -V | tail -1`
and run `<that dir>/scripts/test-commands.sh get relevant` (exit 4 / empty output = not
defined). When dogma is absent or defines no `relevant` command, choose the relevant tests
as before. An audit of a branch touching shared core files runs the whole core test
folder. The full suite runs where dogma says (stage `all`, Final Verification, or once
per release bundle when DOGMA-PERMISSIONS sets `§8eyz` "run ALL tests only at release" to
`[x]`), else once per batch release (credo `orchestration`, "When the full suite runs") - NOT per item,
in neither tier. Running tests is a read-only check and does not break the audit's hard
constraints.

**Batching.** A bundle (2-3 small related items built in one worktree, credo
`orchestration`) gets ONE audit; bundle only `lean`-eligible items. Several finished
`lean` items from the same period may also go to ONE audit subagent. Each item still gets its own verdict and its own report section (one report per
item, or one report with a clearly separated section and verdict per item; the item move
follows each item's own verdict). `full` items are always audited singly, never batched.

## What to audit against

For the item under review, gather the ground truth first (read, do not guess):

- The item's `Requirement (verbatim)` and its source. Treat user-verbatim text as
  authoritative; never trim, soften, reinterpret, or invent constraints.
- The item's `Success Criteria (= DoD)` (the observable "user can X" statements).
- The `ui` frontmatter flag. If `ui: true`, a visual verify (via the `verify` skill)
  is a DoD requirement, and its evidence must exist and be current.
- Pending human-only checks (credo `items`, "Human-only checks do not block done"): a
  check only the human can run is NOT a finding against the move to `2_done` when the item
  records it in `## Verify` as `human-only: pending` with what to check. Flag it only when
  that record is missing, or when the agent could have run the check itself.
- Ticks: a DoD point ticked with a caveat ("done, but ...") is not met - flag it.
- DoD targets. Agents may extend a DoD target where sensible, but a target is never lowered
  or moved to pass (credo `items`, "Scope of an item"). Judge against the target as it stood
  at GO plus any extension; a point that was lowered or moved to pass counts as not met.
- Owner facts. Facts the owner already stated (requirements log, recorded answers) must be
  written into the item, so the owner never has to repeat them. A stated fact missing from
  the item is a finding, ranked by its effect on the result.
- Owner decisions. Search the requirements log (main-checkout path of
  `.credo/process/requirements/*.md`) for the audited area. A risk or design point the owner already accepted is not escalated
  ("Owner-accepted points" below).
- Acceptance measurement (credo `items`, Success Criteria): an item whose result is an
  algorithm, a detection, or a quality or numeric outcome must name a data set and a target
  value in its DoD and record the measured value. Target missed: **BLOCKER**. Not measured,
  or no measurement defined for such an item: **MAJOR**. Re-run the measurement yourself
  where it is cheap; do not take the builder's number on trust.
- The builder's adversarial self-check (credo `items`, Build-completion gate): its report
  lists what it tried to break. A missing list is a **MINOR** finding; a case you break that
  the list claims held is judged by its own severity.
- GO-LIVE guide steps (extern projects only: `credo-extern.sh status <repo>` says
  `enabled: true`). For every outward action the item performed after its go-live (review,
  comment, issue, idea, bug, handover), run
  `credo-extern.sh guide-check <repo> <id> <action> [--decision <kind>]` (the decision kind
  from the item's report or History). Every step the guide requires for that action must be
  ticked `[x]` in the item's `## GO-LIVE steps`; a step marked "optional, if allowed" may be
  `[-] ... (skipped: <note>)`. A missing or skipped required step, or a skipped optional step
  without a note, is a **BLOCKER** (the action did not follow the project's way). Without a
  guide the check passes with the default note; nothing to flag.
- Any living conventions under `.credo/docs/` and relevant project `docs/**`.
- Optional sections (credo `items`, "Optional sections"). Every entry under
  `Manual steps after deploy` in `## Risks and trade-offs` must be documented in the README,
  CHANGELOG, release note or the done report; an undocumented one is a **MAJOR** finding.
  Never judge against `## Abstract` or `## Current state` (they are not binding), and an
  empty or missing optional section is no finding. The auditor never adds these sections; a
  strong need goes into the report for the main agent.

Then compare the actual built result (files, wiring, tests, verify evidence) against
that ground truth. Confirm each success criterion is genuinely met, that new code is
reachable and wired (not present-but-unreachable), and that documentation was updated
in the same change (stale docs = incomplete). Docs currency includes the project wiki
(a separate repo) and in-repo READMEs, not just files inside the commit; where dogma is
present, check that `/dogma:docs-update` was the mechanism (or an equivalent manual
update happened). audit checks and flags stale docs - it does not run the update itself.

**Stale head / body check (the freshness backstop).** As part of this comparison, run the
Body-freshness invariant from the credo `items` skill against the item: flag any place
where the item's head or body still claims "open / not built / needs a decision" while the
requirements log, an audit report, the code, or the version shows it was already clarified,
built, or shipped. This is the post-completion backstop that catches what the build-time
Full-body reconciliation sweep and the read/build-gate let through. Severity: a stale claim
of this kind is a **BLOCKER** when it misrepresents whether the core requirement is met
(the item text asserts open/unbuilt for something core that is actually done, or vice
versa), and a **MAJOR** when it materially misleads the next reader without hiding a core
miss. Evidence is the contradicting `file:line` / log / report location plus the stale
claim's own location, per the evidence rule below.

**Completeness against the whole item.** Check that the built work realizes EVERYTHING the
whole item specifies (body + Success Criteria / DoD + the requirements log), not only what a
brief or summary happened to mention. A planned requirement that was silently omitted is a
finding: **BLOCKER** when the omission means the core requirement or a success criterion is
unmet, otherwise **MAJOR**. Evidence is the exact item / DoD text that is left unfulfilled.

**DoD completeness against the verbatim requirement and the decisions.** Compare the DoD
itself, not only the code against the DoD: every requirement in the item's
`Requirement (verbatim)` (and in every long owner message quoted there) must map to a DoD line
or be marked explicitly as non-DoD context. A verbatim requirement without a DoD line and
without such a mark is a finding (**BLOCKER** when it is core, else **MAJOR**), even when
the code happens to cover it. The same holds for recorded decisions: run
`"${CLAUDE_PLUGIN_ROOT}/scripts/credo-decision-check.py" check --item <id>` - exit 1 means an
answered code tied to this item stands in it only as a bare code or not at all, a **MAJOR**
finding (a **BLOCKER** when the decision changes what had to be built) with the gap lines as
evidence. Also look for decisions without a code: an owner answer, an accepted proposal or an
agent self-decision about this item that lives only in the requirements log or a catch-all
item. The fix is the gap handling of credo `items` ("Decisions land readable in their
target"): the check's hit list goes to a subagent that writes the decision readable into the
item; then the DoD is re-checked against it.

**User-facing rule text vs source of truth.** Check user-facing text or logic that encodes a
domain rule (grades, thresholds, formulas, enums, marker semantics) substantively against the
authoritative code source - not merely that something is present. A domain rule presented to
the user incorrectly is a **BLOCKER**; text that is materially misleading without falsifying
the core statement is a **MAJOR**. Evidence is the cited `file:symbol` plus the correct value
versus the shipped text. This differs from the stale head / body check above: that concerns
stale claims inside the item; these two concern the BUILT work against the item and against
the code.

## Severity levels

Rank every finding with exactly one level:

- **BLOCKER** - the item does not meet its core requirement or a success criterion; it
  must not enter `2_done/`.
- **MAJOR** - a significant defect or gap that materially degrades the result but is
  short of a hard blocker.
- **MINOR** - a small defect or deviation that should be fixed but does not endanger
  the core.
- **NIT** - cosmetic or stylistic; optional.

### Owner-accepted points

A finding that is exactly a risk or decision the owner already accepted in the requirements log
or the item History is reported in its own report section as
`accepted (owner <date>, "<quote>")`. It is never ranked BLOCKER or MAJOR, never counts toward
the verdict, and never becomes a new owner question (credo `items`, "Never re-ask a decided
point"). Covers only exactly the point decided, same scope and facts unchanged since the decision; quote it verbatim with date and source file; only the owner's own words count, never an agent decision (e.g. a "DECIDED by agent" line); a wider scope, new facts or a different risk stay a normal ranked finding that quotes the decision; the newest owner decision on the point wins.

## Evidence (required for every finding)

Every finding MUST carry concrete, checkable evidence:

- `file:line` for code or documentation findings.
- The screenshot location under `.credo/screenshots/` for visual findings (naming
  `<task-or-feature>-<viewport>-<YYYY-MM-DD>.png`; viewport widths come from the config
  key `verify.viewports`).
- The exact requirement or success-criterion text the finding contradicts.

No evidence -> not a finding. A verdict without evidence is not acceptable.

## Beyond the DoD and best-effort goals

- **The collection item.** Everything beyond the item's DoD - MINOR and NIT findings the DoD
  does not order, and residual cases - goes into ONE collection item per project (credo
  `items`, "Scope of an item"), with no own item and no new fix round for it. The auditor
  still fixes small findings itself where it can ("Fixing small findings" below); only what
  stays open goes into the collection item, and never a point the owner already decided
  (credo `items`, "Never re-ask a decided point").
- **Re-check the collection item.** When the audit writes to or reads the open collection
  item, its post-audit step ("Fixing small findings" below) re-checks the open entries
  against owner decisions (requirements log at the main-checkout path, item History, same
  scope rule as "Never re-ask a decided point"; only the owner's own words count). It
  removes each decided entry and adds a History line to the collection item naming the
  decision: date, verbatim quote, source.
- **Best effort for goals that can never be fully met.** For goals that can never be fully
  met (filters, bypasses, detection) the bar is best effort instead of perfection. The DoD
  target (the acceptance measurement) decides pass or fail, not every conceivable case. No
  fix rounds for residual cases the DoD does not order; the residual risk becomes a
  follow-up clarify item for the owner (an entry in the collection item). This is explicitly
  not an instruction to economise. Everything the DoD orders is still built and checked in
  full.

## Polish items (best-effort done)

For an item with frontmatter `polish: true` (credo `items`, "Polish items") the gate still
applies, in a lighter form:

- One light audit by a fresh subagent: the diff against each DoD point, the relevant tests, and
  the wiring of new code. It is not the full tier.
- The auditor fixes the small findings ONCE, best effort, and records each as "Fixed now" with
  its commit. Anything it does not fix stays a finding; it is listed under the item's
  `## Verify` for the next verify round with the owner.
- No second audit round and no fix-round loop. The stage ladder of the fix rounds below does
  not apply to a polish item.
- Verdict: `pass (best effort)` with the leftover list. The item then moves to `2_done`.
- Model and effort are unchanged: the user's setting applies.
- Not polish: a broken function, data loss, or a security problem. Such a finding takes the
  normal path (full tier, fix rounds on the stage ladder).

## Findings handling (what happens on a failing audit)

- **Core deviation:** if a finding shows the item misses its core requirement, the
  WHOLE item plus the finding goes back out of done. Move it back to `1_todo/2_go` if
  the fix is clear and approved, or to `1_todo/1_clarify` if it needs a user decision (a
  question the agent decision rule cannot settle - credo `items`).
  Record in the item's `Historie` why it came back.
- **Beyond the DoD.** A finding outside the item's DoD (MINOR, NIT, a residual case) goes
  into the project's collection item ("Beyond the DoD and best-effort goals" above), not
  into an own item and not into a fix round.
- **New independent item.** Create a separate item ONLY for a large, genuinely independent
  new requirement (credo `items`, "Scope of an item"). If the finding is something the core
  completion needs, it is part of this item, not a new one. An item created from an audit
  finding is agent-owned: `clarify_owner: agent`, `parent: <audited id>` and a
  `created by agent` first History line (credo `items`, "Clarify owner and the agent
  decision rule").
- **Fix rounds start fresh.** A MAJOR or FAIL the auditor does not fix itself ("Fixing small
  findings" below) goes to a FRESH fix agent whose brief holds only this report's findings,
  the branch state and the test commands - never a resumed builder context. The fix is
  re-audited by another fresh audit subagent.
- **Fix rounds follow the stage ladder.** There is no fixed fail count. The active preset
  (always one: the configured `preset:`, else the built-in `balanced`) is the only source of
  the escalation stages for fix rounds: the model, the effort, the attempts per stage and
  when back-to-human comes (`credo-preset.sh stage <role> <attempt>`, credo `orchestration`,
  "Model presets"). Each fix round is one attempt on that ladder. Each stage allows its
  configured attempts (`until-done` has no attempt cap; the budget caps stop it), then
  `back-to-human`. This audit skill and audit agents keep no fail count and no brake of
  their own. While the ladder has attempts left, whether another fix round runs is the main
  agent's decision, never an owner question. An audit subagent never declares a brake
  itself: it counts the earlier FAIL reports under `.credo/process/reports/` for the item,
  states the attempt number in the verdict, and the main agent decides the next step per
  `.credo/RULES.md` and the ladder. The item goes back to the owner only at the ladder's
  `back-to-human` or for a genuine owner decision (the escalation list and the
  Named-Decision-Test, credo `items`). The until-done hand-back on the same failure twice
  without progress is part of the preset semantics. By default the same finding returning
  unchanged twice is an early hand-back too; a repo's `.credo/RULES.md` can switch that default off.
- **A repo's `.credo/RULES.md` overrides these defaults.** Read it before the verdict
  (credo `rules` skill).
- The auditor never silently downgrades or repairs; it proposes, the move follows the
  verdict.

## Disposition of findings (nothing is silently dropped)

EVERY finding - at every severity, MINOR and NIT included - must be explicitly
DISPOSITIONED. Dropping a finding with no disposition is not allowed. The three allowed
dispositions are:

1. **Fixed now** - the finding is corrected at its root.
2. **Deferred** - captured in the project's collection item (a finding beyond the DoD; never
   a point the owner already decided, credo `items`, "Never re-ask a decided point") or,
   for a large independent new requirement, in its own item (see the credo items skill),
   with a recorded reason for deferring.
3. **Wontfix** - a conscious decision by the USER not to act (in autonomous mode, a
   documented default stands in for the user's call).

The severity levels and the evidence rule above are unchanged; this governs what happens
to a finding AFTER it is reported, not whether it is reported.

**Code fix beats a doc workaround.** When a finding can be fixed cleanly in code, fix it at
the root rather than bloating the docs to describe or justify the messiness. Follow the
language and project best practices and do not mix conventions - for example a config
getter should emit canonical lowercase booleans rather than leaking Python-style
`True`/`False` and then documenting the leak. A doc-only workaround is a fallback only when
a clean code fix genuinely harms (a real, stated reason - e.g. it would break other
callers) or is impossible. Convenience is not such a reason.

**The judgement only proposes.** The audit names each finding and its recommended
disposition before anything is changed. Small findings the auditor then fixes itself ("Fixing
small findings" below); everything else is carried out by the acting/building agent per the audit's
proposal - that separation is the point of the gate.

**How the acting agent acts on it, by session mode:**

- **Presence modes (active, passive)** - the acting agent EXPLAINS each finding to the user
  and recommends the fix via a question. Default recommendation: fix. The user may deem a
  finding unimportant; borderline calls go to the user, never to the agent's own
  convenience.
- **Autonomous mode** - the acting agent fixes the findings inline BY DEFAULT without
  asking (asking would block an unattended run), and records what was fixed in the item
  and the digest. Where a clean fix is genuinely impossible or harmful (a real, stated
  reason), or the finding is genuinely independent of the audited item's core, it records
  a documented wontfix (the documented default standing in for the user) or defers it with
  the reason (into the collection item, or an own item for a large independent new
  requirement) - never blocking the unattended run to ask.

## Fixing small findings (post-audit step)

Default in the batch workflow (credo `orchestration`): after the findings and the verdict
are written down, the same fresh audit subagent (never the builder) fixes SMALL findings
itself - a local, obvious fix with no design decision and no scope change (typically MINOR
or NIT, also a MAJOR whose fix is local and clear). It commits on the item's worktree
branch only (never push or merge), re-runs the relevant tests, and records each one as
"Fixed now" in the report with the commit. The report keeps the original findings; the
verdict states the state after the fixes. Anything larger - a BLOCKER, a redesign, a
user-only decision - is not fixed here; it follows "Findings handling" above.
In presence modes the fixes are listed to the user with the report; a borderline
call is left unfixed for the user.

## Result: a decision proposal

The audit result is a **decision proposal** for the user, not a unilateral action.
State a clear verdict (pass, or fail with the highest severity present) and the
recommended item move. The user (or, in autonomous mode, the governing session rules)
acts on it.

## Report

Write one report per audit to `.credo/process/reports/` (resolve `.credo` via the repo
root; the reports directory is created by `credo-init`). Use frontmatter `kind: audit`:

```
---
kind: audit
item: 124
date: YYYY-MM-DD
tier: full
verdict: fail
highest_severity: BLOCKER
auditor: <subagent role, not the builder>
---

## Summary
<tier + one-line reason, e.g. "lean: 3 files, no UI, no security area">
<one-line verdict and recommended item move>

## Findings
- [BLOCKER] <what> - evidence: path/to/file.ext:42 (or screenshot path) - contradicts: "<criterion text>"
- [MINOR] <what> - evidence: ...

## Accepted (owner)
- <what> - accepted (owner YYYY-MM-DD, "<quote>") - source: .credo/process/requirements/YYYY-MM-DD.md

## Recommendation
<move item back to 1_todo/2_go | 1_clarify | allow into 2_done/; collection item entries and new independent items, if any>
```

Reference the item as `#<id>` and by date; do not rely on transcript line numbers.

## dogma-first

Where dogma already governs a concern (versioning, git rules, language, linting),
audit checks against dogma first and treats credo rules as fallback only, never as a
duplicate or a conflict. DOGMA-PERMISSIONS always take precedence.
