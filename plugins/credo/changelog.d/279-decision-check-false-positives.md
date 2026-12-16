---
bump: patch
---

### Fixed

- `credo-decision-check.py` no longer counts code-like prose in owner quotes of the requirements log ("Q4 2026", "the V8 engine", "deploy in Q1", file names, paths) as answered codes: a code counts when the code registry holds it or it has the shape of an answer (`Q12 a`, `Q12: ...`, `Q12 1. go`, `..., q13 ja`, `/ Q14 a go`)
- The prompt hook's fallback without a transcript uses the same answer shape, so a line starting with "Q4 2026" stays silent
- `locate` finds question texts that contain double quotes, backslashes or non-ASCII letters in another case

### Added

- `credo-decision-check.py prune-answers [--max-lines N]` bounds the local `code-answers` file: answers inside the 14-day check window stay, older ones shrink to the newest line per code, at most 1200 lines; the prompt hook runs it once the file passes 512 KiB (`CREDO_DECISION_ANSWERS_MAX_BYTES`)
