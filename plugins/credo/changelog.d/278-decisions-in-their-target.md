---
bump: minor
---

### Added

- Every owner decision and agent self-decision lands readable (question/option text, answer, source) in its target before anyone acts on it: rule in the items, requirements-verbatim, orchestration, audit, compact-plus, verify and session skills, plus a done-gate point
- Target class per typed code: `credo-code-next.sh Q --item <id> | --target rule|new-item|none --text "<question>"` records it in a local code registry; `register X<n>` sets it later, `target` prints the counter dir
- `credo-decision-check.py`: finds answered T/Q/V codes whose target lacks the readable decision (exit 1 as a gate) and lists their hits in the project's session transcripts for a subagent to read
- UserPromptSubmit hook `credo-decision-hint.sh`: when an owner prompt answers T, Q or V codes the agent drew or wrote in this conversation (prose such as "Q4 2026" stays silent), reminds the agent to write each decision into its target first and names the registered target

### Changed

- The requirements log entry of an answered code carries the question text and a `Target:` line (`### Question answered` zone)
- The audit checks the DoD itself against the verbatim requirement and the recorded decisions, not only the code against the DoD
- A late decision to a running subagent goes into the item first; the message points to the item line
- The periodic reminder also asks to check that every decision since the last check stands readable in its target
