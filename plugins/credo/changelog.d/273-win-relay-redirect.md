---
bump: patch
---

### Fixed

- The native Windows LAN relay (`credo-peer-lan-win.ps1`) delivers a message that still reaches an ended or restarted session instance to its newer instance, with the same rule as the Python relay (same user-set name, started no earlier, exactly one live candidate; otherwise dropped as before)
