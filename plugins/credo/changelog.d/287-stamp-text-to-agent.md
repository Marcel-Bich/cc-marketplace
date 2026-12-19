---
bump: patch
---

### Fixed

- Remote bridge: the secret masking no longer turns public key material into `***`. An SSH
  public key (`ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256/384/521`, also inside an
  allowed_signers line) and an OpenSSH `SHA256:` fingerprint stay readable in posts and
  replies, so the stamp rule with its trusted key can reach the agent. The exemption checks
  the exact structure (the blob must decode to a well-formed public key of that type, a
  fingerprint must be 32 bytes); a private key, a token or other text with a fake key-type
  prefix stays masked, and the token and credential rules still apply to everything
- Remote bridge: for an agent with `as_owner: false` (an autonomous agent) the `sign-setup`
  paste text and the session grant no longer say its messages count as the owner's
  instructions: they say its messages are always its own requests and that sensitive data or
  implementations need the owner's own approval. Owner agents are unchanged

### Added

- Remote bridge: `sign-setup --send` (also `sign-rotate --send`, with `--agent` and
  `--session`) posts the stamp rule to the agent with the request to store it in its
  persistent instructions, and reports whether it was queued and woken
