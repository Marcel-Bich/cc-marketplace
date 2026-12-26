---
bump: minor
---

### Added

- Remote bridge: one ntfy push when the linked mailbox was unreachable for `fed_alert_minutes`
  (default 30, 0 = off), and one when it is back.

### Fixed

- Mailbox: after a restart of the Tailscale sidecar the bridge container stayed in the old network
  namespace and answered nothing (HTTP 502, `-32603` in ChatGPT) until somebody restarted it. It now
  notices this and exits once the sidecar runs stably again, so docker starts it in the current
  namespace (`netns_exit_seconds`, default 60).
- Remote bridge: a failed state write (full disk) no longer ends the sync with the mailbox until the
  daemon is restarted. The sync pauses until the state can be written, and the mailbox keeps the
  messages until then.
