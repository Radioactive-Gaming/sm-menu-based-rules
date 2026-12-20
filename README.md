# Menu Based Rules (`sm-menu-based-rules`)

*Originally created by [XARiUS](https://alliedmods.net).*

A SourceMod plugin that displays a configurable rules menu panel to players automatically upon joining a server or on demand via chat and admin commands, persisting agreement timestamps via ClientPrefs cookies.

## Features
* **Automatic Rules Display on Join:** Automatically prompts new or returning players with the server rules panel once they pass admin checks, load ClientPrefs cookies, and select a team (including Spectator).
* **Weapon-Safe Panel Key Bindings:** Places `Yes` (`4`) and `No` (`9`) -- or `Close` (`4`) in read-only/close-only mode -- on keys `4` and `9` so players switching weapons with number keys `1`-`3` cannot accidentally dismiss or decline the rules.
* **ClientPrefs Cookie Expiration:** Persists rule acceptance timestamps (`showrules` cookie) so returning players are not prompted again until `sm_showrules_expiration` hours have elapsed (or never, when set to `0`).
* **Agree / Disagree or Read-Only Modes:** Display interactive `4. Yes` / `9. No` agreement choices (`sm_showrules_showmenuoptions 1`) that kick dissenting or timed-out players, or a single `4. Close` informational button (`sm_showrules_showmenuoptions 0`).
* **On-Demand Chat & Admin Commands:** Players can review the rules anytime with `!rules` or `/rules`, and admins can force the mandatory rules prompt onto specific players or target groups via `sm_showrules`.
* **Smart Menu Queueing & False-Positive Kick Protection:** Waits cleanly while a player is on MOTD/team/class VGUI screens (including a 5-second post-join VGUI/MOTD settle window in non-class Source mods such as CS:S, L4D2, and HL2DM), typing in chat, viewing another menu, dead on an active team, AFK/Alt-Tabbed (requiring live non-scoreboard button transitions, impulses, or alive active-team mouse movement past a sensor deadzone while ignoring Spectator cursor movement and `IN_SCORE` toggles), frozen or resetting across round/map/team-swap/respawn transitions and live plugin reloads, or awaiting ClientPrefs cookie loading—retrying every 3 seconds up to `sm_showrules_displayattempts` for active players whose clients block panels (`sm_showrules_displayfailurekick`).
* **Admin Bypass & Override Support:** Exempts admins (`ADMFLAG_GENERIC` or custom `sm_showrules_bypass` override) from automatic join prompts unless `sm_showrules_showtoadmins` is enabled.
* **Audit Logging & Input Hardening:** Emits SourceMod `LogAction()` entries for forced prompts and compliance kicks, deduplicates kick timers, validates cookie timestamps against corruption or clock skew, and strips ASCII control characters and Unicode bidirectional formatting overrides from player names before broadcasting or logging.

---

## Requirements
* **Game:** Team Fortress 2 (or compatible Source engine game)
* **SourceMod:** 1.12 or newer (64-bit compliant, with the `clientprefs` extension enabled)

---

## Installation
1. Download or compile `sm-menu-based-rules.smx`.
2. Place `sm-menu-based-rules.smx` into `addons/sourcemod/plugins/`.
3. Copy `showrules.phrases.txt` and `showrulesdata.phrases.txt` into `addons/sourcemod/translations/`.
4. Edit `addons/sourcemod/translations/showrulesdata.phrases.txt` to configure your server's rule lines (`Rule Line 1` through `Rule Line 10`).
5. Restart the server, change the map, or run `sm plugins load sm-menu-based-rules`.
6. Edit the auto-generated configuration file at `cfg/sourcemod/plugin.sm-menu-based-rules.cfg` as needed.

---

## ConVars

| ConVar | Default | Range / Values | Description |
| :--- | :--- | :--- | :--- |
| `sm_showrules_version` | `2.3.2` | Read-only | Displays the running version of Menu Based Rules. |
| `sm_showrules_enabled` | `1` | `0` or `1` | Enables or disables the plugin (`1` = Enabled, `0` = Disabled). |
| `sm_showrules_menutime` | `120` | `1` to `3600` | Time in seconds to display the rules menu before it times out and kicks the client. |
| `sm_showrules_showonjoin` | `1` | `0` or `1` | Displays the rules menu automatically when clients join the server (`1` = Yes, `0` = No). |
| `sm_showrules_showtoadmins` | `0` | `0` or `1` | Displays the rules menu on join to admins (`1` = Yes, `0` = No). |
| `sm_showrules_displayattempts` | `20` | `1` to `200` | Maximum number of 3-second retry attempts to display the rules menu before giving up. |
| `sm_showrules_displayfailurekick` | `1` | `0` or `1` | Kicks the client if the rules menu cannot be displayed within `sm_showrules_displayattempts` (`1` = Yes, `0` = No). |
| `sm_showrules_showmenuoptions` | `1` | `0` or `1` | Shows `4. Yes` / `9. No` agreement options instead of a single `4. Close` option (`1` = Agree/Disagree, `0` = Close only). |
| `sm_showrules_expiration` | `24` | `0` to `87600` | Hours before a previous rules agreement expires (`0` = Never expires, max `87600` hours / 10 years). |

---

## Commands & Overrides

### Admin Commands

| Command | Flag | Description |
| :--- | :--- | :--- |
| `sm_showrules <#userid\|name>` | `ADMFLAG_KICK` (`c`) | Forces the mandatory rules menu to display for the specified player(s). |

### Player Chat Commands

| Trigger | Access | Description |
| :--- | :--- | :--- |
| `!rules` / `/rules` | All players | Opens the server rules panel in voluntary read-only mode (`4. Close`) unless a mandatory prompt or pending kick is active. |

### Admin Overrides

| Override | Default Flag | Description |
| :--- | :--- | :--- |
| `sm_showrules_bypass` | `ADMFLAG_GENERIC` (`b`) | Exempts matching players from automatic join prompts when `sm_showrules_showtoadmins` is `0`. |

---

## Configuring Rules (`showrulesdata.phrases.txt`)
Edit `addons/sourcemod/translations/showrulesdata.phrases.txt` to define up to 10 rule lines (`Rule Line 1` through `Rule Line 10`). Any line left blank (`""`) is automatically skipped when building the panel:

```text
"Phrases"
{
    "Rule Line 1"
    {
        "en"        "1. Respect all players and staff."
    }
    "Rule Line 2"
    {
        "en"        "2. No cheating, exploiting, or griefing."
    }
    "Rule Line 3"
    {
        "en"        ""
    }
}
```

---

## Compiling from Source
1. Ensure SourceMod 1.12+ (`spcomp64` and its `include/` directory) is available on your build host.
2. From the repository root, run the 64-bit SourcePawn compiler:
   ```bash
   /path/to/sourcemod/scripting/spcomp64 src/scripting/sm-menu-based-rules.sp -i/path/to/sourcemod/scripting/include -o sm-menu-based-rules.smx
   ```

---

## Testing
### 1. Boot, Configuration & Late-Load Behavior

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **Default Startup** | Load `sm-menu-based-rules.smx` with no existing `.cfg` file. | `cfg/sourcemod/plugin.sm-menu-based-rules.cfg` is auto-generated with all `sm_showrules_*` ConVars. |
| **Mid-Game Disable** | Set `sm_showrules_enabled 0` while players are queued in the 3-second retry loop. | All active retry timers are immediately cancelled and no further rules prompts or kicks occur. |
| **Late-Load Evaluation** | Run `sm plugins load sm-menu-based-rules` while non-admin players without valid cookies are in-game. | Existing players have their ClientPrefs cookies checked and receive the mandatory rules prompt. |

### 2. Join Flow, Cookies & Expiration

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **New Player Agreement (`4. Yes`)** | Connect as a non-admin player with no `showrules` cookie, join a team (or Spectator), and press **4** (**Yes**). | Acceptance message displays in chat and the current Unix timestamp is saved to the `showrules` cookie. |
| **Weapon-Switch Key Guard (`1`-`3`)** | Press number keys **1**, **2**, or **3** while the mandatory rules menu is displayed. | Keys `1`-`3` do not trigger agreement, disagreement, or panel dismissal. |
| **Returning Player Within Window** | Reconnect within `sm_showrules_expiration` hours after accepting. | Rules menu does not appear on join. |
| **Never-Expires Mode (`0`)** | Set `sm_showrules_expiration 0` and reconnect after previously accepting. | Player is exempted and the rules menu does not re-appear. |
| **Corrupt / Future Timestamp** | Set a corrupt (`0` or non-numeric) or future timestamp in ClientPrefs and reconnect. | Invalid cookie is rejected and the player is prompted to accept the rules again. |
| **Admin Bypass** | Connect as an admin (`b` flag or `sm_showrules_bypass` override) with `sm_showrules_showtoadmins 0`, then test with `1`. | Exempted when set to `0`; prompted on join when set to `1`. |

### 3. Enforcement, Anti-Evasion & Commands

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **Disagree (`9. No`) & Timeout** | Wait at least 1.5 seconds after the menu renders, then press **9** (**No**); separately test letting `sm_showrules_menutime` expire while active in-game. | Client is kicked once with the translated disagreement reason and a single `LogAction()` entry is recorded. |
| **AFK, Dead, Team-Swap & Intermission Deferral** | Let `sm_showrules_menutime` expire while AFK (no input during the menu), dead on an active team, swapped/auto-balanced between teams, freshly respawned, or during round-end/scoreboard intermission. | Kick is deferred and the rules menu re-queues safely until the player is alive and sends fresh input in-game. |
| **Alt-Tab, Scoreboard, Toggle Keys & Chat Typing** | Hold `+voicerecord`, Alt-Tab while holding a movement key, tap `Tab` (`IN_SCORE`), or move the Spectator mouse cursor over MOTD/VGUI screens and let `sm_showrules_menutime` expire; separately open chat (`messagemode`) while the panel is queued. | Static held keys, scoreboard checks, Spectator cursor movement, and chat typing do not trigger false timeout or `MenuCancel_NoDisplay` kicks. |
| **Panel Exit & Menu Interruption** | Press `0` (Exit) or open another plugin menu (`!settings`) to interrupt the mandatory rules panel. | `displayCount` resets (confirming panel delivery) and the mandatory prompt re-queues cleanly every 3 seconds until accepted or declined. |
| **Close-Only Mode (`0`)** | Set `sm_showrules_showmenuoptions 0`, prompt a player, and press **4** (**Close**). | Panel closes cleanly without writing a rules agreement timestamp cookie. |
| **Voluntary View (`!rules` / `/rules`)** | Type `!rules` and `/rules` in chat (or unquoted `say /rules` in console) after accepting the rules. | Opens the read-only rules panel with a single **4. Close** option; `/rules` is suppressed from public chat. |
| **Admin Force Prompt (`sm_showrules`)** | Run `sm_showrules <target>` in console or chat (including while target is viewing `!rules`). | Forces the rules prompt onto the target without auto-kicking on timeout/display failure, and records a `LogAction()` audit entry. |

---

## Authors
* XARiUS
* X8ETr1x
* TheOGCaptainUndies
