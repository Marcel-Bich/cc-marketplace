---
bump: minor
---

### Added

- LAN relay offline outbox: `credo-peer-lan.py send --to <session name> "<text>"` leaves a
  message for a peer session on another machine that is offline right now. The relay keeps
  it (0600, atomic, persistent, a corrupt file is moved aside) and sends it over the link
  once a linked relay announces a live session with that name, with the same envelope,
  labels and consent gate as a live message (never a trust marker) plus a queued note
- Delivered means received: the receiving relay confirms a queued message only when its
  id (`credo-queued-id` in the opening tag) shows up in the target session's transcript as
  input the session took into its context; until then it stays "sent, awaiting receipt"
  and is resent, never shown twice to a live session, injected again only into a new
  session of that name when the first one ended without receiving it
- At most once across machines: a handed-over message stays bound to the relay that may
  have injected it until that relay confirms the receipt or answers that the session ended
  without it (after an address change it follows the paired peer id, never a relay that
  only announces the same machine name); a receipt counts from every address the message
  was sent to
- `outbox` lists queued / sent / delivered messages, `outbox cancel <id>|--to <name>`
  withdraws them; messages never expire; caps per target (20) and in total (200) refuse the
  new message; the sending session gets a one-time delivered notice on its next prompt
  (only sessions named in the profile's notice flag run the check; an unseen notice ages
  out after 7 days)
- The `[credo-peer]` SendMessage hint points agents to `send --to` when a peer on another
  machine is not reachable
- Tests: `test-credo-peer-lan-outbox.sh` (store, receipts, end to end over two relays);
  outbox cases in `test-credo-peer-message.sh`; a third relay covers the cross-machine case
