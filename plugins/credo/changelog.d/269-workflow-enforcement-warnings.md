---
bump: patch
---

### Fixed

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
