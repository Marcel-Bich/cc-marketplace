---
bump: patch
---

### Fixed

- The bash guard no longer blocks a read-only call of dogma's own permission library: `source <dogma>/scripts/lib-permissions.sh && get_permission_mode "..." DOGMA-PERMISSIONS.md` (and the other read-only functions of that library) passes when the library is the installed one or a byte-identical copy and the command defines no function, alias or PATH of its own. The call must run in the same shell (a subshell or `$(...)` is fine, `bash -c` is not), the library path must contain a slash, and `unset` or a `DOGMA_DEBUG_LOG` setting in the command makes it a write again. Writing DOGMA-PERMISSIONS.md stays blocked, and so does an unknown command or script that receives it as an argument
