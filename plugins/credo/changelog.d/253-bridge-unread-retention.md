---
bump: minor
---

### Fixed

- The remote bridge no longer drops a message silently when its recipient has not fetched
  it within 7 days (#253). An unread item for a chat (also a linked one, the dot, a reply to
  a chat's message) is kept however long the chat does not poll, on the pc and on the
  mailbox; fetched items keep the 7-day lifetime.
- On the pc, a session's answer to a mailbox chat that is not pushed to the mailbox yet
  counts as unread: it no longer ages out silently after 7 days or under the 500-item cap
  while the mailbox is unreachable.

### Added

- Unread retention is bounded by `remote.bridge.unread_max_per_recipient` (200) and
  `unread_max_total` (1000). A cap drops side notes (acks, receipts, retraction notices)
  before real messages, and expiry notices are capped in their own pool, so notices never
  push out a message. When a cap drops the oldest unread message, the sender gets an
  "expired unread" notice (a chat an `expired` item on its next `wait_replies`, a session a
  silent line like a read receipt) and the recipient sees `expired_unread` ("N older
  messages expired unread (oldest from <time>)") on its next `wait_replies`.
- A recipient gone from the registry or not seen for `unread_stale_days` (90) loses its
  unread items older than 7 days, with the same sender notice.
- Expiries cross the pc/mailbox federation (`expiry`, capability `expiry`), so a sender on
  the other side hears of them too; a retraction of an expired message says "before
  delivery".
