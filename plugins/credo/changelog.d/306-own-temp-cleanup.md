---
bump: minor
---

### Added

- Closing an item lists the entries of the session's own TMPDIR and scratchpad with sizes and prints
  one ready `own-rm` command for them. The items skill says to run it for what is no longer needed.
- The periodic reminder names the own temp dirs once they hold 1 GB or more.

### Changed

- `credo-cleanup.py own-rm` and the sweep remove a folder in a session's own temp dir that only holds
  dead sockets. A live socket, a fifo or a device still refuses it.
- `credo-cleanup.py own-rm` removes copies with preserved times from the own temp dir when every such
  file has a byte-identical original outside the temp dirs. Without one the folder stays, because it
  could be data moved in from another drive.
