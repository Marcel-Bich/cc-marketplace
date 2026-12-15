---
bump: patch
---

### Fixed

- session-move cleanup-script no longer refuses a session resumed in the target because the
  peer bridge mirrored its pid file into the source (or a profile whose sessions/ links to
  it): a live holder counts as resumed in the target when its process environment names the
  target (when readable), every native pid file lies in the target, every bridge mirror names
  the target as origin, and the target transcript was written since the copy; a session
  really live in the source still refuses
- session-move counts a sessions/ dir reached through a symlink once
- session-move cleanup-script skips a manifest item gone from both profiles with a report
  line instead of refusing the whole cleanup
- session-move plan skips Claude Code's shared failed-telemetry queue files
  (telemetry/1p_failed_events.<id>.<other>.json) with a report line instead of refusing the
  session; they are never copied or cleaned up
