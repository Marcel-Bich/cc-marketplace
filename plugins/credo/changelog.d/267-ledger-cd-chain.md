---
bump: patch
---

### Fixed

- The Bash ledger records relative creation targets (`mkdir` and the other creating commands) and
  follows relative `mv` paths after literal `cd <dir>` steps of a plain top-level `&&`/`;`/newline
  chain, so `cd /repo && mkdir -p .review/1 && ...` makes `/repo/.review` own and an emptied dir
  goes by `own-rm` without asking. A variable cd, `cd -`, `pushd`/`popd`, a cd in a subshell,
  brace group, `if` or `$(...)`, a cd reached through `&&` (for commands after a later `;`), and
  a `||`, pipe or `&` before the command keep the old behaviour (not recorded).
- An own-rm refusal "not in its ledger" names why own material can be missing there (a command credo
  cannot follow) and that rm/rmdir is no fallback; the safety skill states the owner rule: own,
  provable, surely unneeded material goes through own-rm without asking.
