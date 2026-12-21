# Menu Based Rules

A SourceMod plugin that displays a configurable rules menu panel to players automatically upon joining a server or on demand via chat and admin commands, persisting agreement timestamps via ClientPrefs cookies.

## Features
- **Automatic Rules Display on Join:** Automatically prompts new or returning players with the server rules panel once they pass admin checks, load ClientPrefs cookies, and select a team (including Spectator).
- **Weapon-Safe Panel Key Bindings:** Places `Yes` (`4`) and `No` (`9`) -- or `Close` (`4`) in read-only/close-only mode -- on keys `4` and `9` so players switching weapons with number keys `1`-`3` cannot accidentally dismiss or decline the rules.
- **ClientPrefs Cookie Expiration:** Persists rule acceptance timestamps (`showrules` cookie) so returning players are not prompted again until `sm_showrules_expiration` hours have elapsed (or never, when set to `0`).
- **Agree / Disagree or Read-Only Modes:** Display interactive `4. Yes` / `9. No` agreement choices (`sm_showrules_showmenuoptions 1`) that kick dissenting or timed-out players, or a single `4. Close` informational button (`sm_showrules_showmenuoptions 0`).
- **On-Demand Chat & Admin Commands:** Players can review the rules anytime with `!rules` or `/rules`, and admins can force the mandatory rules prompt onto specific players or target groups via `sm_showrules`.
- **Smart Queueing & Kick Protection:** Holds off on showing panels or enforcing kicks until a player is actively playing:
  - **VGUI & MOTD Screens:** Waits for team and class selection (ignoring Unassigned/Spectator observer connect spawns), plus a 5-second settle window on join in games without class selection.
  - **Combat, Chat & Menus:** Pauses prompts and timeout kicks during gunfights, chat typing, or when another plugin menu is open.
  - **AFK, Overlays & Spectators:** Never kicks Spectators, dead players, or frozen clients; requires active mouse movement, impulse commands, or button state transitions (ignoring static held/Alt-Tab keys) within 5 seconds of timeout and at least the full panel display duration (10-second minimum floor).
  - **Round & Map Transitions:** Pauses kicks during round-end humiliation, intermission, `changelevel` / `map` / `sm_map` / `mp_restartgame` transitions, team swaps, and plugin reloads, and keeps completed join-check state across map changes.
  - **Accidental Key Guards:** Re-displays the mandatory panel if key `0` (`Exit`) is pressed, or if key `9` (`No`) is pressed within 1.5 seconds of display, during combat, while holding active movement/action/weapon/zoom/scoreboard (`IN_SCORE`) buttons, within 2 seconds of chatting, while dead, in Spectator, or still transitioning through team/class VGUI screens, or without confirmed alive gameplay input within the preceding 1.5 seconds.
  - **Hidden HUD Detection (`cl_showtextmsg`):** Queries and re-verifies `cl_showtextmsg` on timeout and display failures, warns players once in chat if radio text is turned off, defers kicks during transient VGUI overlays, on mods/clients where `cl_showtextmsg` is unavailable or protected, or if `cl_showtextmsg 1` is re-enabled after the warning cycle, and resets HUD query state whenever enforcement ConVars, admin privileges, teams, or rounds change.
- **Admin Bypass & Override Support:** Exempts admins (`ADMFLAG_GENERIC` or custom `sm_showrules_bypass` override) from automatic join prompts unless `sm_showrules_showtoadmins` is enabled.
- **Audit Logging & Input Hardening:** Emits SourceMod `LogAction()` entries for forced prompts and compliance kicks, deduplicates kick timers, validates cookie timestamps against corruption or clock skew, and strips ASCII control characters and Unicode bidirectional formatting overrides from player names before broadcasting or logging.

---

## Requirements
- **Game:** Team Fortress 2 (or compatible Source engine game)
- **SourceMod:** 1.12 or newer (64-bit compliant, with the `clientprefs` extension enabled)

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
| `sm_showrules_menutime` | `120` | `1` to `3600` | Time in seconds to display the rules menu before it times out and kicks an active player (enforces a 10-second minimum display floor before timeout kicks can fire). |
| `sm_showrules_showonjoin` | `1` | `0` or `1` | Displays the rules menu automatically when clients join the server (`1` = Yes, `0` = No). |
| `sm_showrules_showtoadmins` | `0` | `0` or `1` | Displays the rules menu on join to admins (`1` = Yes, `0` = No). |
| `sm_showrules_displayattempts` | `20` | `1` to `200` | Maximum number of 3-second retry attempts to display the rules menu before giving up. |
| `sm_showrules_displayfailurekick` | `1` | `0` or `1` | Kicks alive active-team clients if the rules menu cannot be displayed and `cl_showtextmsg` is confirmed suppressed (`0`) after a chat warning and a follow-up retry cycle of at least 3 attempts (`1` = Yes, `0` = No). |
| `sm_showrules_showmenuoptions` | `1` | `0` or `1` | Shows `4. Yes` / `9. No` agreement options instead of a single `4. Close` option (`1` = Agree/Disagree, `0` = Close only). |
| `sm_showrules_expiration` | `24` | `0` to `87600` | Hours before a previous rules agreement expires (`0` = Never expires, max `87600` hours / 10 years). |

---

## Commands & Overrides

### Admin Commands

| Command | Flag | Description |
| :--- | :--- | :--- |
| `sm_showrules <target>` | `ADMFLAG_KICK` (`c`) | Forces the mandatory rules menu to display for the specified player(s). |

### Player Chat Commands

| Trigger | Access | Description |
| :--- | :--- | :--- |
| `!rules` / `/rules` | All players | Opens the server rules panel in voluntary read-only mode (`4. Close`), or re-displays an active or queued mandatory prompt if no kick is pending. |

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

1. **Default Startup**
   - **Steps:** Load `sm-menu-based-rules.smx` with no existing `.cfg` file.
   - **Expected Result:** `cfg/sourcemod/plugin.sm-menu-based-rules.cfg` is auto-generated with all `sm_showrules_*` ConVars.
2. **Mid-Game Disable**
   - **Steps:** Set `sm_showrules_enabled 0` while players are queued in the 3-second retry loop.
   - **Expected Result:** All active retry timers are immediately cancelled and no further rules prompts or kicks occur.
3. **Late-Load Evaluation**
   - **Steps:** Run `sm plugins load sm-menu-based-rules` while non-admin players without valid cookies are in-game.
   - **Expected Result:** Existing players have their ClientPrefs cookies checked and receive the mandatory rules prompt.

### 2. Join Flow, Cookies & Expiration

1. **New Player Agreement (`4. Yes`)**
   - **Steps:** Connect as a non-admin player with no `showrules` cookie, join a team (or Spectator), and press **4** (**Yes**).
   - **Expected Result:** Acceptance message displays in chat and the current Unix timestamp is saved to the `showrules` cookie.
2. **Weapon-Switch Key Guard (`1`-`3`)**
   - **Steps:** Press number keys **1**, **2**, or **3** while the mandatory rules menu is displayed.
   - **Expected Result:** Keys `1`-`3` do not trigger agreement, disagreement, or panel dismissal.
3. **Returning Player Within Window & Map Changes**
   - **Steps:** Reconnect within `sm_showrules_expiration` hours after accepting, and transition across map changes.
   - **Expected Result:** Rules menu does not appear on join or across map changes.
4. **Never-Expires Mode (`0`)**
   - **Steps:** Set `sm_showrules_expiration 0` and reconnect after previously accepting.
   - **Expected Result:** Player is exempted and the rules menu does not re-appear.
5. **Corrupt / Future Timestamp & NTP Drift**
   - **Steps:** Set a corrupt (`0` or non-numeric) or far-future timestamp in ClientPrefs and reconnect; separately test a timestamp within 300 seconds of server time.
   - **Expected Result:** Timestamps within 300 seconds of server time are honored; corrupt or far-future cookies are rejected and the player is prompted again.
6. **Admin Bypass**
   - **Steps:** Connect as an admin (`b` flag or `sm_showrules_bypass` override) with `sm_showrules_showtoadmins 0`, then test with `1`.
   - **Expected Result:** Exempted when set to `0`; prompted on join when set to `1`.

### 3. Enforcement, Anti-Evasion & Commands

1. **Disagree (`9. No`)**
   - **Steps:** While alive on an active team outside combat, with no movement/action/weapon/zoom/scoreboard (`IN_SCORE`) buttons held, more than 2s after chatting, with confirmed gameplay input within the last 1.5s, and at least 1.5s after display, press **9** (**No**); separately test pressing **9** within 1.5s of display, during combat, while holding movement/attack/zoom/weapon/`Tab` keys, within 2s of chatting, while dead/spectating/in team-class VGUI, or after going idle for >1.5s.
   - **Expected Result:** Confirmed presses kick the client once with the translated disagreement reason and a single `LogAction()` entry; accidental presses under any guarded condition re-display the panel instead of kicking.
2. **Exit (`0`) & Timeout**
   - **Steps:** Press **0** (**Exit**) while the mandatory panel is open; separately let `sm_showrules_menutime` (>= 10s) expire while alive, visibly prompted, outside combat/chat, and active within the last 5 seconds.
   - **Expected Result:** Pressing **0** re-displays the mandatory panel; timeout kicks an active player once with a single `LogAction()` entry.
3. **AFK, Overlay, Dead, Combat & Intermission Deferral**
   - **Steps:** Let `sm_showrules_menutime` expire while AFK, Alt-Tabbed, frozen (`mp_freezetime`), in Steam Overlay/console/chat (no input within 5 seconds of timeout), dead on an active team, swapped/auto-balanced, or during round-end/`changelevel`/`map`/`sm_map`/`mp_restartgame` transitions; separately test late-loading mid-combat.
   - **Expected Result:** Kick or mid-combat popup is deferred and the rules menu re-queues safely until the player is alive, out of combat, and active in-game.
4. **Alt-Tab, Scoreboard, Spectator & HUD Suppression (`cl_showtextmsg 0`)**
   - **Steps:** Hold `+voicerecord`, Alt-Tab while holding a movement key, tap `Tab` (`IN_SCORE`), let the menu time out in Spectator, test on a mod/client without `cl_showtextmsg`, or set `cl_showtextmsg 0` while alive (testing both `sm_showrules_displayfailurekick 1` and `0`, as well as re-enabling `cl_showtextmsg 1` after the warning).
   - **Expected Result:** Static held keys, scoreboard checks, Spectator timeouts, and missing/protected `cl_showtextmsg` ConVars never trigger kicks; `cl_showtextmsg 0` sends a localized chat warning first, verifies `cl_showtextmsg` across at least 3 follow-up attempts before enforcing `sm_showrules_displayfailurekick` (deferring if `cl_showtextmsg 1` is restored, or stopping retries when set to `0`).
5. **Menu Interruption**
   - **Steps:** Open another plugin menu (`!settings`) to interrupt the mandatory rules panel (or during the 0.5s kick delay window).
   - **Expected Result:** `displayCount` resets and the mandatory prompt re-queues cleanly every 3 seconds until accepted or declined.
6. **Close-Only Mode (`0`)**
   - **Steps:** Set `sm_showrules_showmenuoptions 0` or `sm_showrules_showonjoin 0` live (including while players are queued in the retry loop or viewing the panel), prompt a player, and press **4** (**Close**) or **9** (**No**).
   - **Expected Result:** Non-forced retry timers and HUD query flags reset immediately when disabled live, pressing **9** does not kick when join enforcement or options are disabled, and pressing **4** closes the panel cleanly without writing a rules agreement timestamp cookie.
7. **Voluntary View (`!rules` / `/rules`)**
   - **Steps:** Type `!rules` and `/rules` in chat (or unquoted `say /rules` in console) both while a mandatory prompt is active/queued and after accepting the rules.
   - **Expected Result:** Re-displays the mandatory Agree/Disagree panel when a mandatory prompt is active or queued; opens the read-only rules panel with a single **4. Close** option once accepted; `/rules` is suppressed from public chat.
8. **Admin Force Prompt (`sm_showrules`)**
   - **Steps:** Run `sm_showrules <target>` in console or chat (including while target is viewing `!rules` or an active join prompt).
   - **Expected Result:** Immediately replaces any active rules panel on the target without auto-kicking on timeout/display failure, and records a `LogAction()` audit entry.

---

## Authors
- *Originally created by [XARiUS](https://forums.alliedmods.net/showthread.php?p=639481).*
- X8ETr1x
- TheOGCaptainUndies
