---
bump: minor
---

### Added

- The first-time credo onboarding at session start asks for the model preset in the same Ask round as the
  mode, pin and optimisation questions: keep the current preset or pick another, with an overview generated
  from the preset definitions (main-agent recommendation, model/effort per role with escalation rungs, rough
  subagent cost relative to the cheapest preset). The answer is stored in the project's `.credo/config` and
  never asked again for that project; never asked in autonomous sessions
- `credo-preset.sh describe [name|--all]`, `ask-due`, `set <name>` and `keep` for that question;
  `/credo:session-init` asks it while still due and `/credo:setup` Step 2d shows the same generated overview
