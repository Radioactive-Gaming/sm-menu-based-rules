/**
 *                                      :---.
 *                                    :---------
 *                                 :-----:  .------.
 *                              :-----:---   --:------.
 *                           :-----:------   -----:------.
 *                        :-----:---------   --------:------.
 *                     :-----:------------   -----------:------.
 *                  :-----:-------.   ----   ----  .:------:------.
 *               .-----:  :---:       ----   ----       :---  .------.
 *            .-----:     :---:       ----   ----                .------.
 *         .-----:        :---:       ----   ----                   .-----:
 *      .-----:           :---:       ----   ----                      .-----:
 *   .------              :---------------   ----   :------:              .-----:
 *  :-----.               :---------------   ----   --------               .:-----
 *     :-----.            :---::---::::--:   ----   ... ----             :-----.
 *        :-----.         :---: :---.        ----       ----          :-----.
 *           :-----.      :---:  ----        ----       ----       :-----.
 *             .------.   :---:   ----       ----       ----    :-----.
 *                .------.:---:    ---:      ----    .:----- :-----:
 *                   .------:-:    .---.     ----.:-------:-----:
 *                      .------.    :---     ----------:-----:
 *                         .------.  ---:    -------..----:
 *                            .------.---    ----..----:
 *                               .-----------..----:
 *                                  .-----------:
 *                                     .-----:
 *
 * @file        src/scripting/sm-menu-based-rules.sp
 * @brief       Menu Based Rules v3.0.0 — State-machine SourceMod 1.12 plugin.
 *
 * @version     3.0.0
 * @copyright   Radioactive Gaming
 * License:     GPL-3.0-or-later
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools_entoutput>
#include <rg_utf8>
#include <rg_command_utils>
#include "rules_state.inc"

#define PLUGIN_AUTHORS     "XARiUS, X8ETr1x, TheOGCaptainUndies"
/**< Plugin author list. */
#define PLUGIN_DESCRIPTION "Display menu of rules to clients when they join a server, or by console command."
/**< Plugin description string. */
#define PLUGIN_NAME        "Menu Based Rules"
/**< Display name of the plugin. */
#define PLUGIN_URL         "https://github.com/Radioactive-Gaming/sm-menu-based-rules"
/**< Repository URL for plugin metadata. */
#define PLUGIN_VERSION     "3.0.0"
/**< Semantic version of the plugin. */

ConVar g_cvEnabled;            /**< Whether the plugin is enabled. */
ConVar g_cvMenuTime;           /**< Seconds before the rules menu times out. */
ConVar g_cvShowOnJoin;         /**< Whether to show the rules menu automatically on join. */
ConVar g_cvShowToAdmins;       /**< Whether to show the rules menu on join to admins. */
ConVar g_cvDisplayAttempts;    /**< Maximum 3-second retry attempts to display the rules menu. */
ConVar g_cvDisplayFailureKick; /**< Whether to kick clients after exhausting display attempts. */
ConVar g_cvShowMenuOptions;    /**< Whether to show Agree/Disagree options vs. Close only. */
ConVar g_cvExpiration;         /**< Hours before a prior rules agreement expires. */
ConVar g_cvStorageMode;        /**< Storage backend mode ("sqlite" or "sql"). */
ConVar g_cvSqliteDb;           /**< SQLite3 database filename stem in addons/sourcemod/data/sqlite/. */
ConVar g_cvDbConfig;           /**< Named database entry in addons/sourcemod/configs/databases.cfg. */
ConVar g_cvServerId;           /**< Optional server identifier override (defaults to server SteamID64). */
ConVar g_cvAuditLog;           /**< Relative path under addons/sourcemod/ for NDJSON sidecar audit log. */
ConVar g_cvHostIp;             /**< Cached engine hostip ConVar handle. */
ConVar g_cvHostPort;           /**< Cached engine hostport ConVar handle. */

PlayerRuleState g_Player[MAXPLAYERS + 1]; /**< Per-client state machine and activity tracking. */
PluginConfig g_Plugin; /**< Global cached ConVar settings and runtime state. */
Handle g_hEvalTimer;   /**< Active 1.0s repeating state-machine evaluation timer. */

#include "rules_storage.inc"
#include "rules_audit.inc"
#include "rules_panel.inc"

/**
 * SourceMod plugin metadata registration.
 */
public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHORS,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

/**
 * Called when the plugin is loaded. Registers ConVars, hooks events, loads
 * translations, starts the 1.0s state-machine evaluator, and handles late-load.
 */
public void OnPluginStart()
{
    CreateConVar(
        "sm_showrules_version",
        PLUGIN_VERSION,
        "Menu Rules Version",
        FCVAR_SPONLY | FCVAR_REPLICATED | FCVAR_NOTIFY | FCVAR_DONTRECORD
    );

    g_cvEnabled            = CreateConVar("sm_showrules_enabled", "1", "Enable this plugin. (1 = Enabled, 0 = Disabled)", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvMenuTime           = CreateConVar("sm_showrules_menutime", "120", "Time in seconds to display rules menu before timeout.", FCVAR_NONE, true, 1.0, true, 3600.0);
    g_cvShowOnJoin         = CreateConVar("sm_showrules_showonjoin", "1", "Display rules menu automatically on join. (1 = Yes, 0 = No)", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvShowToAdmins       = CreateConVar("sm_showrules_showtoadmins", "0", "On join, display menu to admins. (1 = Yes, 0 = No)", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvDisplayAttempts    = CreateConVar("sm_showrules_displayattempts", "20", "Number of attempts to display the rules menu.", FCVAR_NONE, true, 1.0, true, 200.0);
    g_cvDisplayFailureKick = CreateConVar("sm_showrules_displayfailurekick", "1", "Kick client if rules cannot be displayed. (1 = Yes, 0 = No)", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvShowMenuOptions    = CreateConVar("sm_showrules_showmenuoptions", "1", "Show agree/disagree options vs Close only. (1 = Agree/Disagree, 0 = Close)", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvExpiration         = CreateConVar("sm_showrules_expiration", "24", "Hours before previous rules agreement expires. (0 = Never)", FCVAR_NONE, true, 0.0, true, 87600.0);
    g_cvStorageMode        = CreateConVar("sm_showrules_storage", "sqlite", "Agreement storage backend: sqlite or sql.", FCVAR_NONE);
    g_cvSqliteDb           = CreateConVar("sm_showrules_sqlite_db", "sm-menu-based-rules", "SQLite3 database name when sm_showrules_storage is sqlite.", FCVAR_NONE);
    g_cvDbConfig           = CreateConVar("sm_showrules_db_config", "menu-based-rules", "Database config entry in databases.cfg when sm_showrules_storage is sql.", FCVAR_NONE);
    g_cvServerId           = CreateConVar("sm_showrules_server_id", "", "Server identifier stamped in sidecar audit logs (blank = auto-detect server SteamID64).", FCVAR_NONE);
    g_cvAuditLog           = CreateConVar("sm_showrules_audit_log", "logs/sm-menu-based-rules-audit.jsonl", "Path relative to addons/sourcemod/ for NDJSON player action audit log (blank = disabled).", FCVAR_NONE);

    SyncConVarCache();

    g_cvEnabled.AddChangeHook(OnConVarChanged);
    g_cvMenuTime.AddChangeHook(OnConVarChanged);
    g_cvShowOnJoin.AddChangeHook(OnConVarChanged);
    g_cvShowToAdmins.AddChangeHook(OnConVarChanged);
    g_cvDisplayAttempts.AddChangeHook(OnConVarChanged);
    g_cvDisplayFailureKick.AddChangeHook(OnConVarChanged);
    g_cvShowMenuOptions.AddChangeHook(OnConVarChanged);
    g_cvExpiration.AddChangeHook(OnConVarChanged);
    g_cvServerId.AddChangeHook(OnConVarChanged);
    g_cvAuditLog.AddChangeHook(OnConVarChanged);
    // Storage ConVars (sm_showrules_storage, sm_showrules_sqlite_db, sm_showrules_db_config) are intentionally
    // applied in OnConfigsExecuted() on map start so multi-ConVar changes never spawn duplicate connections.

    g_cvHostIp   = FindConVar("hostip");
    g_cvHostPort = FindConVar("hostport");

    RegAdminCmd("sm_showrules", Command_AdminShowRules, ADMFLAG_KICK, "sm_showrules <#userid|name>");
    RegConsoleCmd("sm_rules", Command_ConsoleShowRules, "View the server rules.");
    AddCommandListener(CommandListener_MapTransition, "changelevel");
    AddCommandListener(CommandListener_MapTransition, "map");
    AddCommandListener(CommandListener_MapTransition, "sm_map");

    ConVar cvRestartGame = FindConVar("mp_restartgame");
    if (cvRestartGame != null)
    {
        cvRestartGame.AddChangeHook(OnRestartGameConVarChanged);
    }

    HookEventEx("teamplay_round_start",     Event_RoundStart,  EventHookMode_PostNoCopy);
    HookEventEx("teamplay_restart_round",   Event_RoundStart,  EventHookMode_PostNoCopy);
    HookEventEx("round_start",              Event_RoundStart,  EventHookMode_PostNoCopy);
    HookEventEx("dod_round_start",          Event_RoundStart,  EventHookMode_PostNoCopy);
    HookEventEx("game_start",               Event_RoundStart,  EventHookMode_PostNoCopy);
    HookEventEx("teamplay_round_win",       Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("teamplay_round_stalemate", Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("round_end",                Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("dod_round_win",            Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("teamplay_game_over",       Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("tf_game_over",             Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("cs_intermission",          Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("finale_win",               Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("map_transition",           Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("server_changelevel",       Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("game_end",                 Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("game_newmap",              Event_GameOver,    EventHookMode_PostNoCopy);
    HookEventEx("hl2mp_round_end",          Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("ins_round_end",            Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("nmrih_round_end",          Event_RoundWin,    EventHookMode_PostNoCopy);
    HookEventEx("player_spawn",             Event_PlayerSpawn, EventHookMode_Post);
    HookEventEx("player_death",             Event_PlayerDeath, EventHookMode_Post);
    HookEventEx("player_team",              Event_PlayerTeam,  EventHookMode_Post);
    HookEventEx("player_hurt",              Event_PlayerHurt,  EventHookMode_Post);

    HookEntityOutput("game_end", "EndGame", EntityOutput_GameOver);
    HookEntityOutput("point_intermission", "Activate", EntityOutput_GameOver);

    LoadTranslations("core.phrases");
    LoadTranslations("common.phrases");
    LoadTranslations("showrules.phrases");
    LoadTranslations("showrulesdata.phrases");

    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].index      = i;
        if (IsClientConnected(i))
        {
            InitializeLateLoadedClient(i);
        }
    }

    g_hEvalTimer = CreateTimer(1.0, Timer_EvaluateClients, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    AutoExecConfig(true, "plugin.sm-menu-based-rules");
    LogMessage("[INFO] Menu Based Rules v%s loaded.", PLUGIN_VERSION);
}

/**
 * Refreshes all cached ConVar values into g_Plugin.
 */
void SyncConVarCache()
{
    g_Plugin.enabled            = g_cvEnabled.BoolValue;
    g_Plugin.menuTime           = g_cvMenuTime.IntValue;
    g_Plugin.showOnJoin         = g_cvShowOnJoin.BoolValue;
    g_Plugin.showToAdmins       = g_cvShowToAdmins.BoolValue;
    g_Plugin.displayAttempts    = g_cvDisplayAttempts.IntValue;
    g_Plugin.displayFailureKick = g_cvDisplayFailureKick.BoolValue;
    g_Plugin.showMenuOptions    = g_cvShowMenuOptions.BoolValue;
    g_Plugin.expiration         = g_cvExpiration.IntValue * 3600;

    g_cvStorageMode.GetString(g_Plugin.storageMode, sizeof(g_Plugin.storageMode));
    TrimString(g_Plugin.storageMode);
    if (!StrEqual(g_Plugin.storageMode, "sql", false))
    {
        strcopy(g_Plugin.storageMode, sizeof(g_Plugin.storageMode), "sqlite");
    }

    g_cvSqliteDb.GetString(g_Plugin.sqliteDbName, sizeof(g_Plugin.sqliteDbName));
    TrimString(g_Plugin.sqliteDbName);
    if (g_Plugin.sqliteDbName[0] == '\0')
    {
        strcopy(g_Plugin.sqliteDbName, sizeof(g_Plugin.sqliteDbName), "sm-menu-based-rules");
    }

    g_cvDbConfig.GetString(g_Plugin.dbConfigName, sizeof(g_Plugin.dbConfigName));
    TrimString(g_Plugin.dbConfigName);
    if (g_Plugin.dbConfigName[0] == '\0')
    {
        strcopy(g_Plugin.dbConfigName, sizeof(g_Plugin.dbConfigName), "menu-based-rules");
    }

    g_cvServerId.GetString(g_Plugin.serverId, sizeof(g_Plugin.serverId));
    TrimString(g_Plugin.serverId);

    g_cvAuditLog.GetString(g_Plugin.auditLogPath, sizeof(g_Plugin.auditLogPath));
    TrimString(g_Plugin.auditLogPath);
}

/**
 * Initializes the configured SteamID64 storage backend once AutoExecConfig
 * has applied server ConVar overrides.
 */
public void OnConfigsExecuted()
{
    char prevMode[16];
    char prevSqlite[64];
    char prevDbCfg[64];
    strcopy(prevMode, sizeof(prevMode), g_Plugin.storageMode);
    strcopy(prevSqlite, sizeof(prevSqlite), g_Plugin.sqliteDbName);
    strcopy(prevDbCfg, sizeof(prevDbCfg), g_Plugin.dbConfigName);

    SyncConVarCache();

    bool configChanged = (!StrEqual(prevMode, g_Plugin.storageMode, false) ||
                          !StrEqual(prevSqlite, g_Plugin.sqliteDbName, false) ||
                          !StrEqual(prevDbCfg, g_Plugin.dbConfigName, false));

    if ((g_Plugin.db == null && !g_Plugin.storageDegraded) || configChanged)
    {
        Storage_Initialize();
    }
}

/**
 * Initializes state for an already-connected client when the plugin late-loads.
 *
 * @param client  Client index.
 */
void InitializeLateLoadedClient(int client)
{
    g_Player[client].userId = GetClientUserId(client);

    if (!IsClientInGame(client) || !IsValidHumanClient(client))
    {
        return;
    }

    g_Player[client].hasCompletedJoinCheck = true;

    if (GetClientTeam(client) >= 1)
    {
        g_Player[client].readySinceTime = GetEngineTime();
    }

    if (IsPlayerAlive(client))
    {
        g_Player[client].lastButtons = GetClientButtons(client);
    }
    else if (IsClientReadyForMenu(client))
    {
        g_Player[client].lastButtons = GetClientButtons(client);
    }

    if (IsClientAuthorized(client))
    {
        OnClientPostAdminCheck(client);
    }
}

/**
 * Clears intermission latch and resets per-map activity state on map start.
 */
public void OnMapStart()
{
    g_Plugin.intermissionCalled = false;
    if (g_hEvalTimer == null)
    {
        g_hEvalTimer = CreateTimer(1.0, Timer_EvaluateClients, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i))
        {
            continue;
        }

        bool hadPrompt      = (g_Player[i].phase == Phase_Queued || g_Player[i].phase == Phase_PanelOpen || g_Player[i].phase == Phase_HudVerify);
        bool wasAdminForced = g_Player[i].adminForced;

        g_Player[i].ResetPrompt();
        g_Player[i].ResetActivityState(0);
        g_Player[i].sessionActed   = false;
        g_Player[i].lastChatTime   = 0.0;
        g_Player[i].readySinceTime = 0.0;

        if (hadPrompt && !wasAdminForced)
        {
            g_Player[i].hasCompletedJoinCheck = false;
        }

        if (IsClientInGame(i) &&
            !g_Player[i].hasCompletedJoinCheck &&
            g_Player[i].adminChecked &&
            g_Player[i].storageLoaded)
        {
            EvaluateClientJoinRules(i);
        }
        else if (hadPrompt && wasAdminForced)
        {
            g_Player[i].adminForced = true;
            g_Player[i].QueuePrompt(0.0, true);
        }
    }
}

/**
 * Latches intermission active during map teardown so level transition callbacks
 * never trigger player kicks.
 */
public void OnMapEnd()
{
    g_Plugin.intermissionCalled = true;
    g_hEvalTimer = null;
}

/**
 * Resets all client slots and global plugin state when unloaded.
 */
public void OnPluginEnd()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].Reset();
    }
    delete g_hEvalTimer;
    g_Plugin.Reset();
}

/**
 * Resets slot state and caches UserID on client connection.
 *
 * @param client  Client index.
 */
public void OnClientConnected(int client)
{
    g_Player[client].Reset();
    g_Player[client].userId     = GetClientUserId(client);
}

/**
 * Caches SteamID64 once the client receives a Steam authorization ticket.
 *
 * @param client  Client index.
 * @param auth    Client SteamID2 string.
 */
public void OnClientAuthorized(int client, const char[] auth)
{
    if (IsValidHumanClient(client) && !g_Player[client].storageLoaded)
    {
        Storage_LoadClient(client);
    }
}

/**
 * Evaluates join rules eligibility once admin checks and SteamID64 storage lookup complete.
 *
 * @param client  Client index.
 */
public void OnClientPostAdminCheck(int client)
{
    if (!IsValidHumanClient(client))
    {
        return;
    }

    g_Player[client].adminChecked = true;

    if (!g_Player[client].storageLoaded && IsClientAuthorized(client))
    {
        Storage_LoadClient(client);
    }

    if (g_Player[client].storageLoaded && !g_Player[client].hasCompletedJoinCheck)
    {
        EvaluateClientJoinRules(client);
    }
}

/**
 * Cancels pending non-forced prompts when admin cache rebuilds grant bypass privileges.
 *
 * @param part  Rebuilt admin cache section.
 */
public void OnRebuildAdminCache(AdminCachePart part)
{
    if (!g_Plugin.enabled || g_Plugin.showToAdmins)
    {
        return;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) &&
            !IsFakeClient(i) &&
            !g_Player[i].adminForced &&
            IsClientRulesExempt(i))
        {
            g_Player[i].ResetPrompt();
        }
    }
}

/**
 * Resets per-slot state when a client disconnects.
 *
 * @param client  Client index.
 */
public void OnClientDisconnect(int client)
{
    g_Player[client].Reset();
}

/**
 * Tracks confirmed keyboard/mouse transitions and combat windows per client tick.
 *
 * @param client     Client index.
 * @param buttons    IN_* button bitmask.
 * @param impulse    Impulse command value.
 * @param vel        Desired velocity vector.
 * @param angles     Desired view angles.
 * @param weapon     Weapon entity index being switched to.
 * @param subtype    Weapon subtype.
 * @param cmdnum     Command number.
 * @param tickcount  Server tick count.
 * @param seed       Random seed.
 * @param mouse      Mouse delta x/y array.
 */
public void OnPlayerRunCmdPost(
    int client,
    int buttons,
    int impulse,
    const float vel[3],
    const float angles[3],
    int weapon,
    int subtype,
    int cmdnum,
    int tickcount,
    int seed,
    const int mouse[2]
)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return;
    }

    int team = GetClientTeam(client);
    int prevButtons = g_Player[client].lastButtons;
    g_Player[client].lastButtons = buttons;

    bool isAliveActiveTeam  = (team > 1 && IsPlayerAlive(client));
    int effectiveButtons    = (buttons & ~IN_SCORE);
    int effectivePrevBtns   = (prevButtons & ~IN_SCORE);
    bool hasDeliberateMouse = isAliveActiveTeam && (mouse[0] > 5 || mouse[0] < -5 || mouse[1] > 5 || mouse[1] < -5);
    bool hasFineMouse       = isAliveActiveTeam && g_Player[client].hasActed && (mouse[0] != 0 || mouse[1] != 0);
    bool hasWeaponSelect    = isAliveActiveTeam && (weapon != 0);
    bool hasFreshInput      = (effectiveButtons != effectivePrevBtns) || (impulse != 0) || hasWeaponSelect || hasDeliberateMouse;
    bool hasOngoingInput    = hasFreshInput || hasFineMouse;

    float nowEngine = GetEngineTime();
    if (hasFreshInput && team >= 1 && IsClientReadyForMenu(client))
    {
        float requiredSettle = (team == 1) ? 5.0 : 1.0;
        if ((nowEngine - g_Player[client].readySinceTime) >= requiredSettle)
        {
            g_Player[client].sessionActed = true;
        }
    }

    if (hasOngoingInput && isAliveActiveTeam && IsClientReadyForMenu(client))
    {
        if (hasWeaponSelect)
        {
            g_Player[client].lastWeaponSelectTime = nowEngine;
        }

        if ((buttons & (IN_ATTACK | IN_ATTACK2)) != 0)
        {
            g_Player[client].ExtendCombatWindow(nowEngine + 3.0);
        }

        if ((nowEngine - g_Player[client].readySinceTime) >= 1.0)
        {
            if (!g_Player[client].hasActed && hasFreshInput)
            {
                g_Player[client].hasActed     = true;
                g_Player[client].sessionActed = true;
            }
            if (g_Player[client].hasActed)
            {
                g_Player[client].lastInputTime = nowEngine;
            }
        }
    }

}

/**
 * Unified 1.0-second state-machine evaluator driving queued panel deliveries
 * and pending mandatory kicks without per-client timer handles or DataPacks.
 *
 * @param timer  Repeating 1.0s global timer handle.
 * @return       Plugin_Continue.
 */
public Action Timer_EvaluateClients(Handle timer)
{
    if (!g_Plugin.enabled || !IsServerProcessing())
    {
        return Plugin_Continue;
    }

    float nowEngine = GetEngineTime();
    int nowUnix     = GetTime();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
        {
            continue;
        }

        if (g_Player[i].phase == Phase_Queued || g_Player[i].phase == Phase_HudVerify)
        {
            EvaluateQueuedClient(i, nowEngine, nowUnix);
        }
        else if (g_Player[i].phase == Phase_KickPending)
        {
            EvaluatePendingKick(i, nowEngine, nowUnix);
        }
    }

    return Plugin_Continue;
}

/**
 * Evaluates a client in Phase_Queued or Phase_HudVerify and sends the rules
 * panel once readiness, settle windows, and menu availability are satisfied.
 *
 * @param client     Client index.
 * @param nowEngine  Current engine timestamp.
 * @param nowUnix    Current Unix timestamp.
 */
void EvaluateQueuedClient(int client, float nowEngine, int nowUnix)
{
    if (g_Plugin.intermissionCalled)
    {
        return;
    }

    if ((!g_Plugin.showOnJoin || !g_Plugin.showMenuOptions) && !g_Player[client].adminForced)
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (IsClientRulesExempt(client))
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (!g_Player[client].adminForced && (g_Plugin.storageDegraded || g_Player[client].HasValidAgreement(nowUnix, g_Plugin.expiration)))
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (nowEngine < g_Player[client].nextPollTime)
    {
        return;
    }

    if (!IsClientReadyForMenu(client) || GetClientMenu(client) != MenuSource_None)
    {
        g_Player[client].nextPollTime = nowEngine + 3.0;
        return;
    }

    if (!g_Player[client].adminForced &&
        GetClientTeam(client) > 1 &&
        IsPlayerAlive(client) &&
        g_Player[client].combatUntilTime > nowEngine)
    {
        g_Player[client].nextPollTime = nowEngine + 1.0;
        return;
    }

    g_Player[client].nextPollTime = nowEngine + 3.0;
    ShowRulesPanel(client, false);
}

/**
 * Evaluates a client in Phase_KickPending, re-verifying all safety guards
 * before executing KickClient once kickExecuteTime elapses.
 *
 * @param client     Client index.
 * @param nowEngine  Current engine timestamp.
 * @param nowUnix    Current Unix timestamp.
 */
void EvaluatePendingKick(int client, float nowEngine, int nowUnix)
{
    if (nowEngine < g_Player[client].kickExecuteTime)
    {
        return;
    }

    KickReason reason = g_Player[client].kickReason;
    bool wasExplicit  = (reason == Kick_Disagree);
    bool wasDispFail  = (reason == Kick_DisplayFailure);
    g_Player[client].CancelKick();

    if (wasDispFail)
    {
        g_Player[client].displayCount = 0;
        g_Player[client].hudChecked   = false;
    }

    if (g_Plugin.intermissionCalled ||
        !g_Plugin.showMenuOptions ||
        !g_Plugin.showOnJoin ||
        g_Player[client].adminForced)
    {
        return;
    }

    if (wasDispFail && !g_Plugin.displayFailureKick)
    {
        return;
    }

    if (g_Plugin.storageDegraded || g_Player[client].HasValidAgreement(nowUnix, g_Plugin.expiration) || IsClientRulesExempt(client))
    {
        return;
    }

    if (!wasExplicit)
    {
        if ((!g_Player[client].storageLoaded) ||
            IsClientControlsFrozen(client) ||
            g_Player[client].awaitingHudQuery ||
            (wasDispFail && !g_Player[client].hudSuppressed))
        {
            g_Player[client].QueuePrompt(3.0, false);
            return;
        }

        bool recentlyActive = (g_Player[client].lastInputTime > 0.0 &&
                               (nowEngine - g_Player[client].lastInputTime) <= 5.5);
        if (!IsClientReadyForMenu(client) ||
            GetClientMenu(client) != MenuSource_None ||
            g_Player[client].combatUntilTime > nowEngine ||
            g_Player[client].ShouldDeferForChat(nowEngine) ||
            (!g_Player[client].sessionActed && (GetClientTeam(client) <= 1 || !IsPlayerAlive(client) || !g_Player[client].hasActed || !recentlyActive)))
        {
            g_Player[client].QueuePrompt(3.0, false);
            return;
        }
    }

    char rawName[MAX_NAME_LENGTH];
    char safeName[MAX_NAME_LENGTH];
    GetClientName(client, rawName, sizeof(rawName));
    SanitizeClientName(rawName, safeName, sizeof(safeName));

    if (reason == Kick_Timeout || reason == Kick_DisplayFailure)
    {
        LogError(
            "[Menu Based Rules] Unexpected non-interactive kick for \"%L\" (reason=%s, steamid64=%s).",
            client,
            (reason == Kick_Timeout) ? "timeout" : "display_failure",
            (g_Player[client].steamId64[0] != '\0') ? g_Player[client].steamId64 : "unknown"
        );
    }

    LogAction(0, client, "Kicked \"%L\" (rules agreement declined or timed out)", client);
    KickClient(client, "%t", "Player disagrees to rules");
    LogMessage("%T %s", "Log kick message", LANG_SERVER, safeName);
}

/**
 * Handles live ConVar updates and immediately cancels pending prompts or kicks
 * when enforcement settings are relaxed.
 *
 * @param convar    Changed ConVar handle.
 * @param oldValue  Previous string value.
 * @param newValue  New string value.
 */
public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    int prevAttempts = g_Plugin.displayAttempts;
    SyncConVarCache();

    if (convar == g_cvStorageMode || convar == g_cvSqliteDb || convar == g_cvDbConfig)
    {
        Storage_Initialize();
        return;
    }

    if (convar == g_cvDisplayAttempts)
    {
        if (g_Plugin.displayAttempts < prevAttempts)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                g_Player[i].displayCount = 0;
            }
        }
        return;
    }

    if (convar == g_cvEnabled)
    {
        if (!g_Plugin.enabled)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                g_Player[i].ResetPrompt();
            }
        }
        return;
    }

    if (convar == g_cvShowOnJoin)
    {
        if (!g_Plugin.showOnJoin)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!g_Player[i].adminForced)
                {
                    g_Player[i].ResetPrompt();
                }
            }
        }
        return;
    }

    if (convar == g_cvShowToAdmins)
    {
        if (!g_Plugin.showToAdmins)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (IsClientInGame(i) && !g_Player[i].adminForced && IsClientRulesExempt(i))
                {
                    g_Player[i].ResetPrompt();
                }
            }
        }
        return;
    }

    if (convar == g_cvDisplayFailureKick)
    {
        if (!g_Plugin.displayFailureKick)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                g_Player[i].displayCount = 0;
            }
        }
        return;
    }

    if (convar == g_cvShowMenuOptions)
    {
        if (!g_Plugin.showMenuOptions)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                bool keepAdmin = g_Player[i].adminForced;
                g_Player[i].ResetPrompt(keepAdmin);
                if (keepAdmin)
                {
                    g_Player[i].QueuePrompt(0.0, true);
                }
            }
        }
        return;
    }

    if (convar == g_cvExpiration)
    {
        int nowUnix = GetTime();
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || !IsValidHumanClient(i) || !g_Player[i].storageLoaded)
            {
                continue;
            }

            if (!g_Player[i].adminForced && g_Player[i].HasValidAgreement(nowUnix, g_Plugin.expiration))
            {
                g_Player[i].ResetPrompt();
            }
            else if (g_Player[i].phase == Phase_Idle && g_Player[i].adminChecked)
            {
                EvaluateClientJoinRules(i);
            }
        }
        return;
    }
}

/**
 * Clears intermission latch and resets per-round activity timestamps on round start.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_Plugin.intermissionCalled = false;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            g_Player[i].ResetActivityState(GetClientButtons(i));
        }
    }
}

/**
 * Pauses mandatory enforcement during round-win transitions.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_RoundWin(Event event, const char[] name, bool dontBroadcast)
{
    LatchIntermissionState(true);
}

/**
 * Pauses mandatory enforcement during map-end intermissions.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_GameOver(Event event, const char[] name, bool dontBroadcast)
{
    LatchIntermissionState(true);
}

/**
 * Entity output hook pausing enforcement when game_end or point_intermission fires.
 *
 * @param output     Output name.
 * @param caller     Caller entity index.
 * @param activator  Activator entity index.
 * @param delay      Trigger delay.
 */
public void EntityOutput_GameOver(const char[] output, int caller, int activator, float delay)
{
    LatchIntermissionState(false);
}

/**
 * Command listener latching intermission on authorized changelevel/map/restart commands.
 *
 * @param client   Caller client index.
 * @param command  Command name.
 * @param argc     Argument count.
 * @return         Plugin_Continue.
 */
public Action CommandListener_MapTransition(int client, const char[] command, int argc)
{
    if (!RG_CanUseAdminCommand(client, "sm_map", Admin_Changemap, false) || argc < 1)
    {
        return Plugin_Continue;
    }

    char arg[64];
    GetCmdArg(1, arg, sizeof(arg));
    TrimString(arg);
    if (arg[0] == '\0' || !IsMapValid(arg))
    {
        return Plugin_Continue;
    }

    LatchIntermissionState(false);
    return Plugin_Continue;
}

/**
 * ConVar change hook latching intermission when mp_restartgame is set > 0.
 *
 * @param convar    mp_restartgame ConVar handle.
 * @param oldValue  Previous string value.
 * @param newValue  New string value.
 */
public void OnRestartGameConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (StringToInt(newValue) > 0)
    {
        LatchIntermissionState(false);
    }
}

/**
 * Latches intermission state and cancels any pending kicks across all slots.
 *
 * @param clearHud  True to reset cl_showtextmsg verification state on all slots.
 */
void LatchIntermissionState(bool clearHud)
{
    g_Plugin.intermissionCalled = true;
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].CancelKick();
        if (clearHud)
        {
            g_Player[i].ClearHudState();
        }
    }
}

/**
 * Extends combat protection when a player takes or deals damage.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
    float expiry = GetEngineTime() + 4.0;
    int victim   = GetClientOfUserId(event.GetInt("userid"));
    int attacker = GetClientOfUserId(event.GetInt("attacker"));

    if (victim > 0 && victim <= MaxClients && IsClientInGame(victim) && !IsFakeClient(victim))
    {
        g_Player[victim].ExtendCombatWindow(expiry);
    }
    if (attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker) && !IsFakeClient(attacker))
    {
        g_Player[attacker].ExtendCombatWindow(expiry);
    }
}

/**
 * Marks alive team spawn and clears stale pre-death input flags.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client))
    {
        if (GetClientTeam(client) > 1 && IsPlayerAlive(client))
        {
            g_Player[client].ResetActivityState(GetClientButtons(client));
        }
    }
}

/**
 * Resets input activity flags immediately on player death so in-place revivals
 * require fresh post-revival input.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client))
    {
        g_Player[client].ResetActivityState(GetClientButtons(client));
    }
}

/**
 * Resets prior-team activity and defers implicit kicks on team transitions.
 *
 * @param event          Event handle.
 * @param name           Event name.
 * @param dontBroadcast  Broadcast suppression flag.
 */
public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    if (event.GetBool("disconnect"))
    {
        return;
    }

    int client  = GetClientOfUserId(event.GetInt("userid"));
    int newTeam = event.GetInt("team");
    if (client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client))
    {
        g_Player[client].ResetActivityState(GetClientButtons(client));
        g_Player[client].ClearHudState();
        g_Player[client].readySinceTime = (newTeam >= 1) ? GetEngineTime() : 0.0;

        if (g_Player[client].phase == Phase_KickPending && g_Player[client].kickReason != Kick_Disagree)
        {
            g_Player[client].QueuePrompt(3.0, false);
        }
    }
}

/**
 * Admin command callback for sm_showrules (<\#userid|name>).
 *
 * @param client  Caller client index.
 * @param args    Argument count.
 * @return        Plugin_Handled.
 */
public Action Command_AdminShowRules(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "[SM] Usage: sm_showrules <#userid|name>");
        return Plugin_Handled;
    }

    char arg[65];
    GetCmdArg(1, arg, sizeof(arg));

    char targetName[MAX_TARGET_LENGTH];
    int targetList[MAXPLAYERS];
    bool tnIsMl;

    int targetCount = ProcessTargetString(
        arg,
        client,
        targetList,
        sizeof(targetList),
        COMMAND_FILTER_CONNECTED | COMMAND_FILTER_NO_BOTS,
        targetName,
        sizeof(targetName),
        tnIsMl
    );

    if (targetCount <= 0)
    {
        ReplyToTargetError(client, targetCount);
        return Plugin_Handled;
    }

    int successCount = 0;
    int nowUnix      = GetTime();

    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];
        if (!IsClientInGame(target))
        {
            continue;
        }

        bool requiresMandatory = (g_Plugin.enabled &&
                                  g_Plugin.showOnJoin &&
                                  !IsClientRulesExempt(target) &&
                                  !g_Player[target].HasValidAgreement(nowUnix, g_Plugin.expiration));
        g_Player[target].adminForced  = !requiresMandatory;
        g_Player[target].displayCount = 0;
        g_Player[target].currentPage  = 0;
        g_Player[target].ClearHudState();
        g_Player[target].CancelKick();

        if (IsClientReadyForMenu(target) && (GetClientMenu(target) == MenuSource_None || g_Player[target].phase == Phase_PanelOpen))
        {
            ShowRulesPanel(target, false);
        }
        else
        {
            g_Player[target].QueuePrompt(0.0, true);
        }

        LogAction(client, target, "\"%L\" forced rules menu on \"%L\"", client, target);
        successCount++;
    }

    if (successCount > 0)
    {
        ReplyToCommand(client, "[SM] %t %s", "Client Command Success", targetName);
    }

    return Plugin_Handled;
}

/**
 * Global post-chat forward recording lastChatTime so active chatters are
 * never interrupted or timed out mid-sentence.
 *
 * @param client   Client index.
 * @param command  Chat command ("say" or "say_team").
 * @param sArgs    Chat message text.
 */
public void OnClientSayCommand_Post(int client, const char[] command, const char[] sArgs)
{
    if (g_Plugin.enabled && client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client))
    {
        g_Player[client].lastChatTime = GetEngineTime();
    }
}

/**
 * Console and chat-trigger (!rules / /rules) command callback displaying the
 * rules panel voluntarily or re-displaying a pending mandatory prompt.
 *
 * @param client  Client index.
 * @param args    Argument count.
 * @return        Plugin_Handled.
 */
public Action Command_ConsoleShowRules(int client, int args)
{
    if (!g_Plugin.enabled || client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return Plugin_Handled;
    }

    if (g_Player[client].phase == Phase_KickPending)
    {
        return Plugin_Handled;
    }

    MenuSource activeMenu = GetClientMenu(client);
    if (g_Player[client].phase == Phase_PanelOpen ||
        g_Player[client].phase == Phase_Queued ||
        g_Player[client].phase == Phase_HudVerify)
    {
        if (activeMenu == MenuSource_None && IsClientReadyForMenu(client))
        {
            g_Player[client].displayCount = 0;
            ShowRulesPanel(client, false);
        }
        return Plugin_Handled;
    }

    if (activeMenu == MenuSource_None)
    {
        g_Player[client].currentPage = 0;
        ShowRulesPanel(client, true);
    }

    return Plugin_Handled;
}

/**
 * Copies and sanitizes an untrusted player display name on UTF-8 boundaries.
 *
 * @param src     Source player name.
 * @param dest    Sanitized output buffer.
 * @param maxlen  Output buffer capacity.
 */
void SanitizeClientName(const char[] src, char[] dest, int maxlen)
{
    if (maxlen <= 0)
    {
        return;
    }
    int len = RG_Utf8_CopyClamped(src, dest, maxlen);
    RG_Utf8_NeutralizeControls(dest, 0, len);
}

/**
 * Returns true if the connected client is a human player.
 *
 * @param client  Client index.
 * @return        True if human, false for bots/SourceTV/Replay.
 */
bool IsValidHumanClient(int client)
{
    return (!IsFakeClient(client) && !IsClientSourceTV(client) && !IsClientReplay(client));
}

/**
 * Returns true if the client is exempt from mandatory join rules via admin bypass.
 *
 * @param client  Client index.
 * @return        True if exempt.
 */
bool IsClientRulesExempt(int client)
{
    return (!g_Plugin.showToAdmins && CheckCommandAccess(client, "sm_showrules_bypass", ADMFLAG_GENERIC, true));
}

/**
 * Returns true if the client is on a team and past initial MOTD/class screens.
 *
 * @param client  Client index.
 * @return        True if ready to receive a radio panel.
 */
bool IsClientReadyForMenu(int client)
{
    if (!IsClientInGame(client) || !IsClientAuthorized(client))
    {
        g_Player[client].readySinceTime = 0.0;
        return false;
    }

    int team = GetClientTeam(client);
    if (team <= 0)
    {
        g_Player[client].readySinceTime = 0.0;
        return false;
    }

    bool hasClassNetProp = false;
    if (team > 1)
    {
        if (HasEntProp(client, Prop_Send, "m_iDesiredPlayerClass"))
        {
            hasClassNetProp = true;
            if (GetEntProp(client, Prop_Send, "m_iDesiredPlayerClass") == 0)
            {
                g_Player[client].readySinceTime = 0.0;
                return false;
            }
        }
        if (HasEntProp(client, Prop_Send, "m_iPlayerClass"))
        {
            hasClassNetProp = true;
            if (GetEntProp(client, Prop_Send, "m_iPlayerClass") == 0)
            {
                g_Player[client].readySinceTime = 0.0;
                return false;
            }
        }
    }

    float nowEngine = GetEngineTime();
    if (g_Player[client].readySinceTime <= 0.0)
    {
        g_Player[client].readySinceTime = nowEngine;
    }

    if (team > 1 && !hasClassNetProp && (nowEngine - g_Player[client].readySinceTime) < 5.0)
    {
        return false;
    }

    return true;
}

/**
 * Returns true if FL_FROZEN or FL_ATCONTROLS is active on the client.
 *
 * @param client  Client index.
 * @return        True if frozen.
 */
bool IsClientControlsFrozen(int client)
{
    return (IsClientInGame(client) && (GetEntityFlags(client) & (FL_FROZEN | FL_ATCONTROLS)) != 0);
}

/**
 * Returns true if repeated panel.Send() failures should count toward HUD checks.
 *
 * @param client  Client index.
 * @return        True if failure should be counted.
 */
bool ShouldCountDisplayFailure(int client)
{
    if (!IsClientReadyForMenu(client) || IsClientControlsFrozen(client))
    {
        return false;
    }

    float nowEngine = GetEngineTime();
    if (g_Player[client].combatUntilTime > nowEngine || g_Player[client].ShouldDeferForChat(nowEngine))
    {
        return false;
    }

    bool recentlyActive = (g_Player[client].hasActed &&
                           g_Player[client].lastInputTime > 0.0 &&
                           (nowEngine - g_Player[client].lastInputTime) <= 15.0);
    if (!recentlyActive && !g_Player[client].sessionActed)
    {
        return false;
    }

    return true;
}

/**
 * Re-displays a mandatory rules panel immediately if >= 1.0s has elapsed and
 * no menu is open; otherwise queues it via the 1.0s evaluator.
 *
 * @param client  Client index.
 */
void RequeueMandatoryPrompt(int client)
{
    if ((GetEngineTime() - g_Player[client].menuShownTime) >= 1.0 && GetClientMenu(client) == MenuSource_None)
    {
        ShowRulesPanel(client, false);
    }
    else
    {
        g_Player[client].QueuePrompt(1.0, false);
    }
}

/**
 * Broadcasts a sanitized public chat message when a client declines the rules.
 *
 * @param client  Client index.
 */
void AnnouncePublicDisagreement(int client)
{
    char rawName[MAX_NAME_LENGTH];
    char safeName[MAX_NAME_LENGTH];
    GetClientName(client, rawName, sizeof(rawName));
    SanitizeClientName(rawName, safeName, sizeof(safeName));

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            PrintToChat(i, "[SM] %s %t", safeName, "Player disagreed public");
        }
    }
}

/**
 * Persists a rules agreement timestamp in memory and SteamID64 database storage,
 * and emits an interactive acceptance event to the sidecar NDJSON audit log.
 *
 * @param client       Client index.
 * @param now          Current Unix timestamp.
 * @param adminForced  True if triggered manually via sm_showrules.
 */
void RecordClientAgreement(int client, int now, bool adminForced = false)
{
    g_Player[client].agreedTimestamp = now;
    Storage_SaveAgreement(client, now);
    Audit_LogPlayerAction(client, "accept", adminForced ? "admin_forced" : "join_prompt");
    PrintToChat(client, "[SM] %t", "Player agrees to rules");
}

/**
 * Evaluates whether a newly connected client requires a mandatory rules prompt.
 * Fails open when storage is degraded so DB outages never cause unfair kicks.
 *
 * @param client  Client index.
 */
void EvaluateClientJoinRules(int client)
{
    if (!IsValidHumanClient(client))
    {
        return;
    }

    g_Player[client].hasCompletedJoinCheck = true;

    if (!g_Plugin.enabled || !g_Plugin.showOnJoin || IsClientRulesExempt(client) || g_Player[client].adminForced)
    {
        return;
    }

    if (g_Plugin.storageDegraded || g_Player[client].HasValidAgreement(GetTime(), g_Plugin.expiration))
    {
        return;
    }

    g_Player[client].adminForced = false;
    g_Player[client].currentPage = 0;
    g_Player[client].QueuePrompt(0.0, true);
}
