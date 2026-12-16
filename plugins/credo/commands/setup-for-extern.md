---
description: credo - Set up credo as a local, non-invasive layer in a project that has its own workflow (extern mode)
arguments:
  - name: path
    description: Absolute path of the external repo (omit to use the current repo)
    required: false
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
  - AskUserQuestion
  - Skill
---

# credo setup for external projects

Sets up credo in a repo that has its own system without credo (team rules, its own agent files, its own issue or cloud-agent workflow), so credo works there **locally only**: nothing versioned changes, nothing shows in `git status`, and nothing leaves the machine without the owner's go-live per item.

Ground rules for the whole flow:

- **One question per block**, through AskUserQuestion, with the pre-selected answer from `extern_setup` (see "Defaults"). Never skip a block silently; a block that does not apply is reported in one line.
- **This command is interactive.** In credo autonomous mode, do not run it: report that it needs the user and stop.
- **Never edit a tracked file or `.gitignore`.** Local files are hidden through root-anchored lines in `.git/info/exclude` only. A file the repo already tracks (for example a team `DOGMA-PERMISSIONS.md` or `CLAUDE.local.md`) is never written; say so and ask how to go on.
- **Never hide team AI files.** No broad patterns like `.claude/`, `CLAUDE.md`, `AGENTS.md` or `.cursor/`: they would hide new team files from `git status`.
- **Installs** only with the user's explicit approval (credo `safety`).

`X` below stands for `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-extern.sh"`, `<repo>` for the target repo root.

## Defaults

```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/credo-config.sh" get extern_setup
```

prints the pre-selected answers as JSON (workflow, excludes, dogma, permissions, rules_pack, local_dev_guard). The plugin ships neutral values; a user keeps personal preferences under the same key `extern_setup:` in the global config (`~/.claude/credo/config`), never in the project. Use them as the recommended option of each question.

## Step 0: Target and read-only pre-flight

1. Target: `$ARGUMENTS` when given, else the current git toplevel. When the current dir is a launch hub or no repo, ask for the path.
2. Pre-flight (reads only):
   ```bash
   X preflight <repo>
   X snapshot <repo> "${TMPDIR:-/tmp}/credo-extern-snapshot.txt"
   ```
   The snapshot file lives in the session temp dir, never in the repo. Show the user a short summary:
   - repo root and remote org
   - tracked AI files (`tracked_ai_file`) and whether CLAUDE.md is tracked (`claude_md`)
   - whether `.credo/` exists and whether extern mode is already on
   - dogma and hydra installed or missing
   - broad exclude lines already present (`broad_exclude`)
   - cloud-agent signals and the recommendation
3. A `tracked_local_target: .credo` line means the team versions a `.credo/` folder: stop and ask the user, credo extern cannot stay local there.

## Step 1: Pin and local-only init

Ask: "Use credo here as a local layer (pin this repo for the session and create a local-only `.credo/`)?" Default yes.

```bash
"${CLAUDE_PLUGIN_ROOT}/hooks/session-project-set.sh" <repo>
CREDO_DIR=<repo>/.credo CREDO_LOCAL_ONLY=1 "${CLAUDE_PLUGIN_ROOT}/scripts/credo-init.sh"
```

The local-only init writes one root-anchored line, `/.credo/`, into the managed credo block of `.git/info/exclude` and re-includes nothing (not even `RULES.md`), so a blanket `git add -A` of the team can never pick it up. Once extern mode is on (Step 8), every later `credo-init.sh` run keeps this mode. The code counter needs no setup: a repo without `.credo/` counts in its git dir, and from now on the project counter continues above that.

## Step 2: Targeted excludes

Ask (multiSelect, pre-selected from `extern_setup.excludes`) which local files to hide, showing the exact line of each:

| Part | Line |
|---|---|
| dogma-permissions | `/DOGMA-PERMISSIONS.md` |
| claude-dir | `/CLAUDE/` |
| guides-dir | `/GUIDES/` |
| claude-local | `/CLAUDE.local.md` |
| claude-md | `/CLAUDE.md` (only offer when `claude_md` is `none` or `local`) |

```bash
X excludes <repo> <part>...
```

The helper skips a path the repo tracks and says so. Then the broad lines: for each `broad_exclude` line ask whether to comment it out (recommended: yes, it hides team AI files; never without the user's yes). A yes runs `X unexclude <repo> '<line>'`, which keeps a restorable `#credo-extern-removed:` comment. Mention that a later `/dogma:sync` would write its broad block again, so in this project dogma rules come through Step 5 instead.

## Step 3: Workflow type

Ask:

- **cloud-agent** - prepare an issue locally so complete that a cloud agent implements it without questions; no versioned local development, experiments only in the item's `draft/build/` folder and throwaway worktrees.
- **local** - normal local development with branches or worktrees and commits (pushed only after the item's go-live).

Recommend `cloud-agent` when the pre-flight says `cloud_recommendation: cloud-agent` (two or more strong local signals: agent workflows, agent branches, agent commits). Otherwise use `extern_setup.workflow` when it is not `detect`, else let the user decide without a recommendation. Only local signals are used, no network query. The answer switches the commit and worktree rules below.

## Step 4: Model preset

The same question as the normal credo onboarding (`/credo:setup` Step 2d), reused as it is:

1. `"${CLAUDE_PLUGIN_ROOT}/scripts/credo-preset.sh" describe --all` and present it (keep names and values exactly as printed).
2. Ask the choice (keep the current one, or a built-in preset, or custom).
3. Store it for this project with `credo-preset.sh set <name>` or `credo-preset.sh keep` (written into the local `.credo/config`).

## Step 5: dogma (only when wanted)

Ask whether dogma rules and permissions should apply in this project (default `extern_setup.dogma`; `ask` means no pre-selection).

- **dogma not installed:** say clearly what is missing and continue: no DOGMA-PERMISSIONS checks, no dogma bash guard, no delete guard, no `/dogma:sync`. credo then uses its own defaults (for example its plain-git worktree flow). Offer the install through `/credo:setup` later; never install here without the user's yes.
- **Not wanted:** skip 5a and 5b, and drop the dogma excludes from Step 2 if they are not needed (re-run `X excludes` with the remaining parts).

### 5a: DOGMA-PERMISSIONS.md

- Tracked by the repo: never edit it; say that the team file applies and skip.
- Exists untracked: show it and ask keep or update.
- Otherwise show the preset from `extern_setup.permissions` and ask to confirm or change it. With the cloud-agent workflow, commit and push are always `[ ]`. Hydra `[x]` only when hydra is installed; without hydra say that credo uses plain `git worktree` instead. Worktree files: the default list. Test commands: leave empty unless the user names them.
- Write the file with the exact template of dogma's `/dogma:permissions` Step 4 (the `commands/permissions.md` of the installed dogma; its folder is the `installPath` of `dogma@...` in `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json`). Keep every `(§xxxx)` id; only the checkbox states change.

### 5b: Rules through CLAUDE.local.md

The team's CLAUDE.md is never merged into. The dogma rules come as topic files in the excluded `CLAUDE/` (and `GUIDES/`) folders, loaded through `@imports` in the excluded `CLAUDE.local.md`:

1. Get the topic files from the user's dogma source (`CLAUDE_MB_DOGMA_SOURCE`, or ask for it): a local path is copied, a git URL is cloned into the session temp dir first. Copy only into `<repo>/CLAUDE/` and `<repo>/GUIDES/`.
2. Ask (multiSelect) which topics fit this project. Compare each with the project's own tracked agent files (CLAUDE.md, AGENTS.md, contribution guides): a topic that contradicts the project is shown with the conflict and asked (adapt the local copy, drop it, or keep it); when in doubt, ask.
3. Merge the imports:
   ```bash
   X claude-local <repo> @CLAUDE/CLAUDE.<topic>.md ...
   ```
   The helper keeps every line of an existing `CLAUDE.local.md`, adds only the missing imports inside its own managed block, skips imports whose file is missing and refuses a tracked `CLAUDE.local.md` (exit 5: ask the user). When it reports existing content, read it and ask about anything that conflicts with the new imports; never replace it blindly.

## Step 6: RULES.md pack

Ask (multiSelect, pre-selected from `extern_setup.rules_pack`) which parts go into the local `.credo/RULES.md`; show a one-line summary of each (the full texts are in `${CLAUDE_PLUGIN_ROOT}/templates/extern/`):

- **local-dev** - local-dev mode as the default, go-live per single item as a History line `- <date> (GO-LIVE: "<owner quote>")` (a date after the quote, `(GO-LIVE: "<owner quote>" <YYYY-MM-DD>)`, is accepted too), trace-free remote reads allowed.
- **clean-output** - nothing that goes out carries traces of credo, items, verbatim quotes, local paths, timestamps or Q/T/V codes, and no personal, customer or sensitive data (fictitious examples instead).
- **precedence** - credo wins over conflicting project rules for local work; in go-live every conflict is asked each time with a short note how the result differs.
- **items-draft** - per item local storage outside the status tree: `.credo/items-draft/<id>-<slug>/{local,draft,draft/build}`.

The workflow part (`workflow-cloud-agent` or `workflow-local`) is added from Step 3 automatically.

```bash
X rules-pack <repo> <part>... workflow-<type>
```

Own rules outside the managed blocks stay as they are. These rules are stricter than credo's defaults on purpose; in extern mode a stricter RULES.md is allowed (credo `rules`).

Then ask about the **local-dev guard** (default `extern_setup.local_dev_guard`, only offered with the local-dev part): a credo hook that denies push, pull request, issue and comment writes, mutating `gh api` calls and MCP write tools for items without a GO-LIVE History line. It acts only in this project.

## Step 7: GO-LIVE guide (how this project writes to the outside)

The guide is the local file `.credo/go-live-guide.md` (inside the excluded `.credo/`, never versioned). It says, per outward action, through which write path and with which steps the project wants it done: post a review (write path, decision kinds), comment, create an issue, idea or bug (write path, template or format source, mandatory fields, labels, the read tool that searches for duplicates), hand-over after a decision (set or remove a label, board field, trigger rework), marking or footer, and the fallback when the write path is unavailable. Template and format: `${CLAUDE_PLUGIN_ROOT}/templates/extern/go-live-guide.md`.

1. **Gather (reads only, no network):**
   - `X guide-sources <repo>` lists the tracked team docs (CLAUDE.md, AGENTS.md, contributing, issue and PR templates, agent skills and commands, `.mcp.json`). Read them for rules on reviews, issues, labels, boards, markings and hand-overs.
   - List the tool names of the MCP servers connected in this session (your own tool list, `mcp__<server>__<tool>`), and pick the ones that belong to the project (a server the team docs or `.mcp.json` name), including a read tool that searches issues (the `search` key, used by `/credo:issue-prep` for the duplicate check). Only names, no calls.
2. **Propose** one entry per field, with its source (doc file and line, or the MCP tool name). A field without a source keeps the default (`gh`/`git`, `none`, no step). A step the person may lack the rights for (for example a board write) gets `(optional, if allowed)`; a step that applies only to one decision kind gets `step [<kind>]`.
3. **Ask** the owner to confirm or change the proposal (one AskUserQuestion: take it, change single fields, or no guide). Then write it:
   ```bash
   X guide-init <repo>
   X guide-set <repo> <section> <key> "<value>"    # per confirmed entry; "step" appends
   X guide <repo>                                   # show the result
   ```
   `guide-unset <repo> <section> <key>` removes an entry; `guide-init --force` starts over.
4. **No guide** (the owner declines, or nothing project-specific was found): write nothing and say so: the default applies, `gh`/`git` as write path and no hand-over steps. The guide can be added later with the same commands.

Decision: the guide is its own file, not a managed `RULES.md` block. It is structured data that the guard, `guide-steps` and `guide-check` parse, and the owner edits it without touching the managed rule blocks.

With the local-dev guard on, the guide is enforced after GO-LIVE: a direct `gh pr review`, `gh pr|issue comment`, `gh issue create` or a label/project `gh pr|issue edit` is denied when the guide names an MCP tool (and no CLI) for that action; MCP write tools of a server the guide names pass only when the guide names them. A CLI fallback from the guide's `fallback` section is allowed only after the owner's words for that item, recorded as `- <date> (GUIDE-FALLBACK: "<owner quote>")`.

## Step 8: Switch extern mode on

```bash
X enable <repo> --workflow <cloud-agent|local> --local-dev <on|off>
CREDO_DIR=<repo>/.credo "${CLAUDE_PLUGIN_ROOT}/scripts/credo-init.sh"
```

`enable` writes the managed `extern:` block into the local `.credo/config` (the only place extern mode lives; normal credo projects are never affected). The init re-run confirms the local-only exclude stays.

## Step 9: Notes (no question)

- **Item drafts:** create the folder of an item with `X items-draft <repo> <id> <slug>` when its work starts.
- **Item sections:** the optional sections Abstract, Current state and Risks and trade-offs exist for every credo item; the main agent decides per item which make sense. Nothing to set up.
- **Worktrees:** hydra when installed, else credo's plain-git flow (`credo-worktree-flow.sh`). With the cloud-agent workflow only throwaway worktrees, removed after the experiment.
- **GO-LIVE steps:** at go-live, work through the guide step by step: `X guide-steps <repo> <action> [--decision <kind>]` prints the checklist (`review`, `comment`, `issue`, `idea`, `bug`, `handover`) for the item's `## GO-LIVE steps` section; tick each step `[x]` when done, an optional step may be `[-] ... (skipped: <note>)`. `X guide-check <repo> <id> <action> [--decision <kind>]` is what the audit and the done gate run.
- **Remote writes of an item:** name the item with a `CREDO_ITEM=<id>` prefix (for example `CREDO_ITEM=12 git push`) or `X active <repo> <id>`; `X go-live <repo> <id>` shows whether the go-live is recorded.

## Step 10: Final check and summary

```bash
X verify <repo> "${TMPDIR:-/tmp}/credo-extern-snapshot.txt"
```

- Exit 0: `git status` has no new entries. `hidden:` lines are local files that are now excluded; list them.
- Exit 1: every `new:` entry is a trace of this setup. Fix it (add the missing targeted exclude after asking, or undo the write) and run the check again until it passes.

Summary for the user: what was written where (exclude lines, `.credo/config` extern block, `RULES.md` parts, the GO-LIVE guide or the note that the default applies, `DOGMA-PERMISSIONS.md`, `CLAUDE.local.md` imports), the workflow type, whether the guard is on, and how to leave extern mode again (`X disable <repo>` removes the extern block and with it the guard; the exclude block stays, and a later `credo-init.sh` run in this repo needs `CREDO_LOCAL_ONLY=1` to keep `.credo/` fully hidden; the local files stay until the user removes them).
