Changelog of the limit plugin. Newest first. Months group releases; no day dates. Releases up to v2.35 are summarized by minor version.

# 2026-12

## v2

### v2.37

#### v2.37.8

##### Fixed

- Temp files no longer pile up: a scan or state write that is cancelled (the statusline gets
  stopped during a render) removes its own temp files. What a hard kill leaves behind is removed
  once a day by the background scan, only files of this plugin and this user that are older than
  one day.
- The debug log (`CLAUDE_MB_LIMIT_DEBUG`) no longer grows without a limit. Above 10 MB it is cut
  to its newest 5 MB.

#### v2.37.7

##### Fixed

- Prices for Claude Opus 5.6, Sonnet 5.6, Fable 5.2 and Mythos 5.2 added. Without them the
  lifetime cost showed `+n/a` and left out the tokens of these models; tokens already recorded
  are now priced as well
- Sonnet 5.5 cache reads are priced at $0.10 per MTok (was $0.20)

#### v2.37.6

##### Fixed

- The statusline shows the credo project pin also when the pinned target is no git repo:
  instead of no line at all it shows `pin: <parent>/<folder>`. A pinned git repo keeps
  the `git:` line as before.

# 2026-11

## v2

### v2.37

#### v2.37.5

##### Fixed

- Every hook command quotes `${CLAUDE_PLUGIN_ROOT}`, so the hooks still run when the plugin root
  contains a space (for example a Windows profile like `C:\Users\First Last`)

#### v2.37.4

##### Fixed

- Native Windows (Git Bash): local token counting works. A native `jq.exe` (e.g. from winget) writes CRLF line ends, and the stray `\r` broke offsets, pending flags, completeness and every number read back from jq; jq now runs with `-b` there (or its `\r` is stripped when the build has no `-b`). The local highscore line and the Est100% samples depend on this
- Native Windows: `--arg` values that look like paths are no longer rewritten by Git Bash into `C:/...` before jq sees them, so ledger lookups by transcript path and the pruning of deleted transcripts match the stored keys
- Native Windows: a `transcript_path` in Windows form (`C:\Users\...`) maps to the same ledger entry as its POSIX spelling, so it is not counted twice
- A `CLAUDE_CONFIG_DIR` with backslashes (`C:\Users\me\.claude-x`) keeps its profile name in every limit script; the combined-statusline setup writes it as `C:/...` into `statusLine.command`
- Plan detection, the work-repo hooks, the GLM statusline and the refresh-interval hook get the same jq fix on native Windows
- With jq 1.7 or newer, history entries and the highscore view show `0` / `9` again instead of the literal `0.0` / `9.0`

#### v2.37.3

##### Fixed

- Native Windows (Git Bash): the 5h and weekly figures show again. The usage response is now saved through a command-line path that Git Bash translates; before, the native curl wrote it to the drive root (`C:\tmp`) and the shared cache stayed empty
- Highscore and token figures no longer need `bc` (missing in Git Bash); they use bash integer math with the same one-decimal truncation
- Background refresh, ledger scan, plan detection and the provider hand-off start the running bash instead of a `bash` looked up on PATH, which on native Windows can be the WSL launcher (`System32\bash.exe`)

#### v2.37.2

##### Fixed

- A plan without a 5h limit (five_hour.utilization null, weekly only) no longer shows `invalid_response`; the 5h line is left out and the weekly lines render

# 2026-10

## v2

### v2.37

#### v2.37.1

##### Fixed

- A limit window without usage (`resets_at` null, utilization 0) no longer shows `invalid_response` and hides the other API lines; the line shows its percent without a reset part, and the highscore view omits the "resets in" note

#### v2.37.0

##### Added

- `CLAUDE_MB_LIMIT_PRESET` selects the statusline layout: `professional` (default), `casual` or `enthusiast`. A per-feature variable set explicitly still wins over the preset

##### Changed

- The default statusline is now `professional`: no Tokens, Context or local highscore lines. Set `CLAUDE_MB_LIMIT_PRESET=enthusiast` to keep the previous layout

##### Fixed

- Scoped limit lines (e.g. `7d <Model>`) and the Opus line are hidden at 0 % utilization, like the Sonnet line

### v2.36

#### v2.36.3

##### Changed

- AvgPeak and Avg values are right-aligned to the width of 100.0, so the line does not shift

##### Fixed

- The 7d and 5h averages group history samples by their reset time, so samples of another window or plan mixed into one series no longer count as consumption
- A window's first sample counts as a restart only after a real window change, not when the history starts recording the reset time
- One history line with an unparsable timestamp no longer blanks all averages

#### v2.36.2

##### Added

- Test script `scripts/test-state-io.sh` covers the state primitives under parallel writers. A read-modify-write held under the lock loses no update, a reader never sees a partial file, a rejected write leaves the target untouched, and the mkdir fallback lock refuses a second holder

##### Changed

- The tokens line label `User Tokens` is now `Work Tokens` (Input + Output, cache reads excluded), matching the README and the ledger's work tokens
- Context cache fields `total_input` and `total_output` are renamed to `last_input_tokens` and `last_output_tokens`; they hold the most recent API response, not session totals

##### Fixed

- The threshold inject state is read, decided and written under one lock for the session, so parallel hook calls no longer all inject the same ACTION or status line
- The z.ai statusline line is labelled `LastReq` with `In+Out`, since it shows the last API response
- A stale mkdir lock that cannot be removed no longer makes the lock wait spin forever

#### v2.36.1

##### Added

- `scripts/test-inject-status.sh`: fixture test for the main-session-only ACTION, the untouched main state on subagent calls, the reset after a drop (also inside the throttle interval) and malformed input

##### Fixed

- The threshold ACTION line is injected into the main session only: a tool call inside a subagent (`agent_id` in the hook input) no longer receives it and never writes the main session's inject state (fired thresholds, throttle, delta baseline), so the main session still gets the ACTION on its next prompt or tool call; a subagent gets at most the plain status line, throttled by its own per-agent state file
- A threshold reset (fill dropped back below it, e.g. after a compact) is persisted for the main session even when no status line is written on that call, so the threshold fires again when the fill climbs back before the next line

#### v2.36.0

##### Added

- One deduplicated token ledger (`scripts/usage-ledger.sh`) for main agent and subagents: transcript lines are counted once per API message (`message.id` + `requestId`, last line wins), read incrementally without consuming a partial trailing line, and summed into 5-minute buckets so window tokens come from timestamps
- `[Est100%:X]` on the 5h / 7d device lines: median of window tokens / (API% / 100) over samples at >= 20 % in the current window, falling back to the previous window (`~`). It is a per-device value (only this device's transcripts are readable, API% is account-wide) and a lower bound with parallel use on other devices; no samples are taken while the transcript backfill is incomplete or the API numbers are older than `CLAUDE_MB_LIMIT_EST_MAX_AGE` (default 120 s)
- `[AvgPeak:X%]` (average peak per completed window) and `[Avg:Y%/h]` / `[Avg:Y%/d]` (average consumption incl. idle time) from the history; history entries now record `resets_at`
- Further limits from the API's `limits[]` list (e.g. `weekly_scoped` per model) as their own lines (`CLAUDE_MB_LIMIT_SCOPED`)
- `[stale Xm]` when the usage cache is older than `CLAUDE_MB_LIMIT_STALE_AFTER` (default 600 s); after `resets_at` a limit shows `0.0% ... (reset)`
- `scripts/state-io.sh`: shared lock, atomic write, safe read, debug flag, half-up rounding and backoff helpers
- Fixture tests: `test-usage-ledger.sh` (duplicated message ids, split messages, partial lines, parallel scans, pricing), `test-local-tracking.sh` (reset detection incl. utilization drop with unchanged `resets_at`, parallel writers, Est100%, averages, backoff), `test-statusline-render.sh` (end-to-end render, parallel renders)

##### Changed

- Tokens line shows the session sums (main agent + its subagents) from the ledger: Input incl. cache writes, Output, Cached (cache reads); it falls back to `LastReq` (last request from stdin) when the ledger is unreadable
- Window tokens, highscores and LifetimeTotal count work tokens (input + output + cache writes); cache reads are tracked and shown separately
- LifetimeTotal and `/limit:highscore` price usage per concrete model id with cache writes by TTL; models without a known price show `$X+n/a` instead of Opus pricing
- Window resets are also detected on a sharp utilization drop (> 20 points or below half) with an unchanged `resets_at`, and when `resets_at` has passed
- All state read-modify-writes run under a lock with atomic writes; an unreadable state skips the local values for one render instead of counting from 0
- A 429 stores one `retry_at`; the statusline shows exactly that countdown and `refresh-usage.sh` does not call the API before it
- `CLAUDE_MB_LIMIT_DEBUG` accepts `true`/`1`/`yes`/`on` in every script
- `/limit:highscore` uses `CLAUDE_MB_LIMIT_DEVICE_LABEL` and shows Est100%, window tokens with cache reads and a per-model lifetime breakdown
- Transcript reading is linear in the bytes read (grep prefilter, one streaming jq pass, one awk pass for dedup and sums) and always bounded: the render reads about `CLAUDE_MB_LIMIT_SESSION_SCAN_BYTES` (default 2 MiB) of the current transcript per render (a single longer line is read whole), the global scan runs detached with a time budget (default 25 s, checked with millisecond resolution) (optional byte budget `CLAUDE_MB_LIMIT_SCAN_BYTES`), small transcripts are read in batches, and both resume from stored byte offsets with unfinished files marked pending, so a first backfill never blocks the statusline. The render-time scan is gated per transcript and writes nothing when the transcript did not grow; entries of deleted transcripts are pruned (lifetime totals stay; a transcript read or marked pending in the same run is never pruned). Transcript paths are canonicalized, so one file is never counted under two spellings. Known limit: deduplication is per file, so an API message present in two transcripts (e.g. a subagent sidechain and its parent) is counted in both (about 1 %)
- Fewer jq calls per render: highscore/window updates and the ledger summary each read their state in a single jq pass
- Highscore state schema 2: highscores and LimitAt values of the old counting scheme are discarded once (a `.bak` copy is kept)

##### Removed

- `[LimitAt:...]` and the `[Average:L%/A%]` display (both halves read the same field)
- The stdin delta accounting (`limit-usage-state_<profile>.json`, no longer written) with its false "session reset" path, and the separate main/subagent scanner states (`subagent-tokens.sh` is a compatibility wrapper now)

##### Fixed

- Token counts were ~2.3x too high because every content-block line of a message was counted
- Main-agent window tokens measured context growth and re-added the full context on almost every other turn
- Mid-window drops caused by empty reads of non-atomically written state files (subagent baseline reset)
- `test-local-tracking.sh` deleted and rewrote the real state file; it now runs in a temp profile

# 2026-09

## v2

### v2.35

#### Added

- Live session effort level in the model line

#### Removed

- `Style:` label

### v2.34

#### Changed

- Statusline git line follows the main agent's live work repo (session-scoped, subagents excluded)

### v2.33

#### Changed

- Statusline git line shows the resolved target repo, hub-aware via the credo project pin

# 2026-08

## v2

### v2.32

#### Changed

- Context fill is reported as distance to auto-compact

### v2.31

#### Added

- Configurable usage-API refresh cadence (`CLAUDE_MB_LIMIT_REFRESH_CADENCE`) to reduce rate limiting

### v2.30

#### Added

- SessionStart hook auto-heals a missing `statusLine.refreshInterval` (with settings backup)

#### Changed

- Default refresh interval raised to 20

### v2.29

#### Changed

- Statusline stays live during idle and subagent waits: refresh runs detached and renders from cache

### v2.28

#### Security

- OAuth token isolated in the refresh script; the statusline itself is token-free

### v2.27

#### Changed

- Injected time and limits are kept fresh

# 2026-06

## v2

### v2.26

#### Added

- z.ai/GLM provider support

### v2.25

#### Added

- Agent context-injection hook

# 2026-02

## v2

### v2.21

#### Added

- `CLAUDE_MB_LIMIT_PROFILE` toggle for profile display
- Session caption in the statusline

# 2026-01

## v2

### v2.20

#### Added

- Multi-account support via `CLAUDE_CONFIG_DIR`

### v2.19

#### Added

- Configurable progress bar mode for auto-compact

### v2.17

#### Added

- History tracking and average display

### v2.16

#### Changed

- Usage API requests use jitter and backoff

### v2.15

#### Changed

- Graceful degradation when the usage API is unavailable

### v2.14

#### Changed

- Tiered git fallback for slow 9p filesystems (WSL2)

### v2.13

#### Changed

- Script-based highscore command, SI units up to Yotta

### v2.9

#### Added

- Compact warning

### v2.5

#### Added

- Session progress bar and detailed context labels

### v2.4

#### Changed

- Compact labels and a combined model info line

### v2.3

#### Added

- Context line progress bar

### v2.2

#### Added

- JSONL-based lifetime tracking for the main agent

### v2.1

#### Changed

- Subagent cost is included in all lifetime displays

### v2.0

#### Added

- Current usage and reset times in the highscore command

#### Changed

- State files renamed with a `limit-` prefix (breaking), schema version reset mechanism

## v1

### v1.10

#### Added

- Subagent token tracking with cost calculation

### v1.9

#### Changed

- Highscore tracking enabled by default

### v1.8

#### Added

- Highscore tracking and `/limit:highscore` command
- Plan detection

### v1.7

#### Added

- Local usage tracking with reset-aware, token-based calibration
- Git worktree detection with colored git changes

### v1.6

#### Added

- Local device usage tracking

### v1.5

#### Added

- Git and model colors, line labels and model version display

### v1.4

#### Added

- Tokens, session and style/cost lines

### v1.3

#### Added

- Extended statusline features including git info

### v1.2

#### Added

- Active model display

### v1.1

#### Added

- Rate-limiting cache and ccstatusline integration

#### Changed

- Multiline output
- Environment variables and temp files use the `MB` prefix

### v1.0

#### Added

- limit plugin: live API usage in the statusline
