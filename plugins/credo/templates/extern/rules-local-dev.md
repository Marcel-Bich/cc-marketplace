## Local-dev mode and go-live (credo extern)

These rules are stricter than credo's defaults on purpose; in this project they win over every wider grant.

- Local-dev mode is the default for every item: nothing that leaves an external trace happens without the owner's go-live for that item. No push, no pull request, no issue, comment or review, no write through an MCP tool, no message to an outside system.
- Trace-free remote reads are allowed without asking: `git fetch`, read-only `gh` (`pr list`, `pr view`, `issue view`, `api` GET) and MCP read tools (get, list, search). Prefer local data and skip remote reads that are not needed.
- Go-live is approved per single item, by the owner, in chat or in the item. Record it verbatim as a History line of the item: `- <date> (GO-LIVE: "<owner quote>")` (a date after the quote, `(GO-LIVE: "<owner quote>" <YYYY-MM-DD>)`, is accepted too). Only then the project's real remote and MCP workflow is allowed, and only for that item.
- Never write a GO-LIVE line without the owner's own words; an agent decision is no go-live.
- Name the item of every remote write: prefix the command with `CREDO_ITEM=<id>` (for example `CREDO_ITEM=12 git push`), or set the session's active item with credo's `scripts/credo-extern.sh active <repo> <id>`. The credo extern guard denies a remote write that names no item or whose item has no go-live.
- At go-live, every outward action follows the project's GO-LIVE guide `.credo/go-live-guide.md` step by step: its write path (for example the project's MCP tool instead of `gh`), its hand-over steps after a decision, its marking. List the steps with credo's `scripts/credo-extern.sh guide-steps <repo> <action>` in the item's `## GO-LIVE steps` section and tick each one; an optional step ("optional, if allowed") may be skipped with a note. Without a guide the default applies: `gh`/`git`, no hand-over steps.
