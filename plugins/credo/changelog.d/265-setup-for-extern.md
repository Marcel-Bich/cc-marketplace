---
bump: minor
---

### Added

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
