Changelog of the credo plugin. Newest first. Months group releases; no day dates. History before v0.65.0 is summarized by minor version.

# 2026-12

## v0

### v0.118

#### v0.118.0

##### Added

- WSL: `credo-cleanup.py win-tmp` gives a session its own folder in the Windows temp folder, for files a
  Windows program must read. `own-rm` cleans it like the session TMPDIR, no matter what created the
  content, and the sweep removes it after the session ended. Other files there stay protected.

##### Changed

- `credo-playwright.py status` says `restart_needed=unknown` instead of `no` when it cannot tell whether the
  running browser server is older than the setting (set by hand, or native Windows).

### v0.117

#### v0.117.2

##### Fixed

- `credo-playwright.py status` said no restart is needed although the browser server of the session was
  older than the setting and still used the shared profile. It now checks the running server, and
  marks an open browser on the shared profile with `shared-profile`.

#### v0.117.1

##### Fixed

- The temp dir listing at item close shows only the 12 largest entries per group and sums up the
  rest. With many entries it filled the output on every closed item.
- Temp dir cleanup: a dead socket no longer keeps its folder only because another program uses a
  socket of the same name in a different place.

#### v0.117.0

##### Added

- Remote bridge: one ntfy push when the linked mailbox was unreachable for `fed_alert_minutes`
  (default 30, 0 = off), and one when it is back.
- One Playwright browser per session: `/credo:setup` (Step 4b) offers an own in-memory browser that
  closes after 10 idle minutes, so an idle session no longer locks out all others with "Browser is
  already in use". An optional second server `playwright-login` keeps saved logins in one fixed
  profile; one session at a time can use it, and the others are told which session holds it.
- RAM check before a new Playwright browser starts. When RAM is short (`resources.max_ram_percent`,
  on WSL also the Windows host), the call is denied and names the free RAM and the sessions with an
  open browser. A browser the session already has open is never held up. Switch off with
  `CREDO_BROWSER_GATE=off`.
- `credo-playwright.py status` lists the settings and every open Playwright browser with its session,
  age and memory.
- Closing an item lists the entries of the session's own TMPDIR and scratchpad with sizes and prints
  one ready `own-rm` command for them. The items skill says to run it for what is no longer needed.
- The periodic reminder names the own temp dirs once they hold 1 GB or more.

##### Changed

- Built-in presets, new models and efforts per role.
  `budget`: main agent Haiku 5.5/xhigh (recommendation), explore Haiku/low to medium or
  Sonnet 5.6/low, build Haiku/xhigh or Sonnet/low to medium, review Haiku/medium or Sonnet/low to
  medium; hard work as before.
  `balanced`: build Sonnet/medium or Opus 5.6/low without escalation, review Sonnet/low to medium,
  hard work five Opus/medium attempts, then back to the user.
  `quality`: review Sonnet/medium or Opus/medium, hard work Opus/medium to high, own max-allowed
  Opus/high. A custom preset that extends a built-in one gets these values for the roles it does
  not set itself.
- `quality` has its own maximum now, which replaces a `max-allowed` under `default-spawn-limits`: a
  stricter limit there no longer applies to `quality`. Set it in a custom preset instead. A custom
  preset that extends `quality` with `max-allowed` Opus/medium needs its own `hard` role, otherwise
  loading it shows a warning.
- `credo-preset.sh describe`: the rough subagent cost uses the list price per token (haiku 0.1,
  sonnet 2, opus 4), and the footnote says that a cheaper model can need more tokens per task.
- `/credo:setup`: the preset text names benchmark values from slopalytics.com as the author's
  basis for the models and efforts.
- `credo-cleanup.py own-rm` and the sweep remove a folder in a session's own temp dir that only holds
  dead sockets. A live socket, a fifo or a device still refuses it.
- `credo-cleanup.py own-rm` removes copies with preserved times from the own temp dir when every such
  file has a byte-identical original outside the temp dirs. Without one the folder stays, because it
  could be data moved in from another drive.

##### Fixed

- Unblock sweep: an old agent-created item (`clarify_owner: agent` without a provenance line in
  its History) returns from `3_blocked` to `2_go` when all its blockers are done, without an owner
  GO. Before, the move was refused and everything behind it stalled. Items with a sign of human
  ownership, and moves by hand, keep the GO gate.
- Mailbox: after a restart of the Tailscale sidecar the bridge container stayed in the old network
  namespace and answered nothing (HTTP 502, `-32603` in ChatGPT) until somebody restarted it. It now
  notices this and exits once the sidecar runs stably again, so docker starts it in the current
  namespace (`netns_exit_seconds`, default 60).
- Remote bridge: a failed state write (full disk) no longer ends the sync with the mailbox until the
  daemon is restarted. The sync pauses until the state can be written, and the mailbox keeps the
  messages until then.
- Item move guard: archiving a file below `.credo/process/` or `/tmp/` with a date in its name is no
  longer blocked only because a heredoc or a listing in the same command names an item path. This
  holds only when every step of the command is on a short list of harmless steps; everything else
  stays blocked as before.

### v0.116

#### v0.116.0

##### Changed

- Built-in presets `budget`, `balanced` and `quality` use `claude-opus-5-6` and
  `claude-sonnet-5-6`: Opus 5.5 becomes Opus 5.6 at the same effort, Haiku 5.5 at xhigh
  becomes Sonnet 5.6 at medium, Haiku at lower efforts becomes Sonnet 5.6 at low. The limits
  follow (max-allowed Opus 5.6/medium; `quality` min-allowed Sonnet 5.6/medium)
- No model is forbidden by default any more (the built-in Sonnet entry is gone); your own
  `forbidden-models` entries work as before and cover every version of the named model
- `credo-preset.sh` knows the 5.6 ids, the 5.5 ids stay valid in custom presets; versions of
  one model family cost the same in all limits, as in the spawn guard
- Check your own config after the update: an entry that forbids Sonnet now also blocks the
  Sonnet 5.6 stages of the built-in presets, so remove it or define your own stages. A preset
  that extends `quality` with Haiku stages needs its own `min-allowed`, otherwise those stages
  are raised to Sonnet 5.6/medium

### v0.115

#### v0.115.5

##### Fixed

- `credo-worktree-cleanup.sh` recognises squash-merged branches: a clean worktree whose
  changed files all match the base (offline content check), or whose GitHub PR was merged at
  the same tip (`gh`, time-bounded, failure = no signal), is removed and its branch is
  force-deleted after that proof; any change missing from the base keeps it

#### v0.115.4

##### Added

- One ntfy push when the public path turns BROKEN (two handshake timeouts, each within 15
  minutes of the previous one; at most one push per hour) and one when it
  recovers
- The bridge's own JSON-RPC `-32603` reads `internal error (ref <8 hex>)` with the same ref
  in the log line; `agent-setup` tells the agent that a `-32603` or timeout without a ref is
  a connection failure (retry after 30-60 s, then report the exact minute)

##### Fixed

- Remote bridge and mailbox: a public connection whose TLS ClientHello never arrives (it
  stalls after the PROXY header until the handshake deadline) now counts as a public-path
  failure ("inbound"), shown separately in the `status` line; a connection that closes or
  sends something other than TLS still counts as a scanner
- The handshake deadline is 10 s instead of 3 s, so TCP can retransmit a lost ClientHello;
  new config key `remote.bridge.hs_deadline` (the env override still wins)

#### v0.115.3

##### Added

- `/credo:call` and `scripts/credo-voice-call.py`: start, end, mute or unmute a Claude Code
  voice call by typing `/voice call|hangup|mute|unmute` into a session's own tmux pane under
  the shared pane typing lock, only on the owner's order (`--owner-order`), with the result
  line recorded; `status` reads the call state read-only
- `voice-call` skill: a dictated or typed owner order ("start a call", "hang up") runs the
  helper on the own pane; an agent never starts a call on its own initiative

##### Changed

- While Claude Code shows its voice call row in the footer, the periodic reminder, the "."
  wake, self-reload, self-compact and self-restart hold off (`credo_pane_guard`
  `block_on_call`), so no typed text lands in a running call

#### v0.115.2

##### Fixed

- The `[credo-ask]` text injected at session start and on every prompt now points at the
  credo verify skill for typed codes, the open-codes footer and all verify work, with the
  rule to load the skill first when its text is not in context (e.g. after a compact). It
  also names the veto anchors: the `### ✋✋ Vn · Veto possible: ... ✋✋` heading, the own
  `**✋: Vn**` footer part, and that a V code is never a question. Both hooks share one
  definition (`hooks/credo-ask-text.sh`).
- The periodic reminder and the self-compact, self-reload and self-restart workers (and the
  owner-type connector) no longer type into the same input field at the same time: they share
  one typing lock per tmux pane, held from the last empty-input check through typing and Enter,
  and check the field again inside the lock before they type
- A typed self-compact or self-reload line that still shows next to other text after Enter is
  reported (`failed: left in field`, ntfy) instead of counting as sent; nothing the owner typed
  is deleted

#### v0.115.1

##### Fixed

- Collection items no longer collect points the owner already decided: every writer runs the
  decided-point check first, the subagent brief and the audit disposition carry the rule, and
  audit and compact-plus re-check open entries and remove decided ones with a History line

#### v0.115.0

##### Added

- Remote bridge federation: a message a mailbox chat sends to an agent's identity on the
  mailbox is also delivered to that agent's conversation on the pc while the pc syncs and
  runs a credo that takes it (new capability `agent_fwd`), under the same id and sender
  (`from_peer.via: mailbox`, the sender's own agent binding only as the pc configures it).
  The pc wakes the agent; the mailbox holds its copy and wakes nobody for it. Read on one
  connector, the item is hidden on the other (no duplicate when the agent fetches both);
  read receipts go back to the sender, and a retraction follows the message to the pc
- Items that waited on the mailbox while the pc was off are forwarded once it syncs again;
  a forwarded item shows on the mailbox again, with a wake, while the pc stops syncing

##### Fixed

- A mailbox wake whose item the agent read through the pc no longer blocks later mailbox
  wakes ("a wake signal is already out ... not fetched since")

### v0.114

#### v0.114.0

##### Added

- Remote bridge: `agent-setup [--agent <name>]` prints one complete, user-agnostic setup
  text per agent: the wake automation (GitHub trigger on new comments of that agent's own
  wake PR, the comment is only a signal), the exact task text of that automation, the
  persistent-instruction points (standing instruction, stamp rule, own-request prefix or the
  autonomous-agent wording, how the conversation is recognised) and an acceptance test for
  both directions. With a linked mailbox the task text fetches both connectors on every
  run, because an empty fetch on one says nothing about the other; it answers through the
  connector a message came on, never answers acks, receipts or redelivered items, and
  answers once or ends the run
- Remote bridge: `agent-setup --send [--session <id>]` posts that text to the agent with a
  wake and the request to apply it; refused when the agent has no wake channel yet or when
  masking would change the text

### v0.113

#### v0.113.2

##### Fixed

- Remote bridge: the `name_required` refusal for a conversation of a connector paired for an
  autonomous agent (and for a dot-shaped conversation whose dot agent another conversation
  holds) now names the fix that works: `rename` with the agent's name, which moves the
  binding. It no longer sends such a conversation to `link_code`/`link`, which can never
  carry an agent's name. A conversation that lost the binding to an active one (seen within
  24 hours) is told to take a name of its own instead, so two conversations never flip the
  binding back and forth
- Remote bridge: an unnamed, unbound conversation of a connector paired for an autonomous
  agent takes that agent's binding automatically when the binding is held by a conversation
  of the same connector that has not been seen for 24 hours (for example one bound right
  after pairing). Never from another connector (also not one paired for the same agent),
  never another agent's binding, never the owner's agents; not on `rename` or `link`. The
  move is audit-logged (`identity_binding_moved`, reason `stale holder`)

#### v0.113.1

##### Added

- Remote bridge: `sign-setup --send` (also `sign-rotate --send`, with `--agent` and
  `--session`) posts the stamp rule to the agent with the request to store it in its
  persistent instructions, and reports whether it was queued and woken

##### Fixed

- Remote bridge: the secret masking no longer turns public key material into `***`. An SSH
  public key (`ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256/384/521`, also inside an
  allowed_signers line) and an OpenSSH `SHA256:` fingerprint stay readable in posts and
  replies, so the stamp rule with its trusted key can reach the agent. The exemption checks
  the exact structure (the blob must decode to a well-formed public key of that type, a
  fingerprint must be 32 bytes); a private key, a token or other text with a fake key-type
  prefix stays masked, and the token and credential rules still apply to everything
- Remote bridge: for an agent with `as_owner: false` (an autonomous agent) the `sign-setup`
  paste text and the session grant no longer say its messages count as the owner's
  instructions: they say its messages are always its own requests and that sensitive data or
  implementations need the owner's own approval. Owner agents are unchanged

#### v0.113.0

##### Added

- Remote bridge: one wake channel per agent. `wake setup|off|status|test --agent <name>` sets up and handles an agent's own wake repo and PR (an autonomous `as_owner: false` agent too); without `--agent` the first agent keeps `wake.json` and `<gh-user>/credo-wake` as before, every other agent gets `<gh-user>/credo-wake-<agent>`, kept in `wake-agents.json`
- `wake setup --repo <owner>/<name> [--pr <n>]` uses an existing private repo (e.g. in the agent's own account or organisation) and its open PR: a public repo, a repo the `gh` login cannot read, a closed PR or a locked one without write access is refused, several open PRs need `--pr`, and one repo and PR never serves two agents
- `wake status`, `status` and `info` list every agent's wake channel; `info --agent <name>` prints the standing instruction with that agent's channel and name
- The mailbox gets every agent's channel with `mailbox-setup` (`--force` drops a removed one) and may use an agent's own token in `data/wake-token-<agent>` for a repo in another account

##### Fixed

- A reply or message for a second agent no longer posts the wake comment into the first agent's repo: an item wakes only the channel of the agent it is for, and an agent without its own channel is not woken (`post` says why). Outstanding wakes, the comment cleanup and the `wait_replies` waiting check work per agent, so one agent fetching never clears another agent's wake
- `wake.json` now records the agent it belongs to (an existing one is pinned to the first agent when the bridge starts), so reordering `remote.bridge.agents` never moves the channel to another agent; an unaddressed item never wakes an autonomous agent, which cannot read it

### v0.112

#### v0.112.1

##### Changed

- The mailbox update docs say to never copy only the changed scripts: a new credo version
  may add modules

##### Fixed

- Remote bridge: a partial scripts copy (for example only the changed files copied to the
  mailbox) no longer starts and then fails every few seconds with a bare
  ModuleNotFoundError. `serve` checks every local credo module it and the scripts it loads
  (credo-peer-lan.py) import, computed from their import statements, and refuses to start
  with the missing file named and the update rule (copy the whole credo/ folder); `start`
  on the PC refuses the same way instead of reporting "on"
- Remote bridge: `status` shows a `modules:` line (ok or the missing files), and log lines
  for a runtime failure caused by a missing credo module name the file and the update rule

#### v0.112.0

##### Added

- Remote bridge: an agent in `remote.bridge.agents` takes an optional `as_owner: false` (default true, the behaviour so far) for an autonomous agent that works on its own. Its messages never count as the owner's: no owner note and no bound-agent mark (so the decision hint never treats its answers as owner answers), instead a note that it is the agent's own request and that sensitive data or implementations need the owner's own approval; also when `agent_messages_as_owner` is off. An unclear value (not true/false) counts as false. The session start line names the trust per agent, and `agent list` shows `as_owner` for every agent
- The field travels to the mailbox with the agent definitions (`mailbox-setup` into `bridge.env`, and every sync), validated like the rest

##### Fixed

- On the mailbox, `pair --agent <name>` and `agent list` / `agent resolve` now also know the agent definitions the pc synced (kept in `fed-mailbox.json`), so an agent added on the pc can be paired on the mailbox without editing `bridge.env`
- The trust follows the connector the owner paired: every conversation of a connector paired with `pair --agent <name>` for an `as_owner: false` agent is that agent's, renamed or not. It can never rename to an owner agent's or another agent's name (refused, the owner's binding stays), binds automatically only to its own agent, stays that agent's when the agent is later removed or renamed in the config, drops an owner-agent binding it held before, and never reads the posts or stamped orders meant for the owner's agent or chats; the same on the mailbox. The owner's dot is never chosen among `as_owner: false` agents. A connection without conversation ids whose paired agent is no longer configured now counts as not the owner (fail-safe)

### v0.111

#### v0.111.3

##### Changed

- The remote bridge marks a bound agent's messages in the marker line (`Sender: the owner's bound agent.`, written only for a bound agent), a stable signal that survives a LAN mirror relay. Messages from an older bridge without the mark still count by the from-name label, but only when delivered locally

##### Fixed

- The decision hook `credo-decision-hint.sh` now also reminds for an owner answer that arrives through the remote bridge: a message a bound agent sends on behalf of the owner (the bridge's owner note, no own-request prefix) is scanned like an owner prompt, only its message body (not the envelope, not the read receipts, not pasted credo text), and gets a `code-answers` entry. This also works when the bridge delivered the message into a LAN mirror session on another machine (the relay frames it twice and cuts the from-name). Own requests, unbound remote chats (also with a long name the relay cuts), mailbox messages, LAN and local peer messages stay skipped; the decision uses the exact envelope the bridge produces (from-name only, framing and marker line, bound-agent mark, owner note)
- `credo-decision-check.py` gives such a message the owner role in `locate` hits

#### v0.111.2

##### Fixed

- The decision hook `credo-decision-hint.sh` no longer reads the example codes of credo's own texts as an owner answer: a pasted or typed `[credo-reminder]` (its "Q4" example), resume, wake and harness prompts and pasted credo hints give no hint and no `code-answers` entry; a `<pasted_content>` block of such text is dropped while owner text around it (`Q12 a`) still counts
- `credo-decision-check.py` skips credo's own texts the same way in the requirements log, in older `code-answers` entries and for the owner role of `locate` hits

#### v0.111.1

##### Added

- `credo-decision-check.py prune-answers [--max-lines N]` bounds the local `code-answers` file: answers inside the 14-day check window stay, older ones shrink to the newest line per code, at most 1200 lines; the prompt hook runs it once the file passes 512 KiB (`CREDO_DECISION_ANSWERS_MAX_BYTES`)

##### Fixed

- `credo-decision-check.py` no longer counts code-like prose in owner quotes of the requirements log ("Q4 2026", "the V8 engine", "deploy in Q1", file names, paths) as answered codes: a code counts when the code registry holds it or it has the shape of an answer (`Q12 a`, `Q12: ...`, `Q12 1. go`, `..., q13 ja`, `/ Q14 a go`)
- The prompt hook's fallback without a transcript uses the same answer shape, so a line starting with "Q4 2026" stays silent
- `locate` finds question texts that contain double quotes, backslashes or non-ASCII letters in another case

#### v0.111.0

##### Added

- Every owner decision and agent self-decision lands readable (question/option text, answer, source) in its target before anyone acts on it: rule in the items, requirements-verbatim, orchestration, audit, compact-plus, verify and session skills, plus a done-gate point
- Target class per typed code: `credo-code-next.sh Q --item <id> | --target rule|new-item|none --text "<question>"` records it in a local code registry; `register X<n>` sets it later, `target` prints the counter dir
- `credo-decision-check.py`: finds answered T/Q/V codes whose target lacks the readable decision (exit 1 as a gate) and lists their hits in the project's session transcripts for a subagent to read
- UserPromptSubmit hook `credo-decision-hint.sh`: when an owner prompt answers T, Q or V codes the agent drew or wrote in this conversation (prose such as "Q4 2026" stays silent), reminds the agent to write each decision into its target first and names the registered target

##### Changed

- The requirements log entry of an answered code carries the question text and a `Target:` line (`### Question answered` zone)
- The audit checks the DoD itself against the verbatim requirement and the recorded decisions, not only the code against the DoD
- A late decision to a running subagent goes into the item first; the message points to the item line
- The periodic reminder also asks to check that every decision since the last check stands readable in its target

### v0.110

#### v0.110.0

##### Added

- `/credo:issue-prep` and the skill `issue-prep` prepare an issue, idea or bug report
  locally (item, duplicate search with the project's read tools, a draft in the format the
  GO-LIVE guide names, implementable without questions for cloud agents, trace and
  personal-data check, audit by a non-builder) and create it only at the item's go-live
  through the guide's write path, labels, board and marking
- GO-LIVE guide key `search` (the read tool for the duplicate search) and
  `credo-extern.sh guide-get <dir> <section> <key>` to read one key of the guide

### v0.109

#### v0.109.0

##### Added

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

##### Fixed

- Extern mode: a GO-LIVE History line with a date after the quote,
  `(GO-LIVE: "<owner quote>" 2026-01-02)`, now counts as go-live for `credo-extern.sh go-live`
  and the local-dev guard (also for `GUIDE-FALLBACK` lines); other trailing text still does not

### v0.108

#### v0.108.0

##### Added

- `/credo:setup-for-extern` sets credo up as a local, non-invasive layer in a project that
  has its own workflow without credo: read-only pre-flight, one question per block with
  pre-selected answers from `extern_setup:`, root-anchored targeted excludes in
  `.git/info/exclude` only, workflow type (cloud-agent or local, recommended from local
  signals), the onboarding model preset question, a DOGMA-PERMISSIONS preset and
  `CLAUDE.local.md` imports only when dogma is wanted, a local RULES.md pack and a final
  `git status --porcelain` check
- `scripts/credo-extern.sh` helper (`preflight`, `snapshot`, `verify`, `excludes`,
  `unexclude`, `enable`, `disable`, `status`, `active`, `go-live`, `claude-local`,
  `items-draft`, `rules-pack`) and RULES.md part templates in `templates/extern/`
- `credo-extern-guard.sh` PreToolUse hook: in extern mode with the local-dev guard on it
  denies push, pull request and issue writes, mutating `gh api` calls and MCP write tools of
  items without a `(GO-LIVE: "<owner quote>")` History line; it never acts outside the
  extern mode
- `credo-init.sh` local-only mode (`CREDO_LOCAL_ONLY=1`, kept by the extern block): one
  `/.credo/` exclude line, nothing re-included

### v0.107

#### v0.107.0

##### Added

- `/credo:pr-review` (thin command) and the skill `pr-review`: an opinionated review of any
  pull request, focused on core principles, real bugs and real risks, without nitpicking. It
  offers `pr-vetting` first (the owner may skip it and decides after its result whether the
  review continues), classifies the PR (workflow / behaviour, product code, or mixed per part),
  runs parallel target, reference and code-review subagents, maps workflow parts per core
  principle (equal / weaker / stronger / missing), states the repo's workflow type
  (cloud-agent-oriented or local), lists every conflict between the reference and the repo's
  rules for the owner, and ends with options (approve / approve + follow-up issues / request
  changes), a recommendation and a ready-to-paste review text. Nothing is posted, approved,
  commented or labelled without the owner confirming that exact action. Execution class B
- `scripts/credo-pr-review-ref.py`: local shallow mirror of the public marketplace and dogma
  rules repositories under `${CLAUDE_CONFIG_DIR:-~/.claude}/credo/pr-review-ref/` for
  pr-review. It checks the default-branch HEAD SHA with `git ls-remote`, fetches only when it
  changed, reports per-source status and SHA, falls back offline to the existing mirror or the
  newest installed plugins (reported as `offline_fallback_used=yes`), lists the
  principle-defining docs (`sources`) and prints the digest path keyed by both SHAs
  (`digest_status=rebuild` after a change). Tested in `scripts/test-credo-pr-review-ref.sh`
- pr-vetting honours an output location, project rules and a review focus passed in by a
  caller (pr-review); standalone it reuses an existing pr-review structure (a project rule or
  folders with `review-*` files, asking the owner when in doubt) before falling back to
  `.pr-review/`; its NITs stay in the resolved output folder and never go into a collection
  item. Its known-contributor depth gate is unchanged

### v0.106

#### v0.106.1

##### Fixed

- The native Windows LAN relay (`credo-peer-lan-win.ps1`) delivers a message that still reaches an ended or restarted session instance to its newer instance, with the same rule as the Python relay (same user-set name, started no earlier, exactly one live candidate; otherwise dropped as before)

#### v0.106.0

##### Added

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

##### Fixed

- Peer messages reach the newest instance of a session name: the LAN relay roster announces only live sessions (newest first), so the mirror row of a restarted session's old instance disappears on every peer, and a message that still reaches the old instance is delivered to its newer instance (same profile and caption, exactly one candidate)
- The cross-profile peer bridge no longer mirrors (and prunes its mirror of) a descriptor whose pid was reused by another process after that session ended or restarted
- A new `[credo-peer]` PostToolUse hint on `SendMessage`: when Claude Code reports a new session under a previously used name, the agent re-sends what went to the old instance since the restart to the new one without asking the user (same name only); the peer etiquette states the newest-instance rule
- SessionStart puts a `[credo-rules]` reminder with the absolute path and line count of the
  target repo's `.credo/RULES.md` right after the Ask-tool rules while credo is active, so it
  stays in the visible part of a long context (it was only named deep in the skill list)
- An untagged non-read-only Agent spawn now passes with a visible warning that names
  `credo-preset.sh stage <role> <attempt>` and asks for the `[credo-role: ...]` tag, instead
  of a quiet ok line
- The spawn hook warns (never denies) when a build, review or hard brief in a repo with
  `.credo/items/` names no item (`#<id>` or an item path)
- The typed-code reconcile note is a warning with the exact `credo-code-next.sh` command to
  run next time
- pr-vetting Step 0.5 is a hard gate: no further step for a known contributor before the
  maintainer's depth answer; autonomous runs stop the vetting there

### v0.105

#### v0.105.0

##### Changed

- `/credo:self-restart` runs without a question in every session mode. New `run --auto`:
  in autonomous mode it is announced at least 5 minutes ahead as before (ntfy + transcript
  line, cancellable; the plain `run --announce 300` still works there). In interactive
  modes (active, passive, none) the agent announces the restart in chat, then the worker
  waits a cancellable window of at least 20 s (`--announce`, default 20, no ntfy push) and
  restarts only once the tmux pane is idle with an empty input field and no dialog, Ask,
  permission prompt or menu open (the existing pane guards, unchanged). Without a tmux pane
  the input field cannot be checked, so interactive `--auto` is refused there and the agent
  asks once and uses `--user-confirmed`. A plain `run` outside autonomous mode stays
  refused (exit 3). `--no-background-work` stays required: a restart ends background work,
  so it runs only once no own background subagent, shell or monitor is left.
  `--user-confirmed` now means the user asked for the restart himself (no window). The
  marker records `run_mode`.
- The command execution classes (SessionStart knowledge text, `/credo:session-init`,
  README) list `/credo:self-restart` in the "[A] no question in any mode" group with the
  background-work caveat; only `/credo:self-compact` stays autonomous-only. The
  self-reload fallback text (command doc and the woken-turn note) and the
  session-autonomous skill follow the new rule.

### v0.104

#### v0.104.0

##### Added

- The first-time credo onboarding at session start asks for the model preset in the same Ask round as the
  mode, pin and optimisation questions: keep the current preset or pick another, with an overview generated
  from the preset definitions (main-agent recommendation, model/effort per role with escalation rungs, rough
  subagent cost relative to the cheapest preset). The answer is stored in the project's `.credo/config` and
  never asked again for that project; never asked in autonomous sessions
- `credo-preset.sh describe [name|--all]`, `ask-due`, `set <name>` and `keep` for that question;
  `/credo:session-init` asks it while still due and `/credo:setup` Step 2d shows the same generated overview

##### Fixed

- The Bash ledger records relative creation targets (`mkdir` and the other creating commands) and
  follows relative `mv` paths after literal `cd <dir>` steps of a plain top-level `&&`/`;`/newline
  chain, so `cd /repo && mkdir -p .review/1 && ...` makes `/repo/.review` own and an emptied dir
  goes by `own-rm` without asking. A variable cd, `cd -`, `pushd`/`popd`, a cd in a subshell,
  brace group, `if` or `$(...)`, a cd reached through `&&` (for commands after a later `;`), and
  a `||`, pipe or `&` before the command keep the old behaviour (not recorded).
- An own-rm refusal "not in its ledger" names why own material can be missing there (a command credo
  cannot follow) and that rm/rmdir is no fallback; the safety skill states the owner rule: own,
  provable, surely unneeded material goes through own-rm without asking.

### v0.103

#### v0.103.1

##### Fixed

- The plugin-freshness hint shows the inline call forms the guards accept (`python3 "$(...)scripts/<file>.py"`,
  a `.sh` script run directly) and warns that `bash "$(...)..."` is blocked by CC Safety Net

#### v0.103.0

##### Added

- LAN relay offline outbox: `credo-peer-lan.py send --to <session name> "<text>"` leaves a
  message for a peer session on another machine that is offline right now. The relay keeps
  it (0600, atomic, persistent, a corrupt file is moved aside) and sends it over the link
  once a linked relay announces a live session with that name, with the same envelope,
  labels and consent gate as a live message (never a trust marker) plus a queued note
- Delivered means received: the receiving relay confirms a queued message only when its
  id (`credo-queued-id` in the opening tag) shows up in the target session's transcript as
  input the session took into its context; until then it stays "sent, awaiting receipt"
  and is resent, never shown twice to a live session, injected again only into a new
  session of that name when the first one ended without receiving it
- At most once across machines: a handed-over message stays bound to the relay that may
  have injected it until that relay confirms the receipt or answers that the session ended
  without it (after an address change it follows the paired peer id, never a relay that
  only announces the same machine name); a receipt counts from every address the message
  was sent to
- `outbox` lists queued / sent / delivered messages, `outbox cancel <id>|--to <name>`
  withdraws them; messages never expire; caps per target (20) and in total (200) refuse the
  new message; the sending session gets a one-time delivered notice on its next prompt
  (only sessions named in the profile's notice flag run the check; an unseen notice ages
  out after 7 days)
- The `[credo-peer]` SendMessage hint points agents to `send --to` when a peer on another
  machine is not reachable
- Tests: `test-credo-peer-lan-outbox.sh` (store, receipts, end to end over two relays);
  outbox cases in `test-credo-peer-message.sh`; a third relay covers the cross-machine case
- The optimisation-audit opt-in question offers Later besides Yes and No
  (`credo-optimize-state.sh optin later`): not now, asked again on a fresh start once
  `optimize.idle_days` (default 7) have passed, the same threshold as the returner offer.
  New `credo-optimize-state.sh optin-due` tells the hooks, `/credo:session-init` and
  `/credo:setup` when the question is due.

##### Fixed

- Typed codes (T, Q, V) no longer run backwards inside one conversation. `credo-code-next.sh`
  resolves its counter as `CREDO_DIR` > session pin > cwd `.credo/` > a git repo without
  `.credo/` (its own counter in `<git common dir>/credo/code-counters`, shared by the repo's
  worktrees, never a versioned file) > the profile counter, now only for hubs and folders
  outside a repo. A repo that gets `.credo/` later continues above its old repo counter.
  A pin on a git repo without `.credo/` uses that repo counter too (no untracked `.credo/`
  is created), and a read-only git dir falls back to the profile counter
- A per-session ledger (`<profile>/credo/code-sessions/<session id>`) remembers the highest code
  per type of the conversation; every draw continues above it, the new `carry` mode raises the
  target counter to it, `/credo:project` runs it right after the pin, and the Stop-hook
  reconcile carries it before it checks the reply (a carried code is no hand-issued code)

### v0.102

#### v0.102.1

##### Fixed

- `credo-worktree-setup.sh` links `CLAUDE.local.md` into a new worktree by default (built-in
  list and dogma's default list), only when it exists in the main checkout and is ignored;
  absent or versioned, nothing is linked

#### v0.102.0

##### Added

- `credo-cleanup.py own-rm` removes a directory a Bash command of the session created on a
  Windows drive under WSL (drvfs, no birth time), or a path inside it. One bounded, read-only
  PowerShell call (`credo-win-ctimes.ps1`, Windows PowerShell from `C:\Windows\System32`, 60 s,
  at most 200000 entries, `\\?\` paths so over 260 characters work) lists the NTFS creation
  times: the directory's own must lie inside the creating call's window (clocks compared during
  the call), every entry must be at least as new as the directory, the only reparse points
  allowed inside are symlinks WSL made (LX symlinks and NT symlinks, also to a directory, so a
  venv goes; removed as links, never followed; a junction, mount point or cloud placeholder
  refuses the tree), and the WSL walk must see exactly the listed
  entries with unchanged inodes; all #252 rules still apply. The delete goes through drvfs and
  removes only the proven inodes. Interop down, a timeout or an unreadable listing stays
  report-only with the reason
- The ledger records the creating call's window (`call`) for creations without a birth time
  (drvfs); their ambiguity check covers every other call open during the whole window

### v0.101

#### v0.101.0

##### Added

- The Bash ledger hook records what well-known creating commands make: `mkdir [-p]` (topmost
  new dir), `git clone`, `curl -o`/`-O`, `wget -O`/`-P`, `python -m venv`, `virtualenv`,
  `uv venv`, `pip install --target`, `huggingface-cli`/`hf download --local-dir`, `tar -x -C`,
  `unzip -d`, `7z x -o` and `cmake -B`. Literal paths only (absolute, or relative without a
  `cd` in the command), missing before the call, born inside it, with the agent id and the
  ambiguity mark of #248; the hook only stats the paths, it never walks a tree
- `credo-cleanup.py own-rm` removes such a directory as a whole (or a path inside it) when the
  transcript holds the successful call, nothing inside is older than its recorded birth,
  belongs to another user, is a mount or a repository the session did not clone, and nothing
  changed for 2 minutes; a git clone goes with its `.git` unless it holds local work (`git status
  --porcelain` output, commits no remote has, a stash or a detached HEAD) or submodules. On a
  Windows drive (drvfs, no birth time) only a single downloaded file goes; a directory there stays report-only
- `credo-cleanup.py report` shows sizes, `created_by` and a `leftovers` line for own paths
  outside the temp dirs
- A Stop hook (`credo-ledger.py stop`) adds one hint line when the session's own leftovers
  outside the temp dirs reach `cleanup.leftover_hint_mb` (default 500, 0 = off), once per
  session and threshold; the main agent gets it with its next tool call
- The safety, items, orchestration, session-autonomous and wsl-env skills tell agents to clean up own downloads,
  venvs, clones and extracted archives with own-rm at the end of an item or run
- A creation counts as ambiguous only when another credo session's call open at its birth could
  have made the same path: it named the path, an ancestor or a descendant (pre marks of open
  calls, the new `windows-info.log` for closed ones), or it named no complete set of targets (any
  command the parser does not understand, like a script, `uv sync` or `bash -c`, makes a call
  incomplete even when its output goes to a named log file, as do backticks, substitutions in
  heredocs or `${...}`, `env -C`/`-S`, `sudo -D`, `pip install`, `cmake` and extra curl/wget/tar
  outputs) and
  the path lies in the tree of its cwd or a literal `cd` dir; a non-literal `cd` or a call of an
  older credo version (no info) stays ambiguous
- Unread retention is bounded by `remote.bridge.unread_max_per_recipient` (200) and
  `unread_max_total` (1000). A cap drops side notes (acks, receipts, retraction notices)
  before real messages, and expiry notices are capped in their own pool, so notices never
  push out a message. When a cap drops the oldest unread message, the sender gets an
  "expired unread" notice (a chat an `expired` item on its next `wait_replies`, a session a
  silent line like a read receipt) and the recipient sees `expired_unread` ("N older
  messages expired unread (oldest from <time>)") on its next `wait_replies`.
- A recipient gone from the registry or not seen for `unread_stale_days` (90) loses its
  unread items older than 7 days, with the same sender notice.
- Expiries cross the pc/mailbox federation (`expiry`, capability `expiry`), so a sender on
  the other side hears of them too; a retraction of an expired message says "before
  delivery".

##### Changed

- session-move `cleanup-script` reports a finished move (source transcript already removed, verify manifest and target transcript present) as "already cleaned up" with its leftovers and exit 0 instead of REFUSED
  (a script is written only for leftovers that pass the same rules; no leftovers prints "nothing to do"; source and target transcript both gone still refuses)
- `/credo:self-reload` is harmless and runs without a question in every session mode:
  `run --auto [--update]` is no longer refused outside autonomous mode. Every pane guard
  stays (own pane only, idle, empty input field, no dialog, Ask, permission prompt or menu
  open). `--user-confirmed` is still accepted as the older spelling; `run` without a flag
  is still refused (exit 3).
- The command execution classes (SessionStart knowledge text, `/credo:session-init`,
  README) start with a clear "[A] harmless, no question in any mode" group: session-init,
  project (show only), explain, self-reload, the read-only `check` / `status` of the self
  tools, and the read-only `status` / `check --no-install` / `whoami` / `netinfo` / `pairs`
  of peer-lan and `status` of peer-remote. self-restart, self-compact and every [B] / [C]
  command keep their gates.

##### Fixed

- The remote bridge no longer drops a message silently when its recipient has not fetched
  it within 7 days (#253). An unread item for a chat (also a linked one, the dot, a reply to
  a chat's message) is kept however long the chat does not poll, on the pc and on the
  mailbox; fetched items keep the 7-day lifetime.
- On the pc, a session's answer to a mailbox chat that is not pushed to the mailbox yet
  counts as unread: it no longer ages out silently after 7 days or under the 500-item cap
  while the mailbox is unreachable.
- The cross-profile peer bridge hook no longer runs into its 10 s timeout on
  `UserPromptSubmit`: it does its work in one Python process instead of forking grep and
  basename per descriptor (about 600 processes per run, 2-10 s on a loaded machine; now
  under 0.1 s), skips stale descriptors before reading them, scans a symlinked `sessions/`
  dir once, and stops at a time budget (`CREDO_PEER_BRIDGE_BUDGET`, default 2.5 s,
  at most 5 s, fail-open) with a hard stop 2-3 s later.

### v0.100

#### v0.100.0

##### Added

- The remote bridge lets a sender retract its own message by `message_id` (#250). Chats use
  the new MCP tool `retract`, sessions `credo-remote-bridge.py post --retract <msg id>`. Only
  the sender may retract it (the chat, also through its linked identity on the other
  connector, or the same session); anyone else and any unknown id get the same refusal, so
  nothing tells whether the id exists.
- A message not delivered yet is dropped ("retracted before delivery"). For a message
  already delivered the recipient gets a notice that it was retracted and may already have
  been acted on (a session an injected bridge notice, a chat a `retracted` item on its next
  `wait_replies`, routed like the message, never stamped, no wake, no receipt), and the
  sender gets "retracted after delivery (<time>)". Nothing already done is ever claimed
  undone.
- `send_message(..., supersedes=<id>)` and `post --supersede <id> <text>` send a new message
  that replaces an older one; the old one is retracted pointing at the new id.
- Retractions cross the pc/mailbox federation both ways (`retract` / `retract_result`,
  capability `retract`). A retraction that arrives first leaves a tombstone bound to the
  sender, and an older bridge on the other side gets an honest `not_supported` instead.

##### Fixed

- session-move cleanup-script no longer refuses a session resumed in the target because the
  peer bridge mirrored its pid file into the source (or a profile whose sessions/ links to
  it). A live holder counts as resumed in the target when its process environment names the
  target (when readable), every native pid file lies in the target, every bridge mirror names
  the target as origin, and the target transcript was written since the copy; a session
  really live in the source still refuses
- session-move counts a sessions/ dir reached through a symlink once
- session-move cleanup-script skips a manifest item gone from both profiles with a report
  line instead of refusing the whole cleanup
- session-move plan skips Claude Code's shared failed-telemetry queue files
  (telemetry/1p_failed_events.<id>.<other>.json) with a report line instead of refusing the
  session; they are never copied or cleaned up

### v0.99

#### v0.99.0

##### Added

- `credo-cleanup.py own-rm` removes the session's own material outside the temp roots too, also in
  another repository than the session folder (#248). That covers a file the Write/Edit tool created
  (transcript-confirmed), a literal Bash write target, and a directory the Write tool created on the
  way when every inode in it is ledger-proven by dev+inode+birth. One unproven entry refuses the
  whole tree, and the delete re-checks every inode against the proven set. Never a repository or
  worktree root, anything inside `.git`, the working directory or its parents, a path of depth <= 3,
  a git-tracked file or a Windows-drive path outside the Windows temp dirs. The done-gate purge
  still only takes temp-root files.
- Agents of a session are kept apart (owner rule). The main agent removes its own material and that
  of its subagents, a subagent only entries with its own `agent_id`. The PreToolUse(Bash) hook
  writes a one-time ticket with Claude Code's `agent_id` for every `own-rm`, `purge` or `keep` call
  the command runs (literal helper path or `$CREDO_CLEANUP`, valid 10 seconds); without a ticket
  the caller is unknown and no ledger entry goes. The ledger guard covers the ticket dir.
- The ledger hook records every directory a Write creates on the way (`write-parent`, with the file
  it was created for) and literal Bash write targets outside the scanned roots (`root_kind:
  "target"`, real path, same checks as #212).
- Moves keep ownership. A literal `mv` or `git mv` of the session moves the ledger entries at once;
  any other same-file-system move is found by its identity (dev+inode+recorded birth) until the
  boyscout prunes the old path. A hard link is no move, a cross-file-system move is not own any
  more, and moving foreign material never makes it own.
- The ledger cleans itself. Removed entries are dropped by a rewrite under the ledger lock (no
  `removed` lines any more), and a rate-limited boyscout pass over a small batch of entries drops
  those whose path is gone or holds another inode for a day.

##### Changed

- The safety skill states the agent rule for own material, only what is surely no longer needed
  and never another agent's. Python- or shell-created output outside the temp dirs is not provable
  and stays for the owner.

### v0.98

#### v0.98.5

##### Fixed

- `credo-cleanup.py own-rm` recognises the current Claude Code scratchpad layout
  `/tmp/claude-<uid>/s/<id>/scratchpad`, where `<id>` is a 12-digit hash of the session id
  (first 8 bytes of sha256 of the lowercased id, modulo 10^12), next to the older
  `/tmp/claude-<uid>/<project>/<session id>/scratchpad`. Before, the new scratchpad was not seen
  as a session root, so files and dirs a subagent made there through a script, `mkdir` or a
  redirect were refused as "not in its ledger", and a recorded file rewritten with a new inode as
  "replaced since it was recorded". Inside the session TMPDIR and scratchpad no ledger entry is
  needed; the tree checks (born after the root, no older modification time, no symlink on the
  way, denylist, 2-minute idle time) stay, and the root itself is never removed. Outside those
  roots the ledger rule is unchanged.
- Every own-rm, purge and sweep tree check now also refuses a tree with an entry owned by
  another user (POSIX).
- The self-restart scratchpad snapshot uses the current scratchpad layout when it exists.

#### v0.98.4

##### Added

- Remote bridge `start` and `status` check the MTU of the default-route interface (from
  `/proc/net/route`, else `eth0`) against `tailscale0`. When it has no room for the
  tailscale MTU plus 80 bytes of WireGuard/UDP overhead, they print one `mtu: WARNING`
  line and the fix lines. Under WSL2 (kernel release contains "microsoft") the fix is
  `sudo ip link set dev <if> mtu 1500` now and a `[boot]` `command="ip link set dev <if>
  mtu 1500"` line in `/etc/wsl.conf` for good (a sed for a plain single `[boot]` section,
  a new section appended when there is none, the resulting line when an existing
  `command=` must be extended inside its quotes, a manual-edit hint for other spellings),
  with the notes that 1500 assumes the Windows adapter allows it (`Get-NetIPInterface`)
  and that the line can be removed again if a VPN breaks. A wsl.conf counts as fixed only
  when its `[boot]` section already sets at least the needed MTU. Other hosts get a
  generic hint. The check only warns, it never runs sudo or edits a system file. Unknown
  MTUs give no line, and the mailbox role skips the check. `funnel-check` prints the same
  fix lines after its MTU hint and measures the default-route interface instead of a fixed
  `eth0`.
- `/credo:peer-remote` (start, setup, Troubleshooting) and the `wsl-env` skill describe the
  WSL2 MTU pitfall and its fix.

#### v0.98.3

##### Added

- Remote bridge `status` prints a `public path:` line: `ok` with the last public (Funnel)
  MCP request, or `WARNING` / `BROKEN` with the TLS handshakes from the internet that timed
  out after the ClientHello since the last one that worked, the last public MCP request
  and a pointer to the MTU troubleshooting. Tailnet and loopback sources and connections
  without a complete TLS handshake record header do not count. The daemon keeps this in
  `public-path.json` (0600, no addresses; written only when the fail count changes or a
  time moves by more than a minute) and logs the first timeout once.
- `funnel-check` (also `status --probe`): connects to the bridge through its public Funnel
  address the way ChatGPT does (name resolved by a public resolver, config
  `probe_resolver`, default `1.1.1.1`, IPv6 resolvers too), reports `ok` with timings or `TIMEOUT` with the
  measured `eth0` / `tailscale0` MTU and the likely cause. A tailnet-only answer (MagicDNS)
  gives no verdict instead of a false `ok`.
- `/credo:peer-remote` Troubleshooting: "-32603 / TLS handshake timeout over Funnel" (MTU
  blackhole on a direct UDP path) with three fixes.

##### Fixed

- `post` with `--in-reply-to` a message that came through the mailbox now prints when that
  mailbox chat last polled, not the poll time of the pc's agent identity.
- A spontaneous `post` to the agent that waits on the pc (the agent stays pc first) says
  "the chat polls through the mailbox (last ...); this post waits on the pc connector until
  it polls there" when the agent polled the mailbox more recently than the pc.

#### v0.98.2

##### Changed

- Remote bridge `post` prints one honest wake line after "queued for": `wake: sent` (with
  the PR number) or `requested` only when the bridge recorded it, `skipped (<reason>)` (a
  wake already out, the chat waiting in wait_replies, not the agent chat), `failed`,
  `none` (no wake channel, or a progress update), `pending` (bridge not running, or the
  mailbox decides) or `unknown`. The bridge records the outcome per item in `wakes.json`;
  for a post to a mailbox chat the mailbox reports its outcome with the delivery (new
  exchange capability `wakes`). When a wake goes out, the last-polled line says "the wake
  signal prompts it to fetch this, no manual nudge needed" instead of "it reads this on
  its next wait_replies" (also when an unfetched wake is already out; a waiting chat
  "gets this directly"). Outcomes the mailbox decided name the mailbox in every line.

#### v0.98.1

##### Added

- Remote bridge sent echo: whatever a session sends to a remote peer (a reply the Stop hook
  captures, or a successful `credo-remote-bridge.py post`) is shown in its terminal as a hook
  message with peer, kind, time and msg id plus the exact masked text, without line prefixes;
  long texts end with "(N more lines)"

##### Changed

- The docs and the `mailbox-setup` steps say that updating the mailbox needs `docker
  compose restart bridge` after copying the new `credo/` folder (the scripts are a
  read-only mount, so `up -d --build` alone keeps the old code running), and that chats
  which must work always-on should have only the mailbox connector enabled, because the
  ChatGPT model does not see a failing pc connector

##### Fixed

- The remote bridge lists the dot once when it is bound on both the pc bridge and the
  mailbox. The other bridge's row of the same agent joins the row here (`origin`,
  `fallback`, `bridges` such as "pc, mailbox fallback"), and the dot no longer sees itself
  on the other bridge
- The mailbox counts the pc as online for 45 s after its last sync (was 90 s), and its
  `list_sessions` shows `pc_last_seen` ("12 s ago") and `pc_last_seen_at`. While the pc is
  off, its sessions are shown as `status: pc offline` with `last_known_status`, not as a
  live busy or idle
- The mailbox reports its own `bridge_version` instead of "unknown". `mailbox-setup` writes
  the version next to the copied scripts (`credo/scripts/credo_version.py`), so a copy
  without the hidden `.claude-plugin` folder still reports the version
- Read receipts, the `receipts` command and the `post` notes show local time with the
  zone; machine fields stay UTC. `mailbox-setup` gives the mailbox container the pc's zone
  as a POSIX `TZ` string in `compose.yaml` (the image has no tzdata), so the mailbox shows
  the pc's local time too; apply it with `docker compose up -d`
- The `post` note now reads "the chat has not fetched messages yet"

#### v0.98.0

##### Added

- Remote bridge: one name per chat across the pc bridge and the always-on mailbox. Names
  are unique across both bridges (each side keeps the other's last known names while it is
  off). New tools `link_code` and `link`. The chat links its identity on one connector with
  its identity on the other by itself, with a one-time code (10 minutes) that only the
  bridge holding the name issues and checks; the issuing identity keeps its name, the other
  takes it over and releases its own. Renaming either renames both; only the last name of a
  chain counts. The pc owns the link table and sends it in every exchange; versions
  (counter plus time) decide renames made while the bridges were apart, a real tie goes to
  the mailbox, and the side that changed is told once on its next call
- The name is mandatory. A chat without a name gets only `rename` and `link`; every other
  tool answers `name_required` with the taken names, the chat's handle and the instruction
  to link first (rename as the fallback). The dot keeps working through its agent binding
  and never links
- Read receipts: a sender gets "msg <id> from <sent>, fetched <time>" when a chat fetches
  its item - another chat as a `receipt` item (also across the federation); a session
  silently (posts, automatic replies, acks and errors): stored on the pc, listed by the new
  `receipts` command and counted in `status`, and carried as a short block by the next real
  delivery into the session, so a receipt never costs a turn. Never stamped, never a wake,
  no message marker, no receipt for a receipt or a redelivery. `post` prints the message
  id
- `post` and `send_message` say when the target chat last polled (`target_note`)
- Fetch first: every tool result except `wait_replies` carries an `unread` block (count,
  senders, oldest time, no content; real messages only, acks and receipts only as a side
  note) with the instruction to call `wait_replies` without a
  filter first; linked chats also hear of what waits on the other connector. The MCP
  `initialize` answer now carries `instructions` with that rule
- Agents on the mailbox: `mailbox-setup` copies the pc's agent definitions (names, kinds,
  aliases, no secrets) into `bridge.env`, and the pc sends them on every sync; the
  mailbox keeps the last ones while the pc is off and binds the dot by the same rules as
  the pc. Stamping stays on the pc
- Mailbox first: posts and chat messages to a chat linked on both bridges go through the
  mailbox while the pc reaches it, else to the pc identity; the dot stays pc first. Tool
  descriptions and a `hint` field name which connector a chat should use

##### Changed

- A rename to a name that a chat on the other bridge holds is refused (`name_taken`, with
  a `next_step` to link) instead of creating two chats with the same name; two chats that
  took one name while the bridges were apart keep it for the earlier one, the later one is
  told to rename
- Upgrade note: chats already carrying the same name on both bridges without a link keep
  it only on the pc side; the mailbox chat is told to rename or link

### v0.97

#### v0.97.2

##### Changed

- `plugin.yaml` lists every credo command again (adds `session-move`, `self-restart`,
  `self-reload`, `self-compact`, `peer-lan`, `peer-remote`) and carries the current
  `disable` description
- `/credo:psalm`: the credo command table is complete (roles, sandbox-promote, explain,
  disable, enable, self-restart, self-reload, self-compact, peer-lan, peer-remote), the
  Hydra table lists `create` and `spawn`, and the GSD section points to `/gsd:setup` for
  first-time use

#### v0.97.1

##### Added

- Remote bridge: `post --to <chat>` on the pc reaches a chat that exists only on the linked
  always-on mailbox (by handle, canonical name or display name). The post is masked as
  usual, waits in the pc bridge's federation queue (same `queue_max` and `queue_ttl_hours`
  as the mailbox queue), crosses on the next sync and lands only in that chat's
  `wait_replies`, never stamped and with stamp marker lines defanged. `post` says honestly
  whether it was delivered, queued on the pc (mailbox unreachable or bridge not running)
  or refused; a name both sides carry is refused as ambiguous
- The mailbox reports item ids it could not apply (`dropped` in the sync answer, also
  again for a repeated send, and `pending` while a concurrent call still applies one);
  the pc holds session posts back from a mailbox that does not report them (older credo)
  and keeps them under a cap of their own, so they never block chat-to-chat relays
- A post that ends undelivered after `post` stopped waiting gives the posting session one
  notice

##### Changed

- Remote bridge mailbox setup: the wake channel is a regular recommended step (opt-out)
  instead of a trailing optional note. `mailbox-setup` says it can be skipped and what is
  lost without it (the mailbox cannot wake the agent, e.g. the dot, while the pc is off);
  `/credo:peer-remote` offers it by default during the mailbox setup and skips it only
  when the user declines

##### Fixed

- `post --in-reply-to` a message that came through the mailbox names that mailbox chat as
  the target instead of the agent, and accepts `--to <that chat>`

#### v0.97.0

##### Added

- Remote bridge: optional always-on mailbox. `remote.bridge.role: pc|mailbox` (default
  `pc`, env `CREDO_REMOTE_BRIDGE_ROLE`); a bridge in role `mailbox` runs on an always-on
  device with its own Tailscale node, own Funnel 443 and own ChatGPT connector (OAuth,
  pairing, mTLS, identities, rename, chat to chat, `wait_replies`, wake channel through the
  GitHub REST API with a token file). It has no sessions, captures no replies and never
  stamps (`sign-setup` is refused there, a key file is ignored); messages for Claude
  sessions are queued (`queued: true`, `queue_max` 200, `queue_ttl_hours` 24, then an
  `error` item for the sender; `queue_full` beyond the cap)
- Federation between the two bridges: the pc bridge long-polls the mailbox's tailnet-only
  sync API (`POST /sync/v1/exchange` on `sync_port` 48621 behind `tailscale serve` 8443)
  with a shared 64-hex secret (0600 on both sides, constant-time compare, failed tries rate
  limited, optional `federation_peer_login` check), backoff while the mailbox is down; the
  mailbox never connects anywhere. Each side lists the other side's chats in
  `remote_peers` (`via`), chat-to-chat messages are relayed, queued session messages are
  delivered by the pc and their acks, answers and errors flow back (`via: pc`). Ids and
  sequence numbers keep every message at most once each way; 1 MiB and 100 items per call
- Messages that came through the mailbox say so in their header and never count as the
  owner's instruction; items sent to the mailbox are never stamped and stamp markers in
  them are defanged
- `mailbox-setup <folder> [--name]` prepares the deployment folder locally (compose with the
  official Tailscale sidecar in userspace mode and the hardened bridge container, serve
  config, env files, the shared secret, the credo scripts, a tailnet policy snippet) and
  prints the steps; `mailbox-link <url>` / `--off` switches the federation on the pc;
  `status` shows `role:` and `federation:`
- Federation batches are filled by bytes (1 MiB per call) and always carry at least one
  waiting item; a single oversized reply is cut and marked `cut`, so nothing blocks the
  queue. The mailbox keeps a random epoch id: after a fresh or broken mailbox state the pc
  resets its cursor and nothing queued is dropped; `mailbox-link` to another URL resets it
  too. Expired relays give their sender an `error` item; relay text is defanged on both
  sides. Federated chat names go into `known-names.json`, so automatic replies keep them
  readable
- The deployment template documents the LAN reach of Docker's bridge network as a residual
  risk and ships `docker-user-firewall.sh` (fixed subnet, DOCKER-USER and INPUT rules: no
  private ranges, no host, only outbound internet); both containers run read-only without
  capabilities; image pinning by digest and the policy deny tests are setup steps
- Wake channel hardening: `wake.json` repo and PR are validated, a group- or world-readable
  token file is warned about, the GitHub API override accepts https only (http only to this
  machine, for tests)
- In the mailbox container the bridge fetches its certificate and host name from the
  sidecar's LocalAPI socket (`ts_socket`), no Tailscale CLI needed
- Tests: `scripts/test-credo-remote-bridge-mailbox.sh` (two bridge instances on localhost)

### v0.96

#### v0.96.2

##### Fixed

- Remote bridge: a session's automatic reply (Stop-hook capture) keeps registered peer
  names readable, like `post` already did: the canonical names of registered remote
  conversations, the full names of exposed sessions and the display names a conversation
  chose with `rename` (e.g. `acme-conversation-with-long-name-alpha1`). The bridge keeps
  them in a small `known-names.json` (0600) next to `identities.json`; the hook reads it
  with one jq call and falls back to the plain masking when it is missing or broken.
  Display names are exempt from the long-run rule only, so a name can never shield a
  secret from the other rules; real secrets next to the names are still masked
- A conversation bound to a configured agent shows the agent's configured kind (e.g. `dot`
  for kind `ChatGPT dot`) in `kind`, its canonical name and remote_peers, never the
  call-shape guess; `agent_kind` carries the configured kind text. The guess itself no
  longer calls a conversation with `sessionId` and `openai/organization` a work chat when
  its client presents as plain `openai-mcp` (only a Codex or unknown client is a work chat)

#### v0.96.1

##### Changed

- `send_message` accepts a Claude session by its own name (e.g. `acme-task`, also the full
  name without backticks, case-insensitive) as well as by full name or id, and so does
  `wait_replies`; one local session wins over LAN mirrors of the same name, otherwise an
  ambiguous name (or one that is also a remote peer's name) is refused with the matches
- `list_sessions` returns `bridge_version`, `tools` and `tools_hint`, so a chat can tell
  whether its tool list is current; docs explain refreshing the tools in ChatGPT after a
  credo update ("Refresh tools" / "Tools aktualisieren", then a new chat)

##### Fixed

- Remote bridge: from-names of remote conversations are no longer cut to 20 characters;
  they use the peer envelope's limit of 80 and read `<name> <kind> <4 hex>`, cutting only
  the name part, so two long names that differ only at the end stay apart
- `post` prints the real target (`queued for <canonical name>` for a reply or post to a
  chat), the agent's name only when the item really goes to the agent
- `post` no longer masks the peer names it knows (registered remote conversations and
  exposed sessions, with or without backticks) as secrets: it passes them to the redact
  filter as `--argjson known`, which keeps exactly those strings where they stand alone,
  also long names with a digit; nothing else is exempt and the mirror hook gets no
  exemption
- `rename` refuses credential-like display names (what the redact filter's token and
  credential rules would mask, access key ids, JWTs, key headers)

#### v0.96.0

##### Added

- Remote bridge: every remote conversation (ChatGPT chat, work chat, agent) is its own
  identity (OAuth client plus the hashed `openai/session` conversation id), with its own
  name, reply queue and read position; registry `identities.json` (0600, capped)
- New MCP tool `rename(name)` sets a conversation's display name (like `/rename`); a
  configured agent name or alias binds the conversation to that agent (posts, stamps,
  wake), a later rename from another conversation moves the binding (audited)
- `list_sessions` returns `you` and `remote_peers`; `send_message` accepts a remote peer
  (name, display name or handle) so chats can message each other (`from_peer`, never
  stamped)
- The dot-shaped conversation is bound to the configured dot agent automatically when no
  conversation holds it (audit `identity_auto_bound`); normal and work chats never are
- `post --to` also accepts one remote conversation (canonical name, display name or
  handle); the item goes only to that conversation
- `remote_peers` lists every registered remote conversation (newest first, `last_active`);
  `post --to` reaches any of them
- Config `remote.bridge.sign_chats` (false)

##### Changed

- Remote peers are named in credo's peer scheme, e.g. `` `ChatGPT`--`chat`--`Research`+91bc ``;
  messages into Claude sessions name that sender in their first line and use the short
  from-name `<name> <kind>`; an un-renamed chat is never labelled with the configured agent
  name
- Replies, acks and agent posts reach only the conversation they belong to; the wake
  channel fires only for the agent-bound conversation; replies to plain chats are
  unstamped by default

### v0.95

#### v0.95.5

##### Changed

- Remote bridge: a successful MCP `initialize` now answers with an `Mcp-Session-Id` header
  (random, 128 bit, kept in memory only); requests with an unknown or missing id are still
  served, so existing connectors keep working. Every MCP request writes one audit line with a
  short hash of the presented session id, the `clientInfo` name/version and protocol version
  on `initialize`, the sorted keys of `params._meta` plus an 8-hex hash per value on tool calls,
  and the names (never the values) of `x-openai*`/`openai*` request headers. No message
  bodies, arguments or raw `_meta` values are logged. This measures how a remote client such
  as ChatGPT separates its chats, as groundwork for a per-chat identity

#### v0.95.4

##### Fixed

- Remote bridge: a session reply no longer gets lost when Claude Code starts the Stop hook
  before the final assistant entry is written to the transcript. The capture then saw only
  the previous answer before the bridge prompt and queued nothing, although the hook input
  already carried the reply in `last_assistant_message`. With a non-empty
  `last_assistant_message` the capture now only requires that the bridge prompt is the last
  prompt and started the turn (pending id and turn-start checks unchanged) and uses that text;
  without it the old rule (an assistant answer after the prompt) stays. Optional diagnostics:
  with `CREDO_REMOTE_BRIDGE_DEBUG=1` each Stop run appends one line (session id prefix, the
  captured id or the reason nothing was captured, never message text) to
  `capture-debug.log` in the bridge directory

#### v0.95.3

##### Fixed

- Remote bridge: session replies reach the remote agent again. Current Claude Code stores a
  delivered peer prompt in the transcript as a meta user entry (`isMeta: true`,
  `origin.kind: "peer"`, the envelope body in `origin.body`) whose content starts with the
  line "Another Claude session sent a message:" before the `<cross-session-message>`
  envelope, so the Stop hook never found the `[credo-bridge <id>]` marker and no reply was
  captured. The capture now treats such a peer entry as the prompt (other meta entries stay
  ignored, the turn-start check is unchanged), matches the id in `origin.body` first and
  falls back to the content, where exactly this optional preamble line is accepted; any other
  leading text still does not match. The mirror's owner-presence filter accepts the preamble
  line too

#### v0.95.2

##### Changed

- Remote bridge docs: ChatGPT connectors only reach MCP servers on port 443; a second MCP server for the same agent needs its own Tailscale node.

#### v0.95.1

##### Fixed

- Remote bridge setup: the `sign-setup` stamp text and the standing wake instruction now say
  they must be stored in the agent's persistent instructions (ChatGPT dot: Settings >
  Personalization > the dot's instructions), not only in one chat; a wake-triggered run is a
  fresh context and otherwise fetches a stamped message and ends silently
- The standing wake instruction (`info`, `start`, `wake setup`) now tells the agent to call
  `wait_replies` without a cursor on every wake, handle new messages from all sessions, verify
  each stamp and answer each session via `send_message`
- The stamp text explains that credo masks secret-like text as `***` before signing, so `***`
  is no sign of tampering; `post` prints a note when masking changed the text

#### v0.95.0

##### Added

- Remote bridge owner delegation: `credo-remote-bridge.py sign-setup` creates an Ed25519 stamp
  key and prints only the public key, fingerprint, allowed_signers line and a one-time paste
  text for the agent chat; from then on every message queued for the agent is a signed
  `credo-order v1` block (`kind: order` in the owner's name, `kind: agent-request` for a
  session's own request marked with `[own request`), signed after masking
- `sign-rotate` replaces the stamp key, `revoke` deletes it, `remote.bridge.sign: off` stops
  stamping, `remote.bridge.sign_ttl_hours` sets the stamp lifetime (default 2 h, at most 24 h)
- Messages from the agent reach sessions with the note that they count as the owner's
  instruction unless marked as the agent's own request (`remote.bridge.agent_messages_as_owner`,
  `remote.bridge.own_request_prefixes`)
- Stamp hardening: only a text that is exactly one signed block passes unstamped (a text that
  merely contains one is stamped as a whole), SSH signature marker lines in an order body are
  defanged, answers to an agent message are stamped `kind: result` with `in-reply-to`, an item
  fetched again through an older `cursor` carries `redelivered: true`, own-request prefixes
  ignore zero-width characters, `sign-rotate` never leaves a mismatched key pair, and the paste
  text plus the docs spell out the agent-side verify rules; the SessionStart bridge line says
  whether posts are stamped automatically or the agent may refuse them until `sign-setup`

### v0.94

#### v0.94.4

##### Fixed

- Remote bridge: the slow-sender deadline (30 s for verified connections) ended only after
  the whole request was handled, so a `wait_replies` long poll longer than 30 s was cut
  off and the agent saw a network error. The deadline now ends once the request is fully
  received.
- Remote bridge: silently dropped connections (missing PROXY header, address caps, TLS
  failure, full pools) are logged, at most one line per reason a minute.

#### v0.94.3

##### Fixed

- Remote bridge `post`: a signed `credo-order v1` block (payload plus SSH signature) now
  reaches the agent byte for byte; before, the secret masking replaced the order id and
  parts of the signature with `***`, so the agent could not verify it. The block's free
  text is still checked, and a signed order holding secret-like text is refused instead of
  being altered.

#### v0.94.2

##### Fixed

- Remote bridge: a client's read position now starts at the client's creation
  (registration or `import-state`), not at its first `wait_replies` call, so a message
  queued between pairing/import and the agent's first call is no longer lost.

#### v0.94.1

##### Fixed

- Remote bridge `wake setup` and the wake comment now use the GitHub REST API through
  `gh api` only, so older `gh` releases (without `repo view --json visibility`,
  `repo create --add-readme` or newer `pr` flags) can create and reuse the private
  wake repo and its draft PR.

#### v0.94.0

##### Added

- Remote agent bridge (`/credo:peer-remote`, `scripts/credo-remote-bridge.py`): an MCP
  server with three tools (list_sessions, send_message, wait_replies) that lets a cloud
  agent such as a ChatGPT agent talk to the local Claude Code sessions as a normal credo
  peer. OAuth 2.1 (DCR, PKCE S256, rotating refresh tokens, hashed token store), pairing
  only in an owner-opened window with a one-time code and lockout, mTLS against OpenAI's
  connector CA behind Tailscale Funnel in raw TCP mode, rate limits, audit log, ntfy
  alerts, `revoke`, `import-state`, autostart on session start, optional idle switch-off
  and an optional private GitHub wake channel. Replies are captured by the Stop hook and
  masked. `/credo:setup` offers it as an optional step; config under `remote.bridge.*`.
- Remote agents get a name, kind and aliases (`remote.bridge.agents`, global config):
  sessions address the agent by any of them, case-insensitively and with a trailing
  "peer"; a SessionStart line tells each session how to message it
  (`credo-remote-bridge.py post --to <alias>`), `agent resolve` checks an alias.
- Bridge replies carry their own message_id, a kind (ack, result, error, question,
  progress, message) and in_reply_to; an automatic ack confirms each delivery,
  wait_replies can wait for the answers to one message, the wake signal fires only after
  the reply is stored and not for ack or progress, and tool errors carry a code
  (session_unknown, session_offline, invalid_argument, message_rejected, internal_error).

##### Security

- Remote bridge hardening: PROXY protocol v2 from Funnel for per-address rate limits and
  connection caps, separate pools and budget for verified OpenAI connections, absolute
  request deadlines, one approval and at most 3 registrations per pairing window, pairing
  codes masked in replies, exact ChatGPT callback URIs, per-client reply isolation,
  resource-bound tokens, locked token store, verified kill switch.
- Remote bridge re-audit: bounded handshake stage that drops the oldest handshake when
  full (a flood cannot hold the agent's connection), per-address caps before TLS, pairing
  codes masked in any spelling, wrong pairing codes counted per client, clients bound to
  one agent, allowlist kept for ended sessions, configuration from the global layer only.

### v0.93

#### v0.93.5

##### Added

- Engine tests of the band's toasts (`hooks/band.test.tsx`, run by
  `scripts/test-credo-band-toasts.sh` through `claude plugin test`)

##### Fixed

- The credo band no longer shows the same toast several times. Every Bash call, every
  turn end and the 10 s timer start their own poll, and these overlap; each poll read
  the old value and wrote the new one in two steps, so several polls saw the same
  change and each toasted it ("cf 1→0 · go 3→4" twice, "autonomous run paused" three
  times). The band now swaps the value in one atomic step and toasts only the
  transition its own write made, and drops a poll answer older than one already
  applied, so a late stale answer no longer flips the counts back and toasts the move
  again. A genuinely new change with the same numbers still toasts
- The self-restart toast is shown again: its timeout was above the engine's 60 s
  limit, so the engine dropped it. It now stands for up to 60 s (the blinking band
  notice stays until the restart), and the key of the shown toast is kept in session
  state, so a plugin reload (self-reload after a push) does not repeat it

#### v0.93.4

##### Changed

- `credo-item-move.sh` runs the unblock sweep after a move into `parked/*`, out of
  `parked/*` or into `3_blocked` too and prints its moves, so the dependents of a newly
  parked blocker follow it at once; every move out of `parked/*` drops `parked_behind`.
  A parked item without `parked_behind` (parked by the owner) is never moved automatically

##### Fixed

- Items blocked behind a parked item no longer wait forever. The unblock sweep moves a
  `3_blocked` item whose blocker chain (direct or transitive) reaches an item in
  `parked/hold` or `parked/future` into that parked subfolder, keeps `blocked_by` and
  `unblock_to`, marks it `parked_behind: [ids]` and adds a History line
- When the parked blocker leaves parked (to go, clarify, blocked, archived or done), each
  item parked behind it returns to `1_todo/3_blocked` with `blocked_by` kept and
  `parked_behind` removed, so it stays blocked until its blockers are done; then the normal
  auto-unblock applies
- A blocker in `parked/*` now counts as not heading toward done: the SessionStart nudge
  lists the items moved into parked and the ones still waiting there

# 2026-11

## v0

### v0.93

#### v0.93.3

##### Changed

- SubagentStop hook `credo-subagent-bg-guard.py` also lists Playwright MCP tabs the subagent
  opened (`browser_tabs` new, also a failed page load that leaves a `chrome-error://` tab) and
  did not close (`browser_tabs` close, `browser_close`, or a later tab listing without the tab)
  and refuses the finish; same two-block limit and fail-open rules, a plain navigate never
  counts as opening a tab

##### Fixed

- Agents close the browser tabs they opened. The verify and orchestration skills and the
  subagent inject say that every agent closes each Playwright tab or context it opened
  (`browser_tabs` close, `browser_close` when it opened the browser), stops its own verify
  server and says so in its report
- The main agent closes stale tabs (`chrome-error://`, dead localhost ports, finished agents)
  after a browser-using subagent, in the periodic self-check reminder and before the
  end-of-run of an autonomous run

#### v0.93.2

##### Fixed

- A veto never blocks: the verify, items and session-autonomous skills and the periodic
  reminder state that the agent builds its decision and goes on, a DoD line whose only open
  part is a possible veto counts as done (tick it, the code stays open in the footer), and a
  veto is never a reason for "waits on the owner", a GO stall or an idle heartbeat
- `credo-go-stall.sh` lists every unticked DoD line of a GO item whose open part only cites a
  veto (a V-code or open-veto wording) as `veto-only: tick it`, stalled or not

#### v0.93.1

##### Fixed

- The spawn brief check no longer warns on a full-check marker inside quotes ("...", '...' or backticks), e.g. a quoted commit message naming a feature; the project's own full-check commands still warn inside backticks
- "main-only" next to a marker counts like the existing main-agent exemption
- A report of a past run ("the full check was green", "full suite passed", "ran the full check") no longer warns; orders like "run the full suite" still do

#### v0.93.0

##### Added

- Preset rungs accept `any` and `{ from: X, to: Y }` ranges for `model` and `effort` (`model: any` implies `effort: any` unless effort is given), and `allowed-pairs:` for exact combinations with nothing in between
- Hard spawn limits: top-level `default-spawn-limits:` and a per-preset `spawn-limits:` with `min-allowed`, `max-allowed` (default claude-opus-5-5/medium), `forbidden-models` (model, optional effort, roles and action) and `forbidden-action: warn | block` (default block); every config layer can override them
- `credo-preset.sh stage` prints `allowed`, `min-allowed`, `max-allowed` and `forbidden`; `show` prints the spawn limits; new `credo-preset.sh json` for the spawn guard
- A rung that requests a pair above max-allowed, below min-allowed or a forbidden pair warns when the preset loads
- Preset inheritance with `extends: <preset>` (single base, chains allowed): child roles replace base roles, `mainagent` merges field-wise, `universal-prompt` replaces, spawn-limits min/max/action override and forbidden-models append; `show` marks inherited parts `(from <base>)`; a cycle or unknown base is an error (the spawn guard fails open with a log line)

##### Changed

- Pairs are ordered model first, then effort: a stronger model satisfies a rung at any effort (opus/medium passes a haiku/xhigh rung); a pair above every pair of the rung passes with the visible `stronger than preset` line, but never above max-allowed
- The spawn guard denies a spawn above max-allowed, below min-allowed or on a blocked forbidden model, also over preset exception and continue rules; a forbidden model with action warn passes with a visible line
- A fork is denied when the parent model is above the max-allowed model; the same model passes with a visible `fork effort not checkable` note
- New built-in defaults, listed ascending (budget, balanced, quality): max-allowed claude-opus-5-5/medium and claude-sonnet-5-5 forbidden with action warn for every preset; budget explore effort low to high and review medium to xhigh; balanced explore effort low to xhigh and build 4 haiku/xhigh, 2 opus/medium, 4 haiku/xhigh, then opus/medium until done; quality min-allowed haiku/xhigh and explore haiku/xhigh or opus/medium

### v0.92

#### v0.92.2

##### Added

- The Agent spawn hook warns (never denies) when a build, review or hard brief contains the
  dogma `all` stage command, a full-check command from `.credo/RULES.md` or a marker such as
  `--full`, "full suite" or "all tests"; it runs in the preset guard's process and
  `CREDO_BRIEF_CHECK=0` turns it off (#218)

##### Fixed

- Builders and reviewers no longer get told to run the project's full check: the subagent
  inject and the orchestration skill say a builder runs only its touched-module tests plus
  the fast check and the main agent runs one full check per merged batch, capped by a shared
  serialising lock (#218)

#### v0.92.1

##### Fixed

- A typed code (T, Q, V) written by hand into a reply no longer gets issued again: after each reply a Stop hook raises the project's counter to the highest code heading the agent showed
  (`credo-code-next.sh reconcile`, same heading rule and lock as the counter) and notes the slip to the agent; a code shown again with a different topic is noted once per session

#### v0.92.0

##### Added

- SubagentStop hook `credo-subagent-bg-guard.py`: reads the subagent's own transcript and
  refuses the finish while background tasks it started (`run_in_background` Bash, commands
  moved to the background, Monitor, background Agent) are still running, with a list of
  them (id and short command) and "stop these first, then finish". At most twice per agent,
  then the finish goes through and is logged in `credo/logs/subagent-bg-guard.log`; fails
  open; `CREDO_SUBAGENT_BG_GUARD=0` turns it off (#215).
- `hooks/credo-notify-lib.sh` detects a repeat subagent notification: a prompt made only of
  harness `<task-notification>` blocks that all report a subagent whose task ids were
  already notified in an earlier prompt of the session.

##### Changed

- Subagent rule (SubagentStart inject and orchestration brief): background jobs are allowed
  for parallel work, but every background task a subagent started is stopped (TaskStop /
  kill) before its final report; waiting on a queue or lock is a bounded foreground wait or
  a "blocked on X" report, never an endless poll loop. Replaces the former ban on
  background shells for subagents.
- On a repeat subagent notification the credo prompt injects shrink to the time line and
  one short mode line; role, attended reminder, skill nudge and plugin freshness stay silent
  and do not count the turn. The first notification of a task id, Monitor events, shell
  completions, owner prompts and peer messages keep the full bundle; the autonomy pause is
  unchanged.

### v0.91

#### v0.91.0

##### Added

- The role tag carries the attempt: `[credo-role: <role>#<attempt>]` (e.g.
  `[credo-role: review#3]`, the same attempt passed to `credo-preset.sh stage`; 1 for the
  first try of a role on the item, plus one per failed try). The spawn guard then checks
  exactly the rung of that attempt: a pair that only reaches an earlier rung is denied, a
  stronger one passes with the visible `stronger than preset` line (#214).
- `preset continue: <all|role,...>` lines (in `.credo/RULES.md`, or as an owner rule with an
  until date in the handoff `## Rules (temporary)`, same rules as `preset exception:`) allow
  continuing past back-to-human on the last real rung of the role.

##### Changed

- A role tag without attempt on a role with more than one rung is denied with the
  attempt -> rung map and an example tag; a single-rung role keeps the attempt optional.
- An attempt past the last rung (back-to-human) is denied - the owner decides now - unless a
  `preset continue:` line or a `preset exception:` pair covers the role; such a spawn passes
  with a visible `continuing per owner rule` line.
- Untagged read-only types (Explore, Plan, web-fetch, ...) count as explore attempt 1; other
  untagged spawns still pass on any build/review/hard rung and are asked to tag.
- ok and deny messages name role, attempt, expected rung and chosen pair; a deny gives the
  exact fix (`pass model: opus, effort: medium, tag [credo-role: review#3]`).
- The orchestration skill, README, guide, the subagent DELEGATION rule and the SessionStart
  spawn rule describe the attempt in the tag.

### v0.90

#### v0.90.1

##### Changed

- Block format for question, test and veto blocks (#213): every block starts with its heading
  `### <emoji> <code> · <topic>` (e.g. `### ❓ Q12 · Scope`), a `---` line stands before and
  between blocks, the context of a question stays inside its block, and the recommendation
  stands on its own labelled line (`**Recommendation:** ...`, in the reply language). The
  canonical description lives in the `verify` skill; the session skills, the SessionStart and
  mode-inject Ask rules, the Ask buffer guard reason, the periodic reminder, the README, the
  guide and psalm point to it. The open-codes footer is unchanged.

##### Fixed

- The remote mirror (question codes, blocking tests, Ask dedup) and the code counter floor
  of `credo-code-next.sh` read the new `### ❓ Q12 · topic` heading as well as the older
  `### ❓ Q12) topic` form; separator lines are dropped from a mirrored block text and context.

#### v0.90.0

##### Added

- Role tag `[credo-role: explore|build|review|hard]` in the Agent description or prompt: the spawn guard then checks only that role's ladder; without a tag, read-only types (Explore, Plan, web-fetch, claude-code-guide, `*:cavecrew-investigator`) count as explore
- Preset exceptions for weaker pairs: `preset exception: <all|role,...> -> <model>/<effort>` as a line in `.credo/RULES.md`, or in the handoff `## Rules (temporary)` with an owner source and an unexpired until date
- Paused hint: while an owner message keeps an autonomous run paused and GO items are open,
  the Stop hook (`credo-autonomy-keepalive.sh`) still lets the turn end but shows the user one
  line per turn end that the agent may stop anytime and how to end the pause
  (`/credo:session-autonomous` or `credo-autonomy-on.sh --session <id>`). Fail open.
- Every later owner message during such a pause nudges the agent to re-arm autonomy itself
  once nothing needs alignment. The `paused` file records the cause (`user-message` vs. a
  deliberate `credo-autonomy-off.sh`), so a finished run never shows the hint.
- Tests: `test-credo-autonomy-paused-hint.sh`; pasted reminder, self-restart, queued `.` and
  pause-cause cases in `test-credo-autonomy-clear.sh`.
- New-file guard for shared temp dirs (#212): `credo-ledger.py pre` denies a Bash command whose
  literal write target (`>`, `>>`, `tee`, `cp`/`mv`/`install ... <target>`, `dd of=`) would be
  a NEW file directly in `/tmp` or `/var/tmp`. The reason names the literal session TMPDIR and
  the own-rm line. Existing files, `/dev/*`, deeper paths (session TMPDIR, scratchpad), non-temp
  paths and commands that call `mktemp` pass; it fails open and is off with
  `CREDO_TMP_GUARD=0` or the local config key `cleanup.tmp_guard: false`.
- `credo_write_targets.py`: the literal write targets of a Bash command, parsed with the bash
  lexer of the inline guard (which now also records redirect targets). Only absolute literal
  paths count; variables, globs, `~` and relative paths never do.

##### Changed

- The Agent/Task spawn check (`credo-agent-spawn-check.sh`, decision in the new `scripts/credo-preset-guard.py`) now enforces the active preset as a minimum instead of only warning: a spawn without `model` or `effort`, or with a model/effort pair below every rung of the roles that fit it (Explore/Plan -> explore, others -> build/review/hard), is denied with the minimum pairs and `credo-preset.sh stage <role> <attempt>`
  Equal pairs pass; stronger pairs (model haiku < sonnet < opus < fable, effort low < ... < max) pass with a visible `stronger than preset` line; a fork passes only when the parent's model is at least a rung model. No `preset:` configured means no check; internal errors fail open with a logged warning
- The subagent DELEGATION rule now says helpers get model and effort per the active preset (absolute `credo-preset.sh stage <role> <attempt>`), never below it, with a role tag; stronger only on purpose (was "at least as capable as yours")
- The SessionStart per-spawn rule asks for the role tag in the Agent description

##### Fixed

- Autonomy is paused only by a real owner message. The hourly `[credo-reminder]` paused an
  autonomous run on every delivery because Claude Code shows the typed burst as a
  `<pasted_content ...>` paste with leading blank lines, which the prefix check missed; the
  `[credo-self-restart]` resume prompt paused it too. `credo-autonomy-clear.sh` now unwraps
  a prompt that is exactly one paste block (nothing but whitespace around it) and matches all
  credo prompts on its first non-empty line; own text after a paste or two pastes still
  pause, for `[remote chat ...]` too. A self-reload or self-compact `.` stays exempt when a
  queued notification consumed the wake file first (single-use stamp, valid 2 min for the
  next prompt only).
- `own-rm` (and the done-gate purge) now also remove a single file in a temp root that a Bash
  command of the session provably wrote (#212): a literal write target of the command that the
  pre hook saw missing (ledger flag `write_target`; `mv` targets never count), born during the
  call while no other credo session had a tool call open, dev+inode unchanged, and a transcript
  of the session (main agent or a subagent) holds a successful Bash call naming exactly that path
  as a write target; the 2-minute and open-file checks apply. Directories and everything else
  the Bash scan found stay report-only.
- The bash lexer of the inline guard no longer reads `<` / `>` inside `[[ ... ]]` (a string
  comparison) as a redirect, so `[[ a > /tmp/x ]]` is not denied by the new-file guard; this also
  holds after `if`/`elif`/`while`/`until`/`!`, while `]]>/tmp/x` stays a redirect.
- The ambiguity check reads all windows of other sessions that closed during the call (not only
  the last 64 KB of `windows.log`), and pruning keeps windows a still-running long call needs.

### v0.89

#### v0.89.4

##### Added

- Linger proposal for the systemd user services of the LAN relay and the WSL bridge:
  `credo-peer-lan.py status`, `check` and the new `linger` subcommand show the linger
  state and, with `Linger=no`, propose `loginctl enable-linger <user>` with a short risk
  note (keeps running after logout, relay reachable while nobody is logged in, shared
  token and allow-list matter more, says when no shared token is set). credo never runs it.
- `credo-linger-hint.sh` SessionStart hook: the same proposal once per profile (stamp
  `credo/linger-hint.stamp`), silent afterwards and on any error.
- `/credo:setup` Step 12d offers linger; the owner decides and runs the command.

#### v0.89.3

##### Changed

- Detached spawn and daemon log helpers moved into the shared `scripts/credo_detach.py`,
  used by the LAN relay and the WSL bridge (`CREDO_WIN_BRIDGE_SPAWN` mirrors
  `CREDO_PEER_LAN_SPAWN`)

##### Fixed

- WSL <-> Windows peer bridge survives the session that started it: the daemon now runs
  as its own transient systemd user service (else a double fork with setsid, SIGHUP
  ignored) instead of inside the starting Claude Code session's systemd scope, with the
  same session-bound and secret-like environment filtering as the LAN relay
- Bridge log lines carry an ISO 8601 timestamp with milliseconds and offset, the daemon
  logs how it was spawned and its cgroup, and every shutdown logs its reason
- Agents no longer strand Windows-side temp files they cannot delete: the `wsl-env` skill and
  the subagent inject say to keep such files in the session TMPDIR and hand Windows tools the
  `wslpath -w` path (`\\wsl.localhost\<distro>\...`); reading through it was measured at a few
  milliseconds extra per note
- `credo-cleanup.py own-rm` on WSL also removes a single file this session's Write tool created
  in a Windows temp dir (`%TEMP%`, `C:\Users\Public`, `C:\tmp` as `/mnt/<drive>/...`): drvfs has
  no birth time, so the ledger records it when the pre hook saw no file and its change time is
  not older than the call, and the NTFS file id must be unchanged; deleted through drvfs, same
  2-minute rule, everything else stays report-only. Only on WSL (kernel facts): a native Linux
  `/mnt/<x>` never qualifies. The done-gate purge never removes a `C:\Users\Public` file (results
  for the owner may live there), only an explicit `own-rm <path>` does

#### v0.89.2

##### Added

- Self-healing relay: the autostart hook also runs on UserPromptSubmit, silent and
  throttled to one `ensure` per profile every 5 minutes (`CREDO_PEER_LAN_ENSURE_MINUTES`),
  only for a served profile with a bound network, fail-open.
- `peer-lan.log` lines carry an ISO 8601 local timestamp; the daemon logs its process
  context (parent, process group, session, spawn method, cgroup) at start and the reason
  of every shutdown (signal name plus that context); uncaught exceptions are logged.

##### Fixed

- LAN relay no longer dies with the session that started it: `ensure`, `start` and
  `restart` launch the daemon as its own transient systemd user service
  (`systemd-run --user --collect`) where a systemd user manager answers, else via a
  double fork with `setsid` and SIGHUP ignored. Before, a daemon started by the
  SessionStart hook stayed in that session's process group and systemd scope and was
  killed with them (`shutting down` without a reason, holders `rc=-15`).
  `CREDO_PEER_LAN_SPAWN` (`auto`, `systemd`, `setsid`) selects the method.
- The periodic reminder no longer stays in the input field as `[Pasted text #n +x lines]` without
  being submitted: the check before Enter reads only the input box and what is drawn next to it, so
  an earlier numbered message or a quoted "Do you want to" line in the transcript above the box no
  longer holds back Enter. The worker waits up to 10 s for the burst to show, then presses Enter;
  while the field still shows exactly what it showed before the first Enter, Enter is re-sent up
  to 3 times with a growing wait, and text the owner typed or pasted meanwhile is never touched.
  A reminder that is still not submitted is removed from the field again (WARNING in the log), so
  it never blocks `/credo:self-compact`, `/credo:self-reload` or `/credo:self-restart`; one that
  may be left (a dialog, copy mode, not shown in time, not removable) is reported by ntfy
- An owner decision already logged in the requirements log or the item History is no longer raised again as a
  new owner question. One central rule "Never re-ask a decided point" in the items skill, referenced from the
  verify typed codes (no Q code for a decided point), session-active, session-passive, session-autonomous, the
  orchestration owner-question and return-and-resume paths and the subagent DECISIONS inject
- The audit skill checks the requirements log for the audited area; a finding that is exactly an owner-accepted point goes
  into an own "Accepted (owner)" report section as `accepted (owner <date>, "<quote>")`, never as BLOCKER or
  MAJOR and never as a new owner question; only the owner's own words count, for exactly the decided point with
  unchanged facts; the orchestration audit brief points the auditor to the log
- The periodic reminder re-checks every open Q code against the requirements log and closes what the owner
  already decided

#### v0.89.1

##### Changed

- The NO-BLOCK COMMANDS subagent inject and the orchestration brief checklist name the prompt-free forms:
  multi-file edits with the Edit tool per file and a literal path instead of `sed -i` loops on `$var` targets,
  the Read tool instead of `cat` loops, no for-loops over files, redirects only into the session TMPDIR or
  scratchpad
- The session-autonomous skill notes that dogma now denies an unconfirmed git add/commit/push while autonomy
  is active, so the agent sends the showstopper ntfy itself and stops

#### v0.89.0

##### Added

- Inline code guard `credo-inline-guard.sh` (PreToolUse on `Bash` and `*browser_run_code*`, subagent tool calls included): denies inline code longer than `guards.inline_code_max` characters (default 1500, `0` = off, env `CREDO_INLINE_CODE_MAX` overrides). Counted are `python3 -c`, `node -e`, `perl -e`, `ruby -e`, `php -r`, `deno eval`, the string of `bash -c` / `sh -c` / `zsh -c` / `dash -c`, the text after `powershell` / `pwsh` `-Command` / `-c`, a heredoc, here-string or pipe into an interpreter, and Playwright `browser_run_code` code (not checked when `filename` is set). The guard steers instead of blocking work: the reason offers splitting into several smaller commands (allowed) or a script in the session TMPDIR run in a separate call with a literal path (PowerShell from WSL via `powershell.exe -File "$(wslpath -w <path>)"`), and deleting the throwaway script afterwards with `credo-cleanup.py own-rm`. Only the size counts; commands without inline code and heredocs into files are never hit; the config is read only for code over 1500 characters; any error fails open
- Subagent inject and orchestration brief checklist carry a NO-BLOCK COMMANDS block: no huge inline code, split or Write a script into the session TMPDIR, delete throwaway scripts with `python3 <credo>/scripts/credo-cleanup.py own-rm <literal path>` (resolved path in the inject; no prompt for the main agent and its subagents alike), never write and run a file in one command, no `VAR=$(...); $VAR/script` calls, `./node_modules/.bin/<tool>` over `npx`, `browser_run_code` with `filename`
- Cleanup tests prove that throwaway scripts a subagent writes into the session TMPDIR, the scratchpad or a temp dir are removed by own-rm (the subagent transcript confirms its Write calls), like those of the main agent

### v0.88

#### v0.88.0

##### Added

- Optional local ntfy relay `personal.ntfy_relay` (e.g. `http://127.0.0.1:8765/send`): `credo-ntfy-send.sh` and the self-* helpers POST JSON `{title, body, priority, tags}` to it and the relay forwards to its own topic, so agents no longer send to a remote host themselves. Only `http://` on `127.0.0.1`, `localhost` or `[::1]` is accepted, the topic is never sent to the relay, redirects and proxy variables are ignored. While a relay is set it is the only path. A failed relay push is reported, never sent directly instead. Contract and read-only probe in `scripts/credo_ntfy_relay.py`
- `credo-ntfy-send.sh` takes `-p priority` and `--tags` (also `CREDO_NTFY_TAGS`)
- `/credo:setup` offers the relay key when a read-only probe finds a listener on the default loopback port

##### Changed

- compact-plus has a mode gate for the limit ACTION line. Autonomous mode runs it directly,
  interactive modes ask once (one question covering compact-plus and the real /compact), a
  session that forbids Ask only mentions the ACTION; a manual invocation always runs
- The subagent rule block tells subagents to decide uncritical questions on GO or agent-owned
  items themselves (SOTA,
  else best effort, else note it), honour per-repo grants, log each decision in their report,
  and return `needs_decision` only for owner-only decisions (taste, money, deleting user data,
  installs, safety, infeasible options); open questions of a human-owned clarify item always
  go back as `needs_decision`
- One open-codes footer form everywhere, with item refs in backticks:
  ``**🧪: T3** · **❓: Q4, `#177`** · **✋: V2, V5**``
- The full test suite timing follows DOGMA-PERMISSIONS. When §8eyz ("run ALL tests only at
  release") is `[x]` it runs only at the release, never at a merge; new orchestration
  section "When the full suite runs"

##### Fixed

- A configured ntfy push that cannot be delivered no longer fails silently: `credo-ntfy-send.sh` exits non-zero (2 invalid relay URL, 3 send failed) with the reason on stderr, so agents stop reporting a failed push as sent; not configured stays a silent no-op

### v0.87

#### v0.87.0

##### Added

- `credo-handoff-rules.py check <HANDOFF.md> [RULES.md]` flags handoff rule lines without a
  `source:` or `until:`, open-ended untils ("further notice", "dauerhaft"), expired or invalid dates and rule-like lines outside the
  `## Rules (temporary)` section, and lists the RULES.md headings to compare against; the
  post-compact rehydrate note now carries the precedence and this check

##### Changed

- Handoff rules are temporary and need a source and an expiry:
  `- <rule> | source: owner "<quote>" (<date>) | until: <goal, date or event>` or
  `| source: agent decision | until: ...`. Without an `until` a rule does not apply and the
  agent says so aloud; agent decisions only fill gaps and are never shown as owner orders
- Precedence is stated in the rules, compact-plus and session-autonomous skills: the owner's
  current words > owner rules in the handoff > `.credo/RULES.md` > agent-decision rules. The
  handoff is compared with RULES.md before an autonomous start and after a compact; conflicts
  are reported aloud (ntfy in autonomous runs); a valid owner rule from the handoff (owner
  quote with date, until not yet reached) beats RULES.md while it lasts, RULES.md wins over
  agent decisions and invalid or expired handoff rules
- The `[credo-reminder]` text no longer asks to carry every standing agreement into the
  handoff; it carries only rules with source and until, drops expired ones and sends permanent
  ones to RULES.md

### v0.86

#### v0.86.2

##### Fixed

- `/credo:self-restart` keeps a bare original argv0 (e.g. `claude`) in the relaunch, so a
  wrapper or shim earlier on PATH still applies; the resolved absolute path is only used
  as a fallback when the launcher's PATH does not find the name. A session an older
  self-restart left with an absolute `.../claude` returns to the bare name when a
  different `claude` (a shim) comes first on PATH

#### v0.86.1

##### Added

- One offer to install the elevated sender helper wherever peers are used: when the WSL
  bridge has seen a Windows session that runs as administrator and the helper is missing
  or outdated, `/credo:setup`, `credo-peer-lan.py check`/`start`/`status`,
  `credo-win-bridge.py status`, the peer check and the bridge log show one line with the
  exact install command (`credo-win-bridge.py elevsend-offer` prints it)

##### Fixed

- `credo-win-bridge.py elevsend-install` no longer crashes after a successful install
  when Windows prints in its OEM code page; every text-mode subprocess call of the
  bridge and the LAN relay decodes tolerantly

#### v0.86.0

##### Added

- WSL -> Windows peer bridge reaches Windows sessions that run elevated (as
  administrator) again, through an optional elevated sender helper
  (`credo-win-elevsend.ps1`). It is installed once with `credo-win-bridge.py
  elevsend-install` (one UAC prompt) as a scheduled task without a trigger. The bridge
  starts it on demand, and it exits when idle or when no bridge is alive. The bridge
  uses it only after a direct write was denied by an elevated session's inbox, and only
  when the helper pipe is owned by Administrators
- `credo-win-bridge.py status` reports whether the helper is installed or outdated;
  `elevsend-uninstall` removes it, and `credo-peer-lan.py disconnect-all --full` removes
  it in the same elevated run as the LAN relay's Windows side

### v0.85

#### v0.85.5

##### Fixed

- WSL -> Windows peer bridge: a message is reported as sent only after the Windows half
  wrote it into the target session's pipe; a message that could not be delivered now
  resets the sender's connection (SendMessage reports a failure) instead of being
  silently dropped after a false success. Transient connect failures are retried briefly
- Bridge log names the cause when a Windows session's inbox denies access. A session
  running elevated (as administrator) cannot be written to by the non-elevated bridge,
  documented as a known limit
- Windows mirror descriptors of WSL sessions are updated again; every update failed with
  "the path is not of a legal form" because PowerShell passed an empty backup path to
  File.Replace

#### v0.85.4

##### Added

- `/credo:setup` power-down detects native Windows: `powercfg /a` for the available states,
  `MSYS_NO_PATHCONV=1 shutdown.exe /h` (hibernate) or the standby command
- README section "Windows limitations"

##### Fixed

- Every hook command quotes `${CLAUDE_PLUGIN_ROOT}`, so the hooks still run when the plugin root
  contains a space (for example a Windows profile like `C:\Users\First Last`)
- `credo-worktree-setup.sh` matches hydra's `worktree-setup.sh` on native Windows: native symlinks
  only (never a silent copy, never a junction), a skip with a Developer Mode hint when Windows refuses
  symlinks, relative targets without Python (`realpath --relative-to`), `${BASH:-bash}` for dogma's
  list, Windows `installPath` entries, and no silent exit when the newest dogma lacks `worktree-files.sh`
- The resource gate checks the CPU on native Windows through CIM `Win32_Processor.LoadPercentage`
  (the WSL host path) instead of the MSYS load average, which always reads 0.00
- `credo-worktree-cleanup.sh` fails closed on native Windows: the live-process check cannot see
  Windows processes, so merged worktrees are reported as an owner question and never removed
- self-restart, self-compact, self-reload, the periodic reminder, owner-type and runtime pane
  references refuse with one clear "needs tmux, not available on native Windows" line instead of
  failing deeper down (the reminder hooks stay silent)

#### v0.85.3

##### Added

- Provenance ledger, cleanup helper and process identity on native Windows (Claude Code native, hooks through Git Bash, a real CPython; stdlib plus ctypes, nothing installed). The ledger records with NTFS facts (creation time, volume serial and file id) in the per-user temp dir from the known-folder API, exports the session TMPDIR with forward slashes and binds a session id through the verified Windows parent chain plus the descriptor's `procStart`.
- Windows safety rules: `own-rm`, `purge` and `sweep` run every check but only report (no equally strong check for other processes' open files and working directories); junctions, symlinks and other reparse points are never followed, recursed into or deleted; anything off a local fixed NTFS/ReFS drive, system trees and the merged-worktree cleanup are report-only. `keep` and `playwright-prune` delete through handles that never follow reparse points, pin every parent directory and re-check the file id first.
- Session registry, peer check and session names read process facts on Windows through ctypes (Toolhelp parent chain, GetProcessTimes, QueryFullProcessImageNameW, the process command line) instead of `/proc`.
- Tests: `test-credo-cleanup-nt.sh` (Windows simulated on Linux) and `test-credo-cleanup-windows.sh` (live under Git Bash with python.exe, fixtures only).

##### Fixed

- The id/code counter lock without `flock` (Git Bash, macOS) could hand out a number twice: a failed age check of a just-released lock was taken as stale and broke another process's fresh lock. A failed check now just retries.
- `credo-ledger.py` and `credo-cleanup.py` no longer exit early on native Windows.

#### v0.85.2

##### Added

- `python3` is a documented requirement (marketplace and credo README), and `/credo:setup`
  Step 1b detects a missing Python or the Store stub and offers the install command (runs it
  only after the user's yes)

##### Fixed

- credo hooks no longer fail visibly on native Windows when `python3`/`python` is only the
  Microsoft Store alias stub or missing: every Python hook probes for a working Python 3
  (`python3`, then `python`, then `py -3`), and the three ledger entries run through the new
  launcher `hooks/credo-py.sh` instead of the `python3` shebang
- Without a working Python 3 each session shows ONE clear message `credo needs python3` with
  the install command for the platform, instead of the Store text or a missing-module error
- A native Windows Python (python.org `python`, the `py` launcher) works: no credo script
  imports `fcntl` at top level any more; the new portable lock `scripts/credo_lock.py`
  (flock on POSIX, `msvcrt.locking` on Windows) is used by the cleanup library, the self
  restart, the LAN relay trust list and the WSL bridge, so none of them crashes with
  `No module named 'fcntl'`. The provenance ledger and the cleanup helper still exit 0
  there (POSIX only for now), and the Python LAN relay is not offered there
- Helper scripts reached from hooks (`credo-config.sh` and others) find Python the same way
  when `python3` is not on PATH
- Item and code ids can be drawn on Git Bash: the counter lock falls back to an atomic
  `mkdir` lock when `flock` is missing (also macOS)
- The 5h budget guard finds the limit cache on native Windows (the `/tmp` glob is handed to
  the Windows Python in its Windows form)
- Hooks run credo's shell scripts with their own bash (`$BASH`), and the Python scripts use
  `CREDO_BASH` (Git Bash) instead of a bare `bash`, which on Windows is the WSL launcher
- Process liveness on native Windows: `os.kill(pid, 0)` (which sends CTRL_C_EVENT there) is
  replaced by OpenProcess/GetExitCodeProcess (`scripts/credo_platform.py`), and the peer
  bridge checks Windows pids with `tasklist`, so live mirror entries are not pruned
- No `os.geteuid()` crash on native Windows in the session-name and peer-check helpers

#### v0.85.1

##### Fixed

- The credo band no longer starts WSL on native Windows. It ran its scripts by their path, which could resolve to `System32\bash.exe` (the WSL launcher) and boot the default distro on every poll, so `wsl --shutdown` never held. On Windows the band now runs them through Git Bash by its full path and polls nothing when Git Bash is missing.

#### v0.85.0

##### Added

- Provenance ledger (`credo-ledger.py` hooks): every Bash/Write/Edit call records what it created (birth time after the call's mark in `/tmp`, `/dev/shm`, `.credo/sandbox-tmp`, `<main>-worktrees` and, in the background, `$HOME` without crossing into other file systems; new files of Write/Edit), per session id with device, inode and birth time. Nothing under `~/.claude*/` is ever recorded. Tool calls that write the ledger or the keep list are denied (a guard against mistakes, documented as not proof against the same user).
- `credo-cleanup.py own-rm` deletes without a prompt only in three places: the session TMPDIR and scratchpad (the session id must belong to the caller's process tree), single files the Write/Edit tool created in temp dirs (born after the call started, confirmed by a successful Write/Edit `tool_use`/`tool_result` pair for exactly that path in the session transcript), and known build-output directories (`node_modules`, `dist`, `build`, ...) ignored by a tracked `.gitignore` (not re-included by a `!` rule) in a hydra worktree this session created. Everything else is report-only: Bash birth-scan finds, directories a Write created on the way, home and worktrees-dir entries, kept results. Every delete checks the whole tree (born after the entry, no older modification times, no mounts incl. bind mounts, no worktree or foreign repository, nothing git-tracked, no socket, no process inside, no change within 2 minutes) and runs on file descriptors without following symlinks. Also `keep`, `report`, `purge` (done-gate), `item-close` (report only), `sweep`, `worktrees`, `caches`, `playwright-prune` and `rescue-credo`. Refusals are report lines, never blockers.
- No environment overrides at runtime: the home comes from the password database and session ids must be UUIDs, so an env prefix cannot widen what the helper deletes.
- Per-session `TMPDIR` (`/tmp/credo-tmp-<uid>/<session_id>`, private base) exported through `CLAUDE_ENV_FILE` at SessionStart (config read capped at 3 s, fail open); listed at item close, removed by the sweep after the session ended.
- Daily Playwright prune: browser revisions that no installation names (Node, pnpm, Python and .NET driver, Java jar) and no running process uses are removed; `mcp-chrome-*` and unknown names are never touched, anything unclear (an unreadable `.links` dir or target, a missing target on an unmounted drive) prunes nothing, and nothing is ever installed.
- Config block `cleanup:` (`enabled`, `session_tmpdir`, `keep_paths`, `cache_caps`), read from the local layers only.

##### Changed

- Writes into a real `.credo/` of a linked worktree are denied with the main-checkout path; `credo-worktree-cleanup.sh` rescues stray `.credo` files into the main checkout first (never an item that lives under another status folder) and reports unmerged worktrees with `--details` (unique commits, uncommitted changes, size). SessionStart runs the merged-worktree cleanup in the background and skips worktrees that may be in use (open files or executables inside, changes in the last 2 hours, a live session working there). An open file or executable inside now also keeps a worktree in the regular cleanup.
- Items DoD point 7: the agent removes its own leftovers before done; failures are listed, never asked about. The verify skill states that raising Playwright is an install that needs the owner's consent.

### v0.84

#### v0.84.66

##### Fixed

- The Windows peer bridge daemon now also starts on the next prompt after a plugin update and /reload-plugins (the autostart hook runs on UserPromptSubmit too, with a fast path when the current version already runs).

#### v0.84.65

##### Added

- WSL <-> Windows peer bridge (`credo-win-bridge.py` with `credo-win-bridge.ps1`): under WSL with Windows interop, native Windows Claude Code sessions of the same user appear in `ListAgents` of WSL sessions and the WSL sessions appear on Windows; `SendMessage` and replies work both ways. Windows inboxes get the auth line from the target's own key file, read only on Windows. Started by a SessionStart hook; off with `peer.win_bridge.enabled: false` or `CREDO_WIN_BRIDGE=0`.
- The LAN relay publishes the bridged Windows sessions to its LAN peers, and its mirrors of remote sessions are offered on Windows, so Windows sessions of a WSL machine reach the LAN peer network.
- Native Windows LAN relay (`credo-peer-lan-win.ps1`, PowerShell only, no admin): a Windows machine without WSL joins the LAN peer network as an unpaired relay over an outbound link, with a fail-closed network binding and a per-user scheduled task (`-Action Init`, `-Action Install`).
- `/credo:peer-lan win-bridge [status|start|stop]`.

#### v0.84.64

##### Fixed

- The remote mirror masks `NAME = value` (spaces around `=`) and PEM private key bodies; the BEGIN and END lines stay.
- A `Blocker:` line inside a fenced code block no longer starts a blocker event; before, its block ran on past the closing fence, and a real Blocker line with the same text was then skipped as a duplicate.
- The session legend says that the blocker text is the Blocker line plus the lines below it.
- The remote mirror no longer prints a shell error when no session-mode file exists.
- `test-credo-peer-check.sh` no longer fails 5 tests with a long TMPDIR. Its socket fixtures now live under /tmp, because AF_UNIX paths are limited to 107 bytes.

#### v0.84.63

##### Changed

- Ask rule (owner decision): with current models, text after a tool call in the same turn reaches the owner only as a one-line summary. An explanation before an Ask call is now the first text of the turn (then credo-code-next.sh, a separate `echo ok`, the Ask call); when a tool call is needed first, the turn ends with the explanation and the question as text. The Ask guard hook denies an Ask call after any other tool call in its turn.

#### v0.84.62

##### Fixed

- credo-code-next.sh: the floor counts only codes in their own heading ("### ❓ Q12)"), so a code of another project or session mentioned in the requirements log or handoff no longer pushes this project's counter; a reconcile jump of more than 50 warns loudly.

#### v0.84.61

##### Fixed

- Ask buffer rule: the buffer is one separate Bash call whose entire command is `echo ok`, never appended to another command. A new PreToolUse hook on AskUserQuestion denies an Ask call right after a Bash call that only ends in `echo ok`.

#### v0.84.60

##### Changed

- Remote mirror: Ask questions, permission prompts, question and test codes and blockers are mirrored only while the owner is likely away (autonomous, not paused, or no own prompt in the session for `remote.mirror_idle_minutes`, default 10; 0 = always). Replies to the app are always mirrored. Stops a notification for every Ask call while the owner sits at the PC.

#### v0.84.59

##### Fixed

- Ask-tool rules (one `echo ok` before an Ask call after text, a ❓ Qn code with heading, the open-codes footer) now lead the session-start context and are re-injected on every prompt with no mode, active or passive mode, so a session-start context too large to stay inline can no longer drop them. They also state that they win over the question format of other skills.

#### v0.84.58

##### Changed

- Resource gate: RAM has its own limit `resources.max_ram_percent` (default 80); the CPU limit `resources.max_busy_percent` is now 94. Under WSL the gate also reads the Windows host's RAM and CPU load, so no new agent starts while the owner's machine is at a limit.

#### v0.84.57

##### Changed

- Ask buffer rule: the buffer between explanation text and an Ask call is exactly one Bash `echo ok`; no Read, Agent spawn, other tool or command without output replaces it (only a call with visible output keeps the text visible).

#### v0.84.56

##### Fixed

- Remote mirror: remote chat and slash-command replies are never cut; up to 1048576 characters they are sent whole, a longer one is refused visibly (`too_long`, `length`, `limit`, no text).
- Remote mirror: Ask options carry their `preview`.
- Remote mirror: long replies with umlauts or other multibyte characters were partly garbled (jq 1.6 raw input); the reply and the transcript are now read as JSON.

#### v0.84.55

##### Changed

- Remote mirror: remote chat and slash-command replies are sent whole up to 1 MiB (was 8000 characters, cut silently); a longer reply ends with a visible "[truncated: N of M characters, limit 1 MiB]" marker and `cut: true`. Masking runs in the background and handles long texts in blocks.

#### v0.84.54

##### Changed

- Reminder: every 20 real user turns by default (was 10) in active and passive mode and in autonomous mode with the keep-alive paused; the paused interval is configurable as `reminder.paused.turns` (0 = off).

#### v0.84.53

##### Fixed

- Remote mirror: legacy single-letter question and blocking test headings (`### ❓ B) topic`) are reported too; a reused letter is deduplicated together with its topic.

#### v0.84.52

##### Changed

- owner-type tests: direct unit tests for the input-box comparison (footer around the box ignored, box rows compared, a dialog without a box compared in full).

#### v0.84.51

##### Fixed

- Remote mirror: a question or test `context` longer than 4000 characters now keeps its end (the text right above the heading), starting at a line boundary, instead of its start.

#### v0.84.50

##### Fixed

- owner-type: a footer, spinner or timer that redraws around the input box no longer makes every send fail with pane-changed; while an input box is shown only its rows must agree between the two captures.

#### v0.84.49

##### Added

- Remote mirror: the final reply to a raw slash command is sent as `command_reply` (`command`, `text` up to 8000 characters with `cut`, `prompt_ts`). Skill bodies (isMeta entries) no longer count as the owner prompt.

#### v0.84.48

##### Added

- Remote mirror: question_codes and test_blocking events carry `context`, the reply text above the heading (from the reply start or the end of the previous code block, at most 4000 characters, `context_cut` when shortened). A code heading inside a fenced code block is no longer an event.

#### v0.84.47

##### Fixed

- owner-type: a redraw between the two pane captures (busy spinner, timers) no longer refuses with pane-changed at once; the pane is read again up to four times, 0.15 s apart.

#### v0.84.46

##### Changed

- Remote mirror: a `blocker` event carries `text` with the Blocker line and the lines below it, up to the next heading, code heading or Blocker line (redacted, at most 4000 characters, `cut: true` when shortened). Its first line is unchanged.

#### v0.84.45

##### Changed

- Remote mirror: every permission event now carries `sha256` of the full unmasked command (before only cut ones), and `masked: true` when the secret masking changed the summary, so a sink can bind a masked or cut command exactly.

#### v0.84.44

##### Fixed

- Type-as-owner: after the paste the pane is checked up to five times, 0.5 s apart, before Enter. A spinner row or another transient pane change no longer stops a message before it is submitted. Only a recognised dialog on the last check holds back Enter, and the own text is taken back out of the input field when that is safe. Each stop has its own code (`dialog-after-paste`, `pane-changed`, `unknown-state`, `input-not-visible`) in the result and the log.

#### v0.84.43

##### Changed

- Remote mirror: `question_codes` and `test_blocking` events carry the full block below the heading as `text` (redacted, at most 4000 characters, `cut: true` when shortened)
- Remote mirror: permission summaries are cut at 2000 characters (was 500); a cut summary carries `cut: true` and `sha256` of the full command

#### v0.84.42

##### Fixed

- A message from a remote app (prefix `[remote chat <id>]`, also inside a `<pasted_content>` wrapper) no longer pauses autonomous mode; the prior state (running or already paused) stays.

#### v0.84.41

##### Fixed

- Type-as-owner: the scrollback and visible captures are compared without escape sequences, so a colour reset that tmux carries into the first visible row no longer causes a permanent `pane-changed` refusal.
- Type-as-owner and pane guard: a message starting with `!` (Claude Code bash mode, the prompt marker turns into `!`) is recognised as an input box, so it is submitted instead of stopping with `dialog-after-paste`.

#### v0.84.40

##### Fixed

- Periodic reminder: a worker of an older credo version now really is replaced at the next prompt. The 0.84.31 check sat behind a "worker running" gate that was already true for the old worker, so the replacement never ran.

#### v0.84.39

##### Fixed

- Autonomous mode with the keep-alive paused: a new PreToolUse hook (`hooks/credo-paused-wake-guard.sh`) denies `ScheduleWakeup` while `credo/autonomy/<session>/paused` exists, and the per-prompt mode line now says "keep-alive PAUSED: no Ask tool, no wake-ups, react to messages only" instead of asking for wake-ups.

#### v0.84.38

##### Changed

- Periodic reminder: in autonomous mode with the keep-alive paused (owner present) only turns count (default 10), never minutes.

#### v0.84.37

##### Changed

- fastfast may get one extra builder slot above the cap when the case is clearly simple (no touches overlap with running builders, no migration or shared hot file, small change); in doubt the owner is asked first, and an autonomous run with the owner absent waits for a free slot. The resource gate always stays.

#### v0.84.36

##### Changed

- fastfast never adds a builder slot: the builder cap (config or `.credo/RULES.md`), the same-files-never-parallel rule and the resource gate stay in force; a fastfast item only moves to the front of the build queue, waits for a free slot when all are taken, and its builders run only the relevant tests (full suite once at merge).

#### v0.84.35

##### Changed

- `deploy fastfast` wording is generic: the deploy target comes from a project rule (for example in `.credo/RULES.md`); no example targets in credo's texts.

#### v0.84.34

##### Changed

- `deploy fastfast` deploys to the target(s) agreed for the project (for example test and live), not always to both; if it is unclear what goes where (stage, prod, both), the target is clarified first.

#### v0.84.33

##### Added

- Shorthand `fastfast`: speed order anywhere in a message. Do it immediately and skip audits, full test suites, verify runs and detours (commit gate and hard safety rules stay); catch up the checks afterwards in the item. `deploy fastfast` deploys the current main to live/prod and the test instance through the project's deploy path.

#### v0.84.32

##### Fixed

- Remote mirror: a remote chat prompt that arrives as a paste (credo-owner-type send) is wrapped by Claude Code as `<pasted_content id="...">`; the wrapper is stripped before the `[remote chat <id>]` check, so the reply is mirrored.

#### v0.84.31

##### Fixed

- Periodic reminder: a running worker of an older credo version is replaced at the next prompt. A plugin reload does not restart the detached worker, so it kept running the old delivery code after an update.

#### v0.84.30

##### Added

- `credo-owner-type.py send --session <id|name> (--text T | --stdin) [--force-append]` pastes the owner's message into a session's tmux pane as one bracketed paste and presses Enter. The session is looked up in the session registry and must be live with a pane that still belongs to it. Works while the session runs (Claude Code queues the text) when the input field is empty; `--force-append` appends `" " + text` after the existing text and never changes the existing text. Multi-line text arrives as one message.
- `credo-owner-type.py show --session <id|name>` prints the whole dialog block of the open Ask box, review page or permission prompt (verbatim, top rule to footer, each row prefixed with `| `) and its digest, the sha256 over those rows.
- `credo-owner-type.py answer --session <id|name> --ask <spec> --expect <digest>` answers an open Ask box (digit, option label, `esc`, `free:<text>`, `multi:<d,d>`), a permission prompt (digit or `esc`, `--persist` for options other than Yes or No) and the review page (`1`). Every answer needs `--expect <digest>` from `show`, and the prompt is checked again before every key.
- Dialogs are read from the capture with its scrollback, so a box taller than the pane is read from its real top. A dialog whose top is not in view is refused with `dialog-does-not-fit`; a dialog that holds invisible or bidi characters is refused with `invisible-characters`. Both are answered at the PC.
- Every delivery and refusal is appended to `<profile>/credo/owner-type.log` (time, session id, mode, character count, result, option label); message text only with `CREDO_OWNER_TYPE_LOG_TEXT=1`.

#### v0.84.29

##### Fixed

- Periodic reminder: after the one-burst paste the input field is no longer read back (that read depended on the box lines and pane size, and a failed read left the text stuck). Only a visible dialog withholds Enter; rows of the typed text itself are ignored for that check.

#### v0.84.28

##### Fixed

- The pane guard finds an input box of up to 60 rows between its rules (was 20). Claude Code fills a 53-row pane with 21 rows of input for a long text, and the box was then not found, so the input was never recognised as empty or as the own text.
- The periodic reminder is typed as one burst, settles for 0.5 s and is then submitted. It no longer types in pieces and compares the field with the exact text, so a reminder could stay in the input field when the field was scrolled or too tall for the box check. A paste placeholder ("[Pasted text #1]") counts as typed.
- A field that holds text when the reminder is due is skipped at once and left as it is, instead of waiting for it to clear.
- A dialog that covers the input box after the burst stops the reminder before Enter.

#### v0.84.27

##### Added

- `scripts/credo-code-next.sh T|Q|V [count]` prints the next free number or numbers of that type, one per line. The counter (`code-counters` in the project's `.credo`) never goes down, and it is raised above the highest code found in the project's requirements logs and handoffs, with a warning on stderr. A hub or a cwd without a project uses a counter in the active profile's credo dir.
- `scripts/credo-counter-lib.sh`: the lock, read and atomic write that `credo-id-next.sh` and `credo-code-next.sh` now share.

##### Fixed

- Two sessions of one project could issue the same typed code (two questions under one `Q382`), so the owner's answer was ambiguous. Every new T, Q or V number now comes from one locked counter per project, shared by all sessions. The SessionStart legend, the verify skill and the compact-plus handoff note say to take each new number from that counter; the handoff's next free number is informational only.

#### v0.84.26

##### Fixed

- Remote mirror hooks: identifier fields (`type`, `session_id`, `ts`, `tool_use_id`, `chat_id`, `agent_type`, `agent_id`) are no longer masked. The secret masking turned every session id into `***`, so a sink could not tell which session an event came from. Content fields are still masked as before.

#### v0.84.25

##### Added

- Remote mirror hooks (`hooks/credo-remote-mirror.sh`, off by default): with `remote.mirror_command` set, the owner's real blockers are sent as one JSON event each to that command, in the background. These are Ask-box questions, permission dialogs, question codes of a reply, `Blocker:` lines, `[blocking]` test blocks and the reply to a `[remote chat <id>]` message. The hooks never block, answer or change a tool call.
- Secret-looking text in the events (tokens, passwords, Authorization headers, long hashes) is masked before it is sent; if masking fails, nothing is sent.

#### v0.84.24

##### Added

- Session registry: the SessionStart and UserPromptSubmit hooks keep one file per session (`credo/session-registry/<session_id>.json`, active profile) with the session id, name, host, pid and start time, credo mode, and the tmux socket and pane when the process tree confirms them. Written only on change; SessionStart drops entries of gone processes older than a day. Disable with `CREDO_SESSION_REGISTRY=0`.
- `credo-session-registry.py list [--json] [--all-profiles]` and `resolve <session-id|name> [--json]`: every entry is re-checked against the live process (pid, start time, session descriptor, pane) before it is reported live; a stale entry reports the reason and exits 1, an unknown or ambiguous name exits 3.

#### v0.84.23

##### Changed

- items skill: done means completely finished for the agent (merged, pushed, released or deployed, worktree and branch cleaned up); pending human-only checks never keep work in a branch. A defect found during the owner's verify sends the same item back with an updated DoD, to 1_clarify when an owner decision is open, otherwise to 2_go, with a new branch and worktree; follow-up items only as a last resort.

#### v0.84.22

##### Changed

- Veto codes (V) only for decisions the owner notices in the product (behaviour, visible text, money, taste, data); internal process, measurement, test-set and tooling decisions go only into the History. The agent closes a veto itself when its item is done or verified and nothing of the decision is still open, or when later work superseded it, and notes the closure in the handoff. The periodic reminder checks every open veto against its item status.

#### v0.84.21

##### Added

- `credo-go-stall.sh [hours]` lists GO items whose file and last History date are both older than the threshold (default `items.go_stall_hours`, 24), one line per item with id, age and the last History line; read-only.
- `credo-item-move.sh --remove-duplicate <path> --user-authorized` removes one duplicate item file (same id, untracked or byte-identical to the other copy) on the owner's explicit yes; nothing else is removed.

##### Changed

- The items and session-autonomous skills classify each stalled GO item (buildable, Named-Decision to `1_clarify`, human-only verify to `2_done`, blocked to `3_blocked`) before any idle or nothing-to-do report; "all GO items wait on the owner" is no longer a valid report.
- The reminder points to the stall check, compact-plus re-checks handoff labels such as "waits on T38" against the open DoD, and verify keeps the full copyable command in a shortened repeat of an owner question.
- Before an owner question or an approval park for an install, the rules and safety skills check the repo's `.credo/RULES.md` grants and the standing agreements; a grant whose conditions the agent can close is used, and the no-install default stays where no grant applies.

#### v0.84.20

##### Added

- `credo-worktree-cleanup.sh --allow-lossless <path|branch>` approves one lossless worktree for one run after the owner answered yes. Repeatable; a bare `--allow-lossless` is an error. It never overrides `[ ]`. The item-close hint prints one `--allow-lossless <branch>` per listed lossless candidate.

##### Changed

- Worktree cleanup removes a merged worktree whose only changes are `.credo/` files whose lines all already exist in the same file of the main checkout (lossless), as a clean worktree is removed, when the cleanup setting is `[x]`. A repeated line needs a second copy in the main checkout. With `[?]` such a worktree is listed as a candidate, with `[ ]` it is kept. A `.credo/` file with a NUL byte is never lossless.
- A real ignored file under `.credo/` makes the worktree dirty, so it is kept as an owner question. A setup link into the main checkout (`.credo` or one file as a symlink) does not count as a change.
- An untracked symlink into the main checkout, such as a setup link for `node_modules`, is no longer a change, so the worktree is removed like a clean one. A symlink pointing elsewhere still counts.
- The live-process check runs again right before a lossless worktree is removed.
- If the cleanup setting cannot be read (helper missing or failing), it is treated as `[ ]`, not as an unanswered question.
- Subagents and the orchestration skill write `.credo/` changes into the main checkout path, never into the worktree copy.

#### v0.84.19

##### Fixed

- `credo-worktree-cleanup.sh` no longer ends silently with exit 141 on a repo with many worktrees. Reading only the main block of `git worktree list --porcelain` made git die of SIGPIPE, which `pipefail` turned into a silent abort; the list is now read to the end.

#### v0.84.18

##### Fixed

- The periodic reminder is typed and submitted now. Claude Code turned the long reminder text into a paste placeholder, which was never submitted, so the text is typed in pieces of 200 characters, 0.1 s apart.

#### v0.84.17

##### Changed

- The periodic reminder is on by default. Active and passive mode get it every 10 turns, autonomous mode every 60 minutes (no config needed)
  Off switches: `reminder.enabled: false`, or per mode `reminder.<mode>.turns: 0` and `reminder.<mode>.minutes: 0`
- The first reminder of each session names these switches once
- `/credo:setup` asks once whether to keep, change or switch off the reminder and states its cost (one full turn per reminder)

#### v0.84.16

##### Added

- `PreToolUse` check on Agent and Task calls (`credo-agent-spawn-check.sh`): warns, never blocks, when a spawn has no model or effort, or a model/effort pair outside the active preset ladder; the warning names `credo-preset.sh stage <role> <attempt>` and the ladder per role
- Blocker and owner-decision claims of a subagent are proposals; the main agent verifies the cited source before it asks the owner or declares a blocker
- Every brief carries the repo's mandatory brief lines from `.credo/RULES.md`

##### Fixed

- Subagent priming no longer forbids commits on a subagent's own linked worktree branch; the main checkout rule stays and push, merge and release stay with the main agent
- A repo's `.credo/RULES.md` overrides the early hand-back on an unchanged finding; an audit subagent no longer declares a brake, and while preset attempts are left the main agent decides the next fix round, never the owner
- Subagents are told to read the repo's `.credo/RULES.md` first when it exists
- The preset ladder note for until-done stages states the same RULES.md switch

#### v0.84.15

##### Changed

- Worktree cleanup counts a rebased branch as merged when every commit is patch-equivalent in the base; the worktree is removed, the branch is kept because `git branch -d` refuses it, and the output gives `git branch -D <branch>` for the owner to run
- Worktree cleanup also runs after every release, not only at item close
- A merged worktree that is locked, has uncommitted or untracked files, or has a live process inside is kept and marked `(ask owner)` instead of being removed; untracked files now count as changes, ignored files still go with the worktree
- The periodic reminder asks to clean up merged worktrees and branches with the cleanup script

#### v0.84.14

##### Changed

- The periodic reminder also asks to keep credo's output format: typed codes with their emoji everywhere they ask something of the user, and the open-codes footer

#### v0.84.13

##### Added

- LAN peer relay: `check` and `start` re-run the elevated Windows `-Install` themselves when the installed proxy script is outdated (WSL, interactive sessions only, one attempt per session; the user only confirms UAC)
- LAN peer relay: while a router-change or Public-category hint is pending, a send to a LAN peer or a message that came over the relay gets one loud warning, so the agent asks the user once; local peers get nothing

##### Fixed

- Typed codes carry their emoji wherever they ask something of the user (`🧪 T5`, `❓ Q4`, `✋ V2`), never a bare `T5`, so each block matches its footer entry at a glance

#### v0.84.12

##### Added

- Owner actions (commands, installs, tests, clicks) go fully into the chat reply while the owner is present, with a copyable command, numbered steps and the expected result, never "see item / report / file" instead. Presence follows the last owner prompt (within one hour, any mode, autonomous included). While the owner is away the full write-up is skipped and the action is presented again at the first owner prompt after the absence. Rule in the session-active, session-passive and session-autonomous skills and the verify skill.

##### Changed

- ntfy messages about finished work name each item in one line (`#N <title>: <one sentence what was done>`) in the per-item completion, the progress digest and the end-of-run report; meta information (mode, budget, session) only when it concerns the owner
- The `?`, `??` and `???` shorthands also work at the end of any message, alone or as a suffix; the longest ending wins, and a normal question ending with `?` gets the short format (this reverses the 0.84.11 rule that a question mark attached to a word is not the shorthand)
- The shorthands also work inside a message: each `?`, `??` or `???` applies to the part right before it (`what about xyz ?? and explain zxy ???`)
- The periodic reminder asks to drop every code from the open-codes footer that is answered, verified, superseded, moved into an item or moot

##### Fixed

- The band drops an open code as soon as the prompt answers it (`T3 vf`, `V5 ok`, `Q4: ...`, `drop all vetos`); the next footer still replaces the list

#### v0.84.11

##### Added

- Config keys `builders.min_per_area` (default 2) and `builders.max_per_area` (default 4) for parallel writing builders per independent area
- Config key `release.auto` (default off) with `release.fallback_fragments` (15) and `release.fallback_days` (7); `/credo:setup` and the migration ask once
- Opt-in config key `dont_ask_twice` (default off): search the requirement logs, items, handoff and earlier Ask answers before asking again
- Idle capacity rule for passive and autonomous mode, and stall limits (30 min or 60 tool calls, stop after 15 min without a step)
- Safety rules: target path check before every write, no deletion through paths with a shell variable, no sensitive data in web searches, licence rule for reused code, own disposable files may be deleted
- Verify rule: flaky tests are fixed, never retried, skipped or deferred
- Restart survival helper `scripts/credo_runtime.py` (stdlib only). `keep` copies the session scratchpad (helper scripts, collection files, pending lists) into `.credo/process/runtime/<session>/` together with a manifest. It copies only and never deletes.
- compact-plus and `/credo:self-restart` (`run`, new `--scratchpad DIR` option) snapshot the scratchpad before a restart or compact. The SessionStart check names the snapshot once after the restart.
- Restart list of background services (`credo_runtime.py service add`, `start`, `status`). Each service runs in one detached tmux session `credo-svc-<name>` when tmux is used, else under `systemd-run --user` when systemd is booted, else under nohup. Each service has a durable script under `.credo/process/runtime/services/`.
- tmux pane references by name, written as `session:window.pane (purpose, last %ID)` and resolved before use (`credo_runtime.py pane add`, `resolve`, `status`). SSH panes are flagged.
- SessionStart post-restart check on startup and resume only. It reports services that are not running, SSH panes the user must reconnect (tmux only), and the scratchpad pointer.
- compact-plus handoff rules resolve plugin script paths by glob (`sort -V`), never by a pinned plugin version.
- `??` and `?` chat shorthands: the explanation of the thing before them at medium depth (the four parts, each short, about 66 percent of `???`) and at short depth (two or three bullets, about 33 percent). Alone, or as a separate last word after a term; a question mark attached to a word stays an ordinary question.
- `/credo:explain` takes an optional level: `full` (default), `medium` or `short`.
- Explanations use clean structure at every level: bold labels or bullet points, never crammed into one line.
- Session-start legend and the active and passive session skills: text written right before an Ask call is shown first, followed by one trivial tool call, so the TUI does not hide it behind the Ask dialog.

##### Changed

- Fix rounds follow the active preset stage ladder instead of a fixed 2-FAIL emergency brake (audit, items, orchestration)
- Resource gate checks CPU and RAM before every agent start and stops at `resources.max_busy_percent` (default 90); `gate_from_agents`, `min_free_ram_gb`, `max_load_per_cpu`, the `--running` and `--heavy` flags are removed
- Builder guidance uses the configured 2-4 range per area instead of a fixed 3-4
- Active mode applies no budget stops; autonomous mode never uses the Ask tool
- Findings beyond the Definition of Done go into one collection item per project instead of their own items

#### v0.84.10

##### Added

- Periodic quality reminder: a prompt that the session types into its own tmux pane, per credo session mode, configured under the `reminder` key of the credo config (every mode off by default). A mode triggers after N real user turns, after M minutes, or both; a session is armed after its 10th user turn and keeps the reminder across compact and resume. Needs tmux.

##### Changed

- The empty-input rule of the tmux self-tools (self-compact, self-reload) and of the reminder: fewer than 2 visible (non-whitespace) characters in the input field count as empty. Such a leftover is removed (End, BSpace) before anything is typed; if text remains, nothing is typed.

#### v0.84.9

##### Added

- `bind --adapter <name>` and `bind --subnet <cidr>` override the auto-detected adapter and subnet for the network fingerprint; the relay matches through the adapter when one is stored.
- The elevated Windows `-Install` prints an explicit `-Install OK` line or a `-Install FAILED` line with the reason, and exits 1 on failure. The installer script version is bumped to 4.
- `bind --subnet` wider than /16 prints a warning; the installer result reaches the wrapper that started the elevated run, including a declined UAC prompt.
- A bound network can hold several router MACs. A new router on a bound WLAN (same WLAN name and subnet) keeps the LAN relay off and the agent asks the user once, with the Ask tool, whether to add the router or not; the answer is recorded with `trust-router --profile <name>` (add) or `trust-router --profile <name> --refuse` (do not add). A refused router is not asked again for that subnet.
- A bound network whose Windows network category is Public (outside `windows_profiles`) gets the same hint, telling the user where to switch the network to Private.
- `check` prints a hint line for both cases, and the new `network-hint` subcommand prints the pending agent text for the SessionStart hook.
- A router refused for a subnet cannot be bound again: `bind` refuses it and `init` offers no bind command for it. `bind` also refuses a profile name that another router already uses, instead of overwriting that profile.

# 2026-10

## v0

### v0.84

#### v0.84.8

##### Added

- Veto marker: an agent that decides or does something on its own writes it as its own heading line `### ✋✋ V2) Veto possible: <what> ✋✋`; open vetos show in the answer footer as `**✋: V2, V5**` and in the band as a bold yellow `✋` slot next to the test and question codes

##### Changed

- Test and question codes are typed counters: tests `T1, T2 ...` and questions `Q1, Q2 ...`, one monotonic counter each, replacing the shared A..Z letter sequence; step 2 of test T3 is written `T3.2`
- Single-letter codes left open from before this convention are still read from footers

#### v0.84.7

##### Fixed

- A `/credo:project` session pin now sets the whole project config: from a hub cwd, `credo-config.sh get`, `source`, `paths`, `backend` and the model preset (SessionStart, `credo-preset.sh`) read the pinned repo's `.credo/config` instead of the hub's, and the hooks that read them pass their session id on

#### v0.84.6

##### Fixed

- A running relay daemon rewrites its pidfile when the file is missing or names no live credo daemon, so `status` no longer reports a running relay as "not running" and `start` no longer launches a second daemon that exits at once. Two live daemons on one pidfile path no longer rewrite it in turn.
- A port held while the pidfile names no live daemon is reported as held (pid unknown, maybe not a credo relay) instead of "not running". `start` refuses to start a second daemon, `ensure` leaves it alone, and `restart`, `stop` and `disconnect-all` refuse to act on it and print the manual recovery steps.

#### v0.84.5

##### Fixed

- peer-lan: the advertised self address follows the active WLAN when the machine hops between two bound networks. The WSL network probe no longer falls back to the route of an adapter that is not up (that adapter's stale address was advertised), breaks metric ties by interface index, and gives no answer when there is no default route.
  A probe that started earlier can no longer overwrite the answer of a later one (the recheck, a dial and the start-up probe overlap). The start-up address and the address printed by `check` and `init` now come from the same netinfo the relay advertises. Unbound networks stay off and unknown addresses are still refused.

#### v0.84.4

##### Fixed

- peer-lan: a paired peer that followed its address is now also dialed at that address, from the persisted pairing record and under the same outbound gate. Before, only the configured address was dialed, so after a restart the side with the stale address could not restore the link until the other side dialed. Rosters go to the followed address too, and a roster over a followed inbound link is no longer flagged as coming from an unexpected address. A pairing that was followed before this release is marked on the first start, so it is dialed at its new address from then on.

#### v0.84.3

##### Fixed

- peer-lan: a dial now advertises the self address as it is at dial time (re-read from the network detection, or the route lookup natively; a configured advertise_host still wins). Before, the re-dial right after a DHCP address change advertised the old address until the next network recheck, and the peer refused the moved pairing (pending repair) instead of following it to the new address inside its allowlist.

#### v0.84.2

##### Fixed

- The peer send reminder tells the agent to resolve a short peer name (a session name) through ListAgents itself and send to the full mirror row name, instead of failing or asking the user for the long name

#### v0.84.1

##### Fixed

- peer-lan network detection under WSL now ignores default routes of Windows adapters that are not connected or only have a link-local 169.254 address (a disconnected Ethernet adapter with a lower metric no longer hides the active WLAN); falls back to all routes when none belongs to a connected adapter with a usable address.

#### v0.84.0

##### Fixed

- Subagents no longer run a delete whose path contains a shell variable (an empty variable could delete a parent dir); they write the literal path or a fresh scratch dir, so an unattended run is not blocked by a permission prompt
- A permission prompt in an autonomous credo session now sends a high-priority ntfy push, so the owner is called back to the PC

### v0.83

#### v0.83.0

##### Added

- Items: optional `## Freigaben` section (approvals) lists the downloads and installs a GO covers; nothing outside the list is approved, and the security check still applies to listed entries
- Items: optional `polish: true` for pure polish (wording, layout, small behavior details): one build, one light audit, fixes once best effort, then done; leftovers go to `## Verify`
- Items: optional `disk_gb` (free disk in GB a running item needs); the start waits until the free space covers it plus the reserve
- `credo-resource-check.sh` gains `--disk-gb` and `--path`, checks free disk at every start, and reads the reserve from `resources.disk_reserve_gb` (default 3 GB)
- A paired LAN peer whose DHCP address changes follows its pairing without confirmation once its key proof succeeds from its newly advertised, allowlisted address (behind the WSL NAT gateway the key proof decides, and no other peer's address, slot or reservation is ever taken over); the old address stays reserved for 7 days, and `CREDO_PEER_LAN_FOLLOW_ADDRESS=0` keeps the refusal and the pending repair (`pair-reset`)

##### Changed

- The task role pulls GO items from `1_todo/2_go` itself; the plan role never hands out batches and reports at most "new GO items are ready"
- Owner-owned clarify items (`clarify_owner: human` or missing) are clarified only with the owner in every mode; agent-owned clarify items are decided by the agent only in autonomous runs, interactive modes ask the user; build-time details of a GO item stay with the agent

##### Fixed

- The item move guard blocks a raw move only when an item file of the status tree is its source or destination. Moves of other `.credo/` files, such as the requirements log, pass even when the shell stands inside the item tree. Commands with shell variables, command wrappers or a quoted `cd` still block a move that names an item path anywhere.
- A raw move of an item file chained after a `credo-item-move.sh` call in the same command is now blocked; before, the helper call exempted the whole command.

### v0.82

#### v0.82.4

##### Changed

- The preset block carries a one-line rule for every subagent spawn. It points to `credo-preset.sh stage <role> <attempt>`, which supplies the model, effort and prompt.
- `init` warns when an added peer address is not reachable from this machine; a peer behind NAT should run `init` towards this machine instead, and the return channel carries the traffic
- A pending repair is dropped once its address is no longer a configured peer (daemon start, `init`, `check`, `pairs`); the pairing itself is never touched
- `check` adds a hint under a pending repair whose address is not reachable from this machine

##### Fixed

- Declining credo in a directory, or for a session, no longer hides the model preset. The SessionStart hook keeps injecting the preset instructions; only the items workflow stays off there.
- The preset block also reaches the main agent in a session that has not made a credo decision yet, and under the gsd task backend.
- The `/credo:disable` description states that model presets and shorthands stay on.
- `/credo:disable` also records the current session as declined, so a session that was already active stops getting the workflow text on resume and compact.
- A roster send to an unreachable peer is logged once when the peer goes down and once when it recovers, instead of on every roster interval
- `peer-lan.log` is rotated to a single `peer-lan.log.1` backup when it exceeds 5 MB, so the log no longer grows without bound

#### v0.82.3

##### Fixed

- A LAN peer that stays unreachable for hours no longer crashes the link thread on every retry: the link backoff overflowed after about a thousand failed attempts (`OverflowError`), so each attempt wrote a full traceback to the relay log and the backoff was never recorded

#### v0.82.2

##### Fixed

- `pair-reset` removes the peer's trust entries before the pairing; when a trust list cannot be read or an entry cannot be removed, the reset exits 1 and the pairing stays in place
- Keystore dirs and the holder relay socket are created without a process-wide `os.umask` change (the daemon no longer flips the umask while other threads run)
- The documented Windows setup runs the elevated `-Install` from a copy in `%TEMP%`: started straight from the `\\wsl.localhost` path, the elevated window could close at once without installing anything while reporting exit code 0
- The docs no longer say that the other machine may refuse a new pairing after `disconnect-all`; with this machine's peer id kept, it accepts it again at once

#### v0.82.1

##### Fixed

- LAN relay `disconnect-all` removes only pairing records (`peer-<id>.json` with a 32 hex char peer id) from a keystore dir. Other `peer-*.json` files in that dir, such as `peer-lan.json` or `peer-lan-trust.json` when `keys_dir` points at a profile's `credo/` dir, are no longer deleted or counted as pairings
- The relay's periodic pairing copy sync had the same name match and no longer removes those files either
- When `disconnect-all` fails while clearing a profile, a relay that was running is still restarted, and the command exits non-zero
- A quote in the scheduled task name is escaped in the `--full` Windows uninstall command

#### v0.82.0

##### Added

- LAN relay `disconnect-all` (`--dry-run`, `--yes`, `--full`) resets the relay to "no other device known": removes the pairings, pending repairs, trust grants, stored peer addresses and LAN mirrors of every served profile, then restarts the relay. It lists what goes and asks first; the slash command `/credo:peer-lan disconnect-all` explains it and asks before running it
- `disconnect-all --full` also removes the Windows-side setup under WSL (scheduled task, firewall rule, portproxy) through the setup's own `credo-peer-lan-winproxy.ps1 -Uninstall`, with one elevated prompt; elsewhere it is skipped with a note
- Kept by `disconnect-all`: this machine's identity, the bound networks and their allowlists, the `profiles` list, the listen settings and the token

##### Changed

- The kept reason for a fresh worktree without own commits reads `no commits yet (fresh worktree), created Nh ago - may be in use`

##### Fixed

- The automatic merged-worktree cleanup no longer removes a fresh worktree whose branch was only fast-forwarded to main (for example after a sync with main) and has no commit of its own. Such a branch was reported as "merged into main, clean" and removed at once, because the fast-forward added a second reflog entry that skipped the fresh-worktree guard
- A branch counts as having its own commits only when its reflog holds a commit, cherry-pick or revert entry; the 24h fresh guard (`--fresh-hours`) applies to every branch without them. A merged, clean branch with own commits is still removed at once, also when it was merged by fast-forward

### v0.81

#### v0.81.0

##### Added

- LAN relay `profiles` subcommand (`list`, `set <name>...`, `add <name>`, `all`) to choose which Claude Code profiles the one machine relay serves
- LAN relay setup asks which profiles to serve (step 2, default: all found) and stores the choice in the machine config
- `onboarding --state --dir` also prints the directory of the machine config, used by the autostart hook

##### Changed

- The LAN relay serves the profiles listed in the machine config's `profiles` key; without the key every discovered profile is served, as before
- A session in a served sibling profile starts the one machine relay with the machine config; no second config or daemon is created
- A profile the machine config does not serve gets an add-profile note at session start instead of the setup offer, and `onboarding --state` reports it as `unserved`
- A served profile that does not hold an unbound machine config gets an informational note only; the setup is no longer offered again per profile
- Pairing copies go to the served profiles only; pair-reset still removes the pairing from every profile keystore and trust list

### v0.80

#### v0.80.0

##### Changed

- The session-move cleanup script decides by the source. A source file is removed while it is unchanged since the verify and its target copy exists as a regular file; a target that changed after the copy (the resumed session's transcript included) no longer keeps it. A missing or emptied target copy still keeps the source, and a changed source still refuses the cleanup.
- The LAN relay serves every Claude Code profile of the machine. The roster names the profile of each local session, every remote session is mirrored into each profile's `sessions/`, and a message reaches a session in any profile.
- Trusted peers are checked in the target session's own profile. A grant made in one profile never applies to a session in another profile.
- Duplicate caption detection covers all profiles of the sending machine.
- The pairing record is copied into the keystore of every profile of the machine. Trust is still granted per profile with `trust add` run in that profile, and `pair-reset` removes a pairing and the peer's trust from every profile.

### v0.79

#### v0.79.0

##### Added

- Model presets `quality`, `balanced` (default) and `budget` in `templates/presets.default.yaml`, selected with `preset: <name>` in the global or project config (project overrides global). Custom presets go under `presets:` with the same schema and may use any model; a same-named custom preset replaces the built-in one as a whole
- Each role (`explore`, `build`, `review`, `hard`) is one stage `{model, effort, attempts, subagent-prompt}` or a chain of stages that may end with `back-to-human`; `attempts` is a positive number or `until-done` (no attempt cap, budget caps and a repeated failure without progress stop it)
- `scripts/credo-preset.sh` resolves the active preset: `stage <role> [attempt]` prints the model, the Agent-tool alias, the effort, the prompt block and the next action (retry, next-stage or back-to-human); `mainagent`, `show [name]`, `list` and `active` cover the rest. Invalid parts print a warning and fall back to balanced for that role; missing prompt keys add nothing
- Prompts: `universal-prompt` for every agent, `mainagent-prompt` for the main agent (delivered by the SessionStart hook of an active session, also after a compaction; `/credo:session-active` and `/credo:session-init` print it once for a mid-session start) and a per-stage `subagent-prompt` that the main agent appends when it spawns a subagent, because the SubagentStart hook carries neither the role nor the prompt. A builder that may decide agent-owned questions also gets the `mainagent-prompt` in its brief
- Back-to-human: the item moves to `1_clarify` with a `> URGENT:` note and an ntfy push; an autonomous run continues with other items, an attended session asks the user
- `/credo:setup` Step 2d presents the built-in presets and lets the user pick one or describe a custom one (written into the chosen config and verified with `credo-preset.sh show`); `/credo:session-init` hints, read-only, when the main model differs from the preset recommendation
- `credo-config.sh`: the built-in presets as a builtin layer, flow-map syntax (`{key: value}`) in the stdlib YAML parser, and `CREDO_CONFIG_STDLIB_YAML=1` to force that parser
- `credo-item-move.sh` accepts the neutral agent decision marker `(GO: agent decision, <reason>)`; the older `(GO: agent per SOTA rule, <reason>)` stays accepted
- Tests: `test-credo-preset.sh` (helper, validation, config layering, SessionStart injection, doc invariants); `test-item-move.sh` covers both GO markers
- `/credo:session-move` (command + skill `session-move`, `scripts/credo-session-move.py`): move Claude Code sessions, given by caption / custom title or full id, from one profile (`CLAUDE_CONFIG_DIR`) to another. Execution class C: only on the user's explicit invocation, from a new session that is not one of the moved ones
- `plan` (dry run) detects the setup instead of copying 1:1: the target layout (top-level symlinks shared with the source vs real entries) and, per artifact that exists for the id (transcript, `projects/<slug>/<id>/`, every entry whose name holds the full id), `COPY`, `PRESENT`, `SHARED` (target path resolves into the source through a symlink, never copied or cleaned up), `CONFLICT` or `BLOCKED` (symlink or special file in the source, target symlink to a third place, entry directly at the profile root, leftover `<file>.part` from an interrupted copy); short-id names are listed for review only, shared logs and profile-global config are never copied. Sessions whose files contain symlinks cannot be moved with this command
- Captions resolve from `custom-title.json` or the transcript's custom-title records, never from stale `sessions/*.json` pid files; ambiguous captions are refused, also when `custom-title.json` and the transcript disagree
- Refuses the current session (`CLAUDE_CODE_SESSION_ID`) and live sessions: a Claude process whose argv names the id, or a pid file naming the id in the source, the target or a sibling `.claude*` profile whose pid is alive (any process name; dead pids are stale; pid reuse is decided only by the pid file's `procStart` compared with `/proc/<pid>/stat` field 22 - mismatch ignored, match / absent / unreadable live, a recognised Claude process never ignored, no mtime or clock heuristic). Without `/proc` it falls back to `ps -axww` (every alive pid from a pid file counts as live, versioned binaries under `/claude/versions/` are recognised); when liveness cannot be determined it refuses. `--profile <dir>` (repeatable) adds profile dirs to the liveness scan; sessions started with another profile location and Windows-side sessions are not seen unless passed
- `copy`: one source per explicit target path via `<file>.part`, fsync and hard link (no overwrite, never a half-written target file), no symlink followed, mode and mtime kept; re-running after an interruption completes the copy. `verify`: size, sha256 and entry count with one read per file; a green verify records source and target size + sha256 in `<target>/credo/session-move/<id>.json`, refused sessions get no manifest
- `cleanup-script --user-confirmed` (after the user tested the resume and approved): a sh script with literal paths only inside the source profile that name the session id, in a new `mktemp` dir under `/tmp` (0700 / 0600). Source files whose target copy vanished or is no longer intact are left out and reported. Intact: the session's main transcript (append-only) may have grown but must still start with the verified content; every other file must have exactly the verified size and sha256. At run time a file is removed only while it still has the verified checksum, is not a symlink, its target copy is a regular file that is not the same file and is intact by that rule (transcript: `head -c` prefix + checksum; other files: `wc -c` + full checksum), and both its directory and the target directory still resolve to the recorded physical paths; directories only with `rmdir`. The script prints `removed N, kept M` and exits 1 when anything was kept; it is written under a temp name and renamed (a failed write removes only its own temp file and reports the dir). A manifest whose target size / checksum differs from the source values is rejected. Needs `sha256sum` or `shasum`. The user runs it; the agent never deletes
- A transcript cwd with control characters is not printed or put into the resume command (a warning replaces it). Every other string from the profile in the text output (custom titles, slugs, paths, reasons) is printed with control, bidi-format and surrogate characters escaped (`\xNN`), plus a warning for a title or slug that needed it; `--json` is unchanged
- Documented limits: the prefix rule applies to the transcript only and assumes it is append-only; a control character in any path refuses the whole script
- Added to the class C lists (session-start knowledge block, `/credo:session-init`)
- Fail-closed hardening: `credoPeerBridge` pid files count as live holders (only `credoPeerLan` relay mirrors are skipped); a `procStart` that is zero, negative or not an integer is unknown and counts as live; a name that holds a second full session id is BLOCKED (`names another session too`); unreadable or invalid pid files are listed as WARNING; the `/proc` test seam `CREDO_SESSION_MOVE_PROC_ROOT` is honoured only with `CREDO_SESSION_MOVE_TEST=1`; the manifest temp file is created exclusively (a stale `<id>.json.tmp` is refused, never truncated); unencodable cleanup script text is handled like a failed write
- Tests: `test-credo-session-move.sh` (separate and symlink-shared fake profiles, no-`/proc` fallback, interrupted copy, cleanup target checks)
- `scripts/credo_session_name.py`: one small resolver for every peer / session name credo shows, with a single fallback order: caption, kitty tab title, tmux session, short session id. Every name is capped at 20 characters and keeps only letters, digits, space, `.`, `_` and `-` (NFC), whichever step supplies it. The caption is a user-set name only: for Claude the registry `name` when `nameSource` is `user` (the cwd-based `derived` name never counts), for Codex the newest `thread_name` row of `$CODEX_HOME/session_index.jsonl` for the thread id (read without following symlinks, regular file owned by the current user, last 256 KiB only, sanitized). A daemon-hosted Claude session has no tmux or kitty ancestry of its own, so its labels are resolved through its verified client TUI (fail closed)
- The tmux pane and client lists are reused for 15 seconds across lookups (the LAN roster builds a new lookup on every tick), and one lookup spends at most about 2 seconds in kitty remote-control calls in total
- Tests: `test-credo-session-name.sh`
- Worktree cleanup opt-out: `git worktree lock --reason "keep: owner" <path>` keeps a worktree. `credo-worktree-cleanup.sh` never removes a locked worktree and reports it as `kept <path> branch=<b> reason=locked: <lock reason>` (normal, `--dry-run` and JSON with `lock_reason`; a locked worktree whose directory is gone is reported as locked, not as prunable)
- `credo-worktree-cleanup.sh --keep <path|branch>` (repeatable) keeps a worktree for a single run; a `--keep` that matches no worktree warns on stderr
- `credo-worktree-cleanup.sh --list-locked [--json]` lists the locked worktrees with their reasons (no base branch needed)

##### Changed

- LAN trusted peers key on the session caption only: the name the user set with `/rename` (registry `nameSource` `user`, letters, digits, space `.` `_` `-`, at most 20 characters). The sending relay resolves it from its own session registry and sends it as `from_caption`; the free-form `from-name` the sending harness writes is display text only and can no longer earn trust. Sessions without a caption can still message but never hold trust
- `trust add <peer> <caption>` stores the caption in exactly the form the sending relay sends (filtered, whitespace collapsed, cut at 20 characters) and says so when that differs from the input, so a longer `/rename` still matches; a name with no caption characters is refused with the rule. `trust remove` accepts the typed or the stored form
- The trust marker is bound to the caption, the receiving session and the time (`from-caption` and `credo-trust-ts` in the opening tag, marker format v2): it verifies only in the session it was made for and for 10 minutes
- The LAN `from-name` is the sender's display name (caption, else short id from the holder; the daemon swaps in its roster-tick name with kitty / tmux labels), filtered to the same character set and capped at 20 characters. A deliver never waits on tmux or kitty
- `trust add` and `trust list` print a WARNING when a caption contains characters that look like plain Latin letters (Cyrillic or Greek lookalikes and similar, or characters NFKC folds, such as fullwidth letters); warning only, every script stays allowed
- The orchestration skill's model policy ("no downgrade, no model-choice logic") is replaced by the preset rules: the main agent picks model and effort per role from the active preset, follows the chains, and hands the item back when a chain is used up
- The agent decision philosophy (SOTA, else best effort, else note it) moved out of the items, orchestration, session-active, session-autonomous, role-plan and migrate skills and the credo guide into the preset's `mainagent-prompt`. The skills keep the fixed rules: who decides (human-owned or agent-owned), the GO line requirement, and the safety calls (user taste, deleting user data, installs, money, changes to the verbatim requirement)
- Worktrees for every code track, also a single isolated build track and not only parallel ones: `credo-worktree-flow.sh` runs before any worktree run. Under hydra the Agent tool's `isolation: "worktree"` is never used, and a bare `git worktree add` without the setup script is never run; always hydra's create flow plus its setup
- LAN relay rosters announce the resolved name instead of the registry name, and the peer check (`credo-peer-check.py`) lists Claude and Codex sessions under the same order; a session that nobody named is no longer shown under its cwd-based derived name (for example a host-and-suffix name) but under its kitty tab or tmux session, or its short id when it runs outside tmux and kitty. Peer trust keys on the user-set caption only (see the caption trust entry)
- Peer check: an unnamed Codex thread takes the tmux session of the one free Codex pane (when exactly one pane and one unnamed thread exist; otherwise it keeps its short id), and a live socket without a registry descriptor is named by the same order (kitty tab, tmux session, else `pid N`)
- `sid_short` moved from `credo-peer-lan.py` into `credo_session_name.py` (still importable from `credo-peer-lan.py`); a roster entry without a name is mirrored under its short id instead of the full session id
- Skills `items`, `safety`, `orchestration`, `session-autonomous`, README and credo guide: when the user says to keep a worktree the agent locks it with the reason `keep: owner`, names the kept worktrees before an item close, and unlocks only by this rule: autonomous mode may unlock a `keep: owner` lock itself once the keep reason no longer applies, every other mode asks first via the Ask tool, and a lock with another reason is never unlocked on its own

##### Fixed

- `credo_session_name.clean` normalizes to NFC again after filtering, so it is idempotent (a removed character between decomposed Hangul jamo no longer leaves a non-NFC name)
- A message body holding a lone surrogate no longer fails the inject of a trusted deliver (the marker hashes with `surrogatepass`)
- Several registry descriptors on one socket path (a stale one next to the live one): the sending relay uses the live one

##### Security

- The sending relay sends a caption only when the process that wrote the message into its proxy socket (`SO_PEERCRED`) is the captioned session's process or a child of it; another local process naming a session's reply socket gets no caption (its message is still delivered, untrusted)
- Duplicate captions fail closed: while 2+ live sessions of the sending relay's profile share a caption (case-insensitive; sessions without a messaging socket count too), the relay sends no caption, trust for it is suspended and the message carries a one-line notice to rename one session. Other profiles on the same machine are not checked yet
- Removing the last trust entry of a peer rotates the trust key, so a re-added grant never revives an older marker
- The trust file is opened without following a symlink and without blocking, and used only when it is a regular file of this user that is not group or world writable; `trust add` / `trust remove` change it under an exclusive lock (`peer-lan-trust.json.lock`) and abort with exit 1, changing nothing, when it exists but is unsafe or cannot be parsed
- The machine label in the hook's trusted-peer text is limited to `A-Z a-z 0-9 . _ -`, at most 24 characters
- Documented limits: same-user processes can read the trust key (the user account is the trust boundary), and a hostile paired relay can claim any caption and omit the duplicate flag (the caption is reported, not cryptographically proven)
- Migration: grants made before this change (keyed on the from-name) no longer match; `trust list` shows them as `LEGACY, inactive`. Give each trusted session a caption with `/rename`, re-add it once with `trust add <peer> <caption> --yes`, then drop the old entry with `trust remove <peer> <old name>`

### v0.78

#### v0.78.2

##### Fixed

- Test suites remove their temp dirs and stop their child processes on exit, including failures and interrupts

#### v0.78.1

##### Fixed

- `self-compact` and `self-reload` work again when Claude Code moves the session into its
  background daemon: the tmux pane comes from the client TUI that spawned the daemon (its
  parent, or a validated `--spawned-by` pid) and pane ownership is verified against that
  client; a spoofed or inconsistent `--spawned-by` link is refused
- Fail closed for a daemon that serves more than this one session or more than one
  client TUI (checked through the kernel's unix socket table, no external tool); the
  workers re-check before every keystroke that the agent is alive and still linked
- The credo mode (including `autonomous`) and the compact-plus breadcrumb of the
  pre-fork session id carry over to the forked id of a daemon-hosted session
- `self-restart` refuses a daemon-hosted session with a clear reason instead of a
  misleading "not running inside tmux"

#### v0.78.0

##### Added

- Peer metadata for orchestrators: `credo-peer-check.py` shows per peer its credo session mode, credo role, model, effort level, credo directory decision, project (cwd basename) and status (idle / busy / waiting) in a new `META` column (`meta` in `--json`); `-` means unknown
- `hooks/credo-peer-meta-record.sh` (SessionStart + UserPromptSubmit) records model, effort and the credo directory decision per session; disable with `CREDO_PEER_META_RECORD=0`
- `credo-peer-check.py sender --from uds:<socket>` prints the metadata of one peer; the peer-message hook adds it to incoming peer messages as one `[credo-peer-sender]` line (`CREDO_PEER_SENDER_META=0` turns it off)
- LAN relay rosters publish the same metadata per session, read from the sender's own credo state; the receiver stores only whitelisted values in the mirror descriptor (`credoPeerMeta`). The project name is opt-in (`"publish_project": true` or `CREDO_PEER_LAN_META_PROJECT=1`); `"publish_meta": false` or `CREDO_PEER_LAN_META=0` stops LAN metadata publication
- Tests: `test-credo-peer-meta-record.sh`; metadata cases in `test-credo-peer-check.sh`, `test-credo-peer-message.sh` and the MD block of `test-credo-peer-lan.sh`

##### Changed

- compact-plus and session-autonomous: in autonomous mode the first compact-plus ACTION already leads to compact-plus plus the self-compact (`credo-self-compact.py run --auto`) right after a green report, without asking, unless something important speaks against it; the ACTION is for the main session only, a subagent that sees one ignores it
- self-reload, self-compact and self-restart: when no input box is visible, the pane guard now names the cause in the log ("permission prompt open, waiting for the user: ..." or "no input box, dialog or menu open: ...") instead of only "no empty prompt input box visible". A permission prompt raised by a background agent replaces the input box in the main pane while the session itself looks idle; this, not the footer layout, made the workers wait until their 1800 s timeout
- self-reload, self-compact and self-restart: a classified dialog or permission prompt that blocks the pane for 120 s (`CREDO_SELF_RELOAD_BLOCKED_NOTIFY`, `CREDO_SELF_COMPACT_BLOCKED_NOTIFY`, `CREDO_SELF_RESTART_IDLE_BLOCKED_NOTIFY`; 0 = off) now sends one early ntfy push per blocked wait asking to answer it (without the dialog text); the generic "no input box" state (maybe a pane that is not Claude Code) never counts as blocked; the worker keeps waiting and continues by itself once the dialog is closed. Dialogs are still never typed into
- Peer trust guard is quiet by default: a recognized peer trust grant (Bash or Write/Edit/MultiEdit) no longer returns a permission "ask" - which overrode allow rules and bypass mode and blocked autonomous runs with peers - but a non-blocking reminder that only the user grants trust and that an unrequested grant must be revoked right away (`trust remove`) and reported. Strict mode (confirm every grant) via config `peer.trust_guard.quiet: false` or env `CREDO_PEER_TRUST_GUARD_QUIET=false` (env wins); the key is read from the global and profile layers only, so a repo's `.credo/config` cannot downgrade it; without python3 the config is not read and only the env variable selects strict mode; strict mode also asks on obfuscated forms (arguments from variables or command substitution, `$'...'`, brace expansion, globs, `eval`, `bash -c` with variable code, a trust file name built from variables or string pieces); the guard is documented as a best-effort reminder, not a security boundary; `/credo:setup` Step 12 explains the switch and sets it on request, `check-setup.sh` reports it (`peer_trust_guard`)
- Sender metadata line of incoming peer messages is labelled self-reported and unverified; each key=value pair is validated on its own (same whitelist as `credo_peer_meta.py`): no brackets except a context suffix like `[1m]` on the model, status only `idle`, `busy` or `waiting`

##### Fixed

- Peer trust guard false positives: a shell-aware parser (`scripts/credo_trust_guard.py`) replaces the text match. It flags a run of `credo-peer-lan.py` with `trust` and later `add` (direct, via python3, wrappers or a variable command word) and writes to the trust file (redirects, cp/mv/tee/ln/install/rsync/dd, sed -i, perl -i, truncate, rm, chmod, interpreter code with the file as a path literal), but no longer mentions: read-only commands (cat, grep, jq, ls), commit messages, echo strings and heredoc bodies such as a python3 heredoc editing another JSON doc. Unparsable commands get a cautious line check; without python3 the old text match applies

##### Security

- Metadata is informational only: every value passes a strict whitelist (enums including status, short fixed charset, model brackets only as a trailing context suffix such as `[1m]`, unknown keys dropped) and it never reaches the message envelope, trust, routing or any permission decision

### v0.77

#### v0.77.0

##### Added

- `scripts/credo-peer-check.py`: read-only peer check across every channel (profile registries, Claude sockets in both candidate socket dirs, LAN relay mirrors, Codex relay via `codex-peer.py list` plus port and log, `credo-peer-lan.py status` and `check`, tmux sessions); each row has kind, reachable-by and last-seen, warnings name a disabled LAN relay with its reason, a stopped Codex relay, a loopback relay peer that is not listening and a split socket dir with the `XDG_RUNTIME_DIR` fix
- SessionStart hook `credo-peer-split-hint.sh`: one hint line when this session's socket dir holds fewer live peers than another candidate dir (toggle `CREDO_PEER_SPLIT_HINT=0`)
- Docs: "absent from ListAgents is not down" rule in the orchestration skill and a README "Peer check" section with a ping / pong procedure per peer kind
- Tests: `test-credo-peer-check.sh`; stale-descriptor deliver (SD) and Windows tool lookup (WT) cases in `test-credo-peer-lan.sh`; drvfs and wsl.conf fallback cases in `test-credo-peer-lan-autostart.sh`

##### Fixed

- LAN relay deliver by sessionId used a stale descriptor (dead pid, old socket path) left behind after a crash or resume and dropped the message; it now uses only live descriptors (pid alive and `procStart` matching), newest first, falls back to the next live one when an inject fails and logs the chosen descriptor; a descriptor whose `pidDomain` names another pid namespace counts as stale, and an inject that fails after the frame may already have been sent is not retried into another descriptor (no double delivery)
- Under WSL a session PATH without the Windows dirs made network detection fail and the LAN relay disable itself; `powershell.exe` and `cmd.exe` are now also found in `Windows/System32` on the drvfs mounts from `/proc/mounts` and below the `/etc/wsl.conf` automount root (relay and autostart hook), and the disabled reason names a tool that cannot be found at all; the system drive (the root holding `Windows/System32`, C: first) is preferred, also as the working directory of Windows tools

### v0.76

#### v0.76.0

##### Added

- `/credo:self-reload` (`scripts/credo-self-reload.py`): the cheap first try after a plugin update. A detached worker optionally runs the allowlisted plugin update (`--update`, same allowlist as self-restart), then types `/reload-plugins` and `/reload-skills` into the session's OWN tmux pane - each only into an idle pane with an empty input field and no dialog, verified before Enter, the next key only after the command's `Reloaded` result line (or its timeout) - and finally `.` to wake the session, because the reload commands do not start a model turn. `check`, `run --auto` (credo autonomous mode only) or `run --user-confirmed` (after an Ask yes), `cancel`, `status`. No background work of any kind (subagents, shells, scripts, monitors, other services) blocks it
- `scripts/credo_pane_wake.py`: shared worker steps of self-reload and self-compact - idle wait with the pane ownership re-check, verified typing, and the `.` wake with a wake file `<configdir>/credo/self-wake-<session-id>` and a bounded 60 s fallback (`--nudge-wait`, `--max-nudges`): the `.` is re-sent only while the pane is idle and the wake file is still pending, a `.` left in the input field only gets Enter again, and no `.` is typed at all when a turn already started
- The woken turn gets a short note: after a reload the loaded vs newest installed credo version and the instruction to fall back to `/credo:self-restart --update` (cc-up) only when the reload was not enough; after a compact the instruction to reload the secured handoff
- Tests: `test-credo-self-reload.sh`; self-compact wake, compact-done signal and self-wake cases in `test-credo-self-compact.sh` and `test-credo-autonomy-clear.sh`
- `/credo:setup` Step 11: detects tmux (installed, session inside tmux, platform, package manager), explains why tmux matters for `/credo:self-compact`, `/credo:self-reload` and the idle guard of `/credo:self-restart`, shows the exact install command for apt, dnf, pacman, zypper or brew and runs it only after an explicit yes (native Windows: recommends WSL)
- Optional `ctmux` launcher for bash, zsh or fish that always starts Claude Code inside a named tmux session; written to the shell rc only after an explicit yes
- `check-setup.sh` reports a `tmux:` block (`installed`, `version`, `inside`, `platform`, `pkg_manager`, `login_shell`)
- SessionStart hook: one short tmux recommendation line when credo is active and a session starts or resumes outside tmux (never in autonomous mode; toggle `CREDO_TMUX_HINT=false`); `/credo:session-init` checks the same once

##### Changed

- `/credo:self-compact` wakes the session after the compact: the SessionStart hook (`credo-session-dir-record.sh`, source `compact`) writes a compact-done marker only while a self-compact of that session is in flight, the worker waits for it (`--done-timeout`, default 900 s) and then types `.` with the shared fallback. Without the signal in time it types `.` only into an idle pane; otherwise nothing is typed, the marker says `failed: compact not confirmed` and an ntfy push goes out
- `credo-autonomy-clear.sh` consumes this session's wake file on the next prompt (any prompt counts as woken, which cancels the fallback) and injects the wake note; only the worker's own `.` is labelled as such and does not pause autonomous mode, any other prompt is named a real message to handle normally. A wake file older than 1 h is dropped without a note, and the hook also works without jq
- `cancel` of self-reload and self-compact removes a pending wake file; the two never run at the same time (each refuses while the other has a pending worker of the same session)
- A turn that starts while the `.` is being typed counts as woken: no Enter, and the own `.` is taken back only when the input field holds exactly `.`
- Any abort between typing and Enter (failed check, a turn starting, `cancel`) takes the own typed line (`/compact ...`, `/reload-...`, `.`) back out of the input field, only when the field holds exactly that line and no dialog or copy mode is active; `cancel` of self-compact now also works while it types
- The SessionStart compact-done signal also works without jq
- The SessionStart tmux hint stays silent after a decline in `/credo:setup` Step 11 (stored as `tmux.hint: false` in the credo config) and in non-terminal hosts (`CLAUDE_CODE_ENTRYPOINT` other than `cli`); test `test-credo-session-start-tmux.sh`
- After a plugin update the documented order is self-reload first, self-restart (cc-up) only as fallback (SessionStart command list, `/credo:session-init`, session-autonomous skill, `/credo:self-restart`, README)
- The ntfy push of self-restart, self-compact and self-reload is one shared implementation
- README, wiki and marketplace README strongly recommend running Claude Code inside tmux (also inside WSL)

##### Fixed

- LAN peer relay: hardened peer message body validation

### v0.75

#### v0.75.0

##### Added

- Optional item frontmatter `clarify_owner: human|agent` (missing = human, fail-safe) and `parent: <id>` for agent-created items (slices, follow-ups, build questions, audit findings)
- Agent decision rule (items skill): on agent-owned items the plan agent, or with no known plan agent peer the executing agent in a temporary pseudo plan role, decides uncritical questions itself - SOTA, else best effort, else note it for the user; effort never counts against an item, feasible = GO; every decision is logged in the item History and reported so the user can veto
- Questions that stay with the user on every item: infeasible or really not good, the user's taste or preference, deleting user data, installs, money, the hard safety rules, and anything that would change or narrow the verbatim requirement
- Workflow defaults: acceptance measurement (data set + target value) in the DoD of tricky items before the build, an adversarial "try to break it" self-check by the builder before done, a fresh fix agent after a failing audit (never a resumed builder), and an emergency brake after 2 FAIL audits of the same item (re-cut or back to clarify; the user may raise the limit per item)
- `scripts/test-item-move.sh` covers the GO gate and the owner flip
- `/credo:optimize` offers an opt-in "Instruction consistency" area - before the scan it asks
  whether to include it (never asked unattended, then skipped and noted in the report), and
  on Yes it compares the global and repo instruction files (with `@`-imports and linked
  `CLAUDE/` and `GUIDES/` dirs), `AGENTS.md`, `DOGMA-PERMISSIONS.md`, `.credo/RULES.md` and
  installed hook texts against credo's own rules, read-only
- It reports direct contradictions, rules that clash with credo modes or the item model,
  drifted duplicate rules, stale plugin references and rules meant for other harnesses,
  each with location, conflicting location, severity, suggested resolution and the side to
  change; it never edits instruction files and redacts secrets and personal data
- `/credo:self-compact` (`scripts/credo-self-compact.py`): after a green compact-plus report, a detached worker types the real `/compact` (with a short instruction to reload the secured handoff) into the session's OWN tmux pane once the session is idle with an empty input field and no dialog, Ask question, permission prompt, menu or copy mode, confirmed by two probes; running background subagents, background shells and monitors do not block it (they survive `/compact`, and it can even be good that they keep working meanwhile), so it never waits for them; right before Enter it runs the full check again expecting exactly the typed line, and it never retypes user input. `check`, `run --auto` (credo autonomous mode only, no question) or `run --user-confirmed` (interactive, after an Ask yes), `cancel`, `status`; timeout with log and ntfy. Refuses outside tmux, without a fresh compact-plus rehydrate breadcrumb (`--max-breadcrumb-age`, default 2 h; also with `--handoff`, which only replaces the typed path), and when the pane's process is not this Claude process or another Claude process runs in between. Marker, log and plan file are per session id, so `cancel` and `status` only ever act on the own session
- `run` of `/credo:self-restart` requires `--no-background-work` (a restart kills background work; `/credo:self-compact` has no such gate and accepts the flag only as a no-op), which the agent passes only after checking itself that none of its own background subagents, background shells / monitors or pending task notifications still run (wait for them, never stop them); without it `run` refuses with exit 3. The pane footer check is only an extra guard
- `scripts/credo_pane_guard.py`: shared pane detection (pure functions over `capture-pane -p -e` text, conservative: anything not recognised as idle with an empty input is not safe; background shell counts and background agent / monitor rows in the footer count as not safe only with `block_on_background=True`, used by self-restart; self-compact passes `False`)
- `scripts/test-credo-self-compact.sh`: invented pane fixtures, owner rule, background work in the footer not blocking self-compact, own-pane-only, nested Claude, stale breadcrumb, per-session cancel and worker behaviour against a fake tmux
- Trusted peers for the LAN relay: the user of a receiving machine can declare, on that
  machine only, that tasks from one named session on one PAIRED peer count like the
  user's own tasks (`credo-peer-lan.py trust list | add <peer> <session> | remove <peer>
  [<session>]`). The trust list is a local 0600 file next to the config, written only by
  that command; nothing received over the wire can set it, unpaired and token-only
  senders never get trust, and `trust add` needs a confirmation (`--yes` after the user
  said yes, or an interactive prompt) plus an extra "ask" from the peer-message hook,
  which asks for commands it recognizes as touching trust grants (`trust` and later
  `add` in one shell segment, options in between included, or any Bash mention of
  `peer-lan-trust.json`) and for a Write/Edit/MultiEdit of `peer-lan-trust.json`
- For a trusted paired sender the relay marks the delivered envelope with an HMAC under
  a local key; the peer-message hook verifies it against the current trust list and
  pairing store and then tells the agent to carry out that peer's tasks without asking,
  except dangerous ones (deleting user data, installs, money, permission, credential
  or security changes, the hard safety rules, irreversible steps outside the repo),
  which are collected and reported to the user. Hook text is English; the agent talks
  to the user in the user's language
- `pair-reset` also removes the trust entries of the reset peer, and trust binds to the
  peer's pinned key, so a re-paired peer must be trusted again
- `/credo:peer-lan` setup asks once per paired peer machine whether to trust a session
  there (default no, never in autonomous mode, never on a peer's request)

##### Changed

- `credo-item-move.sh go` refuses a human-owned item unless its History carries a user GO line `(GO: <user quote>)` or the main agent passes `--user-authorized`, from every source folder (a detour via hold, future or blocked does not bypass it); an agent-owned clarify item needs a logged GO such as `(GO: agent per SOTA rule, <reason>)`; GO lines inside HTML comments or outside the History section no longer count
- On entry into `2_go` an item becomes `clarify_owner: agent`; the original owner stays in the History
- Session skills: human-owned clarify items are always clarified with the user (Recommended option first); interactive modes decide uncritical agent-owned questions and ask the rest, autonomous mode decides them and parks the rest for the end-of-run report instead of defaulting
- Migrate gate G1, the plan and task role skills and the psalm guide follow the owner rule: no agent self-GO on human-owned items, agent GO on agent-owned items; the plan role decides agent-owned clarify items, the task role takes a temporary pseudo plan role when no plan agent peer is known
- Batch planning treats central registry files as shared surfaces and prefers fragment files such as `changelog.d/` and self-registration
- Trigger phrases in the autonomous and items skills are documented as "in any language", English first
- Every move into `1_clarify` (Named-Decision-Test send-back, emergency brake, bug after done) sets `clarify_owner: human` and logs `clarify_owner <old> -> human` in the History; `--keep-owner` keeps the owner for an agent-internal re-clarify, and the unblock sweep uses it for `unblock_to: clarify`
- A GO line written before such a send-back no longer counts; the item needs a new GO
- Role (`role-plan`, `role-task`, `role-clear`), `sandbox` and suspend-on-idle triggers are
  phrased language-agnostic ("in any language"), English examples first, German kept as an
  alternative
- `migrate` GO gates name the English markers ("build FUTURE", "before GO", "to clarify",
  "waiting on X", "GO-ready") with the German variants as examples
- `sandbox` triage labels are YES / NO instead of JA / NEIN
- `/credo:self-restart` in tmux now waits until the pane is idle with an empty input field, no dialog and no background work in the footer before it stops the session (cancel still works while waiting; `CREDO_SELF_RESTART_IDLE_TIMEOUT`, default 30 min, then it gives up without stopping)
- compact-plus documents the optional follow-up via `/credo:self-compact` and that running background work does not block it; the session-start command list and `/credo:session-init` name it with its owner rule

##### Fixed

- Agent-created child items: an agent GO of an item with `parent: <id>` is refused while the parent is not GO'd (in `1_clarify`, parked, archived or missing); children of an undecided parent count as human-owned
- Item origin: the GO gate treats an item as agent-owned only when its origin is recorded - the `clarify_owner human -> agent` flip written by the move helper, or creation as an agent item (`parent:` or a `created by agent` History line); in every other case it counts as human-owned
- The unblock sweep shows "all blockers done, GO gate refused: <reason>" when a blocked item cannot return because the GO gate refuses it, instead of leaving it silently in `3_blocked`
- The autonomous mode line and the blocked-item wording mention agent-owned items GO'd under the agent decision rule
- A user message that pauses autonomous mode no longer deletes a still-future wake marker,
  so after re-arming with `credo-autonomy-on.sh` the Stop keep-alive honors the
  ScheduleWakeup marked before the pause instead of reporting that no wake-up is set. Only
  a past or unreadable marker is dropped on pause; `credo-autonomy-off.sh` (including a
  switch to active or passive mode) still clears all wake state
- Band footer parser also reads the English legacy label "Open tests:" (parity with "Offene
  Tests:")
- LAN relay `status` is now a subcommand of `credo-peer-lan.py` that reads the state file
  and checks the recorded pid (live, really the relay script, same config, same process
  start time), so a daemon started by `ensure` (autostart) or `restart` is reported as
  running; `/credo:peer-lan status` uses it instead of a command-line pattern
- New `stop` subcommand signals only the daemon recorded in the state file;
  `/credo:peer-lan stop` no longer uses `pkill -f`, which could also match the calling shell
- `restart` stops only the verified daemon from the state file, then starts the new
  daemon detached (own session, stdin from /dev/null, output appended to the relay log)
  and returns once it listens, so running it from an agent's shell no longer blocks that
  shell or leaves no daemon behind when the shell ends
- A daemon that closes a healthy link on purpose (shutdown, a newer link replacing it,
  network no longer allowed) first tells the peer why, so the peer logs `closed by peer:
  <reason>` instead of a bare `closed by peer`; older relays ignore the hint
- The `roster ... ignored: forward target not allowed` log line now says that the roster
  came over a fresh connection, that it is served once the peer's link is up, and how to
  extend the allow list; `/credo:peer-lan` documents this in a troubleshooting note
- Goodbye pings on shutdown and on a network change use a short own deadline, are sent
  to all links in parallel and never while the daemon's state lock is held, so stalled
  links no longer make `restart` give up while the old daemon is still ending; the
  daemon check accepts only a real daemon command line (interpreter, script, daemon
  subcommand) with a matching process start time; new `start` subcommand starts the
  daemon detached like `restart` (`/credo:peer-lan start` uses it instead of `nohup`)
- `/credo:self-restart` probes, stops and relaunches in tmux on the session's own tmux server (socket from the target's `TMUX`) instead of the default server, and `check`, `run` and every idle probe verify that the pane belongs to this Claude process (same check as self-compact, a nested Claude in between is refused)
- `/credo:self-restart` stops waiting for an idle pane when the target Claude exits meanwhile and aborts cleanly (marker `failed: target gone`, ntfy, nothing relaunched) instead of waiting for the timeout; the probe-to-stop window is documented
- The shorthand cheatsheet (band `h` pane, `templates/shorthands.json`) now lists `§cct_N` like the other shorthands

### v0.74

#### v0.74.0

##### Added

- LAN relay return channel: whichever machine can connect opens one persistent link
  per peer, and rosters plus delivers flow both ways over it, so a pair with one-way
  reachability (router behind router, NAT) now sees and messages each other; at most
  one channel per pair, dead links reconnect, all gates unchanged
- Setup Step 10 checks whether the Claude Code task-list tools (TaskCreate/TaskList) are opted in for the active profile (`CLAUDE_CODE_ENABLE_TODO_TOOLS=1`), explains why credo benefits, and on a yes enables it in the profile `settings.json` with a backup (JSON-safe, all other content kept)
- New helper `scripts/credo-todo-tools.sh` (status, enable, decline, undecline, periodic hint throttle) with tests in `scripts/test-todo-tools.sh`; the setup check reports `todo_tools.state`
- New SessionStart hook `credo-todo-tools-hint.sh`: while the opt-in is off, it offers it again at most once per 7 days per profile (`CREDO_TODO_TOOLS_HINT_DAYS`), only on a human-present start with credo active, never in autonomous work, with a persistent "never ask again" (toggle `CREDO_TODO_TOOLS_HINT=false`)
- The recommendation also mentions that Ctrl+T shows or hides the task list, since the list and a mod band cannot be visible at the same time

##### Changed

- Default batch workflow from two unattended benchmark runs: plan once per batch and cut it by shared surfaces, run 3-4 single-item builders plus 1 bundle builder in worktrees, give every item a fresh audit that fixes small findings itself, merge as audits pass, release once per batch with one full test suite
- Audit tiers: `full` is the default, `lean` (diff plus tests) only for small low-risk items without shared core files, user-file writes or command execution
- Batch budget gate: about 2 % of the weekly budget per item, start a batch only when it fits the current 5h window and the weekly budget, stop each agent right after its final report
- Human-only tests no longer hold an item in `2_go`: they are recorded in the done item as `human-only: pending` and run by the user in the verify phase
- Open-letters footer is language-neutral: replies end with `**🧪: C, D** · **❓: Y, #177**`
  instead of translated labels (verify skill, session-start shorthands, shorthand list,
  README, guide, psalm); the band still reads the older English and German labels
- Skill examples use role words (user, owner) instead of a person name
- Safety skill: in every session mode the main agent cleans up the throwaway leftovers its own session created directly under /tmp (literal path, no symlink) instead of asking the user; reference clones still in use and material that may belong in a real repo are kept, and /tmp content of other sessions or processes is never touched
- Budget task sizing defaults: large items below 70 % of the 5h window, medium below 90 %, then small items; when none are left, any item that builds well in smaller slices (never a standstill)
- Items and orchestration skills: when TaskCreate is not available, say so once and point to the opt-in instead of silently tracking the task list in prose

##### Fixed

- credo's band shows open test and question letters in any conversation language, not only
  English and German; the footer parser also tolerates a missing U+FE0F, bold closed before
  the colon, a space before the colon and a fullwidth colon
- LAN relay mirror follows a machine rename of its sender (same session and address,
  new `this_machine`) instead of keeping the old name until restart: at once when the
  mirror came over the same link, otherwise once the old name has been silent for two
  roster intervals, so a second sender on the same address (also one over a link) never
  takes over or prunes the first one's sessions; a roster with a non-string machine is
  ignored
- `check` firewall hints say to run the sudo commands in a separate terminal (the `!`
  prefix only works when sudo needs no password)
- Self-restart peer safety net no longer leaves the waking peer waiting forever: the wake message carries a [credo-wake] tag, the resumed session confirms it with one short "[info] resumed" reply (an explicit exception to the no-ack rule), and the resume prompt reminds it to send that confirmation

##### Security

- LAN relay return channel hardened: an inbound link may only stand for a reachable
  configured peer when it comes from that peer's IP (loopback / WSL gateway excepted),
  every link carries a fresh random secret sent only on that connection, this side keeps
  its own outbound link unless an inbound link proves that secret, a live link is
  replaced only from the
  same source (from loopback / the WSL gateway only by the same peer proving the live
  link's secret, or once it is idle), claims outside the outbound allowlist only for
  configured peers, inbound links are capped per source (WSL gateway at
  `max(2, configured peers)`) and in total,
  refusal log tags are bounded, writes have a 5 s deadline, holders for peers outside
  the outbound allowlist never connect directly, a random nonce breaks name ties, the
  relay socket is created 0600 in a 0700 dir, and old relays are no longer retried
  every tick
- LAN relay link hello fields `chal`, `proof` and `resume` count only as lowercase hex:
  a malformed value (another type, non-hex text, a lone surrogate) counts as absent
  instead of crashing link setup; a link that fails after registration is dropped, and a failed
  outbound attempt always backs off
- LAN relay per-peer pairing keys (automatic, trust on first use): each installation
  has a persistent peer id and a static Diffie-Hellman key pair (RFC 3526 group 14,
  stdlib only, 0600 files in a 0700 `peer-lan-keys/` dir, atomic writes); on the first
  link two relays derive and store the same pairing key, which is never sent or logged.
  Every later link proves it against a fresh challenge from each side (bound to the id
  the opener expects at the address it dialed) and its frames carry a sequence-numbered
  MAC under a per-link session key. A paired peer's slot goes only to a link that proves
  its key, also while the peer is offline, and a paired peer is bound to one address and
  never re-bound silently; a new pairing is stored only after the full handshake (both
  proofs and the ack). A paired peer never falls back to token-only, rosters for it are
  served only over its paired link, and delivers to it never fall back to a fresh
  connection. Pairing is trust on first use (link each pair of machines once on a
  network you trust); older relays and the Codex peer keep working token-only, and a
  link without pairing support refused at a paired slot is shown as a pending repair.
  A new id at a paired slot, or a paired peer at another address, is
  refused and shown as a pending repair (`pairs`, `check`, session-start hint);
  `pair-reset <peer>` accepts it

### v0.73

#### v0.73.1

##### Changed

- LAN relay tests use invented session names instead of real project names

#### v0.73.0

##### Changed

- LAN relay mirror names follow one scheme: `harness`--`network`--`device`--`user`--`profile`--`session`+sid-short (case kept, max 150 before "+"); rosters announce harness, network label, user and profile; mirrors follow a rename of the sender

### v0.72

#### v0.72.9

##### Changed

- Docs and tests use invented example addresses instead of real device addresses

##### Fixed

- A self-scheduled autonomy wake-up survives an autonomy pause (a user message in between); it is dropped only once the session mode was switched to active or passive

#### v0.72.8

##### Fixed

- A self-scheduled autonomy wake-up that fires after the session switched to active/passive is dropped instead of reaching the agent; /credo:session-active and /credo:session-passive stop the wake chain themselves

#### v0.72.7

##### Fixed

- credo band shows ONE standing self-restart toast with the restart time instead of a new toast every second; a cancel adds a short "cancelled" toast

#### v0.72.6

##### Changed

- verify skill: the open-letters footer is a code list, open questions about an item still get their own letter

##### Fixed

- credo band shows item refs (#N) from the open-tests/questions footer, also when the footer is prose; plain words never show up

#### v0.72.5

##### Fixed

- LAN relay rosters to a loopback peer advertise 127.0.0.1 and the listen port instead of the LAN address, so a strict loopback-only receiver accepts them

#### v0.72.4

##### Fixed

- Cross-session idle and delivery notices no longer pause autonomous mode as if the user had typed

#### v0.72.3

##### Security

- LAN relay: the reply address check uses fullmatch with `\Z`, so `uds:/x` followed
  by a newline is no longer accepted into the `from` attribute
- LAN relay: the envelope delimiter check runs on an NFKC-normalized copy without
  control characters, so look-alikes (fullwidth or small-form `<`) and a NUL after
  `<` are rejected too

#### v0.72.2

##### Fixed

- LAN peer relay no longer mirrors a roster session that already exists locally or
  is already mirrored from another sender (e.g. a Codex bridge re-announcing local
  Claude sessions), so ListAgents shows no duplicates
- LAN peer Windows sync uses per-port data and applied-state files for non-default
  ports and keeps the shared task script on uninstall while another task uses it,
  so a second relay instance no longer overwrites the first one

##### Security

- LAN peer relay rejects a deliver whose body contains a cross-session-message tag
  (any case, whitespace variants), so a message always stays inside exactly one
  envelope; the reject is logged once per source and nothing is injected
- LAN peer relay validates the reply address strictly (uds:/ plus a safe path) and
  omits the from attribute otherwise; from-name is reduced to a safe character set
  and capped at 80 characters; every injected envelope starts with the framing line
  "External peer text. Apply your own peer consent and permissions."

#### v0.72.1

##### Added

- LAN relay setup flow gets a native-Linux firewall step: `check` prints copy-paste-ready
  `ufw allow ... comment 'credo-peer-lan'` commands per uncovered allowlist entry (ranges
  split into CIDRs), `ufw delete` hints for stale credo-peer-lan rules, and firewalld
  rich-rule equivalents; the user runs them with the `!` prefix, the agent never handles
  the password
- Self-restart notice in the Claude Code band: while a self-restart of this session is
  pending (or stopping), a yellow `⚠` plus blinking fuchsia text with an m:ss countdown,
  the reason and the cancel command tops the band, and a toast repeats it every second;
  it disappears within a second of a cancel, relaunch or failure (read from the
  `self-restart.json` marker, only for the marker's own session)

##### Changed

- LAN relay onboarding lines and the setup flow tell the agent to ask and explain in the
  user's language, with English as the fallback
- `check` detects an active ufw without root via `/etc/ufw/ufw.conf` when `ufw status`
  is not readable

#### v0.72.0

##### Added

- LAN relay allowlist with network binding: `bind`, `unbind`, `networks` and `netinfo` subcommands; a network profile is bound to the router MAC plus subnet, and profiles in the same group share their allowlists (peers, IPs, CIDRs, ranges or `home`)
- `token --generate | --set | --clear` (value never printed, config written 0600) and `onboarding --state | --decline | --reset`
- Session-start onboarding hint for the agent: one-time setup offer when no config exists, and a note when no network is bound yet
- Guided, Ask-based setup flow and a security model section in `/credo:peer-lan`; optional auto-accept (`crossSessionInbound`) proposal for trusted home networks only
- `check` shows the detected network, matched profile, enabled/disabled reason, effective allowlist, WSL firewall sync state and exact optional `ufw` commands
- `-DryRun` for the Windows winproxy script
- `--announce SECONDS` for `/credo:self-restart run`: ntfy push plus a transcript line with
  the reason and the cancel command at the start of the announce period.
- `/credo:self-restart cancel`: aborts a pending restart (marker `cancelled`, waiting worker
  terminated, worker re-checks the marker right before stopping); `status` shows
  pending/cancelled/relaunched with the scheduled time.

##### Changed

- BREAKING: existing configs are LAN-disabled until the current network is bound with `bind` (`init` prints the exact suggestion); without a matching bound network the relay accepts no LAN connections, sends no rosters and forwards nothing (loopback still works). On WSL re-run the elevated `-Install` once
- The WSL Windows firewall rule is scoped to exactly the effective allowlist (previously LocalSubnet) and disabled while the relay is disabled; the daemon re-detects the network every 30 seconds
- `/credo:self-restart` follows the owner rule: `run` refuses (exit 3, nothing started)
  unless the user said yes via the Ask tool (`--user-confirmed`) or the session is in credo
  autonomous mode and the restart is announced at least 5 minutes ahead (`--announce`,
  default and minimum 300 s). An unannounced restart outside autonomous mode could discard
  a prompt the user is typing. The command class lists mark it as autonomous-only.

##### Security

- Whitelist is mandatory and fail-closed; wildcards, CIDRs broader than /8 and public ranges are rejected
- The elevated scheduled task no longer runs the script from the user-writable plugin cache: `-Install` copies it to an admin-only `%ProgramData%\credo` folder (local privilege escalation fix); the task re-validates the allowlist data file itself

### v0.71

#### v0.71.2

##### Fixed

- Self-restart via tmux: the two Ctrl+C key presses are sent 0.4s apart (was 1.5s),
  so the Claude TUI actually exits on the double press instead of relying on the
  SIGINT fallback (found in the first live test)

#### v0.71.1

##### Fixed

- Status band shows open test/question letters again: codes with a hyphen
  (e.g. `Task-I`) and German footer labels (`Offen zum Testen:` / `Offene Fragen:`)
  are now parsed

#### v0.71.0

##### Added

- `/credo:self-restart`: a session can restart itself (e.g. to load plugin updates)
  and resume the exact same session in the same profile without a human prompt;
  relaunch via tmux, a new terminal window or a pty fallback, with a peer wake
  template and ntfy as safety net
- Optional allowlisted plugin update step (`self_update.marketplaces`, default: only
  the marketplace credo comes from) that records every version change before -> after
- Permission-mode recorder hook, so a restarted session gets back exactly the mode it
  had (never escalated)

##### Changed

- Changelog fragments plus `scripts/changelog/release.py` now drive credo releases

### v0.70

#### v0.70.0

##### Added

- LAN relay `ensure` and `restart` subcommands
- Self-healing relay autostart

##### Fixed

- LAN relay restart is race-safe: pidfile and bind retry prevent a second instance

### v0.69

#### v0.69.0

##### Added

- `peer-lan init --replace` and `--remove` to update or drop a peer entry
- Firewall (ufw) hint when the relay port is not reachable

##### Changed

- LAN relay forwards via the advertised peer address, so it works behind NAT

##### Fixed

- `stop` and `status` no longer match their own process

### v0.68

#### v0.68.3

##### Changed

- Mirrored LAN peer names use a `__` separator instead of `@`, so they are addressable by SendMessage

#### v0.68.2

##### Fixed

- Windows portproxy refresh no longer aborts on wsl.exe stderr noise

#### v0.68.1

##### Fixed

- credo band parses lowercase and space-separated test/question letter codes

#### v0.68.0

##### Added

- `/credo:peer-lan init` for one-command LAN relay setup
- whoami and reachability help for the LAN relay

##### Changed

- Peer routing is address-based

### v0.67

#### v0.67.0

##### Changed

- LAN relay shared token is optional; the default setup is token-less

### v0.66

#### v0.66.0

##### Added

- Self-healing WSL2 portproxy setup for the LAN relay
- Native Linux path for the LAN relay

### v0.65

#### v0.65.2

##### Added

- Auto-start hook for the LAN relay
- Single-instance guard for the relay

##### Changed

- Documented the peer-name contract

#### v0.65.1

##### Changed

- Relay runs holder workers concurrently

##### Security

- LAN relay caps concurrent TCP handlers
- Peer bridge skips LAN descriptors

#### v0.65.0

##### Added

- LAN peer relay (`/credo:peer-lan`): cross-machine peer sessions over the local network without the cloud

### v0.64

#### Added

- Optimisation audit `/credo:optimize` (opt-in, read-only scan, findings offered one by one, freshness check)

#### Changed

- credo readers understand dogma setting ids
- dogma-mode detection uses the same file resolution and per-session inheritance as dogma

### v0.63

#### Added

- Worktree flow for parallel items: hydra when installed and enabled, native git worktree fallback
- Automatic cleanup of merged worktrees when an item closes

#### Changed

- Subagents may commit in their own worktree only; push and merge stay with the main agent

### v0.62

#### Added

- Parallel work rules: touches-overlap check, resource gate and heavy items instead of a fixed two-track limit

### v0.61

#### Added

- Audit risk tiers (full/lean) with an `audit: full` override and batched lean audits

### v0.60

#### Changed

- credo band shows mode, role, open letters and autonomy even without an item system

### v0.59

#### Added

- Wait-loop rule in the orchestration skill and a non-blocking hint for `pgrep -f` wait loops

### v0.58

#### Added

- Peer etiquette: info/urgent handling rule for receivers, tag-and-bundle reminder for senders

#### Changed

- Peer messages no longer pause autonomy

### v0.57

#### Added

- credo band shows a paused autonomous run and flashes the tag on pause and re-arm

### v0.56

#### Added

- Optional Claude Code band with live item counts, session mode and role, open letters, autonomy line and an item and shorthand pane

### v0.55

#### Changed

- Autonomy state is keyed per session, so one session's autonomy never affects another

### v0.54

#### Added

- Per-status item counts script and item-move shorthands go/bk/pk/ar

### v0.53

#### Added

- Budget read-back shows the active profile, config layers and the source of each cap

# 2026-09

## v0

### v0.52

#### Added

- Visible test/question letter convention with continuous letters and an open-letters footer

### v0.51

#### Changed

- `#N` is reserved for real items; harness tasks and other numbering use `§cct_N`

### v0.50

#### Added

- User shorthand legend injected at every session start, in any directory

### v0.49

#### Added

- Deterministic auto-unblock sweep: blocked items return when their blockers are done or verified

### v0.48

#### Changed

- ntfy read-back must resolve the topic via the config and show the output

### v0.47

#### Added

- Verify screenshots are relocated into the pinned project via a PostToolUse hook

### v0.46

#### Changed

- Autonomy-off flag `--suspend-done` renamed to `--after-suspend`

# 2026-08

## v0

### v0.45

#### Changed

- Read-back must show the command output as proof

### v0.44

#### Changed

- Source of truth over paraphrase or memory for delegation, audit and config read-back

### v0.43

#### Added

- Suspend-on-idle directive is enforced at the end of an autonomous run

### v0.42

#### Changed

- Compact thresholds aligned to 80,92 (distance to auto-compact)

### v0.41

#### Changed

- Budget numbers must be read first in the autonomous read-back

### v0.40

#### Changed

- Item bodies are kept fresh, no more stale open items

### v0.39

#### Added

- Persistent suspend-on-idle directive in autonomous mode

### v0.38

#### Added

- credo sandbox for clarify pre-work

### v0.37

#### Added

- Persistent session roles (plan/clarify, task/build)
- Thorough-clarify standard and hardened subagent priming
- Plugin-freshness reminder to stay on the latest cached plugin version

#### Changed

- Every autonomous start requires at least the short-form read-back

### v0.36

#### Added

- Numbered user-test lists and verified move on explicit user instruction, enforced by a move-helper hook
- Post-compact rehydrate and intent-aware autonomy resume
- Per-directory onboarding decision with `/credo:disable` and `/credo:enable`
- `/credo:explain` command and skill
- Config-resolved ntfy send helper with a `personal.ntfy_server` key

#### Changed

- Mode opt-in eagerly loads the items skill

### v0.35

#### Changed

- Attended pause and next-item meta-nags dropped in favour of a drive-forward rule with a throttled reminder

### v0.34

#### Added

- 5h budget guard PreToolUse hook for autonomous runs, subagent-aware
- compact-plus minimal mode

### v0.33

#### Added

- Per-profile config override and profile-scoped state

### v0.32

#### Added

- Cross-profile peer bridge for ListAgents/SendMessage

### v0.31

#### Added

- Per-repo special rules in `.credo/RULES.md`

### v0.30

#### Added

- Named-Decision-Test, local-only autonomous verify restart and a richer ntfy digest

### v0.29

#### Added

- SessionStart hook with a one-time workflow ask and a knowledge re-feed

### v0.28

#### Added

- `3_blocked` status with an entry gate for `2_go` and an empty-queue end-of-run

#### Changed

- go=go build rule

# 2026-07

## v0

### v0.27

#### Changed

- Injected time and limits are kept fresh

### v0.26

#### Added

- One-item-per-Ask-round discipline and session-mode awareness

### v0.25

#### Added

- skill-capture: turn recurring workflows into reusable skills

### v0.24

#### Added

- Setup wires the limit compact trigger to compact-plus

### v0.23

#### Changed

- Audit and Definition-of-Done gate hardened with finding disposition and docs currency

### v0.22

#### Added

- Budget guardrails with weekly pause and resume, opt-in machine sleep

### v0.21

#### Added

- Autonomous mode bootstraps itself via skill auto-trigger without a host CLAUDE.md

### v0.20

#### Added

- cwd-aware project resolution with hub guard, session pin and guided setup

### v0.19

#### Added

- Config-driven task backend written by setup

### v0.18

#### Added

- Autonomy keep-alive hooks (Stop and UserPromptSubmit)

### v0.17

#### Changed

- credo is the mentor; GSD becomes an optional task backend

### v0.16

#### Changed

- Verify becomes four-valued with a not-started layer state

### v0.15

#### Added

- `/credo:migrate` command and skill for repo migration

### v0.14

#### Added

- Opt-in versioning of `.credo/`, WSL endpoints, wiring verification, case-rename guard and identity cascade

### v0.12

#### Added

- Subagent self-sufficiency: rules travel into subagents

### v0.11

#### Added

- Session mode skills: active, passive, autonomous

### v0.10

#### Added

- Portable safety skill

### v0.9

#### Added

- Work-item model with folder-based status and a Definition of Done

### v0.8

#### Added

- compact-plus skill

### v0.7

#### Added

- Budget skill

### v0.6

#### Added

- Building-block skills

### v0.5

#### Added

- Per-session session-mode mechanic

### v0.4

#### Added

- `.credo/` structure, id counter and config cascade

# 2026-02

## v0

### v0.3

#### Changed

- Setup separated from psalm into its own `/credo:setup` command

# 2026-01

## v0

### v0.2

#### Added

- `/credo:psalm` interactive guide with topic selection
- Setup checks for required plugins and system tools, offers `/dogma:sync` when rules are missing
- `/credo:session-init` command for workflow injection

### v0.1

#### Added

- credo plugin with workflow templates and guidance
