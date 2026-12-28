# Menu Based Rules

A SourceMod plugin that displays a configurable rules menu panel to players automatically upon joining a server or on
demand via chat and admin commands, persisting SteamID64-keyed agreement timestamps in SQLite3 or remote MariaDB/PostgreSQL.

## Features

- **Automatic Rules on Join:** Shows the server rules menu automatically to new or returning players after they finish
  loading, pass admin checks, and join a team — including Spectator.
- **Weapon-Safe Menu Keys:** Places **Yes** on key `4` and **No** on key `9` — or **Close** on key `4` in read-only mode
  so players switching weapons with keys `1`-`3` never decline the rules by accident.
- **Automatic Multi-Page Pagination:** Splits longer rule lists across up to 5 pages using **6. Back** and **7. Next**
  whenever total rule text exceeds Source's 511-byte radio panel limit, keeping **4. Yes** and **9. No** visible on
  every page without cutting off text.
- **Remembered Agreements:** Saves when a player accepts the rules so they are not prompted again until
  `sm_showrules_expiration` hours pass — or never, when set to `0`.
- **Interactive or Read-Only Modes:** Choose between required **4. Yes** / **9. No** prompts — `sm_showrules_showmenuoptions 1` or an informational **4. Close** panel — `sm_showrules_showmenuoptions 0`.
- **Chat & Admin Commands:** Players can view the rules anytime with `!rules` or `/rules`, and admins can send the rules
  menu to specific players with `sm_showrules`.
- **Smart Protection Against Unfair Kicks:**
    - **Loading & Team Screens:** Waits until players finish reading the MOTD and pick a team and class — with a 5-second
      grace period in games without class selection.
    - **Combat, Chat & Competing Menus:** Delays prompts and timeout kicks while players are fighting, typing in chat — up to 3 deferrals per prompt cycle, or using another plugin's menu.
    - **AFK & Presence Verification:** Never kicks frozen players or genuinely AFK joiners who have not yet moved or
      interacted in-game. Once a player confirms active presence on the map — including active Spectators after a
      5-second MOTD grace window, timeout kicks trigger after the full prompt duration elapses — at least 10 seconds
      even if they later switch to Spectator, self-kill, or pause movement.
    - **Round, Revival & Map Transitions:** Pauses kicks during valid round ends, intermissions, map changes, restarts,
      team swaps, deaths/in-place revivals, and plugin reloads, and automatically re-queues pending join or admin-forced
      prompts interrupted by a map transition.
    - **Accidental Keypress Protection:** Re-shows the rules menu up to 3 times if a player closes it with `0`, Exit, or
      sends an invalid menu selection — treating a 4th dismissal as a refusal, and re-shows it once if a player presses
      `9`, No, within 2 seconds of the menu opening, while switching weapons, moving/firing, during combat, while
      checking the scoreboard, right after chatting, or while dead or spectating. Pressing `9` deliberately while
      stationary to read the rules kicks immediately.
    - **Hidden HUD Text Warnings:** Checks if an active player — including active Spectators has disabled game HUD text `cl_showtextmsg 0` warns them once in chat to re-enable it or type `!rules`, and gives them a full retry cycle
      before enforcing a display-failure kick — resetting the warning if `cl_showtextmsg 1` is restored, and enforcing
      the configured failure policy across repeated timeouts if `cl_showtextmsg 0` remains disabled.
- **Full SourceMod Language Coverage (33 Languages):** Ships localized phrase files in `src/translations/<lang>/` for every language supported by SourceMod 1.12 (`ar`, `bg`, `chi`, `cze`, `da`, `de`, `el`, `en`, `es`, `fi`, `fr`, `he`, `hu`, `it`, `jp`, `ko`, `las`, `lt`, `lv`, `nl`, `no`, `pl`, `pt`, `pt_p`, `ro`, `ru`, `sk`, `sv`, `th`, `tr`, `ua`, `vi`, `zho`).
- **Admin Exemptions:** Automatically skips join prompts for admins — `ADMFLAG_GENERIC` or the `sm_showrules_bypass`
  override unless `sm_showrules_showtoadmins` is enabled.
- **Audit Logs & Name Safety:** Logs forced prompts and rule kicks to SourceMod logs, prevents duplicate kicks,
  validates saved timestamps against clock drift, and cleans hidden control characters from player names.

---

## Requirements

- **Game:** Team Fortress 2 — or compatible Source engine game
- **Server OS:** Debian 13.8, 64-bit, or compatible 64-bit Linux dedicated server host
- **SourceMod:** 1.12 or newer — 64-bit compliant, with `dbi.sqlite` or `dbi.mysql` / `dbi.pgsql` enabled

---

## Installation

1. Download the latest `sm-menu-based-rules-v*-sm1.12-linux-x64.tar.gz` release archive and `SHA256SUMS` from GitHub
   Releases — or compile from source on your build host.
2. Verify the archive checksum — `sha256sum -c SHA256SUMS` and extract `addons/` into your server's game directory — `addons/sourcemod/plugins/sm-menu-based-rules.smx` and `addons/sourcemod/translations/`.
3. Edit `addons/sourcemod/translations/showrulesdata.phrases.txt` to configure your server's rule lines — `Rule Line 1`
   through `Rule Line 10`.
4. Restart the server, change the map, or run `sm plugins load sm-menu-based-rules`.
5. Edit the auto-generated configuration file at `cfg/sourcemod/plugin.sm-menu-based-rules.cfg` as needed.

---

## ConVars

| ConVar                            | Default | Range / Values | Description                                                                                                                                                                                                                                |
|:----------------------------------|:--------|:---------------|:-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `sm_showrules_version`            | `3.0.0` | Read-only      | Displays the running version of Menu Based Rules.                                                                                                                                                                                          |
| `sm_showrules_enabled`            | `1`     | `0` or `1`     | Enables or disables the plugin — `1` = Enabled, `0` = Disabled.                                                                                                                                                                            |
| `sm_showrules_menutime`           | `120`   | `1` to `3600`  | Time in seconds to display the rules menu before it times out and kicks an active player — enforces a 10-second minimum display floor before timeout kicks can fire.                                                                       |
| `sm_showrules_showonjoin`         | `1`     | `0` or `1`     | Displays the rules menu automatically when clients join the server — `1` = Yes, `0` = No.                                                                                                                                                  |
| `sm_showrules_showtoadmins`       | `0`     | `0` or `1`     | Displays the rules menu on join to admins — `1` = Yes, `0` = No.                                                                                                                                                                           |
| `sm_showrules_displayattempts`    | `20`    | `1` to `200`   | Maximum number of 3-second retry attempts to display the rules menu before giving up.                                                                                                                                                      |
| `sm_showrules_displayfailurekick` | `1`     | `0` or `1`     | Kicks active clients — including active Spectators if the rules menu cannot be displayed and `cl_showtextmsg` is confirmed suppressed `0` after a chat warning and a follow-up retry cycle of at least 3 attempts — `1` = Yes, `0` = No. |
| `sm_showrules_showmenuoptions`    | `1`     | `0` or `1`     | Shows `4. Yes` / `9. No` agreement options instead of a single `4. Close` option — `1` = Agree/Disagree, `0` = Close only.                                                                                                                 |
| `sm_showrules_expiration`         | `24`    | `0` to `87600` | Hours before a previous rules agreement expires — `0` = Never expires, max `87600` hours / 10 years.                                                                                                                                       |
| `sm_showrules_storage`            | `sqlite` | `sqlite` or `sql` | Storage backend — `sqlite` (local SQLite3 with WAL mode for sidecar sync) or `sql` (remote MariaDB/PostgreSQL via `databases.cfg`).                                                                                                     |
| `sm_showrules_sqlite_db`          | `sm-menu-based-rules` | Filename stem | SQLite3 database name in `addons/sourcemod/data/sqlite/` when `sm_showrules_storage` is `sqlite`.                                                                                                                                          |
| `sm_showrules_db_config`          | `menu-based-rules` | Config section | Database configuration entry in `addons/sourcemod/configs/databases.cfg` when `sm_showrules_storage` is `sql`.                                                                                                                             |
| `sm_showrules_server_id`          | `""` (auto) | Server ID / SteamID64 | Server identifier stamped in sidecar audit logs — defaults to the game server's `SteamID64` via `GetServerAuthId` (falling back to `hostip:hostport` until Steam logon completes).                                                         |
| `sm_showrules_audit_log`          | `logs/sm-menu-based-rules-audit.jsonl` | Relative path | Path relative to `addons/sourcemod/` for the append-only NDJSON player action audit log (`""` = disabled).                                                                                                                            |

---

## Commands & Overrides

### Admin Commands

| Command                 | Flag                 | Description                                                                                                                                              |
|:------------------------|:---------------------|:---------------------------------------------------------------------------------------------------------------------------------------------------------|
| `sm_showrules <target>` | `ADMFLAG_KICK` `c` | Forces the rules menu to display for the specified player, s, — preserves mandatory join-enforcement kicks if the target has not yet agreed to the rules. |

### Player Chat Commands

| Trigger             | Access      | Description                                                                                                                                       |
|:--------------------|:------------|:--------------------------------------------------------------------------------------------------------------------------------------------------|
| `sm_rules` (`!rules` / `/rules`) | All players | Opens the server rules panel in voluntary read-only mode `4. Close` or re-displays an active or queued mandatory prompt if no kick is pending. |

### Admin Overrides

| Override              | Default Flag            | Description                                                                                   |
|:----------------------|:------------------------|:----------------------------------------------------------------------------------------------|
| `sm_showrules_bypass` | `ADMFLAG_GENERIC` `b` | Exempts matching players from automatic join prompts when `sm_showrules_showtoadmins` is `0`. |

---

## Database Storage & Least-Privilege SQL Setup

- **Local SQLite3 (`sm_showrules_storage "sqlite"`, default):** Automatically initializes `addons/sourcemod/data/sqlite/sm-menu-based-rules.sq3` in WAL mode (`PRAGMA busy_timeout = 5000`) for standalone servers, local multi-instance sharing, or sidecar replication.
- **Remote MariaDB / PostgreSQL (`sm_showrules_storage "sql"`):** Connects to the `menu-based-rules` entry in `addons/sourcemod/configs/databases.cfg`. Provision the table once as a privileged DBA using `addons/sourcemod/configs/sm-menu-based-rules/schema_mysql.sql` or `schema_pgsql.sql`, and grant only `SELECT`, `INSERT`, and `UPDATE` on `sm_rules_agreements` to the game server database user. If the database becomes unreachable, the plugin fails open and alerts online admins.

## Configuring Rules

Edit `addons/sourcemod/translations/showrulesdata.phrases.txt` (and any per-language files under `addons/sourcemod/translations/<lang>/showrulesdata.phrases.txt`) to define up to 10 rule lines — `Rule Line 1` through
`Rule Line 10`. Any line left blank `""` is automatically skipped when building the panel, and rule lists that exceed
one radio panel page automatically paginate with **6. Back** and **7. Next**:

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

1. Ensure SourceMod 1.12+ — `spcomp64` and its `include/` directory is available on your build host.
2. Run the automated GNU/Linux build and verification script from the repository root — optionally pass `--spcomp64` if
   `spcomp64` is not in `PATH`:
   ```bash
   ./scripts/build.sh --spcomp64 /path/to/sourcemod/scripting/spcomp64
   ```
3. Or run individual verification steps manually:
   ```bash
   # Validate translation key and format-specifier parity, Python 3.13+,
   python3 scripts/validate_translations.py src/translations

   # Compile with 64-bit SourcePawn compiler — warnings treated as errors
   /path/to/sourcemod/scripting/spcomp64 src/scripting/sm-menu-based-rules.sp -i/path/to/sourcemod/scripting/include -E -o sm-menu-based-rules.smx

   #, Optional, Generate and verify Doxygen HTML documentation into build/docs/html/
   doxygen Doxyfile
   ```

---

## Testing

### 1. Boot, Configuration & Late-Load Behavior

1. **Default Startup**
    - **Steps:** Load `sm-menu-based-rules.smx` with no existing `.cfg` file.
    - **Expected Result:** `cfg/sourcemod/plugin.sm-menu-based-rules.cfg` is auto-generated with all `sm_showrules_*`
      ConVars.
2. **Mid-Game Disable**
    - **Steps:** Set `sm_showrules_enabled 0` while players are queued in the 3-second retry loop.
    - **Expected Result:** All active retry timers are immediately canceled and no further rules prompts or kicks
      occur.
3. **Late-Load Safety**
    - **Steps:** Run `sm plugins load sm-menu-based-rules` while non-admin players are already in-game, then connect a
      new non-admin player.
    - **Expected Result:** Already-connected players are not disrupted by unexpected join-enforcement kicks mid-match,
      while newly connecting players are evaluated and prompted on join.

### 2. Join Flow, Cookies & Expiration

1. **New Player Agreement `4. Yes`**
    - **Steps:** Connect as a non-admin player with no saved `steamid64` agreement row, join a team, or Spectator, and press **4** **Yes**.
    - **Expected Result:** Acceptance message displays in chat and the current Unix timestamp is saved to the database for their `SteamID64`.
2. **Weapon-Switch Key Guard, `1`-`3`,**
    - **Steps:** Press number keys **1** **2** or **3** while the mandatory rules menu is displayed.
    - **Expected Result:** Keys `1`-`3` do not trigger agreement, disagreement, or panel dismissal.
3. **Multi-Page Rules Navigation — `7. Next` / `6. Back`**
    - **Steps:** Configure all 10 rule lines with multi-sentence rules exceeding one radio panel page, open the rules
      menu — both mandatory and via `!rules`, and browse pages using **7** **Next** and **6** **Back**.
    - **Expected Result:** Title displays `, 1/N,`, all 10 rule lines render completely across pages without mid-word
      truncation, **4. Yes** and **9. No** remain accessible on every page, and turning pages does not reset the prompt
      timeout or increment dismissal counts.
4. **Returning Player Within Window & Map Changes**
    - **Steps:** Reconnect within `sm_showrules_expiration` hours after accepting, and transition across map changes.
    - **Expected Result:** Rules menu does not appear on join or across map changes.
5. **Never-Expires Mode `0`**
    - **Steps:** Set `sm_showrules_expiration 0` and reconnect after previously accepting.
    - **Expected Result:** Player is exempted and the rules menu does not re-appear.
6. **Corrupt / Future Timestamp & NTP Drift**
    - **Steps:** Set a corrupt, `0` or non-numeric, or far-future timestamp in `sm_rules_agreements` and reconnect; separately
      test a timestamp within 300 seconds of server time.
    - **Expected Result:** Timestamps within 300 seconds of server time are honored; corrupt or far-future timestamps are
      rejected and the player is prompted again.
7. **Admin Bypass**
    - **Steps:** Connect as an admin — `b` flag or `sm_showrules_bypass` override with `sm_showrules_showtoadmins 0`,
      then test with `1`.
    - **Expected Result:** Exempted when set to `0`; prompted on join when set to `1`.

### 3. Enforcement, Anti-Evasion & Commands

1. **Disagree `9. No`**
    - **Steps:** Press **9** **No** while stationary and reading the menu — at least 2.0s after the menu appears.
      Separately test pressing **9** within 2.0s of the menu opening, while switching weapons, during combat, while
      holding movement/sprint/walk/attack/ability keys or `Tab`, right after chatting, or while dead or spectating.
    - **Expected Result:** Deliberate presses kick the player immediately and log a single audit entry. Accidental
      presses under any guarded condition re-display the rules menu once; a 2nd press kicks the player as an explicit
      refusal.
2. **Exit `0` & Timeout**
    - **Steps:** Press or hold **0** **Exit** while the rules menu is open. Separately let `sm_showrules_menutime`, at
      least 10s, expire while active outside combat and chat — including after spamming chat or `!rules`.
    - **Expected Result:** Pressing **0** re-displays the rules menu up to 3 times — throttled via the retry timer if
      pressed within 1 second and kicks on the 4th dismissal; spamming `!rules` or sending more than 3 chat messages
      does not reset or indefinitely defer timeout enforcement, kicking the active player once and logs a single audit
      entry.
3. **AFK, Overlay, Dead, Combat & Intermission Deferral**
    - **Steps:** Let the menu expire while genuinely AFK — before any confirmed map presence, frozen, or during
      round-end and map transitions — including connecting mid-map change or running an invalid `sm_map` command.
      Separately confirm active map presence `sessionActed` and then self-kill, pause movement, or switch to Spectator
      right before timeout, or reload the plugin mid-firefight.
    - **Expected Result:** Kicks and mid-combat popups are deferred for genuinely AFK joiners, frozen players, and
      active combat/transitions; once a player has confirmed active presence on the map, pausing movement, self-killing,
      or camping in Spectator no longer prevents timeout enforcement.
4. **Held Keys, Scoreboard, Spectator & Hidden HUD Text `cl_showtextmsg 0`**
    - **Steps:** Hold a movement key while Alt-Tabbed, tap `Tab` for the scoreboard, join Spectator without interacting
      beyond MOTD dismissal, or set `cl_showtextmsg 0` while active — alive or in Spectator across both send failures
      and repeated menu timeouts — testing both `sm_showrules_displayfailurekick 1` and `0`, as well as toggling
      `cl_showtextmsg 1` back after the warning.
    - **Expected Result:** Held keys, scoreboard checks, and idle Spectator joins never cause kicks. Active players — including active Spectators with `cl_showtextmsg 0` receive one chat warning first and a full retry cycle before
      enforcing a display-failure kick — or stopping retries when `displayfailurekick` is `0`, and restore the warning
      grace cycle if `cl_showtextmsg 1` is re-enabled.
5. **Competing Menus**
    - **Steps:** Open another plugin menu — such as `!settings` while the rules menu is open or during the 0.5-second
      kick delay.
    - **Expected Result:** The rules menu re-queues cleanly every 3 seconds without penalizing the player.
6. **Close-Only Mode & Live Settings Changes**
    - **Steps:** Set `sm_showrules_showmenuoptions 0` or `sm_showrules_showonjoin 0` while players are queued or viewing
      the menu, then press **4** **Close** or **9** **No**.
    - **Expected Result:** Queued enforcement clears immediately, pressing **9** does not kick, and pressing **4**
      closes the panel without saving a database agreement.
7. **Viewing Rules on Demand — `!rules` / `/rules`**
    - **Steps:** Type `!rules` and `/rules` in chat both before and after accepting the rules — including while
      `sm_showrules_showonjoin 0`, and press **4** **Close** on the read-only panel.
    - **Expected Result:** Re-opens the mandatory **Yes** / **No** menu once ready if a prompt is still pending, or
      opens the read-only **4. Close** panel without saving a database agreement when closed. Commands starting with `/`
      are hidden from public chat.
8. **Admin Force Prompt `sm_showrules`**
    - **Steps:** Run `sm_showrules <target>` from console or chat on both a player who has already agreed to the rules
      and an unverified player who has not yet agreed.
    - **Expected Result:** Shows the rules menu immediately and records an admin audit log entry; already-verified
      players are not auto-kicked on timeout/dismissal, while unverified players retain mandatory join-enforcement
      kicks.

---

## Authors

- *Originally created by [XARiUS] — https://forums.alliedmods.net/showthread.php?p=639481.*
- X8ETr1x
- TheOGCaptainUndies
