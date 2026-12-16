## Precedence against the project's own rules (credo extern)

This project has its own workflow and agent files (for example CLAUDE.md, AGENTS.md, contribution guides).

- Local work (items, drafts, experiments) follows credo's rules where they conflict with the project's rules, because none of it leaves the machine.
- For an item in go-live, every conflict between credo and the project's rules is asked each time, with a short note how the result would differ. The goal is to spot the differences so the local setup can be adapted to the project's workflow.
- The safety floor (credo `safety`) always wins.
