---
description: credo - Set up Claude Code with recommended workflows and plugins
arguments: none
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - AskUserQuestion
  - Skill
---

# Credo Setup

Set up Claude Code with the preacher's recommended tools, instructions, and project structure. credo is the core; everything else is recommended or optional and slots in around it.

**Goal:** Only ask about things that are NOT yet done. Skip everything already configured.

## Step 1: Run Setup Check

Run the setup check script to gather all information at once:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/check-setup.sh"
```

This outputs structured results for all checks. Parse the output to determine:

- `plugins.dogma` - Is the recommended dogma plugin installed?
- `plugins.gsd` - Is the optional get-shit-done plugin installed?
- `directories.claude` - Are Claude instructions present?
- `files.project_md` - Does PROJECT.md exist? (only relevant if GSD is used)
- `directories.codebase_map` - Is codebase mapped? (only relevant if GSD is used)
- `files.roadmap` - Does ROADMAP.md exist? (only relevant if GSD is used)
- `project.state` - Overall state (needs_setup, needs_mapping, needs_project, needs_roadmap, ready)
- `todo_tools.state` / `todo_tools.declined` - Is the Claude Code task-list tools opt-in on for the active profile (see Step 10)?
- `python.working` / `python.command` / `python.os` / `python.store_stub` / `python.install_hint` - Is a real Python 3 available (python3, python or `py -3`, each started once, so the Windows Store alias stub counts as missing), and how could it be installed (see Step 1b)?
- `tmux.installed` / `tmux.inside` / `tmux.platform` / `tmux.pkg_manager` / `tmux.login_shell` - Is tmux installed, does this session run inside it, and how could it be installed (see Step 11)?
- `peer_trust_guard.quiet` / `peer_trust_guard.env` - Does credo only remind (quiet, default) or ask for confirmation (strict) when a command grants LAN peer trust, and is the env override `CREDO_PEER_TRUST_GUARD_QUIET` set (see Step 12)?

**If project.state = ready:** Run Step 1b (it is silent when Python works), then skip directly to "Setup Complete" section. Ask no other questions.

## Step 1b: Python 3 (Required)

credo's hooks and helper scripts are Python 3 (stdlib only). Without a working Python 3 the
hooks that need it are skipped and each session shows one "credo needs python3" message.

**(a) `python.working = true`** -> nothing to do, skip silently. A native Windows Python
(`python.os = nt`, e.g. python.org's `python` or the `py` launcher) counts as working; the
POSIX-only parts (provenance ledger, cleanup helper, LAN relay) stay off there by design.

**(b) `python.working = false`** -> tell the user in 2-3 lines that python3 is a requirement
of credo, and when `python.store_stub = true` that `python3`/`python` are only the Microsoft
Store alias stub (it prints "Python was not found" and exits). Then show the exact install
command, which is `python.install_hint`:

| Platform | Command |
|----------|---------|
| native Windows (Git Bash) | `winget install Python.Python.3.12`, then turn off the python.exe and python3.exe App Execution Aliases (Settings, Apps, Advanced app settings, App execution aliases) and restart Claude Code |
| `apt` | `sudo apt install python3` |
| `dnf` | `sudo dnf install python3` |
| `pacman` | `sudo pacman -S python` |
| `zypper` | `sudo zypper install python3` |
| macOS | `brew install python` |

Ask via AskUserQuestion (hard rule - never install anything without the user's explicit yes;
never run this step in autonomous mode, report the missing Python instead):

```
credo needs python3, and no working Python 3 was found. credo can install it with:
  <exact command>
Run it now?

- Yes, install Python 3 (Recommended) - runs exactly the command above
- I'll run it myself - show the command only
- No, skip (credo hooks that need Python stay off)
```

- "Yes" -> for a `sudo` command, first check `sudo -n true 2>/dev/null`. If that fails, sudo
  needs a password, which the agent cannot type. Do NOT run it; tell the user to run the
  exact command in their own terminal (or via the `!` prefix in the Claude Code prompt) and
  to say when it is done. Otherwise run exactly the shown command (for winget only the
  `winget install ...` part; the App Execution Aliases are switched off by the user in
  Windows Settings), then verify by running `check-setup.sh` again: `python.working` must
  be `true` (on Windows often only in a new terminal or after a Claude Code restart, because
  a PATH change reaches new processes only). On failure show the error and stop; never try
  another package manager or source on your own.
- "I'll run it myself" -> show the command again, nothing else.
- "No" -> nothing is stored; the per-session message keeps reminding the user.

## Step 2: Initialize the credo Framework (Core)

This is the real first step - credo's own state tree. It is self-contained and needs no other plugin.

Run the init script (idempotent - safe to run again):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-init.sh"
```

This creates the `.credo/` structure (items, process, screenshots, checklists, config, id-counter) and adds the git-exclude lines. `.credo/**` stays local by default. For teams that want items and process versioned in the repo, run it with `CREDO_VERSION_TRACKED=1` instead (per-project `config` and `screenshots/` stay local either way).

### Handling the target guard (fail-safe)

credo-init is fail-safe: it never creates `.credo/` in the wrong place. If the current directory is a launch hub, or is ambiguous (no `.credo/` yet and no explicit target given), the script exits non-zero (code 4) with a message like:

```
credo-init: cwd '<path>' is a hub or has no credo project, and no explicit target was given.
Set CREDO_DIR to the target repo, or pin it with /credo:project <path>, then retry.
```

**If you see this (a non-zero exit), do NOT force a directory.** The user must not have to know about env vars or config keys - guide them with AskUserQuestion:

```
credo could not decide which repo to target from here.

Where should credo set up its project layer (.credo/)?
- This directory - the current working directory IS the repo I want credo in
- Another repo - I will give you the absolute path of the target repo
- This is a launch hub - I start other repos from here; never auto-target it
```

Then act on the answer:

- **This directory:** re-run init pinned to the cwd, which creates `.credo/` here:
  ```bash
  CREDO_DIR="$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.credo" bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-init.sh"
  ```
- **Another repo:** ask for the absolute path, pin it, then re-run init:
  ```bash
  "${CLAUDE_PLUGIN_ROOT}/hooks/session-project-set.sh" "<abs-path>"
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-init.sh"
  ```
  (The pin is layer 2 of the resolver, so plain `credo-init.sh` now finds the target.)
- **This is a launch hub:** mark the cwd as a hub so credo never auto-targets it. Write `hub: true` at the top level of `<cwd>/.credo/config` (create the file if missing) with Read + Edit or Write, then tell the user to pin the real repo with `/credo:project <path>` whenever they work. Do NOT create the full `.credo/` item tree here - a hub is not a work repo.

**Existing repository with prior work?** Instead of the fresh-init path above, run `/credo:migrate` once to onboard the existing codebase into the `.credo/` structure (it inventories current state and seeds items rather than assuming a blank slate).

Once `.credo/` exists here, record this directory as opted-in. Running setup is an explicit act of
setting credo up here, so this FORCES the accepted state, overriding any earlier `/credo:disable`
(declined) for this directory:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-dir-decision.sh" set accepted
```

After this, credo's session modes, item lifecycle, Definition of Done, budget awareness, verify, and safety are ready. Pick a session mode when you start working:

- `/credo:session-active` - intensive live collaboration.
- `/credo:session-passive` - agent carries most work, you answer clarifications.
- `/credo:session-autonomous` - approved GO items worked unattended.

## Step 2b: Per-repo special rules (optional)

credo supports per-repo **special rules** - project-local grants that widen credo's autonomy
for THIS repo (for example "restarting local services is always allowed without asking" in a
debug-only repo). They live in `.credo/RULES.md`, travel with the repo, and are honored every
session and inside subagents (credo `rules` skill).

Offer to capture some now with AskUserQuestion:

```
Do you want to set any per-repo credo rules for this repo? (grants that widen autonomy,
e.g. "always allowed to restart local services without asking")

- Yes, let me name a rule
- No, skip (you can add rules any time by just asking)
```

If yes, invoke the credo `rules` skill (Skill tool) to write the rule verbatim into
`.credo/RULES.md`. If no, continue - rules can be added later at any time.

## Step 2c: Optimisation audit (optional, opt-in)

Only in a git repo. Check whether the per-repo question is due:

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-optimize-state.sh" optin-due
```

Exit 1 (answered `yes` or `no`, or `later` only recently) -> skip this step. Exit 0 (never
answered, or `later` at least `optimize.idle_days` days ago) -> ask with AskUserQuestion
(nothing is scanned before the answer):

```
Optimisation audit wanted for this repo? A read-only scan (conflict hotspots, changelog
fragments, test-stage convention, dogma settings, parallelism readiness); every finding
is offered to you as Implement / Later / Never.

- Yes - run it after this setup; later it is offered again only when you return after a
  longer break (default 7 days idle, config optimize.idle_days)
- Later - not now; asked again on a fresh start after the same number of days
- No - never offered automatically; /credo:optimize stays available any time
```

Record the answer with `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-optimize-state.sh" optin yes`,
`... optin later` or `... optin no`. On Yes, run `/credo:optimize` once the remaining setup steps are done
(before "Setup Complete").

## Step 2d: Model Preset (Recommended)

credo chooses the model and effort for every subagent from a model preset. This is the same question the SessionStart onboarding asks; running setup asks it again even when it was answered before. `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" source preset` tells where the current preset comes from: `global:` or `project:` means a preset is already chosen, so "keep the current one" is the recommended option; an empty result (exit 3, the key is unset) means nothing is chosen yet, so balanced applies and `balanced` is the recommended option.

1. Run `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-preset.sh" describe --all`. It prints the current preset and where it is set, then per preset the main-agent recommendation, model/effort per role (explore, build, review, hard) with the escalation rungs and a rough subagent cost relative to the cheapest preset, generated from the preset definitions. Present that output plus the setup text below to the user, in the user's configured language (German when the user's language is German). Keep the preset names, model ids and aliases, effort values, numbers, YAML keys, command names and the author's experience quotes exactly as written; translate only the surrounding prose. Never retype the preset data by hand.
2. Ask the choice with AskUserQuestion (at most four options): "Keep <current>" in place of the current preset's own option, then the other built-in presets among `quality`, `balanced` (recommended) and `budget`, then `custom` (the user describes it); a custom current preset replaces the least fitting built-in option, the user can still type any preset name. In the same round ask where it applies: `global` (all projects, `~/.claude/credo/config`) or `this project only` (`.credo/config`).
3. This project only, built-in or existing preset: run `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-preset.sh" set <name>` (writes `preset: <name>` into the project config, creating `.credo/` when missing), or `... keep` for "keep the current one" (records `preset_onboarded: kept`, so the onboarding never asks again). Global: write `preset: <name>` into `~/.claude/credo/config` (replace an existing `preset:` line or append it; the shipped template has none). For a custom preset, first confirm the description with the user, then write it under `presets:` in the chosen file (insert it below an existing `presets:` line, or append a `presets:` block). Use the flow or block syntax of the built-in presets (`templates/presets.default.yaml`); never duplicate a top-level key.
4. Verify with `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-preset.sh" show <name>`. Show any warning to the user and fix the entry until the helper reports none. Then `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-preset.sh" active` must print the chosen name.
5. Tell the user that the main-agent prompt reaches the main agent at the next SessionStart or after `/compact`; subagents use the preset right away.

Setup text (present it together with the `describe --all` output as described in step 1):

```text
Model presets
-------------
credo picks the model and effort for every subagent from a preset. Your main
model is your own choice (set it with /model and /effort); each preset only
recommends one. The author picks the models and efforts of each preset based
on benchmark values from slopalytics.com. The overview above shows each
preset's models, efforts, escalation rungs and rough cost; below you find the
author's own experience with each.

quality - state-of-the-art results
   For every project where quality has the highest priority.
   Author's experience: "I rarely use it myself because it is expensive."

balanced - the default
   Recommended for basically every project.
   Author's experience: "My own standard when I run only a few parallel
   sessions (about 1-3)."

budget - save tokens, still good results
   Recommended for simple projects.
   Author's experience: "I use it for many parallel sessions (4 or more),
   otherwise the weekly limit burns too fast."

Every preset has a hard spawn limit (max-allowed): never above
claude-opus-5-6 / medium, in quality never above claude-opus-5-6 / high.
No model is forbidden by default. To ban one, list it in forbidden-models
under default-spawn-limits in your config ("forbidden-action: warn" only notes
it, "block" denies it); an entry covers every version of that model.

Every preset also carries prompts: a universal-prompt for every agent, a
mainagent-prompt for the main agent and a subagent-prompt per role or stage.
Run the preset helper to see them in full.

Custom: describe how you want it, or write your own preset under "presets:"
in the credo config and select it with "preset: <name>". Every stage takes a
model id, an effort (low, medium, high, xhigh, max) and how many attempts it
gets before the next stage takes over; "until-done" means no limit,
"back-to-human" hands the item back to you. Model and effort also take
"any" or a range like "{ from: low, to: high }"; "allowed-pairs" lists exact
combinations; "spawn-limits" sets min-allowed, max-allowed and
forbidden-models per preset.

What else you can do (examples)
-------------------------------
a) Your own instructions for the main agent and for every agent:
   mainagent: {model: claude-opus-5-6, effort: medium, mainagent-prompt: "KISS: simplest working solution, effort counts."}
   universal-prompt: "Answer in short sentences."

b) A quick first check, then a thorough one (subagent-prompt per stage):
   review:
     - {model: claude-sonnet-5-6, effort: low, attempts: 1, subagent-prompt: "Check only the surface and report back fast."}
     - {model: claude-sonnet-5-6, effort: medium, attempts: 2}

c) Escalate only the effort, not the model:
   build:
     - {model: claude-sonnet-5-6, effort: low,   attempts: 2}
     - {model: claude-sonnet-5-6, effort: medium, attempts: 2}
     - back-to-human

d) No attempt limit (until-done; budget caps still stop, repeated
   failure without progress goes back to you):
   hard:
     - {model: claude-opus-5-6, effort: medium, attempts: until-done}

e) A different preset per project: put "preset: budget" into the
   project's .credo/config, keep "preset: balanced" globally.

f) Your own preset with any model, e.g. Sonnet at low for narrow fixes:
   presets:
     my-mix:
       build: {model: claude-sonnet-5-6, effort: low}
       ...
   preset: my-mix

Which preset do you want? [1-3, or describe your own]
```

## Step 2e: Automatic Release (asked once per project)

Asked once per project. Skip this step when
`"${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" source release.auto` prints `project:` (the
project layer already holds an answer). Any other layer (`builtin:`, `global:`, `profile:`)
means this project has not answered yet.

Autonomous (unattended) setup never asks this. It skips the step and keeps the default `release.auto: false`.

Otherwise ask with AskUserQuestion:

```
Release finished changes automatically?
When on, credo releases once no GO item is buildable and changelog fragments exist
(fallback at 15 fragments or after 7 days, whichever comes first), using this
project's own release procedure.

- Yes - writes release.auto: true
- No (default) - writes release.auto: false
```

**Writing the answer.** Write it to the project layer: the `config` file in the `.credo/`
directory that `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" resolve-project` prints
(credo-init created it in Step 2). Read it. If a top-level `release:` block is present, set
its `auto:` line to the answer (add the line inside the block if missing); otherwise append
the block below. Use Read + Edit (or Write), keep every other line intact and never
duplicate a top-level key:

```yaml
release:
  auto: true    # or false
```

Verify that `credo-config.sh source release.auto` now prints `project:` and
`credo-config.sh get release.auto` prints the chosen value.

## Step 3: Install Recommended and Optional Plugins

**Skip if:** `plugins.dogma = true` (and, if the user wants GSD, `plugins.gsd = true`)

credo works on its own. These plugins complement it:

- **dogma** (recommended) - syncs and enforces Claude instructions.
- **get-shit-done** (optional) - a spec-driven planning system, an alternative to credo's own item workflow. Only install it if you prefer up-front project decomposition or already like the GSD flow. See "credo vs Get-Shit-Done" in the marketplace README.

**If dogma is missing (dogma: false):**

Use AskUserQuestion:

```
The preacher recommends dogma to sync and enforce your Claude instructions.

Shall the preacher summon it for you?
- Yes, install dogma (Recommended)
- Also install get-shit-done (optional spec-driven planning, alternative to credo items)
- No, I will gather tools myself
- Proceed without (credo alone still works)
```

**The Faithful Choose: "Yes, install dogma"**

Summon the tool:

```bash
claude plugin install dogma@marcel-bich-claude-marketplace
```

**The Faithful Choose: "Also install get-shit-done"**

Summon both:

```bash
claude plugin install dogma@marcel-bich-claude-marketplace
claude plugin install get-shit-done@marcel-bich-claude-marketplace
```

After installing any plugin, speak:

```
The tools have been summoned.

But they slumber until Claude awakens anew.

Please:
1. Leave this session (Ctrl+C or 'exit')
2. Return: claude

Then seek /credo:setup once more.
```

**Halt here** - the tools must awaken before the journey continues.

**The Faithful Choose: "No, I will gather tools myself"**

Provide the incantations:

```
Gather the tools yourself with these commands:

claude plugin install dogma@marcel-bich-claude-marketplace
# Optional, only if you want the GSD planning workflow:
claude plugin install get-shit-done@marcel-bich-claude-marketplace

Then restart Claude and return to /credo:setup.
```

**Halt here** - await their return.

**The Faithful Choose: "Proceed without"**

```
You proceed with credo alone - that is a complete, self-contained setup.

Note: without dogma, /dogma:* commands will not respond. Without get-shit-done,
/gsd:* commands will not respond and the optional GSD planning path is unavailable.
credo's own workflow (session modes, items, Definition of Done) is unaffected.
```

Continue.

## Step 4: Install Recommended Plugins and MCPs (Recommended)

**Skip if:** `directories.claude = true` (user already ran setup before - recommended plugins were offered then)

**Only ask on first setup** (when `directories.claude = false`):

Ask the user:
```
Would you like to install recommended plugins and MCP servers?

This includes tools for planning, debugging, parallel execution, and more.
You can skip this step if you prefer to set them up manually later.

1. Yes, run /dogma:recommended:setup (Recommended)
2. No, skip for now
```

If user chooses option 1:
```
/dogma:recommended:setup
```

**After installing new plugins:** Restart Claude (Ctrl+C, then `claude`) to load them.

## Step 4b: One Playwright Browser per Session (Recommended)

Without settings all sessions started in the same folder share one Playwright browser profile,
and a profile allows one browser. A session that opened a browser and does nothing with it then
locks out every other one ("Browser is already in use").

Skip this step when the Playwright MCP plugin is not installed, and in autonomous mode. Check
the state first (read-only):

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-playwright.py" status
```

`isolated=off` -> ask via AskUserQuestion:

```
Give every session its own Playwright browser? The profile then lives in memory only, and an
idle browser closes after 10 minutes. Logins are not kept in it.

- Yes, own browser per session (Recommended) - backs up settings.json, then adds two variables to its "env" object
- Not now - leave settings.json unchanged
```

On yes run `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-playwright.py" enable` and show the backup path.
Values the user already set stay as they are. Exit code 2 means nothing was changed.

`login_server=off` -> ask in the same round:

```
Do you sometimes need saved logins in the browser? A second server "playwright-login" keeps one
fixed profile. Only one session at a time can use it. It adds one small process per session.

- No, not needed (Recommended)
- Yes, add playwright-login
```

On yes run `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-playwright.py" login-add`. Both changes apply
after a restart of Claude Code (e.g. `/credo:self-restart`).

## Step 5: Sync Claude Instructions

**Skip if:** `directories.claude = true` (dogma already configured) OR dogma is not installed.

**If directories.claude is false and dogma is installed:**

Use AskUserQuestion:

```
The sacred tools are ready, but the teachings have not yet been received.

Would you like to set up dogma now?
- Yes, run /dogma:sync (Recommended) - Syncs Claude instructions from the official Marcel-Bich dogma repo
- Use custom source - Provide your own repo URL or local path as source
- No, skip for now - I will set it up later with /dogma:sync
```

**If user chooses "Yes":** Run `/dogma:sync` via Skill tool.

**If user chooses "Use custom source":** Ask for the repo URL or local path, then run `/dogma:sync <provided-source>`.

When prompted for DOGMA-PERMISSIONS.md, the preacher's recommended settings:

```markdown
## Git Operations

- [x] May run `git add` autonomously
- [x] May run `git commit` autonomously
- [?] May run `git push` autonomously

## File Operations

- [?] May delete files autonomously (rm, unlink, git clean)
```

Legend: `[x]` = auto, `[?]` = ask, `[ ]` = deny

## Step 6: Choose a Task System (Optional)

credo's item lifecycle (from Step 2) is the recommended default and needs no further setup - just create items as you work.

**Only relevant if the user installed get-shit-done and prefers spec-driven planning.** Pick ONE task system per project (credo items OR GSD phases), never both, to avoid competing sources of truth.

**If the user picks GSD as the task system:** write `task_backend: gsd` into the project `.credo/config` for them (see "Writing the GSD backend" below) so credo's own item features stand down (no `.credo/items/` vs `.planning/` double-bookkeeping). credo's operating layer - session modes, budget, safety, verify, subagent priming - keeps working on top of GSD regardless. Leaving the config untouched (backend `credo`) keeps credo items as the task system, no action needed. The `CREDO_TASK_BACKEND` env var still overrides the config if ever needed.

**Writing the GSD backend.** `.credo/config` already exists (credo-init created it in Step 2). Read it: if a top-level `task_backend:` line is present, update its value to `gsd`; otherwise append a `task_backend: gsd` line at the top level. Use Read + Edit (or Write) to make the change - do not shell out to a config setter. Example resulting line:

```yaml
task_backend: gsd
```

**Skip if:** GSD is not installed, OR `files.project_md = true`, OR `directories.codebase_map = true`, OR the user is happy with credo items.

**For NEW projects (project.is_greenfield = true AND no existing code):**

Use AskUserQuestion:
```
You have get-shit-done installed. For this project, which task system?

- credo items (Recommended) - lightweight, already set up, no further action
- GSD: run /gsd:new-project - up-front spec-driven planning (creates PROJECT.md)
```

If user chooses GSD: Run `/gsd:new-project` via Skill tool, then write `task_backend: gsd` into `.credo/config` (see "Writing the GSD backend" above).

**For EXISTING projects (project.is_greenfield = false):**

Use AskUserQuestion:
```
You have get-shit-done installed and existing code that hasn't been mapped.

- credo items (Recommended) - lightweight, already set up, no further action
- GSD: run /gsd:map-codebase - analyze the codebase for spec-driven planning
```

If user chooses GSD: Run `/gsd:map-codebase` via Skill tool, then write `task_backend: gsd` into `.credo/config` (see "Writing the GSD backend" above).

## Step 7: Create Roadmap (Optional, GSD only)

**Skip if:** GSD is not being used, OR `files.roadmap = true`.

If the user chose the GSD path and has no roadmap yet:

Use AskUserQuestion:
```
Would you like to create a GSD project roadmap?

- Yes, run /gsd:new-milestone - Plan milestones and phases
- No, skip for now
```

If user chooses "Yes": Run `/gsd:new-milestone` via Skill tool.

## Step 8: Autonomy Preferences (Optional)

These two preferences are personal / machine-level, so they belong in the GLOBAL credo
config (all repos inherit them), NOT the project `.credo/config`. Get or create the global
config path, then Read + Edit that file to set the keys directly (same approach as the
`task_backend` write in Step 6 - do NOT shell out to a setter):

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" ensure-global
```

That prints (and creates if missing) the global config path. Only ask each question below if
it was not already chosen - but detect "already chosen" from the GLOBAL config FILE itself
(the ensure-global path), NOT from `credo-config.sh get`:

- Sleep (machine power-down): to decide whether it was already chosen, check the GLOBAL
  config file itself (the ensure-global path) for a top-level `sleep:` block (e.g. grep the
  file for a `sleep:` line). Do NOT use `credo-config.sh get sleep.enabled` for this decision -
  it returns the builtin template default `false` via the config cascade even when the global
  file never set it, so it would wrongly look "already configured" and skip the question on
  first-ever setup. Ask the sleep question UNLESS the global file already contains a `sleep:`
  block.
- ntfy: check the same GLOBAL config file for a non-empty `personal.ntfy_topic:` value, a
  non-empty `personal.ntfy_relay:` value OR `personal.ntfy_optout: true`. Skip the ntfy
  question if ANY is present (a set topic or relay means configured; an opt-out means the user
  already declined). Otherwise ask.

### (a) Machine power-down (sleep)

The power-down command is OS-specific and the right MODE differs by platform, so this is a
platform-aware flow. It writes `sleep.enabled`, `sleep.mode`, and `sleep.command` to the
GLOBAL config (Read + Edit the ensure-global path; append or update the `sleep:` block, same
approach as `task_backend`). Ask only if no `sleep:` block exists (per the detection above).

Step 1 - first AskUserQuestion, may it power down THIS machine at all:

```
May autonomous work power down THIS machine when it finishes or hits the weekly cap?

- No, never power down this machine (Recommended) - required for servers; autonomous runs just end cleanly
- Yes, power it down when autonomous work is done - only for a personal machine
```

- "No" -> write the `sleep:` block with `enabled: false` (leave `mode` and `command` empty).
  Done - skip the rest of part (a).
- "Yes" -> continue to Step 2.

Step 2 - detect the platform:

- WSL: `grep -qiE "microsoft|wsl" /proc/version` succeeds.
- else read `uname -s`: `Linux` -> native Linux, `Darwin` -> macOS, `MINGW*`, `MSYS*` or
  `CYGWIN*` -> native Windows (Git Bash; the same detection as `tmux.platform = windows` in
  the check-setup output).

Step 3 - check power-state availability before offering modes:

- native Linux:
  - `grep -qw disk /sys/power/state` -> hibernate (suspend-to-disk) is available.
  - `grep -qw mem /sys/power/state` -> suspend (suspend-to-RAM) is available.
  If `disk` is absent, do NOT offer hibernate (it is unavailable, typically because swap is
  smaller than RAM) - steer to suspend and say why.
- native Windows: `MSYS_NO_PATHCONV=1 powercfg.exe /a` lists the available sleep states
  (first block) and the unavailable ones (second block, localized text, e.g. "Hibernate" /
  "Ruhezustand", "Standby (S3)"). Offer hibernate only when it is in the available block;
  enabling it (`powercfg /hibernate on`, admin) is the user's call - never run it yourself.
  `MSYS_NO_PATHCONV=1` is required in Git Bash: without it MSYS turns a `/a` or `/h`
  argument into a drive path (`A:/`, `H:/`) and the Windows tool rejects it.

Step 4 - second AskUserQuestion, which mode, with a PLATFORM-SPECIFIC recommendation and the
concrete command shown. Per-platform command table:

- WSL: recommended Hibernate (`shutdown.exe /h`); alternative StandBy
  (`rundll32.exe powrprof.dll,SetSuspendState 0,1,0`).
- native Linux: recommended StandBy (`systemctl suspend`); alternative Ruhezustand / hibernate
  (`systemctl hibernate`) - offer the hibernate alternative ONLY if `/sys/power/state` had
  `disk`.
- macOS: StandBy (`pmset sleepnow`) - single reasonable option.
- native Windows (Git Bash): recommended Hibernate (`MSYS_NO_PATHCONV=1 shutdown.exe /h`) -
  offer it ONLY if `powercfg /a` listed hibernate as available; alternative StandBy
  (`rundll32.exe powrprof.dll,SetSuspendState 0,1,0`). Keep the `MSYS_NO_PATHCONV=1` prefix
  in the stored `sleep.command`: the command runs through Git Bash, where a bare
  `shutdown.exe /h` becomes `shutdown.exe H:/` and fails.

Present it like this, adapted to the detected platform (drop the hibernate row where it is
unavailable, and mark the Recommended one per platform):

```
Which power-down mode? (detected platform: <WSL|Linux|macOS|Windows>)

- StandBy (suspend) - <command> (Recommended on Linux) - low power, reliable, fast resume
- Ruhezustand (hibernate) - <command> (Recommended on WSL and Windows) - writes RAM to disk, zero power
```

The shown command is a PROPOSAL the user can accept or override with their own command string
(some machines differ). If the user gives a custom command, take it verbatim.

Step 5 - write to the GLOBAL config: `sleep.enabled: true`, `sleep.mode: suspend` or
`hibernate` (matching the chosen mode), and `sleep.command:` set to the chosen or custom
command. Read + Edit the YAML directly (append or update the `sleep:` block).

### (b) ntfy push notifications

First a read-only relay probe (it only opens and closes a TCP connection to the default
loopback relay port and sends nothing; never install or start a relay yourself):

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/credo_ntfy_relay.py" probe
```

Exit 0 (`listening http://127.0.0.1:8765/send`) means a local service answers there. Only
then add the relay option below (shown first, marked Recommended); otherwise leave it out.
A user with a relay on another loopback port may name its URL in the "Other" answer.

Use AskUserQuestion:

```
credo can send push notifications (via ntfy) so you get called back to the PC during autonomous work. Set it up?

- Use the local relay at http://127.0.0.1:8765/send (Recommended) - a local service that owns the topic; agents never send to ntfy.sh directly   [only when the probe found a listener]
- Yes, I have an ntfy topic - I will paste my topic string
- No, skip notifications - autonomous work runs without push (silent)
```

- "Relay" -> write the URL to `personal.ntfy_relay` in the GLOBAL config AND set
  `personal.ntfy_optout: false` (Read + Edit). Validate a user-given URL first with
  `credo_ntfy_relay.py validate <url>` (only `http://` on `127.0.0.1`, `localhost` or `[::1]`
  is accepted; on exit 2 show the reason and ask again). The relay contract (JSON `title`,
  `body`, `priority`, `tags`; 2xx = sent; the topic is never sent) is documented in
  `scripts/credo_ntfy_relay.py`. While a relay is set it is the only send path (a failed
  relay push is reported, never sent directly instead). Do NOT send a test push without the
  user's yes.
- "Yes" -> ask for the topic string, then write it to `personal.ntfy_topic` in the GLOBAL
  config AND set `personal.ntfy_optout: false` (Read + Edit both values).
- "No" -> leave `personal.ntfy_topic` empty and set `personal.ntfy_optout: true` in the GLOBAL
  config (this explicit opt-out marker is what stops setup re-asking on every future run -
  symmetric with the `sleep:` block). Note in the setup output that autonomous work will then
  run without push notifications (silent) - this is fine and purely informational.

ntfy is decided HERE at setup only. `personal.ntfy_optout` governs ONLY whether setup re-asks;
it adds NO runtime prompt. At autonomous RUNTIME credo does NOT ask about ntfy: if a topic is
set (or a relay) it is used, if both are empty it is silently skipped. Do not imply a runtime prompt.

## Step 9: Compact Trigger Wiring (Optional)

This step offers to wire the `limit` plugin's auto-compact trigger to credo's
`compact-plus` skill, so the user does not have to hand-edit it. The `limit` plugin's
inject hook runs whatever skill is named in the env var `CLAUDE_MB_LIMIT_COMPACT_SKILL`
(it ships no default). credo wants that pointed at `credo:compact-plus`. This writes an
ENV VAR to `~/.claude/settings.json` (the host settings file where that var lives, under
the top-level `env` object) - it does NOT touch `~/.claude/CLAUDE.md`. This is analogous
to Step 8 writing sleep/ntfy to the global credo config.

### Relevance gate (skip silently if limit is not used)

This step is only relevant if the `limit` plugin is installed or active. Detect this
best-effort; if limit cannot be confirmed, SKIP this step silently (do not ask - failing
toward NOT nagging is the correct behavior). Any ONE of these is a sufficient signal that
limit is present:

- The limit plugin is installed: `grep -q '"limit@marcel-bich-claude-marketplace"' "$HOME/.claude/plugins/installed_plugins.json"` succeeds (same installed-plugins file the setup check reads for dogma/gsd).
- A limit cache exists: `ls /tmp/claude-mb-limit-cache_*.json` matches at least one file.
- A `[limit] ...` inject line has appeared in this session's context.

If none of these hold, limit is not in use here - skip Step 9 entirely and continue to
"Setup Complete".

### Inspect the current value

Read `env.CLAUDE_MB_LIMIT_COMPACT_SKILL` from `~/.claude/settings.json` (the file may not
exist yet, and the `env` object may be absent - treat both as "unset"):

```bash
SETTINGS="$HOME/.claude/settings.json"
CUR="$( [ -f "$SETTINGS" ] && jq -r '.env.CLAUDE_MB_LIMIT_COMPACT_SKILL // ""' "$SETTINGS" 2>/dev/null || echo "" )"
echo "current: [$CUR]"
```

The target value is exactly `credo:compact-plus` with NO leading slash (credo skills are
referenced without a leading slash). Also read the optional thresholds var, which is
handled INDEPENDENTLY of the skill value:

```bash
CURTH="$( [ -f "$SETTINGS" ] && jq -r '.env.CLAUDE_MB_LIMIT_INJECT_THRESHOLDS // ""' "$SETTINGS" 2>/dev/null || echo "" )"
```

Classify the skill value in `$CUR`:

- **Already correct:** `$CUR` is exactly `credo:compact-plus`.
- **Needs fixing:** any of these cases ->
  - unset or empty
  - a leading-slash form (e.g. `/credo:compact-plus` or `/compact-plus`)
  - a stale/nonexistent target: the old personal `compact-plus` / `/compact-plus`
    slash-command name, or a `credo:<name>` whose skill does not exist. Verify a
    `credo:<name>` target by checking that `"${CLAUDE_PLUGIN_ROOT}/skills/<name>/SKILL.md"`
    exists; for `credo:compact-plus` that file is present, so it counts as valid.

The thresholds var (`CLAUDE_MB_LIMIT_INJECT_THRESHOLDS`) is decoupled from the skill state:
an unset thresholds var is worth offering even when the skill value is already correct,
because setup is a deliberate, user-initiated moment, not a runtime nag.

### Offer via AskUserQuestion (permission-per-change)

Pick the flow from the state above:

**Skill needs fixing** - offer the skill, and fold in the thresholds within the same
question when `$CURTH` is empty:

```
The limit plugin is installed, but its auto-compact trigger is not wired to credo's
compact-plus in the expected form. credo can set
env.CLAUDE_MB_LIMIT_COMPACT_SKILL = "credo:compact-plus" in
~/.claude/settings.json so compact-plus runs automatically at the context-fill thresholds.

- Yes, wire compact-plus (Recommended) - sets CLAUDE_MB_LIMIT_COMPACT_SKILL to credo:compact-plus; also sets CLAUDE_MB_LIMIT_INJECT_THRESHOLDS to 80,92 if unset
- Set the skill only - just CLAUDE_MB_LIMIT_COMPACT_SKILL, leave thresholds untouched
- No, leave settings.json unchanged - I will set it myself (or I do not use auto-compact)
```

**Skill already correct** - do NOT skip the step. If `$CURTH` is empty, offer the
thresholds on their own:

```
The limit auto-compact trigger already points at credo:compact-plus, but the fire
thresholds (CLAUDE_MB_LIMIT_INJECT_THRESHOLDS) are unset. credo can set them to 80,92
in ~/.claude/settings.json.

- Yes, set thresholds to 80,92 (Recommended)
- No, leave settings.json unchanged - I will set them myself
```

If the skill value is already correct AND `$CURTH` is already set, do nothing and do NOT
ask (fully idempotent). No decline-marker is stored: setup is rare and user-initiated, so
re-offering at a later explicit setup run is acceptable, unlike a runtime nag.

No coercion: if the user declines, leave `~/.claude/settings.json` unchanged.

### Write it safely with jq (on acceptance)

Write JSON with `jq`, never by hand-editing, so the rest of `settings.json` is preserved.
Create the file as `{}` first if it is missing, and create the `env` object if absent.
Use a temp file then move it into place. The value has NO leading slash.

Run the skill-write only when the user accepted setting the skill (the "needs fixing"
flow):

```bash
SETTINGS="$HOME/.claude/settings.json"
mkdir -p "$(dirname "$SETTINGS")"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"

TMP="$(mktemp "$(dirname "$SETTINGS")/.settings.XXXXXX")"
jq --arg skill "credo:compact-plus" \
   '.env = (.env // {}) | .env.CLAUDE_MB_LIMIT_COMPACT_SKILL = $skill' \
   "$SETTINGS" > "$TMP" && mv "$TMP" "$SETTINGS"
```

Run the thresholds-write whenever the user accepted the thresholds (in EITHER flow), and
only when `$CURTH` was empty, so an existing custom value is never overwritten:

```bash
TMP="$(mktemp "$(dirname "$SETTINGS")/.settings.XXXXXX")"
jq --arg th "80,92" \
   '.env = (.env // {})
    | (if ((.env.CLAUDE_MB_LIMIT_INJECT_THRESHOLDS // "") == "")
       then .env.CLAUDE_MB_LIMIT_INJECT_THRESHOLDS = $th else . end)' \
   "$SETTINGS" > "$TMP" && mv "$TMP" "$SETTINGS"
```

This is the same env var credo's README and compact-plus docs describe for the manual
setup, now offered automatically. It is idempotent: once the value is `credo:compact-plus`,
a later run does nothing and does not ask.

## Step 10: Claude Code Task-List Tools (Recommended)

Newer Claude Code versions offer the task-list tools (`TaskCreate` / `TaskGet` /
`TaskUpdate` / `TaskList`) by default only on older models. On newer models they are
missing unless the env var `CLAUDE_CODE_ENABLE_TODO_TOOLS` is `1` (Claude Code >= 2.1.233,
see https://code.claude.com/docs/en/tools-reference#task-tool-availability). credo uses
that list as its ephemeral coordination layer (the items skill section "Harness task-list
vs .credo items": `[GO]` / `[HOLD]` / `[REMINDER]` entries and `§cct_N` refs, plus
orchestration), and subagents only get the tools when the parent session has them.

Inspect it with the helper (it checks the process environment and the `env` object of the
ACTIVE profile settings file `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json`; it never
writes anything for `status`):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-todo-tools.sh" status
```

It prints key=value lines. `state=on` means opted in: the process environment (the running
session, when called from inside Claude Code) has the variable as `1`, OR the settings file
sets it to the string `"1"` (a JSON number `1` does not count). `in_process` / `in_settings`
show each side, and `restart_needed=yes` (with a `summary` such as
`on (settings), session: off -> restart needed`) means it is enabled in settings.json but
not yet active in this session.

- `state=on` -> do NOT ask. If `restart_needed=yes`, tell the user once that a restart of
  Claude Code (e.g. `/credo:self-restart`) may be needed for the tools to appear.
- `state=off` -> ask via AskUserQuestion (also when `declined=yes`: setup is a deliberate,
  user-initiated moment; the decline only silences the periodic session-start hint).
  Never in autonomous mode - there, skip this step silently.

```
credo works best with Claude Code's task-list tools (TaskCreate/TaskList). On newer models
they are only offered when CLAUDE_CODE_ENABLE_TODO_TOOLS=1 is set. credo uses that list for
[GO]/[HOLD]/[REMINDER] coordination entries and §cct_N refs, and subagents only get the
tools when the parent session has them. Tip: Ctrl+T shows or hides the task list. The
list and a mod band (such as the credo band) cannot be shown at the same time, so keep the
list hidden and press Ctrl+T only when you want a quick look. Enable it in <settings path from status>?

- Yes, enable (Recommended) - backs up settings.json, then adds the variable to its "env" object; everything else stays as it is
- Not now - leave settings.json unchanged (credo reminds you at most once a week)
- No, never ask again - leave settings.json unchanged and silence the periodic reminder
```

- "Yes" -> run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-todo-tools.sh" enable` and show
  the user the printed backup path. The edit is JSON-safe (python, key order and all other
  content kept, a symlinked settings.json is edited at its target); exit code 2 means the
  file is not valid JSON, its `env` is not an object, or the backup / write failed (e.g. a
  read-only profile directory) - then settings.json was not changed, tell the user and let
  them fix it by hand. The file is rewritten with 2-space indentation, so its formatting
  may change; the backup keeps the original bytes. If `declined=yes` was set, also run
  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-todo-tools.sh" undecline`.
  A restart of Claude Code (e.g. `/credo:self-restart`) may be needed for the tools to
  appear; tell the user so. (They have been seen to appear live, but that is not
  guaranteed - `status` shows `restart_needed=yes` while the session lacks them.)
  Also tell them: Ctrl+T toggles the task list; it and a mod band cannot be visible at
  once, so a common setup is list hidden, Ctrl+T for a quick look.
- "Not now" -> do nothing.
- "No, never ask again" -> run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-todo-tools.sh" decline`.

Never change settings.json without a Yes. The periodic re-check is the SessionStart hook
`credo-todo-tools-hint.sh`: while the opt-in is off and not declined, it offers it again
at most once per `CREDO_TODO_TOOLS_HINT_DAYS` (default 7) days per profile, only on a
human-present start of a session where credo is active, never in autonomous work
(toggle: `CREDO_TODO_TOOLS_HINT=false`). At a fresh start the session mode is often not
written yet when the hook runs, so the hook cannot always tell an unattended start; the
injected text therefore opens with the rule never to ask in autonomous / unattended mode.
It also stays silent (without using up its weekly slot) when the optimisation hook asks
its own opt-in or welcome-back question at the same start, so a start carries at most one
credo opt-in question.

## Step 11: Run Claude Code Inside tmux (Strongly Recommended)

Several credo features type into the session's OWN terminal pane, and only tmux gives them
a pane they can safely inspect and type into:

- `/credo:self-compact` (the real `/compact` after compact-plus) - tmux only.
- `/credo:self-reload` (`/reload-plugins` + `/reload-skills` typed into the own pane) - tmux only.
- `/credo:call` (`/voice call` / `/voice hangup` typed into the own pane on the owner's order) - tmux only.
- `/credo:self-restart` - works without tmux (new Windows Terminal tab / terminal window),
  but only inside tmux it waits until the pane is idle with an empty input field (so a
  prompt being typed is never lost) and relaunches in the SAME pane.

Never run this step in autonomous mode (setup is user-initiated anyway). Use the `tmux.*`
lines from Step 1:

**(a) `tmux.installed = true` and `tmux.inside = true`** -> nothing to do, skip silently.

**(b) `tmux.installed = true`, `tmux.inside = false`** -> tell the user in 2-3 lines why
tmux matters (the list above) and that this session itself is not inside tmux, so those
features are unavailable until Claude Code is started inside tmux. Then offer the launcher
in (d).

**(c) `tmux.installed = false`** -> explain the benefit in 2-3 lines, then pick the install
command for `tmux.pkg_manager`:

| `pkg_manager` | Command |
|---|---|
| `apt` | `sudo apt update && sudo apt install -y tmux` |
| `dnf` | `sudo dnf install -y tmux` |
| `pacman` | `sudo pacman -S --needed --noconfirm tmux` |
| `zypper` | `sudo zypper --non-interactive install tmux` |
| `brew` | `brew install tmux` |
| `none` | no known package manager: point to https://github.com/tmux/tmux/wiki/Installing and stop here |

`tmux.platform = windows` (native Windows, Git Bash / MSYS / Cygwin) means tmux does not run
natively. Recommend running Claude Code inside WSL (`wsl --install` in an admin PowerShell,
then install Claude Code and tmux inside the Linux distro) and stop - do not run anything.
`tmux.platform = wsl` is fine, because tmux runs inside WSL like on any Linux and a Windows
Terminal tab is simply the window around it.

Show the exact command, then ask via AskUserQuestion (hard rule - never install anything
without the user's explicit yes):

```
tmux is not installed. credo can install it with:
  <exact command>
Run it now?

- Yes, install tmux (Recommended) - runs exactly the command above
- I'll run it myself - show the command only
- No, skip tmux
```

- "Yes" -> for a `sudo` command, first check `sudo -n true 2>/dev/null`. If that fails, sudo
  needs a password, which the agent cannot type. Do NOT run it; tell the user to run the
  exact command in their own terminal (or via the `!` prefix in the Claude Code prompt)
  and to say when it is done. Otherwise run exactly the shown command, then verify with
  `tmux -V`. On failure show the error and stop; never try another package manager or
  source on your own.
- "I'll run it myself" -> show the command again, nothing else.
- "No" -> persist the decline (below), then skip the rest of this step.

**(d) Launcher (optional, after tmux is available and `tmux.inside = false`)** - a shell
function that always starts Claude Code inside a named tmux session (`tmux new-session -A`
attaches to the session when it already exists, so a closed terminal can be re-attached).
`tmux.login_shell` is only `$SHELL`, which may differ from the shell the user really works
in, so let them confirm the shell. Show the exact lines first, then ask via
AskUserQuestion:

```
Start Claude Code inside tmux automatically? This adds a function "ctmux" to <rc file>:
  <exact lines for the chosen shell>
Usage: ctmux (session "claude") or ctmux <name> for a second session.

- Yes, add it for bash (~/.bashrc)
- Yes, add it for zsh (~/.zshrc)
- Yes, add it for fish (~/.config/fish/functions/ctmux.fish)
- No, I start tmux myself
```

Put the detected `tmux.login_shell` option first. The exact lines:

bash / zsh (appended to `~/.bashrc` / `~/.zshrc`):

```bash
# credo: start Claude Code inside tmux (attach if the session exists)
ctmux() { if [ -n "$TMUX" ]; then claude; else tmux new-session -A -s "${1:-claude}" claude; fi; }
```

fish (new file `~/.config/fish/functions/ctmux.fish`):

```fish
# credo: start Claude Code inside tmux (attach if the session exists)
function ctmux
    if set -q TMUX
        claude
    else if set -q argv[1]
        tmux new-session -A -s $argv[1] claude
    else
        tmux new-session -A -s claude claude
    end
end
```

- On a Yes, first check that the target does not already define `ctmux`
  (`grep -n 'ctmux' <rc file>`, or the fish file exists). If it does, show it and do not
  write. Otherwise append the lines (bash/zsh: `printf` with `>>`, never overwrite the rc
  file; fish: create the functions file, `mkdir -p ~/.config/fish/functions` first) and
  show the user what was written. Tell them it takes effect in a new shell (or after
  `source <rc file>`), and that this current session stays outside tmux until they quit
  and start it again with `ctmux` (they can resume it with `claude --resume`).
- "No, I start tmux myself" -> nothing is written to any rc file; persist the decline
  (below).

Never write to any shell rc file without that explicit Yes.

**(e) Persist a decline.** After "No, skip tmux" or "No, I start tmux myself", record it so
the SessionStart tmux hint stays silent from now on. Find the config file with
`bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" paths` - the `profile:` file when a
non-default Claude Code profile is active (it is listed there), else the `global:` file. Add
or set this top-level key with Read + Edit (create the block if it is missing, change only
this key, keep everything else):

```yaml
tmux:
  hint: false
```

Then confirm in one line that the hint is off and how to turn it back on (set `hint: true`
again, or run this step again). `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" get
tmux.hint` must now print `false`.

## Step 12: Peer Trust Confirmation (Optional)

Only relevant when the user uses LAN peers (`/credo:peer-lan`); otherwise mention it in one
line at most. Never run this step in autonomous mode. Use the `peer_trust_guard.*` lines
from Step 1.

Explain in 2-3 lines: a trusted LAN peer's tasks count like the user's own, and only the
user may grant that trust (`credo-peer-lan.py trust add`). credo recognizes such a grant
(and any write to the trust file `peer-lan-trust.json`). By default (`quiet: true`) it only
adds a non-blocking reminder and does NOT ask for confirmation, because a hook confirmation
overrides the user's allow rules and bypass mode and would block unattended (autonomous)
runs with peers. Users who want to confirm every grant themselves can switch on strict
mode. Then ask via AskUserQuestion:

```
Confirm every peer trust grant yourself (strict mode)?

- No, keep the default (Recommended) - only a reminder, autonomous runs are never blocked
- Yes, ask me for confirmation on every trust grant
```

- "No" -> nothing is written.
- "Yes" -> find the config file with `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh"
  paths` (the `profile:` file when a non-default Claude Code profile is active, else the
  `global:` file) and add or set this key with Read + Edit (create the block if missing,
  change only this key, keep everything else):

  ```yaml
  peer:
    trust_guard:
      quiet: false
  ```

  `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" get peer.trust_guard.quiet` must
  now print `false`. Tell the user how to switch back (`quiet: true`, or run this step
  again).

When `peer_trust_guard.env` is not `unset`, tell the user that the env variable
`CREDO_PEER_TRUST_GUARD_QUIET` overrides the config key in that shell. The key is read
only from the global and profile layers (a repo's `.credo/config` cannot change it), and
reading the config needs `python3`: without python3 the strict config is not read, only
`CREDO_PEER_TRUST_GUARD_QUIET=false` in the environment selects strict mode.

## Step 12b: Periodic Reminder (Recommended)

Never run this step in autonomous mode (the default stays on, so there is nothing to ask).
Run it only while no layer has answered yet. `credo-config.sh source reminder.enabled` prints
`builtin:` when no layer sets the switch; any other layer name (`global:`, `profile:` or
`project:`) means the question was answered before, so skip the step silently.

```
bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" source reminder.enabled
```

Explain in 2-3 lines. The periodic reminder is on by default: in tmux, a quality prompt is
typed into the session's own pane every 20 real user turns (active and passive mode, and
autonomous mode while the keep-alive is paused) or every 60 minutes (autonomous mode). Each reminder is one full turn for Claude (it re-reads the rules,
the open items, the logs and the handoff), so it costs tokens; an unattended autonomous run can
send up to 24 per day per session. Then ask via AskUserQuestion:

```
Keep the periodic reminder (on, every 20 turns and every 60 minutes in autonomous mode)?

- Keep the defaults (Recommended) - on, each reminder costs one full turn
- Change the intervals - I will ask for the new values
- Off - no periodic reminder (it can be switched on again at any time)
```

- "Keep the defaults" -> write `enabled: true` as described below. The question is answered.
- "Change the intervals" -> ask once more via AskUserQuestion:

  ```
  Which intervals? Turns for active and passive mode, minutes for autonomous mode (0 switches that trigger off).

  - Less often - 20 turns, 120 minutes
  - More often - 5 turns, 30 minutes
  - Other - type the values as "turns, minutes", for example "15, 90"
  ```

  Then write `enabled: true` and the three keys below with the chosen numbers.
- "Off" -> write `enabled: false` as described below.

**Writing the keys.** Find the file with `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" paths` (the
`profile:` file when a non-default Claude Code profile is active, else the `global:` file; run
`ensure-global` first when the global file does not exist yet). With Read + Edit, set only these
keys under the top-level `reminder:` block (create the block if it is missing, keep every other
key such as `text`):

```yaml
reminder:
  enabled: true                # false for "Off"
  active: {turns: 20}          # the chosen turns, only for "Change the intervals"
  passive: {turns: 20}
  autonomous: {minutes: 120}   # the chosen minutes
```

Verify: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" get reminder.enabled` prints `true`
or `false`. After "Change the intervals", `get reminder.active.turns` and
`get reminder.autonomous.minutes` print the chosen values. Tell the user in one line which keys
to edit later, and that `enabled: false` switches the reminder off at any time.

## Step 12c: Elevated Sender Helper for Windows Sessions (WSL only)

Only on WSL with Windows interop: skip silently unless `grep -qiE "microsoft|wsl"
/proc/version` succeeds and `command -v powershell.exe` finds it. Never run this step in
autonomous mode or any unattended run: it opens a UAC prompt that only the user at the
screen can confirm.

Background (2 lines for the user): the WSL <-> Windows peer bridge cannot write into a
Windows Claude Code session that runs as administrator unless a small elevated helper is
installed once (scheduled task, started on demand, exits when idle; details in
`/credo:peer-lan`, Windows sessions).

Check (the same offer line `/credo:peer-lan` and the peer check show; `--always` asks
even before an elevated session was seen):

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/credo-win-bridge.py" elevsend-offer --always
```

- No output -> the helper is installed and current (or this is not WSL): say nothing more.
- An offer line (`credo: WSL -> elevated Windows sessions ... need the elevated sender
  helper (not installed | outdated ...)`) -> ask via AskUserQuestion:

```
Install the elevated sender helper so WSL sessions can message Windows sessions that run as administrator?

- Yes, install it now (Recommended if you run Claude Code as administrator on Windows) - one UAC prompt, confirm it on screen
- No, skip - messages to elevated Windows sessions keep failing with an install hint
```

- "Yes" -> run it yourself (the user only confirms the UAC prompt; tell them a prompt is
  about to open):

  ```bash
  python3 "${CLAUDE_PLUGIN_ROOT}/scripts/credo-win-bridge.py" elevsend-install
  ```

  It prints `-Install OK: ...` on success or `-Install FAILED: <reason>` (for example a
  declined prompt). Run `status` again and report the `elevated sender helper:` line.
- "No" -> nothing is changed. Mention that `/credo:peer-lan win-bridge install-elevated`
  installs it later and `elevsend-uninstall` removes it.

## Step 12d: Keep the LAN Relay and Bridge Running After Logout (linger, optional)

Only relevant on Linux (also WSL with systemd) when the LAN relay or the WSL bridge run as
systemd user services. Never run this step in autonomous mode. The agent never runs
`loginctl enable-linger` itself: it changes system state, so only the owner runs it.

Check (read only; prints nothing when it does not apply - no loginctl, no systemd, no
credo unit running, or any error):

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/credo-peer-lan.py" linger
```

- No output, or `linger: yes ...` -> say nothing more.
- `linger: no for <user> ...` -> explain in 2 lines: the relay/bridge are systemd user
  services and stop at the user's last logout; with linger they keep running. Show the
  printed risk note (services keep running after logout, the relay stays reachable on its
  port while nobody is logged in, so the shared token and the allow-list matter more; when
  it says no shared token is set, mention `/credo:peer-lan` Token). Then ask via
  AskUserQuestion:

```
Keep the credo relay/bridge running after you log out (enable linger)?

- No, keep the default - the relay stops at logout and starts with the next session
- Yes - I run the printed `loginctl enable-linger <user>` myself in my terminal
```

- "Yes" -> give the exact command from the output and ask the user to run it in their own
  terminal (on some systems it needs sudo / polkit); afterwards `credo-peer-lan.py linger`
  prints `linger: yes`. Undo: `loginctl disable-linger <user>`.
- "No" -> nothing is changed. The one-time SessionStart hint (`credo-linger-hint.sh`) does
  not repeat it in this profile once it was shown.

## Step 12e: Remote Agent Bridge (optional)

Lets a cloud agent (for example a ChatGPT agent with a custom plugin) talk to this
machine's Claude Code sessions like any other credo peer: six tools only (list sessions,
send a message, wait for replies, rename the chat, link its two connectors; every remote chat has its own name and
reply queue), OAuth with a pairing code, mTLS against OpenAI's
connector certificate, reached through Tailscale Funnel. Never run this step in autonomous
mode. Skip it silently when it is already on:

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scripts/credo-remote-bridge.py" status
```

`enabled: yes` -> say nothing. Otherwise ask via AskUserQuestion:

```
Connect a cloud agent (e.g. ChatGPT) to your Claude Code sessions?

- No (default) - nothing is set up; /credo:peer-remote can do it later
- Yes - set up the remote bridge now (needs Tailscale with Funnel)
```

- "Yes" -> run `/credo:peer-remote setup` (it walks through everything, in the user's
  language, and asks once for the agent's name, kind and aliases - default name `dot` -
  which go into the global credo config as `remote.bridge.agents`).
- "No" -> nothing is changed.

## Setup Complete

Before the message below: if Step 2c was skipped because `project.state` was `ready` and
the optimisation-audit question is due (`credo-optimize-state.sh optin-due` exits 0, in
a git repo), ask Step 2c now. If the user said Yes in Step 2c, run
`/credo:optimize` now. Likewise, if Step 2e was skipped because `project.state` was `ready`
and `credo-config.sh source release.auto` does not print `project:`, ask Step 2e now (not in
autonomous setup). Likewise, if Step 10 was skipped because `project.state` was
`ready` and `todo_tools.state` is `off`, run Step 10 now. Likewise, if Step 11 was skipped
because `project.state` was `ready` and `tmux.installed` or `tmux.inside` is `false`, run
Step 11 now. Likewise, if Step 12b was skipped because `project.state` was `ready` and
`credo-config.sh source reminder.enabled` prints `builtin:`, run Step 12b now (not in
autonomous setup). Likewise, run Step 12c now on WSL when it was skipped
because `project.state` was `ready` (not in autonomous setup).

**If all steps were skipped (project.state was ready):**

```
Setup already complete! Your project is fully configured.

Proceeding to workflow guides...
```

**If some steps were executed:**

```
Setup complete!

Your project now has:
- The credo framework initialized (.credo/ ready)
- Recommended plugins installed (if chosen)
- Claude instructions synced (if chosen)
- A task system selected (credo items by default)

Proceeding to workflow guides...
```

**Note:** When invoked via `/credo:psalm`, the psalm command continues automatically after this message. When invoked directly via `/credo:setup`, stop here.
