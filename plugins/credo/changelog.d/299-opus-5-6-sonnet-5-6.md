---
bump: minor
---

### Changed

- Built-in presets `budget`, `balanced` and `quality` use `claude-opus-5-6` and
  `claude-sonnet-5-6`: Opus 5.5 becomes Opus 5.6 at the same effort, Haiku 5.5 at xhigh
  becomes Sonnet 5.6 at medium, Haiku at lower efforts becomes Sonnet 5.6 at low. The limits
  follow (max-allowed Opus 5.6/medium; `quality` min-allowed Sonnet 5.6/medium)
- No model is forbidden by default any more (the built-in Sonnet entry is gone); your own
  `forbidden-models` entries work as before and cover every version of the named model
- `credo-preset.sh` knows the 5.6 ids, the 5.5 ids stay valid in custom presets; versions of
  one model family cost the same in all limits, as in the spawn guard
