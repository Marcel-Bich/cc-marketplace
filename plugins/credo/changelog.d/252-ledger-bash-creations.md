---
bump: minor
---

### Added

- The Bash ledger hook records what well-known creating commands make: `mkdir [-p]` (topmost
  new dir), `git clone`, `curl -o`/`-O`, `wget -O`/`-P`, `python -m venv`, `virtualenv`,
  `uv venv`, `pip install --target`, `huggingface-cli`/`hf download --local-dir`, `tar -x -C`,
  `unzip -d`, `7z x -o` and `cmake -B`. Literal paths only (absolute, or relative without a
  `cd` in the command), missing before the call, born inside it, with the agent id and the
  ambiguity mark of #248; the hook only stats the paths, it never walks a tree
- `credo-cleanup.py own-rm` removes such a directory as a whole (or a path inside it) when the
  transcript holds the successful call, nothing inside is older than its recorded birth,
  belongs to another user, is a mount or a repository the session did not clone, and nothing
  changed for 2 minutes; a git clone goes with its `.git` unless it holds local work (`git status
  --porcelain` output, commits no remote has, a stash or a detached HEAD) or submodules. On a
  Windows drive (drvfs, no birth time) only a single downloaded file goes; a directory there stays report-only
- `credo-cleanup.py report` shows sizes, `created_by` and a `leftovers` line for own paths
  outside the temp dirs
- A Stop hook (`credo-ledger.py stop`) adds one hint line when the session's own leftovers
  outside the temp dirs reach `cleanup.leftover_hint_mb` (default 500, 0 = off), once per
  session and threshold; the main agent gets it with its next tool call
- The safety, items, orchestration, session-autonomous and wsl-env skills tell agents to clean up own downloads,
  venvs, clones and extracted archives with own-rm at the end of an item or run
- A creation counts as ambiguous only when another credo session's call open at its birth could
  have made the same path: it named the path, an ancestor or a descendant (pre marks of open
  calls, the new `windows-info.log` for closed ones), or it named no complete set of targets (any
  command the parser does not understand, like a script, `uv sync` or `bash -c`, makes a call
  incomplete even when its output goes to a named log file, as do backticks, substitutions in
  heredocs or `${...}`, `env -C`/`-S`, `sudo -D`, `pip install`, `cmake` and extra curl/wget/tar
  outputs) and
  the path lies in the tree of its cwd or a literal `cd` dir; a non-literal `cd` or a call of an
  older credo version (no info) stays ambiguous
