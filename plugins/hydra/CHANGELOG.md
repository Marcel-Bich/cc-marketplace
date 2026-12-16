Changelog of the hydra plugin. Newest first. Months group releases; no day dates. Releases up to v0.2 are summarized by minor version.

# 2026-12

## v0

### v0.4

#### v0.4.2

##### Fixed

- `worktree-setup.sh` links `CLAUDE.local.md` into a new worktree by default (built-in list
  and dogma's default list), only when it exists in the main checkout and is ignored;
  absent or versioned, nothing is linked

# 2026-11

## v0

### v0.4

#### v0.4.1

##### Added

- README section "Windows limitations"

##### Fixed

- Every hook command quotes `${CLAUDE_PLUGIN_ROOT}`, so the hooks still run when the plugin root
  contains a space (for example a Windows profile like `C:\Users\First Last`)

#### v0.4.0

##### Added

- Windows test suite `scripts/test-windows.sh` (Python probe, guard without Python, Windows path handling, native symlink setup).

##### Fixed

- The worktree guard no longer switches itself off silently on native Windows: Python is found as `python3`, then `python`, then `py -3` (the Microsoft Store stub is rejected). Without any Python 3 it denies the worktree creations it cannot check and shows a one-time message.
- The worktree guard compares MSYS (`/c/...`) and Windows (`C:/...`, `C:\...`) paths correctly and case-insensitively; a `git worktree add` destination on another drive is denied instead of passing through a relpath error.
- `worktree-setup.sh` creates native Windows symlinks in Git Bash instead of silently copying the linked paths; when Windows refuses symlinks it skips the path with a Developer Mode hint. It no longer needs Python for relative link targets (`realpath --relative-to`), runs dogma's list script through `${BASH:-bash}` (a bare `bash` can be the WSL launcher on Windows), reads Windows `installPath` entries, and no longer exits silently when the last installed dogma version lacks `worktree-files.sh`.
- `/hydra:watch` uses the output file path the tools report instead of a hard-coded `/tmp/claude` path.

### v0.3

#### v0.3.1

##### Changed

- `/hydra:cleanup` names the lossless case: a merged worktree whose only leftovers are setup symlinks into the main checkout or `.credo/` changes already present in the main checkout is removed too, under credo's owner setting

# 2026-10

## v0

### v0.3

#### v0.3.0

##### Added

- Worktree guard (PreToolUse hook): while hydra is installed and the Hydra checkbox in DOGMA-PERMISSIONS.md is on, the Agent tool with `isolation: "worktree"`, `EnterWorktree` without a `path`, and `git worktree add` in command position to any destination other than `../<repo>-worktrees/<name>` are denied, with the hydra flow named in the reason
- Shell variables and globs in the `git worktree add` destination are denied while the guard is active; a command that cannot be parsed is allowed
- Only `git` in command position counts; text in comments, `echo` arguments and `git commit -F -` heredoc messages is not checked. `EnterWorktree` with a `path` (an existing worktree) is allowed
- `/hydra:cleanup` documents the keep marker: locked worktrees are kept and shown with their lock reason, with the commands to keep (`git worktree lock --reason "keep: owner" <path>`), list and release (`git worktree unlock <path>`) them; unlocking asks the user first

##### Changed

- `/hydra:create` and `/hydra:parallel` write the worktree paths literally (no shell variables), so the guard can check them

##### Fixed

- `/hydra:cleanup` no longer tells agents to run `git worktree remove --force`, which dogma's bash-guard denies: it removes without the force flag and, for a verified merged+clean worktree with untracked scratch, uses credo's cleanup script or hands the forced command to the user

### v0.2

#### Added

- Excluded files are linked into new worktrees; untracked paths that are not ignored are skipped
- Agents get the main checkout path and shared cleanup criteria

#### Changed

- Agents commit on their worktree branch, never push or merge

# 2026-01

## v0

### v0.1

#### Added

- hydra plugin for Git worktrees (renamed from the worktree plugin)
- `/hydra:watch` command
- Safety guard against deleting the main worktree
