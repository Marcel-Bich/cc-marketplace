---
bump: patch
---

### Fixed

- The decision hook `credo-decision-hint.sh` now also reminds for an owner answer that arrives through the remote bridge: a message a bound agent sends on behalf of the owner (the bridge's owner note, no own-request prefix) is scanned like an owner prompt, only its message body (not the envelope, not the read receipts, not pasted credo text), and gets a `code-answers` entry. This also works when the bridge delivered the message into a LAN mirror session on another machine (the relay frames it twice and cuts the from-name). Own requests, unbound remote chats (also with a long name the relay cuts), mailbox messages, LAN and local peer messages stay skipped; the decision uses the exact envelope the bridge produces (from-name only, framing and marker line, bound-agent mark, owner note)
- `credo-decision-check.py` gives such a message the owner role in `locate` hits

### Changed

- The remote bridge marks a bound agent's messages in the marker line (`Sender: the owner's bound agent.`, written only for a bound agent), a stable signal that survives a LAN mirror relay. Messages from an older bridge without the mark still count by the from-name label, but only when delivered locally
