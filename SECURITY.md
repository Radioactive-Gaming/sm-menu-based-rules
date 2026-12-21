# Security Policy

## Supported Versions

Only the latest major release of **Menu Based Rules (`sm-menu-based-rules`)** receives active security updates and bug
fixes.

| Version | Supported          |
|---------|--------------------|
| 2.4.x   | :white_check_mark: |
| < 2.4.0 | :x:                |

---

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues, discussions, or pull requests.**

If you discover a potential security issue (such as rules enforcement bypass, privilege/override bypass, cookie
timestamp tampering, chat/log injection, or denial-of-service vectors), please report it privately using one of the
following methods:

1. **GitHub Private Vulnerability Reporting (Preferred):**
    * Navigate to the [**Security** tab of this repository](https://github.com/Radioactive-Gaming/sm-menu-based-rules/).
    * Click **Report a vulnerability** to open a private security advisory with the maintainers.
2. **Direct Maintainer Contact:**
    * If private vulnerability reporting is unavailable, reach out directly to the repository maintainers via GitHub or
      AlliedModders before disclosing any details publicly.

### What to Include in Your Report

To help us investigate and resolve the issue quickly, please include:

* **Plugin Version & SourceMod Version** (e.g., `sm-menu-based-rules v2.4.0` on SourceMod `1.12.X`).
* **Game / Server Environment** (e.g., Team Fortress 2 on Debian 13.8).
* **Description of the Vulnerability** and its potential impact.
* **Step-by-Step Reproduction Instructions** or proof-of-concept configuration/commands.
* **Suggested Mitigation or Patch** (if available).

---

## Response & Disclosure Timeline

* **Acknowledgment:** We aim to acknowledge receipt of your report within **48 hours**.
* **Investigation & Patching:** We will work to validate the issue, develop a fix, and test it on a live server
  environment.
* **Coordinated Disclosure:** Once a patched release is published, we will credit you in the security advisory and
  release notes (unless you prefer to remain anonymous).

---

## Security Scope & Design Assumptions

When evaluating potential issues, please keep the following server trust boundaries in mind:

* **Trusted Administrators:** Server operators with RCON access, `ADMFLAG_ROOT` (`z`), `ADMFLAG_KICK` (`c`), or the
  `sm_showrules_bypass` override are considered trusted administrators.
* **Untrusted Players:** Connected game clients are treated as untrusted input sources (including player display names,
  chat triggers, `menuselect` inputs, menu cancellation events, `QueryClientConVar` responses, and unauthorized
  map-transition command attempts).
* **Bounded Deferrals & Dismissals:** Active players cannot evade mandatory prompts indefinitely. Panel dismissals
  (`0` / `MenuCancel_Exit` and non-navigation out-of-range `menuselect` slots) are capped at 3 per cycle, and guarded
  accidental `9` presses are capped at 1 re-prompt before triggering refusal enforcement, while valid page navigation
  keys (`6` and `7`) browse pages without resetting prompt timers. Chat-activity deferrals are capped at 3 per cycle,
  `!rules` cannot reset an already-visible prompt's timer, and confirmed map presence (`sessionActed`) enforces timeout
  kicks on the first expiration (and `cl_showtextmsg 0` display-failure policies when display failures occur) even if a
  player camps in Spectator or pauses movement.
* **Mandatory Join Preservation on `sm_showrules`:** Running `sm_showrules` on a player who still owes an initial rules
  agreement preserves mandatory join-enforcement kicks rather than downgrading the prompt to non-kicking mode.
* **ClientPrefs Cookie Integrity:** Agreement timestamps are persisted via the `CookieAccess_Protected` `showrules`
  cookie and validated against zero, non-numeric, and far-future timestamps (`0 < timestamp <= GetTime() + 300`,
  allowing a 300-second tolerance for minor NTP clock drift).
