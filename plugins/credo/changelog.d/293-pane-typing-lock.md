---
bump: patch
---

### Fixed

- The periodic reminder and the self-compact, self-reload and self-restart workers (and the
  owner-type connector) no longer type into the same input field at the same time: they share
  one typing lock per tmux pane, held from the last empty-input check through typing and Enter,
  and check the field again inside the lock before they type
- A typed self-compact or self-reload line that still shows next to other text after Enter is
  reported (`failed: left in field`, ntfy) instead of counting as sent; nothing the owner typed
  is deleted
