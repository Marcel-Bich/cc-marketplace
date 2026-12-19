---
bump: minor
---

### Added

- Remote bridge: `agent-setup [--agent <name>]` prints one complete, user-agnostic setup
  text per agent: the wake automation (GitHub trigger on new comments of that agent's own
  wake PR, the comment is only a signal), the exact task text of that automation, the
  persistent-instruction points (standing instruction, stamp rule, own-request prefix or the
  autonomous-agent wording, how the conversation is recognised) and an acceptance test for
  both directions. With a linked mailbox the task text fetches both connectors on every
  run, because an empty fetch on one says nothing about the other; it answers through the
  connector a message came on, never answers acks, receipts or redelivered items, and
  answers once or ends the run
- Remote bridge: `agent-setup --send [--session <id>]` posts that text to the agent with a
  wake and the request to apply it; refused when the agent has no wake channel yet or when
  masking would change the text
