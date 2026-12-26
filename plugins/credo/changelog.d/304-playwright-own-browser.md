---
bump: minor
---

### Added

- One Playwright browser per session: `/credo:setup` (Step 4b) offers an own in-memory browser that
  closes after 10 idle minutes, so an idle session no longer locks out all others with "Browser is
  already in use". An optional second server `playwright-login` keeps saved logins in one fixed
  profile; one session at a time can use it, and the others are told which session holds it.
- RAM check before a new Playwright browser starts. When RAM is short (`resources.max_ram_percent`,
  on WSL also the Windows host), the call is denied and names the free RAM and the sessions with an
  open browser. A browser the session already has open is never held up. Switch off with
  `CREDO_BROWSER_GATE=off`.
- `credo-playwright.py status` lists the settings and every open Playwright browser with its session,
  age and memory.
