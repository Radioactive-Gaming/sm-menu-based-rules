# Change Log

## v3.0.0 - 2026-12-27

### Added

- **SteamID64 Pluggable Database Storage (`sqlite` & `sql`):** Replaced legacy `clientprefs` (`AuthId_Steam2`) cookies with a dedicated `SteamID64`-keyed persistence layer (`src/scripting/rules_storage.inc`) supporting local SQLite3 databases (with WAL mode and `busy_timeout=5000` for multi-instance sharing or sidecar replication) and direct remote MariaDB/MySQL or PostgreSQL servers via `databases.cfg`.
- **Least-Privilege Remote SQL & Fail-Open Outage Protection:** Remote `sql` mode requires only `SELECT`, `INSERT`, and `UPDATE` privileges at runtime (never executing DDL statements) using standalone DBA schemas (`sql/schema_mysql.sql` and `sql/schema_pgsql.sql`), and automatically fails open with rate-limited administrator alerts if the database becomes unreachable.
- **Console & Keybind Command (`sm_rules`):** Registered `RegConsoleCmd("sm_rules", ...)` alongside automatic `!rules` / `/rules` chat triggers while retaining passive `say` / `say_team` activity tracking.
- **Sidecar NDJSON Audit Log & Error Diagnostics:** Added `src/scripting/rules_audit.inc` (`sm_showrules_audit_log` and `sm_showrules_server_id`, auto-detecting the game server's `SteamID64` via `GetServerAuthId`) to record interactive rules acceptances and denials in append-only `.jsonl` format while routing unexpected non-interactive kicks to SourceMod's standard error log.
- **Full Source Engine / SourceMod Language Coverage (33 Languages):** Added localized `showrules.phrases.txt` and `showrulesdata.phrases.txt` files across all 32 non-English SourceMod language directories (`src/translations/<lang>/`) with `"en"` master files at the root.

### Changed

- **Ground-Up State-Machine Architecture:** Rewrote the plugin from scratch around an explicit per-client lifecycle state machine (`Phase_Idle`, `Phase_Queued`, `Phase_PanelOpen`, `Phase_HudVerify`, and `Phase_KickPending`) driven by a single unified 1.0-second evaluator, replacing overlapping per-client timers and boolean flag combinations while preserving compatibility with existing ConVars and translation files.
- **Modular Source Layout:** Split the codebase into focused modules (`src/scripting/sm-menu-based-rules.sp`, `src/scripting/rules_state.inc`, `src/scripting/rules_storage.inc`, and `src/scripting/rules_panel.inc`) and upgraded `mp_restartgame` detection to a `ConVar` change hook.

## v2.4.2 - 2026-12-27

### Changed

- **Cleaner Validation & Translation Scripts:** Broke down `scripts/lint_sourcepawn.py` and `scripts/validate_translations.py` into smaller, single-purpose helper functions and standardized formatting to 120-character lines.
- **Repository Metadata:** Added `.rg-repo.toml` to define the public game-plugin profile for Bash, Python, and SourcePawn.

### Fixed

- **Off-Box Header Downloads & Documentation Builds:** Fixed a duplicate `raw.` subdomain prefix and ShellCheck array warnings in `scripts/build.sh`, and ensured `build/docs` exists before running Doxygen in our build workflows.

### Security

- **Hardened GitHub Actions Workflows:** Wrapped long workflow commands and aligned our compile and release workflows with repository security standards.

## v2.4.1 - 2026-12-21

### Changed
- Adopted the shared `rg_utf8.inc` library (`RG_Utf8_CopyClamped`, `RG_Utf8_NeutralizeControls`, and `RG_Utf8_TrimIncomplete`) from `rg-sourcemod-libraries`, removing duplicated local UTF-8 sanitization and boundary trimming code.
- Added Doxygen docblocks to top-level macro definitions and `myinfo` in `src/scripting/sm-menu-based-rules.sp`.

### Fixed
- Updated `scripts/validate_translations.py` to support split-language translation subdirectories (`src/translations/<lang>/<name>.phrases.txt`) in addition to root `.phrases.txt` files.

## v2.4.0 - 2026-12-20

### Added

- **Broad Source Engine Game Support:** Automatically pauses rules enforcement during round ends, map changes, and
  intermissions across TF2, Counter-Strike: Source, Day of Defeat: Source, Half-Life 2: Deathmatch, Left 4 Dead 2,
  Insurgency, and No More Room in Hell.
- **Smart Activity & Combat Detection:** Waits until players finish loading team/class screens and step out of active
  combat before showing the !rules menu.
- **Chat Warning Before Hidden-HUD Kicks:** Warns players in chat if their game HUD text is turned off
  (`cl_showtextmsg 0`), advising them to re-enable it or type `!rules` and giving them one full retry cycle (at least 3
  attempts) before `sm_showrules_displayfailurekick` kicks them.
- **Live Admin Updates & Last-Second Agreement Grace:** Immediately cancels pending prompts and kicks if a player's
  admin permissions finish loading late, and lets players cancel a timeout kick if they press `4. Yes` right as the menu
  expires.
- **Automatic Multi-Page Rules Pagination:** Automatically splits longer rule sets across up to 5 pages with `6. Back`
  and `7. Next` navigation (showing `(page/total)` in the title) while keeping `4. Yes` and `9. No` accessible on every
  page without cutting off rule lines mid-sentence.
- **Long Rule Line Protection:** Safely trims overly long rule lines without splitting special or non-English characters
  so the `Yes` and `No` buttons are never cut off at the bottom of the menu.

### Changed

- **Weapon-Safe Disagree Key (`9`):** Moved the `No` option from key `5` to key `9` so pressing `5` during gameplay
  (such as Spy disguise kits, Engineer PDAs, or bomb slots) never causes an accidental kick.
- **Safer Kick Verification:** Double-checks that a player is still connected, alive, non-admin, outside intermission,
  out of combat, not chatting, and actively sending input right before executing a delayed kick.
- **Cleaner Code & Lower Server Overhead:** Simplified internal player state, timer, and menu cancellation handling into
  reusable helpers and cached repeated engine time and menu lookups to reduce per-tick server overhead.

### Fixed

- **Unintended Kicks for Spectators, Dead, Frozen & AFK Players:** Spectators, dead players waiting to respawn, frozen
  players (including round-start freeze time), and AFK or Alt-Tabbed players (or players in the Steam Overlay, console,
  or chat) are no longer kicked when the rules menu times out or cannot render.
- **Hidden Text-Reversal Character Filtering:** Strips hidden text-reversal characters and control codes from player
  names so players cannot spoof chat messages or server logs.
- **Competing Server Menus:** Re-queues the rules panel cleanly without penalizing the player or losing track of
  hidden-HUD warnings when another plugin menu (such as a map vote or RTV) interrupts it.
- **Other Source Games & Connecting Spectators:** Prevents false kicks on games or clients that do not support the
  `cl_showtextmsg` setting, ignores initial spectator spawns while a player is still loading in, and respects admin
  exemptions if a menu fails to display.
- **Admin-Forced Prompts, Cookie Re-Caching & Live Settings Changes:** Ensures players targeted by `sm_showrules` and
  exempt admins are never auto-kicked on timeout, prevents duplicate join evaluations if ClientPrefs re-caches cookies
  mid-session, prevents `No` (`9`) kicks after join enforcement is turned off, and cleanly resets queued prompts, kicks,
  and HUD warnings whenever plugin settings, admin permissions, teams, or rounds change.
- **Map Changes & SourceTV/Replay Bots:** Prevents false kicks during map changes and ignores SourceTV and Replay bots.
- **Close-Button Cookie Isolation, Re-Display Throttling & Queued `!rules` Safety:** Prevents pressing `4` (`Close`) on
  voluntary `!rules` / `/rules` panels or read-only informational panels from falsely saving an agreement cookie,
  throttles rapid menu re-displays when `0` is held down to prevent network flooding, waits until loading screens finish
  before `!rules` opens a queued prompt, and preserves admin-forced `sm_showrules` prompts interrupted during
  intermission.
- **Repeated Timeout Enforcement & HUD Check Resilience:** Enforces `sm_showrules_displayfailurekick` (or stops retrying
  cleanly when disabled) across repeated menu timeouts if HUD text (`cl_showtextmsg 0`) remains disabled after the
  warning grace cycle, re-checks HUD settings on deferred kicks, re-arms the chat warning if HUD text is turned back on
  or `sm_showrules` is run, and handles failed or unsupported client setting checks without getting stuck.
- **Map-Transition Prompt Preservation & Command Validation:** Automatically re-queues pending join or admin-forced
  prompts interrupted by a map change, validates map names and restart arguments so typos or blank commands do not pause
  enforcement, and ignores early movement ticks before a player finishes entering the game.
- **Accidental `9` / `0` Keypresses & Short Timers:** Re-shows the rules menu once instead of kicking if a player
  presses `9` within 2 seconds of the menu opening, during combat, while switching weapons, while holding
  movement/action keys, while checking the scoreboard, right after chatting, or while dead/spectating (kicking
  immediately when pressed deliberately while stationary), re-shows up to 3 times on `0` (`Exit`) or invalid menu keys,
  and guarantees at least 10 seconds to read the menu even if `sm_showrules_menutime` is set lower.

### Security

- **Limits on Menu Dismissals, Chat Delays & `!rules` Spam:** Prevented players from evading the rules indefinitely by
  spamming `!rules` to reset the menu timer, sending periodic chat messages (capped at 3 delays per prompt), repeatedly
  closing the menu with `0` or invalid menu keys (capped at 3 dismissals per prompt before treating it as a refusal), or
  triggering guarded accidental `9` presses (capped at 1 re-prompt), while keeping failed display counts intact across
  competing menu interruptions.
- **Active Spectator, Self-Kill & Movement-Pause Enforcement:** Tracks confirmed player presence across the map (with a
  5-second MOTD grace window in Spectator) so active players and Spectators with hidden HUD text cannot evade timeout or
  display-failure kicks by switching to Spectator, self-killing, or standing still right before the menu expires.
- **Mandatory Join Enforcement Preserved on `sm_showrules`:** Running `sm_showrules` on a new player who has not yet
  agreed to the rules preserves mandatory join-enforcement kicks rather than downgrading the prompt to a non-kicking
  display.
- **Protected `Yes` / `No` Menu Buttons:** Reserves enough space inside the menu payload so long rule lines never push
  the `4. Yes` and `9. No` buttons off the bottom of the screen.

## v2.3.1 - 2026-12-18

### Changed

- **Faster Cookie Checks:** Caches each player's stored agreement timestamp when they connect so the plugin does not
  re-query ClientPrefs cookies unnecessarily.
- **Map-Change & Mid-Game Disable Cleanup:** Automatically cleans up pending retry timers on map changes and immediately
  clears active rules prompts when `sm_showrules_enabled` is set to `0`.

### Fixed

- **Blocked Menu Retry Tracking:** Properly detects when a rules panel fails to render on a client and re-queues it so
  blocked prompts are retried instead of getting stuck.
- **Consistent Retry Counting:** Preserves the cumulative retry count across menu interruptions and failed display
  attempts so `sm_showrules_displayattempts` works reliably.
- **Close-Only Mode & Invalid Key Bypasses:** Requires players to press key `4` (`Close`) when
  `sm_showrules_showmenuoptions` is `0` and prevents out-of-range console `menuselect` commands from dismissing
  mandatory prompts.

## v2.3.0 - 2026-12-18

### Added

- **Weapon-Safe Panel Key Bindings (`4` & `5`):** Bound `Yes` (and `Close` in informational mode) to key `4` and `No` to
  key `5` so pressing keys `1`-`3` to switch weapons cannot accidentally decline the rules and trigger a kick.
- **Safe ConVar Upper Limits:** Added maximum limits to `sm_showrules_menutime` (`3600` seconds),
  `sm_showrules_displayattempts` (`200` attempts), and `sm_showrules_expiration` (`87600` hours / 10 years).
- **Duplicate Kick Prevention:** Ensures overlapping timeouts or menu cancellations only queue a single kick and log one
  audit entry per player.

### Changed

- **Lower Timer Overhead:** Caches player UserIDs on connect and plugin reload to reduce repeated lookups during menu
  polling.
- **Lighter Menu Payloads & Chat Broadcasts:** Formats only the menu options needed for the active mode, trims redundant
  spacer lines from the panel, and sends public disagreement notices only to connected human players.
- **Documentation (`README.md`):** Updated ConVar limits, key binding notes (`4` and `5`), compilation instructions, and
  test cases for `v2.3.0`.

### Fixed

- **Map-Change Intermission Reset:** Clears leftover intermission state when a new map starts so rule enforcement
  resumes properly after `changelevel` commands.
- **Close-Only Mode Cookie Saving:** Prevents `sm_showrules_showmenuoptions 0` (`Close`-only mode) from saving a rules
  acceptance cookie when a player closes the informational panel.
- **Spectator & Respawning Player Delivery:** Allows players on the Spectator team and dead players waiting to respawn
  to receive the rules panel instead of getting stuck in the retry queue.
- **Chat Command Handling:** Improved `!rules` and `/rules` chat parsing and prevented players with a pending kick from
  reopening the voluntary rules panel.

### Security

- **Expiration Overflow Protection:** Capped `sm_showrules_expiration` at `87600` hours so large expiration settings
  cannot overflow 32-bit math and make valid cookies appear expired.
- **Player Name Spoofing Protection:** Strips hidden Unicode text-reversal characters and ASCII control codes from
  player names before printing to chat or server logs.

## v2.2.2 - 2026-12-09

### Fixed

- **Compilation Compatibility:** Fixed a compile-time error introduced in v2.2.1 by replacing a missing team-count
  helper with standard team and observer checks.

## v2.2.1 - 2026-12-09

### Added

- **Admin Audit Logging:** Logs administrative actions whenever an admin forces the rules menu via `sm_showrules` or a
  player is kicked for declining or timing out.
- **Admin Override Support (`sm_showrules_bypass`):** Allows server operators to exempt specific groups or players via
  SourceMod overrides (defaults to generic admin flag `b`).
- **Deathmatch & Co-op Mod Support:** Supports single-team, deathmatch, and cooperative game modes when waiting for
  players to join and spawn.
- **Display Name Sanitization:** Strips control characters from player names safely across UTF-8 characters before
  printing to chat or server logs.

### Changed

- **SourceMod 1.12 Modernization:** Updated the plugin to modern SourceMod 1.12 APIs, formatting helpers, and map-safe
  timer flags.
- **Cleaner State Management:** Consolidated per-player and global plugin state with full cleanup when the plugin
  unloads.
- **Explicit Config File Target:** Configured auto-generated settings to write directly to
  `cfg/sourcemod/plugin.sm-menu-based-rules.cfg`.

### Fixed

- **Never-Expires Mode (`0`):** Fixed an issue where setting `sm_showrules_expiration` to `0` still prompted returning
  players on every join instead of exempting them.
- **Unassigned & Spectating Player Handling:** Prevented unassigned or spectating players from permanently bypassing the
  rules or causing infinite retry loops.
- **Menu Exit Bypass:** Closing a mandatory rules panel with `0` (`Exit`) no longer bypasses agreement without
  re-queuing the prompt.
- **Mid-Game Disable Cleanup:** Disabling `sm_showrules_enabled` mid-game now stops active retry timers and pending menu
  checks immediately.
- **Cookie Timing & Late-Load Evaluation:** Resolved race conditions between admin checks and cookie loading, and
  ensured connected players are evaluated when the plugin is loaded mid-map.
- **Voluntary `!rules` Interference:** Closing or interrupting a voluntary `!rules` panel no longer interferes with a
  newly opened mandatory rules prompt.
- **Corrupt Cookie Validation:** Rejected zero, corrupt, or future ClientPrefs timestamps so invalid cookies cannot
  grant an indefinite bypass.
- **Close-Only Mode Bypass:** Prevented invalid console `menuselect` commands from dismissing mandatory prompts in
  `Close`-only mode (`sm_showrules_showmenuoptions 0`).

## v2.2.0 - 2026-12-06

### Added

- **Team-Join Wait Logic:** Delays starting the rules menu timer until a player selects a team.
- **Player Rules Command (`!rules`):** Added a chat command allowing players to view the server rules on demand.

### Fixed

- **Missing Game-End Events:** Ensured rules prompts still function properly on maps or mods that do not fire standard
  game-end events.
- **Empty Server Crash:** Fixed a crash that could occur when the server was empty.

## v2.1.0 - 2026-12-05

### Changed

- **Version Bump:** Updated plugin version to `2.1.0`.
- **Typed ConVar Handles:** Switched settings tracking to strongly typed SourceMod ConVar handles.
- **Simplified Admin Command Handling:** Streamlined target processing for the `sm_showrules` admin command.
- **Improved Cookie Management:** Refined how rules acceptance cookies are read and stored.

### Fixed

- **Menu Visibility:** Fixed a bug that could prevent the rules menu panel from appearing.
- **Live ConVar Evaluation:** Improved performance when settings change and ensured all ConVars are properly monitored.
- **Timer Client Attribution & Safety:** Passed player UserIDs instead of raw slot indices to timers, preventing
  invalid-client crashes and ensuring reconnecting players are never kicked by another player's leftover timer.
- **String Buffer Truncation:** Fixed buffer sizing issues that could cut rule text short.
- **Multi-Stage Map Intermission Reset:** Properly cleared intermission state between rounds on multi-stage maps.
- **Unintended Non-Selection Kicks:** Fixed a bug where players could be kicked unintentionally without selecting the
  disagree option.

### Removed

- **Legacy Code Cleanup:** Removed deprecated ConVar flags and unused global variables.

## v2.0.2 - 2026-09-05

### Changed

- **Build Automation Naming:** Renamed the plugin source file to align with build and release automation standards.

## v2.0.1 - 2026-09-04

### Fixed

- **Whitespace & Code Restoration:** Converted tabs to spaces, cleaned up trailing whitespace, and restored missing
  lines of code.

## v2.0.0 - 2026-02-23

A major rewrite of the original plugin updating it to modern SourceMod standards with improved error reporting to server
logs and console.

### Added

- **Diagnostic Error Logging:** Added error detection and logging to file and console when unexpected conditions occur.
- **Explicit Constants:** Replaced implicit size checks with explicit constant definitions.

### Changed

- **Codebase Modernization:** Reformatted the codebase, reduced reliance on global variables, tightened function scopes,
  and removed duplicate logic.

### Fixed

- **Logic Collisions:** Resolved multiple conflicting conditions that could prevent the plugin from running properly.

### Removed

- **Join Sound Feature:** Removed legacy join sound playback options and code.

## v1.6.1 - 2026-02-21

### Changed

- **Config Naming Standards:** Updated auto-generated configuration naming to follow modern SourceMod conventions.

## v1.6.0 - 2026-02-21

### Changed

- **New-Style SourcePawn Syntax:** Migrated the plugin to modern transitional SourcePawn declarations.

### Fixed

- **Type Safety & Formatting:** Fixed type mismatches, standardized formatting, and added explicit return values to
  callback functions.

## v1.5.2 - 2026-02-21

### Fixed

- **Deprecated API Replacement:** Replaced legacy player-count and SteamID functions with modern SourceMod equivalents.

## v1.5.1 - 2008-10-29

### Changed

- **Dedicated Rules Translation File:** Moved server rule lines out of `showrules.phrases.txt` into
  `showrulesdata.phrases.txt` so plugin translation updates do not overwrite custom server rules.

## v1.5.0 - 2008-10-29

Automatically generates a configuration file in `cfg/sourcemod/`. Remove any `sm_showrules_*` settings from other config
files when upgrading.

### Added

- **Cookie-Based Agreement Expiration:** Saves a ClientPrefs timestamp when players agree to the rules so they are only
  prompted again after the configured number of hours has elapsed.
- **Join Sound Option:** Added support for playing an optional sound when clients connect to the server.

### Fixed

- **Translation Fixes:** Corrected formatting and phrase issues in the translation files.

### Removed

- **Deprecated Map-Change ConVar:** Removed `sm_showrules_showonmapchange` in favor of persistent cookie expiration.

## v1.4.0 - 2008-10-29

### Changed

- **Unpublished Version:** Version number skipped between `1.3.0` and `1.5.0` during the ClientPrefs rewrite.

## v1.3.0 - 2008-09-17

### Added

- **Kick Audit Logging:** Logs a message whenever a player is kicked for declining the rules.
- **Informational Close-Only Mode:** Allows displaying the rules with a single `Close` button instead of `Agree`/
  `Disagree` kick options.
- **Expanded Translations:** Added updated translation phrases to support informational mode and kick logging.

### Changed

- **Multi-Target Admin Command:** Updated `sm_showrules` to support `#userid` targets and multi-target filters.

## v1.2.0 - 2008-07-23

### Added

- **Menu Conflict Detection & Re-Queueing:** Waits for competing menus from other plugins or mods to close before
  showing the rules panel, and automatically re-queues the prompt if interrupted.
- **Configurable Retry Attempts:** Added a 3-second polling limit (default `20` attempts / 60 seconds) for displaying
  the !rules menu.
- **Blocked Menu Enforcement:** Added an option to kick players if the rules menu still cannot be displayed after
  reaching `sm_showrules_displayattempts`.

## v1.1.0 - 2008-07-18

### Added

- **Map-Change Grace Option:** Added an option to remember connected players across map changes so they are not
  re-prompted after a map transition.
- **End-of-Map SteamID Tracking:** Tracks players on the server at map end to skip re-prompting returning players when
  `sm_showrules_showonmapchange` is disabled.

### Fixed

- **Disconnect Timing Error:** Fixed a `GetClientName` not-connected error in `PanelHandler` and post-admin checks when
  a player disconnected or timed out while the rules menu was open.

## v1.0.0 - 2008-06-16

### Added

- **Initial Release:** First public release of Menu Based Rules for SourceMod (inspired by `sm_rules`), featuring
  automatic rules panels on connect, `Agree`/`Disagree` kick prompts, `sm_showrules` admin targeting, and
  `Showrules.ini` rule configuration.
