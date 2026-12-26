---
bump: minor
---

### Changed

- Built-in presets, new models and efforts per role.
  `budget`: main agent Haiku 5.5/xhigh (recommendation), explore Haiku/low to medium or
  Sonnet 5.6/low, build Haiku/xhigh or Sonnet/low to medium, review Haiku/medium or Sonnet/low to
  medium; hard work as before.
  `balanced`: build Sonnet/medium or Opus 5.6/low without escalation, review Sonnet/low to medium,
  hard work five Opus/medium attempts, then back to the user.
  `quality`: review Sonnet/medium or Opus/medium, hard work Opus/medium to high, own max-allowed
  Opus/high. A custom preset that extends a built-in one gets these values for the roles it does
  not set itself.
- `quality` has its own maximum now, which replaces a `max-allowed` under `default-spawn-limits`: a
  stricter limit there no longer applies to `quality`. Set it in a custom preset instead. A custom
  preset that extends `quality` with `max-allowed` Opus/medium needs its own `hard` role, otherwise
  loading it shows a warning.
- `credo-preset.sh describe`: the rough subagent cost uses the list price per token (haiku 0.1,
  sonnet 2, opus 4), and the footnote says that a cheaper model can need more tokens per task.
- `/credo:setup`: the preset text names benchmark values from slopalytics.com as the author's
  basis for the models and efforts.
