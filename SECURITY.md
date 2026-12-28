# Security Policy

## Supported Versions

Only the latest major release of **Menu Based Rules** receives active security updates and bug fixes.

| Version | Supported |
| :--- | :--- |
| 3.0.x | Yes |
| < 3.0.0 | No |

---

## Reporting a Vulnerability

Please do not report security vulnerabilities through public GitHub issues, discussions, or pull requests. If you discover a potential security issue—such as rules enforcement bypasses, permission bypasses, cookie timestamp tampering, chat or log injection, or denial-of-service bugs—please report it privately:

1. **GitHub Private Vulnerability Reporting:** Open the [**Security** tab of this repository](https://github.com) and click **Report a vulnerability** to start a private advisory with the maintainers.
2. **Direct Maintainer Contact:** If private reporting is unavailable, message the maintainers directly on GitHub or AlliedModders before sharing details publicly.

### Helpful Details to Include

* **Plugin & SourceMod Versions:** Include your exact setup, such as `sm-menu-based-rules v3.0.0` on SourceMod `1.12.X`.
* **Server Environment:** Note your game and operating system, such as Team Fortress 2 on Debian 13.8.
* **Summary & Impact:** Explain what goes wrong and how an attacker could abuse it.
* **Reproduction Steps:** Share the exact commands, player actions, or configurations needed to trigger the bug.
* **Suggested Fix:** Include a patch or mitigation idea if you have one.

---

## Response & Disclosure Timeline

* **Initial Reply:** Within **48 hours** of your report.
* **Investigation & Fix:** We will reproduce the issue, build a fix, and test it on a live server.
* **Coordinated Release:** Once a patched version is live, we will credit you in the security advisory and release notes unless you prefer to remain anonymous.

---

## Security Scope & Design Assumptions

Please keep these server trust boundaries in mind when evaluating potential issues:

* **Trusted Administrators:** Server operators with RCON access, root flag `z`, kick flag `c`, or the `sm_showrules_bypass` override are trusted administrators.
* **Untrusted Players:** Connected game clients are treated as untrusted input across player names, chat triggers, menu selections, panel dismissals, client setting queries, and unauthorized map-change commands.
* **Bounded Deferrals & Dismissals:** Active players cannot evade mandatory rules prompts indefinitely. Panel dismissals and invalid menu keys are capped at 3 per cycle, guarded accidental `9` presses are capped at 1 re-prompt before enforcing a refusal kick, and chat deferrals are capped at 3 per cycle. Valid page navigation keys `6` and `7` turn pages without resetting prompt timers, `!rules` cannot reset an active prompt's timer, and confirmed map presence enforces timeout and hidden-HUD policies even if a player switches to Spectator or pauses movement.
* **Mandatory Join Enforcement on `sm_showrules`:** Running `sm_showrules` on a player who still owes an initial rules agreement preserves mandatory join-enforcement kicks rather than downgrading the prompt to a non-kicking display.
* **ClientPrefs Cookie Integrity:** Agreement timestamps are saved in the protected `showrules` cookie and validated against zero, non-numeric, and far-future values, allowing a 300-second window for minor clock drift.
