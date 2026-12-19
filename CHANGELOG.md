# Change Log

## [2.3.1] 2026-12-18

### Changed
- **Cached Agreement Timestamps (`Player.agreedTimestamp`):** Replaced `bool cookieExists` with `int agreedTimestamp` on `Player` so `EvaluateClientJoinRules()` reuses the timestamp read during `OnClientCookiesCached()` without a duplicate `Cookie.GetInt()` native call.
- **Retry Timer Map-Change Safety:** Added `TIMER_FLAG_NO_MAPCHANGE` to `Player.StartRetryTimer()` and cleared `mandatoryActive` on all slots when `sm_showrules_enabled` is set to `0`.

### Fixed
- **Failed `panel.Send()` Handling:** Checked the boolean return value of `panel.Send()` in `ShowRulesMenu()` so failed mandatory panel sends increment `displayCount` and re-queue via `StartRetryTimer(false)` instead of leaving `mandatoryActive` stuck `true`.
- **Preserve Retry Attempts Across Timer Handoffs:** Cleared only `g_Player[client].retryTimer = null` in `Timer_CheckForMenu()` before calling `ShowRulesMenu()` so cumulative `displayCount` attempts are preserved across failed sends and menu interruptions.
- **Enforce Key `4` in Close-Only Mode & Block Out-of-Range `menuselect` Bypasses:** Required `param2 == 4` to dismiss a mandatory close-only panel (`sm_showrules_showmenuoptions 0`) and routed any out-of-range `MenuAction_Select` key values back through the retry counter.


## [2.3.0] 2026-12-18

### Added
- **Weapon-Safe Panel Key Bindings (`4` & `5`):** Bound `Yes` (and `Close` in voluntary/close-only mode) to key `4` and `No` to key `5` via `Panel.CurrentKey = 4` so number keys `1`-`3` used for weapon switching cannot accidentally select `No` and trigger a self-kick.
- **ConVar Upper Bounds:** Added maximum bounds to `sm_showrules_menutime` (`3600.0`), `sm_showrules_displayattempts` (`200.0`), and `sm_showrules_expiration` (`87600.0` hours / 10 years).
- **Per-Client Kick Deduplication (`Player.ScheduleKick`):** Added a `kickPending` state guard on `Player` so overlapping timeout, cancellation, or retry failure events queue at most one `Timer_KickPlayer` handle and emit a single `LogAction()` / `LogMessage()` audit entry.

### Changed
- **Cached Client UserIDs:** Cached `userId` in `Player` on `OnClientConnected()` and late-load initialization in `OnPluginStart()` to avoid repeated `GetClientUserId()` native calls during timer creation.
- **Selective Translation Formatting & Network Payload Optimization:** Deferred formatting of `Agree Question`, `Yes Option`, `No Option`, and `Close Option` in `ShowRulesMenu()` so only phrases rendered for the active mode are evaluated, replaced `strlen()` checks with O(1) null-byte checks, removed three redundant spacer items from the panel payload, and restricted public disagreement messages to active human client slots.
- **Documentation (`README.md`):** Updated ConVar ranges, key binding descriptions (`4` and `5`), compilation path (`addons/sourcemod/scripting/`), and test cases for `v2.3.0`.

### Fixed
- **Map-Start Intermission Reset:** Cleared `g_PluginState.intermissionCalled` in `OnMapStart()` (in addition to `OnMapEnd()` and `Event_RoundStart()`) so stale intermission state cannot persist across administrative `changelevel` transitions or custom game modes.
- **Close-Only Mode Cookie Persistence:** Stopped `MenuHandler_RulesPanel()` from writing a rules agreement timestamp cookie when `sm_showrules_showmenuoptions` is `0`, removed the unreachable retry `else if` branch in `MenuAction_Select`, and guarded `Cookie.SetInt()` with `AreClientCookiesCached()`.
- **Spectator & Dead Observer Menu Blocking:** Replaced `(GetClientTeam(client) == 0 || IsClientObserver(client))` in `Timer_CheckForMenu()` with `GetClientTeam(client) != 0` so Spectator team members and dead players awaiting respawn receive the rules panel instead of exhausting `sm_showrules_displayattempts`.
- **Chat Command Argument Parsing:** Updated `Command_PlayerShowRules()` to parse `say` and `say_team` input using `GetCmdArgString()`, `StripQuotes()`, and `TrimString()`, while filtering out fake clients and slots with `kickPending` active.

### Security
- **Signed 32-Bit Integer Overflow Prevention:** Capped `sm_showrules_expiration` at `87600` hours so multiplying by `3600` seconds cannot overflow signed 32-bit `int` arithmetic and cause stored cookies to evaluate as perpetually expired.
- **Unicode Bidirectional Spoofing Protection:** Hardened `SanitizeClientName()` to replace 3-byte UTF-8 Unicode bidirectional override and isolate sequences (`U+202A`-`U+202E`, `U+2066`-`U+2069`) with spaces alongside ASCII control characters (`0x01`-`0x1F`, `0x7F`).


## [2.2.2] 2026-12-09

### Fixed

- A compile-time error (`undefined symbol "GetTeamCount"`) introduced in v2.2.1 by replacing `GetTeamCount()` with a dependency-free `GetClientTeam(client) == 0 || IsClientObserver(client)` check.


## [2.2.1] 2026-12-09

### Added

- Administrative audit logging via `LogAction()` when forcing the rules menu (`sm_showrules`) or kicking clients for non-agreement/timeout.
- Support for the `sm_showrules_bypass` admin override via `CheckCommandAccess()` (defaults to `ADMFLAG_GENERIC`).
- Support for single-team and deathmatch/coop mods by checking `GetTeamCount()` and `IsClientObserver()` when waiting for players to spawn.
- UTF-8-safe display name sanitization (`SanitizeClientName()`) to strip ASCII control characters before chat broadcasts or server logging.

### Changed

- Modernized codebase for SourceMod 1.12 (`ConVar`, `Cookie`, and `Panel` methodmaps, `MenuCancel` enum constants, `FormatEx`, and `TIMER_FLAG_NO_MAPCHANGE`).
- Refactored per-client tracking and global runtime settings into `Player` and `PluginState` `enum struct`s with clean `Reset()` lifecycle handling in `OnPluginEnd()`.
- Updated `AutoExecConfig` to explicitly target `plugin.sm-menu-based-rules`.

### Fixed

- An issue where setting `sm_showrules_expiration` to `0` ("Never expires") caused returning players to be prompted on every join instead of exempting them.
- An issue where unassigned or spectating players could permanently evade the rules or trigger infinite retry timer loops.
- An issue where dismissing a mandatory rules panel via `MenuCancel_Exit` or `MenuCancel_ExitBack` bypassed rule acceptance without re-queuing the prompt.
- An issue where disabling `sm_showrules_enabled` mid-game left active retry timers and pending menu handlers running.
- A race condition between `OnClientPostAdminCheck()` and `OnClientCookiesCached()`, as well as missing join-rule evaluation on mid-map plugin late loads.
- A cancellation race condition where closing or interrupting a voluntary `!rules` panel could interfere with a newly displayed mandatory prompt.
- An issue where corrupt, zero, or future ClientPrefs timestamps could grant an indefinite rules bypass.
- An issue where sending out-of-range `menuselect` commands in Close-only mode (`sm_showrules_showmenuoptions 0`) could dismiss a mandatory prompt without recording acceptance.

## [2.2.0] 2026-12-06

### Added

- Logic to wait until a player joins a team to start the menu timer.
- A new player command to show the rules.

### Fixed

- An issue where rules may not be displayed during missing game end events.
- An issue where an empty server can result in a plugin crash.

## [2.1.0] 2026-12-05

### Changed

- Bumped the version to 2.1.0.
- Updated the CVars to use the specific ConVar handle instead of a generic handle.
- Simplified the logic for processing the SM admin command for the plugin.
- Improved cookie management logic.

### Fixed

- A bug where the VGUI menu may not appear.
- Improved logic and performance evaluating CVar setting changes.
- An issue where some CVars were missing from setting change evaluation.
- Multiple instances where the client index was incorrectly being passed to a timer, potentially resulting in incorrect client attribution and memory issues.
- An issue where a passed invalid client index could result in a plugin crash.
- An issue where an orphaned client index could result in an incorrect player being kicked.
- A buffer sizing issue cutting strings short.
- An issue where intermission would not be reset on round change in multi-stage maps.
-A bug where a player could get kicked unintentionally for a non-selection menu option.

### Removed
- Deprecated CVar flags.
- Legacy global variables.

## [2.0.2] 2026-09-05

### Changed

- File name to match new automation.

## [2.0.1] 2026-09-04

### Fixed

* Removed white spaces from empty lines.
* Converted tabs to spaces.
* An issue where code was missing.

## [2.0.0] 2026-02-23

A mostly re-write of the original plugin. This version updates the plugin to modern flows and standards, as well as adds additional error notification to log and console.

### Added

* Error detection and logging to file and console for unexpected results in if statements.
* Explicit definitions of static values with less reliance on sizeof().

### Changed

* Major formatting changes.
* Reduction in reliance on global variables.
* Functions are restricted to required scopes.
* Made loops and if statements more explicit wherever possible.
* Reduced duplicate code.

### Fixed

* Multiple logic collisions that would prevent code from running under unexpected conditions.

### Removed

* Join sound options and code.

## [1.6.1] 2026-02-21

### Changed

* Updated AutoExecConfig to follow naming standards.

## [1.6.0] 2026-02-21

### Changed

* Updated the code to the new declarations syntax.

### Fixed

* Formatting fixes.
* Fixed numerous type mismatches.
* Added explicit return values for Action functions.

## [1.5.2] 2026-02-21

### Fixed

* Replaced deprecated GetMaxClients function with MaxClients.
* Replaced deprecated GetClientAuthString function with GetClientAuthId.

## [1.5.1] 2008-10-29

### Changed

* Change of heart, moved the rules out of showrules.phrases.txt and into showrulesdata.phrases.txt. This way if I update the primary translation file with new entries, you don't have to re-do your rules each time.

## [1.5.0] 2008-10-29

This version now automatically creates a config file in cfg/sourcemod/. Please utilize this file and remove sm_showrules cvars from other config files.

### Added

* Added convar sm_showrules_expiration. This plugin now makes use of the clientprefs extension in the SM 1.1 snapshots. When players agree to the rules, a cookie will be stored with a timestamp. The next time they connect, if the time period has been greater than sm_showrules_expiration, the rules will be displayed to them again.
* Added convar sm_showrules_joinsound. This allows you to specify a sound to be played to connecting clients. The sound will not be played on map change.

### Fixed

* Fixed some bugs in the translations.

### Removed

* sm_showrules_showonmapchange has been deprecated. This cvar will no longer do anything!

## [1.4.0] 2008-10-29

## [1.3.0] 2008-09-17

### Added

* Added log message when clients get kicked.
* Added convar sm_showrules_showmenuoptions. When set to false, clients will see a simple 1) Close Window option. Since there is no disagree option, clients will not be kicked.
* Added New Translations - If you update to 1.3, you must use the new translations file, sorry! This was a new feature only release, if the 1.2 is working fine for you, there's no reason to upgrade unless you want one of the new features.

### Changed

* Rewrote the command function using ProcessTargetString instead of FindTarget to support multiple targets as well as #userid as a target.

## [1.2.0] 2008-07-23

### Added

* Added extensive code to check for other types of menus before displaying the rules menu. If the client has another menu open, the rules menu will wait patiently for 60 seconds (default) to display it's menu. Additionally, if another mod or plugin opens a window which cancels the rules menu, it will again wait 60 seconds to redisplay the rules menu. These changes should make this plugin 100% friendly with mods such as GunGame, CSSDM, etc, which open menus on team selection and other various locations.
* Added Convar: sm_showrules_displayattempts.
* The menu re-display code is hardcoded using a 3 second repeating timer. This value is the number of times the timer will repeat. The default value is 20, which would be 60 seconds. The reasons a menu can not be displayed are limited. Client timing out, another window already open, or some sort of general client error.
*  Added Convar: sm_showrules_displayfailurekick. After the repeating timer has hit the maximum number of attempts to display the menu, should we kick the client? Default is yes. If they leave a menu open for 60 seconds, they're either blocking the rules menu, timing out, or afk.

## [1.1.0] 2008-07-18

### Added

* Convar: sm_showrules_showonmapchange.
* Hooked scoreboard on map end. Store a complete list of steam id's currently on the server into an array. When clients reconnect after map change, the connecting client ids are compared to the values within the array to determine if they were on the server previously. If they were, we assume they already agreed to the rules and don't show them the menu again. Obviously, setting this to 1 (true) will continue to display the rules to all clients on map change.

### Fixed

* Fixed a rare issue where PostAdminCheck was returning client not connected error messages. Assume it was due to the timing of clients disconnecting, or timing out. Fixed by issuing a isClientConnected check.

## [1.0.0] 2008-06-16

* Initial release.
