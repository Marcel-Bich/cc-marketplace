---
bump: minor
---

### Added

- `/credo:pr-review` (thin command) and the skill `pr-review`: an opinionated review of any
  pull request, focused on core principles, real bugs and real risks, without nitpicking. It
  offers `pr-vetting` first (the owner may skip it and decides after its result whether the
  review continues), classifies the PR (workflow / behaviour, product code, or mixed per part),
  runs parallel target, reference and code-review subagents, maps workflow parts per core
  principle (equal / weaker / stronger / missing), states the repo's workflow type
  (cloud-agent-oriented or local), lists every conflict between the reference and the repo's
  rules for the owner, and ends with options (approve / approve + follow-up issues / request
  changes), a recommendation and a ready-to-paste review text. Nothing is posted, approved,
  commented or labelled without the owner confirming that exact action. Execution class B
- `scripts/credo-pr-review-ref.py`: local shallow mirror of the public marketplace and dogma
  rules repositories under `${CLAUDE_CONFIG_DIR:-~/.claude}/credo/pr-review-ref/` for
  pr-review. It checks the default-branch HEAD SHA with `git ls-remote`, fetches only when it
  changed, reports per-source status and SHA, falls back offline to the existing mirror or the
  newest installed plugins (reported as `offline_fallback_used=yes`), lists the
  principle-defining docs (`sources`) and prints the digest path keyed by both SHAs
  (`digest_status=rebuild` after a change). Tested in `scripts/test-credo-pr-review-ref.sh`
- pr-vetting honours an output location, project rules and a review focus passed in by a
  caller (pr-review); standalone it reuses an existing pr-review structure (a project rule or
  folders with `review-*` files, asking the owner when in doubt) before falling back to
  `.pr-review/`; its NITs stay in the resolved output folder and never go into a collection
  item. Its known-contributor depth gate is unchanged
