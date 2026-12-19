---
bump: minor
---

### Added

- Remote bridge: one wake channel per agent. `wake setup|off|status|test --agent <name>` sets up and handles an agent's own wake repo and PR (an autonomous `as_owner: false` agent too); without `--agent` the first agent keeps `wake.json` and `<gh-user>/credo-wake` as before, every other agent gets `<gh-user>/credo-wake-<agent>`, kept in `wake-agents.json`
- `wake setup --repo <owner>/<name> [--pr <n>]` uses an existing private repo (e.g. in the agent's own account or organisation) and its open PR: a public repo, a repo the `gh` login cannot read, a closed PR or a locked one without write access is refused, several open PRs need `--pr`, and one repo and PR never serves two agents
- `wake status`, `status` and `info` list every agent's wake channel; `info --agent <name>` prints the standing instruction with that agent's channel and name
- The mailbox gets every agent's channel with `mailbox-setup` (`--force` drops a removed one) and may use an agent's own token in `data/wake-token-<agent>` for a repo in another account

### Fixed

- A reply or message for a second agent no longer posts the wake comment into the first agent's repo: an item wakes only the channel of the agent it is for, and an agent without its own channel is not woken (`post` says why). Outstanding wakes, the comment cleanup and the `wait_replies` waiting check work per agent, so one agent fetching never clears another agent's wake
- `wake.json` now records the agent it belongs to (an existing one is pinned to the first agent when the bridge starts), so reordering `remote.bridge.agents` never moves the channel to another agent; an unaddressed item never wakes an autonomous agent, which cannot read it
