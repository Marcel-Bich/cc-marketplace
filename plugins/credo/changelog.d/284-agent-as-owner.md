---
bump: minor
---

### Added

- Remote bridge: an agent in `remote.bridge.agents` takes an optional `as_owner: false` (default true, the behaviour so far) for an autonomous agent that works on its own. Its messages never count as the owner's: no owner note and no bound-agent mark (so the decision hint never treats its answers as owner answers), instead a note that it is the agent's own request and that sensitive data or implementations need the owner's own approval; also when `agent_messages_as_owner` is off. An unclear value (not true/false) counts as false. The session start line names the trust per agent, and `agent list` shows `as_owner` for every agent
- The field travels to the mailbox with the agent definitions (`mailbox-setup` into `bridge.env`, and every sync), validated like the rest

### Fixed

- On the mailbox, `pair --agent <name>` and `agent list` / `agent resolve` now also know the agent definitions the pc synced (kept in `fed-mailbox.json`), so an agent added on the pc can be paired on the mailbox without editing `bridge.env`
- The trust follows the connector the owner paired: every conversation of a connector paired with `pair --agent <name>` for an `as_owner: false` agent is that agent's, renamed or not. It can never rename to an owner agent's or another agent's name (refused, the owner's binding stays), binds automatically only to its own agent, stays that agent's when the agent is later removed or renamed in the config, drops an owner-agent binding it held before, and never reads the posts or stamped orders meant for the owner's agent or chats; the same on the mailbox. The owner's dot is never chosen among `as_owner: false` agents. A connection without conversation ids whose paired agent is no longer configured now counts as not the owner (fail-safe)
