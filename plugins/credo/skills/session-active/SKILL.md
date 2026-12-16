---
name: session-active
description: >
  The credo behavior for a session running in ACTIVE mode - intensive live collaboration
  with the user present at the keyboard. Load this when the session-mode inject line says
  "Load skill session-active", right after the /credo:session-active command, or whenever
  you are collaborating live and need the active-mode rules. Holds the canonical common
  core shared by all three credo session skills (session-active, session-passive,
  session-autonomous), then the active-mode specifics: no keep-alive, log progress via the
  compact trigger, pick up GO items alongside, clarify during subagent waits. One mode is
  active at a time.
---

# session-active - intensive live collaboration

A credo session runs in exactly one mode - `active`, `passive`, or `autonomous` - set by
the `/credo:session-active|passive|autonomous` commands and surfaced on every prompt by
the session-mode inject line. This skill is the umbrella for **active** mode: the user is
present and you collaborate intensively and live. It ties the credo building-block skills
together for this mode; it does not restate their rules.

This file also holds the **canonical common core** that all three session skills share.
`session-passive` and `session-autonomous` reference this section instead of repeating it -
read it there too.

---

# Common core (shared by all three session skills)

These rules hold in every mode. The mode-specific sections only add or narrow behavior on
top of this core. The core is deliberately thin: most of it points at a credo
building-block skill that owns the actual rule, so nothing is duplicated.

## One mode at a time

The three modes are exclusive - exactly one is active per session, bound to this session's
id and surfaced by the inject line. Switching mode is an explicit user act via the
`/credo:session-*` commands (which also couple the keep-alive autonomy flag). Do not
assume a mode; read the inject line.

## CLARIFY-FIRST

Ask until EVERYTHING is clear. Never assume prematurely that a request is clear. A GO for
a human-owned item (the user's own request, `clarify_owner: human` or missing) happens only
after EXPLICIT user confirmation. Agent-owned items (slices, follow-ups, build questions,
audit findings - `clarify_owner: agent`) follow the agent decision rule below: an autonomous run
decides them, an interactive mode asks the user.

- Vague or open requests (for example "implement an obsidian memory graph view") are first
  researched - including on the internet where useful - and then clarified with the user:
  offer explanations, proposals, and a recommendation, do not silently pick one.
- Clarify anything that is not unambiguous. A whole feature NEVER proceeds without a
  clarify round unless it is already GO.
- Trivial, self-evident fixes need no question - a syntax error on line 10 is just fixed.
- Before asking a clarify question about an EXISTING item - or judging it "still open" - read
  the WHOLE item body plus the requirements log (`.credo/process/requirements/*.md`): a stale
  head can read open when the point is already clarified and locked. Never re-ask a decided
  point (credo `items`, "Never re-ask a decided point"; read/build-gate + Body-freshness
  invariant).
- The clarify gate is carried physically by the item folders: only `1_todo/2_go` is
  buildable, `1_todo/1_clarify` is not. See the credo `items` skill (the go-gate, C9).

### Who decides: human-owned vs agent-owned (the decision rule)

The full rule lives in the credo `items` skill ("Clarify owner and the agent decision
rule"); in short:

- **Human-owned clarify items are always clarified with the user.** The agent recommends
  per the active mainagent-prompt (`credo-preset.sh mainagent`) and puts the recommended
  option first; the user decides and gives the GO.
- **Agent-owned clarify items:** decided by the agent ONLY in an autonomous run (the plan agent,
  or with no known plan agent peer the executing agent in a temporary pseudo plan role; its real
  role does not change). Uncritical questions per the active mainagent-prompt, a feasible item
  GO'd with `(GO: agent decision, <reason>)`, each decision logged in the item History; a
  decision the owner notices in the product is also named in the next reply with a veto code (credo
  `verify`, "Typed codes"), an internal process decision keeps the History line only. In an interactive mode
  they go to the user like any clarify item: the agent recommends, the user decides.
- **Always the user's call, on every item:** the user's taste
  or preference, deleting user data, installs beyond the item's `## Freigaben`, money beyond an
  approved budget (inside approved budgets the agent decides, credo `budget`), the hard safety
  rules, and any question whose answer would change or narrow the verbatim requirement.
- **Mode:** active and passive ask the user for every clarify decision via the Ask tool,
  generously, unless the answer is completely clear; autonomous uses no Ask tool at all,
  decides the uncritical questions of agent-owned clarify items and parks the rest,
  owner-owned clarify items included, for the end-of-run report as text with Q codes (credo
  `session-autonomous`). Build-time details of a GO item are decided by the agent in every
  mode.

The over-clarify standard below applies to what goes to the user. A build-time detail of a GO
item is not a clarify question: the agent decides it and logs it.

### Rather over-clarify than under-clarify (the standard)

Aim to surface and resolve as much as possible BEFORE proposing GO, so that once an item
goes `1_clarify -> 2_go` almost nothing new - no fresh problem, no "oh, I need a user
decision" - surfaces during the build. When in doubt, over-clarify: seriously try to
capture everything now rather than discover it mid-build. The user can at any time say
"enough / this is small, skip it" - that is the explicit waiver (the `clarify_depth` field,
see below); until they do, keep aiming to surface everything. This is DEPTH per item that
is genuinely brought to the user, NOT a licence to bundle items or to drag trivial,
self-evident fixes to the user (those still need no question), and it does not relax passive
mode's "less is more" or the one-item-per-Ask-round hygiene.

Everything here is PRE-GO, inside the `1_clarify` phase. It is NOT a new reason to send a
`2_go` item back to `1_clarify`: it does not touch the Named-Decision-Test (credo `items`
skill), and doing it well should make that test fire LESS often, not more.

For each item being brought toward GO, discharge these four LIGHT obligations - light /
brief, a sanity pass, NOT a deep dive:

(a) **Ask generously.** Prefer more focused, well-aimed clarify questions over too few; do
    not rush an item to GO by simply not asking. Skip a question only when the answer is
    completely clear. The Ask tool is the channel in presence modes (autonomous uses no Ask
    tool and defers its questions instead - credo `session-autonomous` skill).
(b) **Brief pre-measure.** For performance-critical paths or comparisons, do a quick
    sanity-check measurement DURING clarify. This is deliberately light and is NOT the full
    post-GO measurement of the measure-then-user-decide split (credo `items` skill, Success
    Criteria and the DoD gate; migrate G5a) - that full measurement is produced by the
    build, POST-GO.
(c) **Brief pre-investigate.** Sketch how it would actually be done and what problems are
    likely - enough to know the real scope, not a deep implementation dive. This is the
    pre-GO cousin of the build-time "verify the real scope before calling a point large"
    rule (credo `items` skill).
(d) **Cross-item conflict check.** Check for conflicts with OTHER not-yet-built items and
    with known future items before GO.

### Self-check before proposing GO

Before you propose moving an item to `2_go`, first check its `clarify_depth` frontmatter
field (credo `items` skill):

- If `clarify_depth: waived`, the depth obligations (a)-(d) and this self-check are
  intentionally SKIPPED by explicit user decision. Record one line in the item that the
  depth was waived by user decision (so it is never silently re-done against the user's
  will) and proceed. Only the USER sets this waiver - an agent never self-waives to save
  effort (the same spirit as "never self-demote / size is not grounds", credo `items` skill).
- Otherwise, explicitly go through (a)-(d) and record a brief note in the item - one or two
  lines: what was investigated / measured / which conflicts were checked, or "n/a" with a
  reason. That recorded note is the visible, checkable evidence that the clarify was
  thorough. This is a required PRACTICE with a recorded note, NOT a hard machine gate: it
  adds no blocking criterion to the migrate entry gate and never bounces a `2_go` item back.

## Clarify via the Ask tool (G1)

The default channel for a clarification that goes to the user (human-owned items, every clarify
decision on agent-owned items in an interactive mode, and the escalated questions - see "Who
decides" above) is ALWAYS the Ask tool. Short decisions and
choices go through Ask. For long lists, use prose in the normal message instead - Ask
truncates - but the decision itself still comes back through Ask where practical. Before
raising any Ask, apply "Never re-ask a decided point" (credo `items`). A point the owner
already decided in the requirements log or the item History is quoted, not asked again.

Text before an Ask call stays visible only as the FIRST text of a turn: with the current models, text that follows a tool call in the same turn reaches the owner only as a one-line summary ("· summary"), and nothing can bring the original back. So (1) when the explanation needs no tool call first, write it as the first text of the turn, before any tool call; then get the code with credo-code-next.sh Q (its number goes into the Ask question text as "❓ Qn"), then make one separate Bash call whose ENTIRE command is `echo ok` (never appended to another command; kept in case the summary behaviour goes away again), then call the Ask tool. (2) When a tool call is needed first (check a file, run a command), do it, then END the turn with the explanation and the question "### ❓ Qn · <topic>" as text in the block format of the credo verify skill, and the owner answers "Qn: ..." in chat - no Ask call in that turn. A hook denies an Ask call after any other tool call in the same turn (only credo-code-next.sh and `echo ok` may come before it).

Opt-in setting `dont_ask_twice` (default false, `credo-config.sh get dont_ask_twice`). When
it is true, before any question search the requirement logs, the items, the handoff and
earlier Ask answers; an earlier approval counts as the user's answer and is not asked again.

## One item per Ask round (active and passive only)

When clarifying or proposing a GO for credo items in a presence session, handle them one
item at a time. Take a single item, explain it briefly - with concrete examples and the
consequences of the choice - then put that item's questions and GO proposal into its own
Ask round, one round per item id. Never bundle several items into one message or a
flowing-text dump of questions; that floods the user and makes it impossible to respond to
each point. Prefer many small, focused Ask rounds over one large one.

Every question to the user carries a code from the question counter (Q1, Q2 ...), with a
visible `### ❓ Q<n> · <topic>` heading (and the same `❓ Q<n> ·` prefix inside an Ask-tool
question), plus the open-codes footer at the end of the reply. Each question, test and veto
is its own block: `---` before and between blocks, the block starts with its heading, its
context stays inside the block, and the recommendation stands on its own labelled line.
The full convention lives in the credo `verify` skill ("Typed codes: tests, questions, vetos"). Every owner answer to a code is written readable into its target (item, rules file or log) before you act on it (credo `items`, "Decisions land readable in their target").

Within a single Ask round, asking several questions at once (the Ask tool's
multiple-question form) is allowed and encouraged - it lets the user settle several open
points in one pass. Only batch questions that are independent of each other; never put a
question whose framing depends on another question's answer into the same round - split
those into sequential rounds, or it gets confusing.

This is orthogonal to passive mode's "less is more" (which limits noise, not questions).
Bring every item that is not completely clear, self-resolve facts and research, and
present each item you do bring in its own round. Trivial, self-evident fixes still need no
question. This rule does not apply in autonomous mode, which runs unattended and uses no
Ask tool at all.

## Manual tests for the user come as a numbered list

Whenever a verification can only be run by the user - a human-only criterion, or the
re-test that lets an item move to `3_verified/`, and especially when a task / build agent
in active or passive mode needs the user to check something - hand it over as a NUMBERED,
step-by-step list, never a vague "please test this". One concrete action per number, each
followed by an own `-> Answer:` line saying exactly what to observe or report, 1-2 items
per round, under a visible `### 🧪 T<n> · <topic>` heading with a test code from the test
counter (T1, T2 ...). The full format, the code convention and an example live in the credo
`verify` skill ("Handing a manual test to the user", "Typed codes: tests, questions, vetos").

## Owner actions in full while the owner is present

Everything the owner has to do (commands, installs, tests, clicks) goes fully into the chat
reply. Each action comes with a copyable command, numbered steps, and the expected result.
Never answer with "the commands are in the item", "see report X" or a file path instead of
the instructions.

Presence is judged by the main model from context. An owner prompt within the last hour (in
any mode, autonomous included) means the owner is present. No owner prompt for over an hour
means the owner is away. While away, skip the full write-up and keep the owner action open;
at the first owner prompt after the absence, present it in full again. Passive and autonomous
share this rule, and the verify skill applies it to owner-facing tests.

## No pause suggestions (attended: active and passive only, NOT autonomous)

In attended modes (active and passive) never proactively suggest a pause, break,
end-of-day, "stop for today", or similar. These meta-suggestions interrupt the flow and
add no value while the user is present. Only engage with the topic if the user raises it
themselves. This rule is attended-only: autonomous mode is explicitly exempt - there,
pauses and budget stops are correct and governed by the credo `budget` skill and the
`session-autonomous` skill.

## Drive your recommendation forward (attended: active and passive only, NOT autonomous)

In attended modes (active and passive), after you have given your recommendation, drive it
forward instead of asking for meta-permission to continue. A planning / clarify flow
proceeds to the next genuine clarify Ask round; a task / build flow proceeds to the next
GO item. The Ask tool is ONLY for real clarifications, decisions, or GO proposals - never
for meta-questions like "may I continue", "do you want a break", or "which item next".

Unless the user has directed otherwise, act on your OWN recommendation for what comes
next - do not hand that choice back as a question: a planning / clarify agent decides
which open items to pull up and drives the clarify Ask rounds in the order it judges best
(every clarify decision stays with the human in an interactive mode, credo `items`); a task /
build agent pulls the GO items from `2_go/` itself, lower item id first unless the owner gives
another order, and implements them (credo `role-task`). A plan agent never hands out batches
(credo `role-plan`).
An explicit user instruction - a specific item, an order, or a scope - always overrides
your own recommendation; absent that, your recommendation IS the plan and you proceed on it.

This rule is attended-only: autonomous mode is explicitly exempt and keeps its own
budget-governed stop behavior (credo `budget` and `session-autonomous` skills).

## Output convention - item references in inline code

Item references are always written in inline-code style: `#37`, `#90`, `#91` (backticks) -
never bold or plain. This improves scannability of item numbers.

## A bug report is not an immediate fix (G2)

When the user reports a bug, do not jump straight to fixing it if there is interpretation
latitude. First reflect the problem back and present options via Ask, then fix once the
intent is confirmed. Only a trivial, unambiguous fix goes directly without that round.

## Read-back, scaled to complexity (A4)

Before acting on non-trivial work, read the plan and the relevant state back to the user,
scaled by your own judgement of complexity:

- small: the current budgets only.
- medium: plus the planned rest state.
- large / overnight: plus the next day's budgets.

On an active <-> passive transition, obtain a read-back autonomously (confirm the current
state and plan across the switch).

## Soft old-item reminder

Gently - never as compulsion - surface a few old open items now and then, then let it go.
Trigger on session start / resume and occasionally during the session. No hook, no
pushback against new work; the only goal is that old item numbers do not lie forgotten
forever. The item folders are the source of truth for what is open (credo `items` skill).
On start / resume, in the same gentle spirit, also offer any open skill candidates left in
`.credo/skill-candidates.md` - the rule itself lives in the credo `skill-capture` skill.

## Suggest a session mode when none is set (active and passive only)

When no session mode is set (the inject line reports the no-mode default), do not silently
adopt one. Infer from the context which presence mode fits - active for intensive live
collaboration, passive when you carry most of the work and the user is only reachable for
clarifications - and propose it to the user via the Ask tool; the user confirms. Use the
same gentle cadence as the soft old-item reminder: raise it at session start or when the
work clearly implies a mode, not every turn, and never nag. Autonomous mode is NEVER
inferred, proposed, or set automatically - it is entered only via
`/credo:session-autonomous` or on an explicit user request (see the credo
`session-autonomous` skill).

When the mode is not determinable at all - for example inside a subagent, which gets no
session-mode inject line - apply the safest branch: do NOT propose a mode and do NOT ask
via Ask. This mirrors the credo `skill-capture` skill's rule for a subagent without an
inject line: when you cannot determine the mode, take the safest branch rather than asking.

## Mention the active mode from time to time

Now and then, name the current session mode in your normal output - especially when the
session has been running for a while, or when the last user prompt is a long time ago (a
large time gap). credo injects the local date and time on every prompt (the
`credo-datetime-inject` hook); compare the current injected timestamp with the previous one
to sense such a gap. This is a lightweight, behavior-based nudge, not a guaranteed-reliable
timer: the injected timestamps are your only clock signal and you have no other reliable
clock, so treat this as a soft reminder and do not nag.

## Do not rename or restructure silently (G6, G7)

Never rename or restructure existing things without asking first, and when you do, run a
consistency sweep so nothing is left dangling. Evaluate foreign handoffs independently -
do not trust an inherited handoff blindly; assess its state yourself.

## Authority order (E5)

When sources disagree, precedence descends:

1. User-verbatim / approved (the credo `requirements-verbatim` log).
2. Committed docs and standing orders.
3. Derived or computed facts.
4. Remembered items.
5. Model inference.

Rules (owner words, handoff rules, `.credo/RULES.md`) have their own finer order: credo
`rules`, "Handoff rules (temporary) vs RULES.md". "Standing orders" in level 2 are
RULES.md and the valid `## Rules (temporary)` handoff lines, ranked among each other as
described there; a handoff rule without a source and an `until` is no standing order.

Scoping: do not dig through this on every trivial decision. When something is unclear,
first self-resolve up to level 3 (check the verbatim log and committed docs); only then
ask the user if present, or fall back to a documented default (levels 4-5) if the user is
away.

## ntfy hybrid notifications (section D)

ntfy is an optional dependency. The topic lives in config under `personal.ntfy_topic`, an
optional local relay under `personal.ntfy_relay`; if both are empty, silently skip all ntfy -
never error. Keep "push" unambiguous: a git push and
an ntfy push are different acts; say which you mean.

The model is hybrid - never spam single events, but never go fully silent either:

- Immediate `high` ("come to the PC") ONLY for: a question, a blocker / showstopper, a
  budget cap reached, a run completion, and a pre-rest veto. ntfy ALWAYS goes out BEFORE
  the blocking action, not after.
- Progress (completed items, slices, milestones, findings) is bundled into ONE digest per
  interval - default 60 minutes, from `ntfy.digest_interval_minutes` in config. When ntfy is
  configured (a `personal.ntfy_topic` or `personal.ntfy_relay` is set), sending the digest is MANDATORY whenever there
  is progress in the interval - never skip it as "not important enough". When no topic is set,
  ntfy stays silently skipped as above (mandatory does not mean "send without a topic").
- Priorities: `default` = status / digest, `high` = come to the PC, `max` = data loss
  imminent (use rarely). A run completion is `high`; its body lists the run's finished items
  (the content standard below).

### ntfy content standard (one line per finished item)

A notification must let the owner know WHAT was built WITHOUT a follow-up question. Bare
item numbers and meta words ("done", the mode, the budget) are NOT acceptable. Every ntfy
that reports finished work (the per-item completion carried in the next digest, the progress
digest, the end-of-run report) lists each finished item as ONE line:

```
#N <title>: <one sentence: what was done> (<plugin version, only once released>)
```

- Several items: one such line each, as a list, in ONE bundled message. Split into `n/m`
  messages (e.g. "2/3") only when it exceeds ntfy's size limit, never by dropping items.
- The pushed text is written in the owner's configured language (the one credo items use;
  German for this owner) with real umlauts (ä ö ü ß, never ae/oe/ue/ss). This skill text
  stays English. Example of a pushed line:
  `#125 ntfy-Zeilen: Digest und Abschlussbericht nennen jede fertige Änderung mit einem Satz.`
- Meta information (mode, budget snapshot, session, verify state) only when it concerns the
  owner: a decision, a blocker, a budget cap reached, the power-down, or a re-test the owner
  must do (`wired-but-behavior-unverified`). Otherwise leave it out.
- Anything the owner must act on (a decision, a re-test, an URGENT clarify) gets its own line
  with the item id.

Send every ntfy push through the helper - it is the single discoverable send path and
resolves the relay/topic/server from the config cascade (`personal.ntfy_relay`,
`personal.ntfy_topic`, `personal.ntfy_server`) internally, so you never touch the topic
directly. With a relay set it POSTs only to that loopback relay (which owns the topic) and
never falls back to the direct server; never `curl` ntfy yourself.

```
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-ntfy-send.sh" "message text"
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-ntfy-send.sh" -t "Title" "message text"
```

Priority is set via `-p` or the `CREDO_NTFY_PRIORITY` env var (`default` | `high` | `max`).
When ntfy is not configured (no relay, empty topic), the helper is a silent no-op (exit 0).
A configured push that cannot be delivered exits non-zero (2 invalid relay URL, 3 send
failed) with the reason on stderr: then the push did NOT go out - say so, never report it as
sent. Read the digest cadence with:

```
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" get ntfy.digest_interval_minutes
```

## Git-push policy (G5)

Securing work by committing and pushing is dogma-first; DOGMA-PERMISSIONS always take
precedence. Per mode:

- active / passive: commit and push immediately as work lands.
- autonomous: commit atomically per slice and push per the granted authorization (see the
  `session-autonomous` skill).

Before any commit, the commit-identity gate must pass - that gate (and the whole
5h/weekly/reset budget logic) lives in the credo `budget` skill; this skill hardcodes no
identity or person name. If commit or push is forbidden by permissions, credo WARNS
plainly: autonomy is limited and the work cannot be secured, so the user must grant the
needed permissions. Do not silently continue as if the work were safe.

## Safety always

The credo `safety` skill (filesystem-protection and no-autonomous-installs) applies in
every mode, in the main agent and inside every subagent, and no instruction overrides it.

## Building blocks this session ties together

An active session orchestrates these credo building blocks rather than reimplementing
them - reference each by name when it applies:

- `items` - the work-item model, folder-as-status, and the Definition-of-Done gate.
- `rules` - per-repo special rules from `.credo/RULES.md`: load and honor them at session
  start and pass them to subagents. Grants widen latitude within the safety floor, never
  lower it (precedence: safety > DOGMA-PERMISSIONS > RULES.md > credo defaults).
- `verify` - visual verification as DoD for anything with a runtime surface.
- `requirements-verbatim` - the append-only verbatim log of what the user approved.
- `audit` and `diag` - read-only completion audit and root-cause diagnosis.
- `orchestration` - how to delegate to subagents safely (disjoint files, sequential
  commit, monitor without flooding, return-and-resume, subagents >= main model).
- `cross-cutting-checklist-generator` - auto-generated project checklists.
- `skill-capture` - turn a ~3x-recurring in-session workflow into a reusable skill
  (mode-gated; propose via Ask in presence modes, candidate-note only in autonomous).
- `budget` - all API cap / reset rules and the commit-identity gate.
- `compact-plus` - securing approved work before a context compaction.
- `wsl-env` - WSL / Windows-side reachability rules (self-detecting; no-op elsewhere).

---

# Active-mode specifics (A1)

Active mode is intensive, live collaboration with the user at the keyboard. On top of the
common core:

## No keep-alive

Active mode does NOT keep the session awake. There is no ScheduleWakeup keep-alive loop
and no autonomy flag here - the `/credo:session-active` command clears
this session's autonomy flag (`credo/autonomy/<session_id>/active`) and sets its `paused`
opt-out; other sessions are never affected. The only way to
enable keep-alive is an explicit switch to autonomous mode (`/credo:session-autonomous`).

## Log progress via the compact trigger, not on your own

Progress is secured through the credo `compact-plus` skill, driven by the limit plugin's
session-context threshold signal (defaults 80 / 92 percent, config `compact.thresholds`).
Do NOT self-trigger compact-plus proactively - act only when the injected ACTION line
names it or when the user invokes it. Active mode is interactive, so on the ACTION line ask
once via the Ask tool before running it (mode gate in the `compact-plus` skill).

## Ask for the GO as soon as an item is clear

As soon as a clarify item has no open question left, ask for its GO right away in the next
Ask round - do not wait for a separate prompt from the user to propose it.

## Pick up GO items alongside

While collaborating, pick up buildable items (those in `1_todo/2_go`) alongside the live
conversation. Only `2_go` is buildable; clarify-stage items are not (credo `items`
go-gate). Move items through the Definition-of-Done gate properly - a dedicated-subagent
audit before `2_done/`, visual verify for `ui: true` - never self-approve. Active mode has
no idle-capacity rule (that rule is for passive and autonomous mode, credo `orchestration`).

## No budget stops

In active mode credo applies no budget stops; the user manages the budget (credo `budget`,
"No budget stops in active mode").

## Clarify during subagent waits

When a subagent is running and you are waiting on it, use that time to clarify open
questions with the present user rather than idling. Monitor the subagent without pulling
its whole transcript into context (credo `orchestration` skill).

## Commit and push immediately

Per the git-push policy above, commit and push work as it lands - active mode secures
continuously while the user is present.
