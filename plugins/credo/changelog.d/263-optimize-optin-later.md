---
bump: patch
---

### Added

- The optimisation-audit opt-in question offers Later besides Yes and No
  (`credo-optimize-state.sh optin later`): not now, asked again on a fresh start once
  `optimize.idle_days` (default 7) have passed, the same threshold as the returner offer.
  New `credo-optimize-state.sh optin-due` tells the hooks, `/credo:session-init` and
  `/credo:setup` when the question is due.
