---
bump: patch
---

### Fixed

- Remote bridge: the `name_required` refusal for a conversation of a connector paired for an
  autonomous agent (and for a dot-shaped conversation whose dot agent another conversation
  holds) now names the fix that works: `rename` with the agent's name, which moves the
  binding. It no longer sends such a conversation to `link_code`/`link`, which can never
  carry an agent's name
- Remote bridge: an unnamed, unbound conversation of a connector paired for an autonomous
  agent takes that agent's binding automatically when the binding is held by a conversation
  of the same connector that has not been seen for 24 hours (for example one bound right
  after pairing). Never from another connector (also not one paired for the same agent),
  never another agent's binding, never the owner's agents; not on `rename` or `link`. The
  move is audit-logged (`identity_binding_moved`, reason `stale holder`)
