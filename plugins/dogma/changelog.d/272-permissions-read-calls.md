---
bump: patch
---

### Fixed

- The bash guard no longer blocks a read-only call of dogma's own permission library: `source <dogma>/scripts/lib-permissions.sh && get_permission_mode "..." DOGMA-PERMISSIONS.md` (and the other read-only functions of that library) passes when the library is the installed one or a byte-identical copy and the command defines no function, alias or PATH of its own. Writing DOGMA-PERMISSIONS.md stays blocked, and so does an unknown command or script that receives it as an argument
