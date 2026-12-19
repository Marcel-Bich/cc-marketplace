---
bump: minor
---

### Added

- Remote bridge federation: a message a mailbox chat sends to an agent's identity on the
  mailbox is also delivered to that agent's conversation on the pc while the pc syncs and
  runs a credo that takes it (new capability `agent_fwd`), under the same id and sender
  (`from_peer.via: mailbox`, the sender's own agent binding only as the pc configures it).
  The pc wakes the agent; the mailbox holds its copy and wakes nobody for it. Read on one
  connector, the item is hidden on the other (no duplicate when the agent fetches both);
  read receipts go back to the sender, and a retraction follows the message to the pc
- Items that waited on the mailbox while the pc was off are forwarded once it syncs again;
  a forwarded item shows on the mailbox again, with a wake, while the pc stops syncing

### Fixed

- A mailbox wake whose item the agent read through the pc no longer blocks later mailbox
  wakes ("a wake signal is already out ... not fetched since")
