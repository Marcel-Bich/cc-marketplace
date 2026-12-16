---
bump: minor
---

### Changed

- `/credo:self-restart` runs without a question in every session mode. New `run --auto`:
  in autonomous mode it is announced at least 5 minutes ahead as before (ntfy + transcript
  line, cancellable; the plain `run --announce 300` still works there). In interactive
  modes (active, passive, none) the agent announces the restart in chat, then the worker
  waits a cancellable window of at least 20 s (`--announce`, default 20, no ntfy push) and
  restarts only once the tmux pane is idle with an empty input field and no dialog, Ask,
  permission prompt or menu open (the existing pane guards, unchanged). Without a tmux pane
  the input field cannot be checked, so interactive `--auto` is refused there and the agent
  asks once and uses `--user-confirmed`. A plain `run` outside autonomous mode stays
  refused (exit 3). `--no-background-work` stays required: a restart ends background work,
  so it runs only once no own background subagent, shell or monitor is left.
  `--user-confirmed` now means the user asked for the restart himself (no window). The
  marker records `run_mode`.
- The command execution classes (SessionStart knowledge text, `/credo:session-init`,
  README) list `/credo:self-restart` in the "[A] no question in any mode" group with the
  background-work caveat; only `/credo:self-compact` stays autonomous-only. The
  self-reload fallback text (command doc and the woken-turn note) and the
  session-autonomous skill follow the new rule.
