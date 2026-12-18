---
bump: patch
---

### Fixed

- The decision hook `credo-decision-hint.sh` no longer reads the example codes of credo's own texts as an owner answer: a pasted or typed `[credo-reminder]` (its "Q4" example), resume, wake and harness prompts and pasted credo hints give no hint and no `code-answers` entry; a `<pasted_content>` block of such text is dropped while owner text around it (`Q12 a`) still counts
- `credo-decision-check.py` skips credo's own texts the same way in the requirements log, in older `code-answers` entries and for the owner role of `locate` hits
