---
bump: patch
---

### Fixed

- The Bash guard no longer blocks credo's own plugin version resolver: `$(ls -d "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/plugins/cache/<marketplace>/<plugin>/*/ | sort -V | tail -1)`
  (config dir quoted, unquoted or literal) followed by a literal `scripts/` or `hooks/` file is resolved at check
  time to the newest installed version directory and then checked like a literal path; any other substitution
  stays blocked
