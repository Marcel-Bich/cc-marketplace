---
bump: minor
---

### Added

- `credo-cleanup.py own-rm` removes a directory a Bash command of the session created on a
  Windows drive under WSL (drvfs, no birth time), or a path inside it. One bounded, read-only
  PowerShell call (`credo-win-ctimes.ps1`, Windows PowerShell from `C:\Windows\System32`, 60 s,
  at most 200000 entries, `\\?\` paths so over 260 characters work) lists the NTFS creation
  times: the directory's own must lie inside the creating call's window (clocks compared during
  the call), every entry must be at least as new as the directory, the only reparse points
  allowed inside are symlinks WSL made (LX symlinks and NT symlinks, also to a directory, so a
  venv goes; removed as links, never followed; a junction, mount point or cloud placeholder
  refuses the tree), and the WSL walk must see exactly the listed
  entries with unchanged inodes; all #252 rules still apply. The delete goes through drvfs and
  removes only the proven inodes. Interop down, a timeout or an unreadable listing stays
  report-only with the reason
- The ledger records the creating call's window (`call`) for creations without a birth time
  (drvfs); their ambiguity check covers every other call open during the whole window
