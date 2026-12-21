---
bump: patch
---

### Fixed

- Remote bridge and mailbox: a public connection whose TLS ClientHello never arrives (it
  stalls after the PROXY header until the handshake deadline) now counts as a public-path
  failure ("inbound"), shown separately in the `status` line; a connection that closes or
  sends something other than TLS still counts as a scanner
- The handshake deadline is 10 s instead of 3 s, so TCP can retransmit a lost ClientHello;
  new config key `remote.bridge.hs_deadline` (the env override still wins)

### Added

- One ntfy push when the public path turns BROKEN (two handshake timeouts, each within 15
  minutes of the previous one; at most one push per hour) and one when it
  recovers
- The bridge's own JSON-RPC `-32603` reads `internal error (ref <8 hex>)` with the same ref
  in the log line; `agent-setup` tells the agent that a `-32603` or timeout without a ref is
  a connection failure (retry after 30-60 s, then report the exact minute)
