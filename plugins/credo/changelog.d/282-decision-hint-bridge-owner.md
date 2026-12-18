---
bump: patch
---

### Fixed

- The decision hook `credo-decision-hint.sh` now also reminds for an owner answer that arrives through the remote bridge: a message a bound agent sends on behalf of the owner (the bridge's owner note, no own-request prefix) is scanned like an owner prompt, only its message body (not the envelope, not the read receipts, not pasted credo text), and gets a `code-answers` entry. Own requests, unbound remote chats, mailbox messages, LAN and local peer messages stay skipped; the decision uses the exact envelope the bridge produces (from-name only, framing and marker line, owner note, agent label)
- `credo-decision-check.py` gives such a message the owner role in `locate` hits
