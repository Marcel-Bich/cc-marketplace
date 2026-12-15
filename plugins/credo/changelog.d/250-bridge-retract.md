---
bump: minor
---

### Added

- The remote bridge lets a sender retract its own message by `message_id` (#250). Chats use
  the new MCP tool `retract`, sessions `credo-remote-bridge.py post --retract <msg id>`. Only
  the sender may retract it (the chat, also through its linked identity on the other
  connector, or the same session); anyone else and any unknown id get the same refusal, so
  nothing tells whether the id exists.
- A message not delivered yet is dropped ("retracted before delivery"). For a message
  already delivered the recipient gets a notice that it was retracted and may already have
  been acted on (a session an injected bridge notice, a chat a `retracted` item on its next
  `wait_replies`, routed like the message, never stamped, no wake, no receipt), and the
  sender gets "retracted after delivery (<time>)". Nothing already done is ever claimed
  undone.
- `send_message(..., supersedes=<id>)` and `post --supersede <id> <text>` send a new message
  that replaces an older one; the old one is retracted pointing at the new id.
- Retractions cross the pc/mailbox federation both ways (`retract` / `retract_result`,
  capability `retract`). A retraction that arrives first leaves a tombstone bound to the
  sender, and an older bridge on the other side gets an honest `not_supported` instead.
