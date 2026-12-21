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
 * @brief       Menu Based Rules SourceMod Plugin
 * Displays a configurable rules menu panel to clients automatically upon
 * joining a server or on demand via chat/admin commands, persisting agreement
 * timestamps via ClientPrefs cookies.
 *
 * @version     2.3.2
 * @copyright   Radioactive Gaming
 * @license     GPL-3.0-or-later
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <clientprefs>
#include <sdktools_entoutput>

#define MAX_RULE_LINES       10
#define MAX_RULE_LINE_LENGTH 512
#define MAX_MENU_TEXT_LENGTH 128
#define MAX_PANEL_PAGES      5
#define MAX_PANEL_PAYLOAD    440
#define PLUGIN_AUTHORS       "XARiUS, X8ETr1x, TheOGCaptainUndies"
#define PLUGIN_DESCRIPTION   "Display menu of rules to clients when they join a server, or by console command."
#define PLUGIN_NAME          "Menu Based Rules"
#define PLUGIN_URL           "https://github.com/Radioactive-Gaming/sm-menu-based-rules/"
#define PLUGIN_VERSION       "2.3.2"

/* ============================================================================
 * Data Structures
 * ============================================================================ */

enum struct Player
{
    int index;             /**< Client slot index (1 to MaxClients). */
    int userId;            /**< Cached client UserID for fast timer creation without native calls. */
    int agreedTimestamp;   /**< Unix timestamp of the client's last valid rules agreement (0 if none). */
    float firstPromptTime; /**< Engine timestamp when the current mandatory prompt cycle began. */
    float menuShownTime;   /**< Engine timestamp when the active mandatory rules panel was sent. */
    float readySinceTime;  /**< Engine timestamp when the client first passed team/class readiness checks. */
    float actedSinceTime;  /**< Engine timestamp when the client first sent confirmed input this map. */
    float lastInputTime;   /**< Engine timestamp of the client's most recent confirmed input tick. */
    float lastChatTime;    /**< Engine timestamp of the client's most recent say/say_team message. */
    float combatUntilTime; /**< Engine timestamp until which an alive player is considered in active combat. */
    float lastWeaponSelectTime; /**< Engine timestamp of the client's most recent weapon-select command. */
    bool adminChecked;     /**< True once OnClientPostAdminCheck has completed for the slot. */
    bool cookiesCached;    /**< True once ClientPrefs cookies have finished caching for the slot. */
    bool hasCompletedJoinCheck; /**< True once initial join-rules evaluation has executed for this connection. */
    bool mandatoryActive;  /**< True while a mandatory rules panel is actively displayed to the slot. */
    bool replacingPanel;   /**< True while panel.Send() is replacing an active rules panel on the same tick. */
    bool optionsActive;    /**< True if the active mandatory panel rendered Agree/Disagree options. */
    bool panelHadOptions;  /**< True if the most recently sent rules panel rendered Agree/Disagree options. */
    bool adminForced;      /**< True when the active/queued prompt was triggered manually via sm_showrules. */
    bool kickPending;      /**< True once a delayed kick timer has been queued for the slot. */
    bool explicitDisagree; /**< True if the pending kick was triggered by explicit Disagree (slot 9). */
    bool displayFailureKickPending; /**< True if the pending kick was triggered by repeated display failures. */
    bool hudWarningSent;   /**< True once a chat notice has been sent to a client whose HUD suppressed panels. */
    bool hudChecked;       /**< True once cl_showtextmsg has been queried for the current prompt cycle. */
    bool hudSuppressed;    /**< True when cl_showtextmsg is confirmed 0 on the client. */
    bool awaitingHudQuery; /**< True while an in-flight QueryClientConVar for cl_showtextmsg is pending for this slot. */
    bool hasSpawned;       /**< True once the client has spawned alive at least once this session. */
    bool hasActed;         /**< True once the client has sent any button/impulse input or menu response. */
    bool sessionActed;     /**< True once the client has confirmed live keyboard/mouse presence this map. */
    int displayCount;      /**< Number of consecutive menu display retry attempts for the slot. */
    int chatDeferCount;    /**< Number of times recent chat activity has deferred enforcement this cycle. */
    int exitDismissCount;  /**< Number of times slot 0 (MenuCancel_Exit) has dismissed the prompt this cycle. */
    int currentPage;       /**< Zero-based page index currently displayed in the paginated rules panel. */
    int panelDisplayTime;  /**< Duration in seconds configured when the active rules panel was sent. */
    int lastButtons;       /**< Previous tick's IN_* button bitmask to detect actual state changes vs stuck/Alt-Tab keys. */
    int kickSerial;        /**< Monotonic generation counter invalidating cancelled kick timers. */
    Handle retryTimer;     /**< Active repeating timer handle awaiting an unobstructed menu slot. */

    /**
     * Closes any active retry timer handle and resets all per-client state
     * fields to their default zero values while preserving the client index.
     */
    void Reset()
    {
        int savedIndex = this.index;
        delete this.retryTimer;

        Player def;
        this = def;
        this.index = savedIndex;
    }

    /**
     * Resets all cl_showtextmsg HUD verification and warning state fields.
     */
    void ClearHudState()
    {
        this.hudWarningSent   = false;
        this.hudChecked       = false;
        this.hudSuppressed    = false;
        this.awaitingHudQuery = false;
    }

    /**
     * Invalidates any pending delayed kick timer for this slot without altering
     * active prompt or retry state.
     */
    void CancelKick()
    {
        if (this.kickPending)
        {
            this.kickPending               = false;
            this.explicitDisagree          = false;
            this.displayFailureKickPending = false;
            this.kickSerial++;
        }
    }

    /**
     * Resets transient per-round/per-life input and combat activity tracking
     * fields while updating the baseline button bitmask.
     *
     * @param currentButtons  Current IN_* button bitmask (0 on map start).
     */
    void ResetActivityState(int currentButtons = 0)
    {
        this.hasActed             = false;
        this.actedSinceTime       = 0.0;
        this.lastInputTime        = 0.0;
        this.combatUntilTime      = 0.0;
        this.lastWeaponSelectTime = 0.0;
        this.lastButtons          = currentButtons;
    }

    /**
     * Clears active panel display tracking flags without altering retry timers,
     * HUD verification state, or pending kicks.
     */
    void ClearActivePanelState()
    {
        this.mandatoryActive = false;
        this.optionsActive   = false;
        this.panelHadOptions = false;
    }

    /**
     * Resets all transient rules prompt, HUD check, and pending kick state
     * fields while preserving connection-lifetime fields (such as index,
     * userId, agreedTimestamp, adminChecked, and cookiesCached).
     *
     * @param keepAdminForced  True to preserve adminForced across state clear.
     */
    void ClearPromptState(bool keepAdminForced = false)
    {
        this.displayCount              = 0;
        this.chatDeferCount            = 0;
        this.exitDismissCount          = 0;
        this.currentPage               = 0;
        this.firstPromptTime           = 0.0;
        this.replacingPanel            = false;
        this.ClearActivePanelState();
        if (!keepAdminForced)
        {
            this.adminForced           = false;
        }
        this.panelDisplayTime          = 0;
        this.ClearHudState();
        this.CancelKick();
    }

    /**
     * Lazily caches and returns the client's UserID so timer creation avoids
     * redundant GetClientUserId() native calls across retries and kicks.
     *
     * @return  Cached positive client UserID.
     */
    int EnsureUserId()
    {
        if (this.userId <= 0)
        {
            this.userId = GetClientUserId(this.index);
        }
        return this.userId;
    }

    /**
     * Extends the active combat protection timestamp if the new expiry is later
     * than the currently tracked combat window.
     *
     * @param expiryTime  Engine timestamp until which combat protection applies.
     */
    void ExtendCombatWindow(float expiryTime)
    {
        if (expiryTime > this.combatUntilTime)
        {
            this.combatUntilTime = expiryTime;
        }
    }

    /**
     * Evaluates whether recent chat activity (within 5.0 seconds, capped at 3
     * deferrals per cycle) should temporarily defer enforcement, incrementing
     * chatDeferCount when triggered.
     *
     * @param nowEngine  Current engine timestamp from GetEngineTime().
     * @return           True if enforcement should be deferred for active chat.
     */
    bool ShouldDeferForChat(float nowEngine)
    {
        if (this.lastChatTime > 0.0 &&
            (nowEngine - this.lastChatTime) <= 5.0 &&
            this.chatDeferCount < 3)
        {
            this.chatDeferCount++;
            return true;
        }
        return false;
    }

    /**
     * Stops any active retry timer and resets all transient rules prompt,
     * HUD check, and pending kick state fields.
     *
     * @param keepAdminForced  True to preserve adminForced across state clear.
     */
    void CancelPrompt(bool keepAdminForced = false)
    {
        delete this.retryTimer;
        this.ClearPromptState(keepAdminForced);
    }

    /**
     * Clears the active panel options flag, resets the consecutive display
     * failure counter, and re-queues the repeating retry timer.
     */
    void DeferMandatoryPrompt()
    {
        this.panelHadOptions = false;
        this.displayCount    = 0;
        this.StartRetryTimer(false);
    }

    /**
     * Starts or restarts the repeating menu display retry timer for this slot.
     *
     * @param resetAttempts  True to reset displayCount to 0 (new prompt), false
     *                       to preserve cumulative attempts across re-queues.
     */
    void StartRetryTimer(bool resetAttempts = true)
    {
        delete this.retryTimer;

        if (resetAttempts)
        {
            this.displayCount = 0;
        }

        /* Reuse cached UserID via helper to avoid duplicate native calls. */
        this.retryTimer = CreateTimer(3.0, Timer_CheckForMenu, this.EnsureUserId(), TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }

    /**
     * Clears the cached retry timer reference without closing it (used inside
     * the timer callback immediately before returning Plugin_Stop).
     */
    void ClearRetryTimerRef()
    {
        this.retryTimer = null;
        this.displayCount = 0;
    }

    /**
     * Schedules a single delayed kick timer for this client if one is not
     * already pending, preventing duplicate timer allocations and log entries.
     *
     * @param delay               Delay in seconds before executing Timer_KickPlayer.
     * @param explicitDisagree    True when triggered by explicit Disagree (slot 9).
     * @param displayFailureKick  True when triggered by exhausted panel display attempts.
     */
    void ScheduleKick(float delay = 0.5, bool explicitDisagree = false, bool displayFailureKick = false)
    {
        if (this.kickPending)
        {
            return;
        }

        this.kickPending = true;
        this.explicitDisagree = explicitDisagree;
        this.displayFailureKickPending = displayFailureKick;
        this.kickSerial++;

        /* Reuse cached UserID via helper to avoid duplicate native calls. */
        DataPack pack;
        CreateDataTimer(delay, Timer_KickPlayer, pack, TIMER_FLAG_NO_MAPCHANGE);
        pack.WriteCell(this.EnsureUserId());
        pack.WriteCell(this.kickSerial);
    }

    /**
     * Checks whether this client holds a valid, unexpired rules agreement
     * timestamp relative to the provided current time and expiration window.
     *
     * @param now                Current Unix timestamp from GetTime().
     * @param expirationSeconds  Agreement validity duration in seconds (0 = never expires).
     * @return                   True if the client has a valid agreement, false otherwise.
     */
    bool HasValidAgreement(int now, int expirationSeconds)
    {
        /* Allow a 300-second tolerance for minor backward NTP clock adjustments
         * so valid stored agreements are not invalidated by system time drift. */
        if (this.agreedTimestamp <= 0 || (this.agreedTimestamp - now) > 300)
        {
            return false;
        }

        if (expirationSeconds <= 0)
        {
            return true;
        }

        return (now - this.agreedTimestamp) < expirationSeconds;
    }
}

enum struct PluginState
{
    bool enabled;            /**< Cached boolean state of sm_showrules_enabled. */
    bool showOnJoin;         /**< Cached boolean state of sm_showrules_showonjoin. */
    bool showToAdmins;       /**< Cached boolean state of sm_showrules_showtoadmins. */
    bool displayFailureKick; /**< Cached boolean state of sm_showrules_displayfailurekick. */
    bool showMenuOptions;    /**< Cached boolean state of sm_showrules_showmenuoptions. */
    bool intermissionCalled; /**< True while the game is in round-end/map-end intermission. */

    int menuTime;            /**< Cached duration in seconds of sm_showrules_menutime. */
    int displayAttempts;     /**< Cached retry limit of sm_showrules_displayattempts. */
    int expiration;          /**< Cached agreement expiration window in seconds. */

    Cookie cookie;           /**< ClientPrefs cookie handle storing agreement Unix timestamps. */

    /**
     * Frees the cookie handle and resets all plugin state fields to their
     * default zero values.
     */
    void Reset()
    {
        delete this.cookie;

        PluginState def;
        this = def;
    }
}

/* ============================================================================
 * ConVars
 * ============================================================================ */

ConVar g_cvEnabled;            /**< Whether the plugin is enabled. */
ConVar g_cvMenuTime;           /**< Seconds before the rules menu times out. */
ConVar g_cvShowOnJoin;         /**< Whether to show the rules menu automatically on join. */
ConVar g_cvShowToAdmins;       /**< Whether to show the rules menu on join to admins. */
ConVar g_cvDisplayAttempts;    /**< Maximum 3-second retry attempts to display the rules menu. */
ConVar g_cvDisplayFailureKick; /**< Whether to kick clients after exhausting display attempts. */
ConVar g_cvShowMenuOptions;    /**< Whether to show Agree/Disagree options vs. a single Close option. */
ConVar g_cvExpiration;         /**< Hours before a prior rules agreement expires. */

/* ============================================================================
 * Globals
 * ============================================================================ */

Player g_Player[MAXPLAYERS + 1]; /**< Per-client rules state and retry timer tracking. */
PluginState g_PluginState;       /**< Global cached ConVar settings and runtime state. */

/* ============================================================================
 * Plugin Metadata
 * ============================================================================ */

public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHORS,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

/* ============================================================================
 * Global Forwards
 * ============================================================================ */

/**
 * Called when the plugin is loaded. Registers ConVars, hooks change events,
 * registers cookies and translations, and initializes late-loaded clients.
 */
public void OnPluginStart()
{
    CreateConVar(
        "sm_showrules_version",
        PLUGIN_VERSION,
        "Menu Rules Version",
        FCVAR_SPONLY | FCVAR_REPLICATED | FCVAR_NOTIFY | FCVAR_DONTRECORD
    );

    g_cvEnabled = CreateConVar(
        "sm_showrules_enabled",
        "1",
        "Enable this plugin. (1 = Enabled, 0 = Disabled)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvMenuTime = CreateConVar(
        "sm_showrules_menutime",
        "120",
        "Time in seconds to display rules menu to client before dissolving (and kicking them).",
        FCVAR_NONE,
        true,
        1.0,
        true,
        3600.0
    );

    g_cvShowOnJoin = CreateConVar(
        "sm_showrules_showonjoin",
        "1",
        "Display Rules menu to clients automatically upon joining the server. (1 = Yes, 0 = No)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvShowToAdmins = CreateConVar(
        "sm_showrules_showtoadmins",
        "0",
        "On join, display menu to admins. (1 = Yes, 0 = No)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvDisplayAttempts = CreateConVar(
        "sm_showrules_displayattempts",
        "20",
        "Number of times to attempt to display the rules menu. (3 second intervals)",
        FCVAR_NONE,
        true,
        1.0,
        true,
        200.0
    );

    g_cvDisplayFailureKick = CreateConVar(
        "sm_showrules_displayfailurekick",
        "1",
        "Kick the client if the rules cannot be displayed after defined display attempts. (1 = Yes, 0 = No)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvShowMenuOptions = CreateConVar(
        "sm_showrules_showmenuoptions",
        "1",
        "Shows agree/disagree options instead of a single option to close the rules menu. (1 = Agree/Disagree, 0 = Close only)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvExpiration = CreateConVar(
        "sm_showrules_expiration",
        "24",
        "Number of hours before the previous terms agreement expires. (0 = Never expires)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        87600.0
    );

    /* Initialize cached ConVar values immediately */
    g_PluginState.enabled            = g_cvEnabled.BoolValue;
    g_PluginState.menuTime           = g_cvMenuTime.IntValue;
    g_PluginState.showOnJoin         = g_cvShowOnJoin.BoolValue;
    g_PluginState.showToAdmins       = g_cvShowToAdmins.BoolValue;
    g_PluginState.displayAttempts    = g_cvDisplayAttempts.IntValue;
    g_PluginState.displayFailureKick = g_cvDisplayFailureKick.BoolValue;
    g_PluginState.showMenuOptions    = g_cvShowMenuOptions.BoolValue;
    g_PluginState.expiration         = g_cvExpiration.IntValue * 3600;

    /* Hook live ConVar changes */
    g_cvEnabled.AddChangeHook(OnConVarChanged);
    g_cvMenuTime.AddChangeHook(OnConVarChanged);
    g_cvShowOnJoin.AddChangeHook(OnConVarChanged);
    g_cvShowToAdmins.AddChangeHook(OnConVarChanged);
    g_cvDisplayAttempts.AddChangeHook(OnConVarChanged);
    g_cvDisplayFailureKick.AddChangeHook(OnConVarChanged);
    g_cvShowMenuOptions.AddChangeHook(OnConVarChanged);
    g_cvExpiration.AddChangeHook(OnConVarChanged);

    /* Register admin commands and chat command listeners */
    RegAdminCmd("sm_showrules", Command_AdminShowRules, ADMFLAG_KICK, "sm_showrules <#userid|name>");
    AddCommandListener(Command_PlayerShowRules, "say");
    AddCommandListener(Command_PlayerShowRules, "say_team");

    /* Hook server map-change and round-restart commands so intermission state is
     * latched immediately before level teardown cancels active menus. */
    AddCommandListener(CommandListener_MapTransition, "changelevel");
    AddCommandListener(CommandListener_MapTransition, "map");
    AddCommandListener(CommandListener_MapTransition, "sm_map");
    AddCommandListener(CommandListener_MapTransition, "mp_restartgame");

    /* Hook round/game state events via HookEventEx so non-TF2 games load cleanly */
    HookEventEx("teamplay_round_start",     Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("teamplay_restart_round",   Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("round_start",              Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("dod_round_start",          Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("game_start",               Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("teamplay_round_win",       Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("teamplay_round_stalemate", Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("round_end",                Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("dod_round_win",            Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("teamplay_game_over",       Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("tf_game_over",             Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("cs_intermission",          Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("finale_win",               Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("map_transition",           Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("server_changelevel",       Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("game_end",                 Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("game_newmap",              Event_GameOver,   EventHookMode_PostNoCopy);
    HookEventEx("hl2mp_round_end",          Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("ins_round_end",            Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("nmrih_round_end",          Event_RoundWin,   EventHookMode_PostNoCopy);
    HookEventEx("player_spawn",             Event_PlayerSpawn, EventHookMode_Post);
    HookEventEx("player_death",             Event_PlayerDeath, EventHookMode_Post);
    HookEventEx("player_team",              Event_PlayerTeam,  EventHookMode_Post);
    HookEventEx("player_hurt",              Event_PlayerHurt,  EventHookMode_Post);

    /* Hook universal Source engine intermission/end-game entity inputs so custom
     * maps and mods without standard round-end events also pause kicks cleanly. */
    HookEntityOutput("game_end", "EndGame", EntityOutput_GameOver);
    HookEntityOutput("point_intermission", "Activate", EntityOutput_GameOver);

    /* Load translation files */
    LoadTranslations("common.phrases");
    LoadTranslations("showrules.phrases");
    LoadTranslations("showrulesdata.phrases");

    /* Register ClientPrefs cookie for rule acceptance timestamps */
    g_PluginState.cookie = RegClientCookie("showrules", "Rules Agreement Timestamp", CookieAccess_Protected);

    /* Initialize client slot indices and evaluate already-connected clients on late-load */
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].index = i;

        if (!IsClientConnected(i))
        {
            continue;
        }

        g_Player[i].userId = GetClientUserId(i);

        /* Use consolidated human-client check to avoid repeated bot/HLTV/Replay guards. */
        if (!IsClientInGame(i) || !IsValidHumanClient(i))
        {
            continue;
        }

        /* Mark already-in-game clients as having completed initial join checks
         * on late-load so mid-map plugin reloads never trigger unexpected join
         * enforcement kicks on players who are already playing on the server. */
        g_Player[i].hasCompletedJoinCheck = true;

        if (GetClientTeam(i) >= 1)
        {
            g_Player[i].readySinceTime = GetEngineTime();
        }

        if (IsPlayerAlive(i))
        {
            /**
             * Record baseline button state on late-load without synthesizing
             * active input so AFK players standing alive in spawn are not
             * prematurely kicked if the rules menu times out after a reload.
             */
            g_Player[i].hasSpawned = true;
            g_Player[i].lastButtons = GetClientButtons(i);
        }
        else if (IsClientReadyForMenu(i))
        {
            /**
             * Record baseline button state on late-load without assuming a held
             * button is live input, as Alt-Tabbed or toggle-bound clients can
             * transmit static non-zero button masks indefinitely while AFK.
             */
            g_Player[i].lastButtons = GetClientButtons(i);
        }

        if (AreClientCookiesCached(i))
        {
            OnClientCookiesCached(i);
        }

        if (IsClientAuthorized(i))
        {
            OnClientPostAdminCheck(i);
        }
    }

    AutoExecConfig(true, "plugin.sm-menu-based-rules");
    LogMessage("[INFO] Plugin loaded.");
}

/**
 * Called when the map starts. Ensures intermission tracking state is cleared
 * even if the previous map ended abruptly via console changelevel, and resets
 * per-map client spawn/input activity flags so players persisting across map
 * changes are not prematurely kicked while AFK on the new map's MOTD.
 */
public void OnMapStart()
{
    g_PluginState.intermissionCalled = false;

    /* Connected clients do not fire OnClientConnected across map changes;
     * clear per-session spawn, input, readiness timestamps, and transient menu/timer
     * state (TIMER_FLAG_NO_MAPCHANGE timers are already freed by SourceMod on map end). */
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i))
        {
            bool hadPendingPrompt = (g_Player[i].retryTimer != null || g_Player[i].mandatoryActive);
            bool wasAdminForced   = g_Player[i].adminForced;

            g_Player[i].retryTimer       = null;
            /* Clear transient prompt/kick state via helper to avoid duplicated resets. */
            g_Player[i].ClearPromptState();
            g_Player[i].ResetActivityState(0);
            g_Player[i].hasSpawned       = false;
            g_Player[i].sessionActed     = false;
            g_Player[i].lastChatTime     = 0.0;
            g_Player[i].readySinceTime   = 0.0;

            /* If a client connected during map transition and their initial join prompt
             * timer was freed by TIMER_FLAG_NO_MAPCHANGE before they ever answered it,
             * allow EvaluateClientJoinRules() to re-queue the prompt on the new map. */
            if (hadPendingPrompt && !wasAdminForced)
            {
                g_Player[i].hasCompletedJoinCheck = false;
            }

            /* Only evaluate join rules on map start for clients whose initial
             * connection check has not completed yet, preventing already-connected
             * players from being subjected to new join-kick prompts across map changes. */
            if (IsClientInGame(i) &&
                !g_Player[i].hasCompletedJoinCheck &&
                g_Player[i].adminChecked && g_Player[i].cookiesCached)
            {
                EvaluateClientJoinRules(i);
            }
            else if (hadPendingPrompt && wasAdminForced && IsClientInGame(i))
            {
                g_Player[i].adminForced = true;
                g_Player[i].StartRetryTimer(true);
            }
        }
    }
}

/**
 * Called when a client connects to the server. Caches the client's UserID
 * for zero-overhead timer scheduling.
 *
 * @param client    Client index.
 */
public void OnClientConnected(int client)
{
    /* Guarantee a clean per-slot state in case a prior disconnect was missed. */
    g_Player[client].Reset();
    g_Player[client].userId = GetClientUserId(client);
}

/**
 * Called when the map ends. Marks intermission active through map teardown so
 * late MenuCancel_Timeout callbacks during level transition never kick players.
 */
public void OnMapEnd()
{
    g_PluginState.intermissionCalled = true;
}

/**
 * Called when the plugin is unloaded. Cleans up active client retry timers
 * and resets global plugin state.
 */
public void OnPluginEnd()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].Reset();
    }

    g_PluginState.Reset();
}

/**
 * Called once a client has connected and passed admin checks. Evaluates
 * eligibility and cookie expiration before scheduling rules display.
 *
 * @param client    Client index.
 */
public void OnClientPostAdminCheck(int client)
{
    /* Skip bots, SourceTV, and Replay clients via unified helper. */
    if (!IsValidHumanClient(client))
    {
        return;
    }

    g_Player[client].adminChecked = true;

    if (!g_Player[client].cookiesCached && AreClientCookiesCached(client))
    {
        OnClientCookiesCached(client);
    }

    if (g_Player[client].cookiesCached && !g_Player[client].hasCompletedJoinCheck)
    {
        EvaluateClientJoinRules(client);
    }
}

/**
 * Called when SourceMod finishes rebuilding or reloading the admin cache
 * (e.g., asynchronous SQL Admins resolution or sm_reloadadmins). Cancels any
 * pending join rules timers, active mandatory state, or queued kicks for
 * clients who now possess admin bypass privileges.
 *
 * @param part      Section of the admin cache that was rebuilt.
 */
public void OnRebuildAdminCache(AdminCachePart part)
{
    if (!g_PluginState.enabled || g_PluginState.showToAdmins)
    {
        return;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) &&
            !IsFakeClient(i) &&
            !g_Player[i].adminForced && IsClientRulesExempt(i))
        {
            /* Clear pending prompt and kick state for newly exempt admins. */
            g_Player[i].CancelPrompt();
        }
    }
}

/**
 * Called when a client's ClientPrefs cookies have been loaded from storage.
 *
 * @param client    Client index.
 */
public void OnClientCookiesCached(int client)
{
    /* Skip bots, SourceTV, and Replay clients via unified helper. */
    if (g_PluginState.cookie == null || !IsValidHumanClient(client))
    {
        return;
    }

    g_Player[client].cookiesCached = true;

    int cookieTimestamp = g_PluginState.cookie.GetInt(client);
    int now = GetTime();
    if (cookieTimestamp > g_Player[client].agreedTimestamp && (cookieTimestamp - now) <= 300)
    {
        g_Player[client].agreedTimestamp = cookieTimestamp;
    }
    else if (g_Player[client].agreedTimestamp > cookieTimestamp)
    {
        /* Persist an in-memory agreement that occurred before ClientPrefs finished caching. */
        g_PluginState.cookie.SetInt(client, g_Player[client].agreedTimestamp);
    }

    if (g_Player[client].adminChecked && !g_Player[client].hasCompletedJoinCheck)
    {
        EvaluateClientJoinRules(client);
    }
}

/**
 * Called when a client disconnects from the server. Resets all cached
 * state and stops any active retry timer for the slot.
 *
 * @param client    Client index.
 */
public void OnClientDisconnect(int client)
{
    g_Player[client].Reset();
}

/**
 * Called on every player movement command tick. Records the first non-zero
 * button or impulse input from a human client so auto-assigned AFK players
 * who spawn without touching their controls are distinguished from active players.
 *
 * @param client    Client index.
 * @param buttons   Bitmask of IN_* buttons currently held by the client.
 * @param impulse   Impulse command sent by the client on this tick.
 * @param vel       Desired movement velocity vector.
 * @param angles    Desired view angles vector.
 * @param weapon    Entity index of weapon being switched to (0 if none).
 * @param subtype   Weapon subtype.
 * @param cmdnum    Command number.
 * @param tickcount Server tick count.
 * @param seed      Random seed.
 * @param mouse     Mouse delta x/y array.
 * @return          Plugin_Continue.
 */
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon, int &subtype, int &cmdnum, int &tickcount, int &seed, int mouse[2])
{
    /* Guard against non-in-game client ticks during connection/loading or bot
     * entities so GetClientTeam() never throws a native error. */
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    /* Require IsClientReadyForMenu() plus a 1.0s post-readiness settle window before
     * recording player input so clicks or keypresses used to dismiss initial MOTD
     * or team-select VGUI screens (including in non-class games like CS:S/HL2DM/L4D2)
     * do not prematurely flag an idle or Alt-Tabbed player as active in-game.
     * Active-team players (team > 1) must also be alive so clicking to dismiss
     * VGUI screens while dead mid-round does not count as active gameplay input. */
    int team = GetClientTeam(client);
    int prevButtons = g_Player[client].lastButtons;
    g_Player[client].lastButtons = buttons;

    /* Require an actual input change (button press/release transition, non-zero
     * impulse command, or deliberate mouse movement while alive on an active team)
     * so stuck keys from Alt-Tabbing, toggle binds, idle optical mouse jitter,
     * scoreboard checks (IN_SCORE), or Spectator VGUI/MOTD mouse cursor movement
     * do not falsely mark a player active. */
    bool isAliveActiveTeam  = (team > 1 && IsPlayerAlive(client));
    int effectiveButtons    = (buttons & ~IN_SCORE);
    int effectivePrevBtns   = (prevButtons & ~IN_SCORE);
    bool hasDeliberateMouse = isAliveActiveTeam && (mouse[0] > 5 || mouse[0] < -5 || mouse[1] > 5 || mouse[1] < -5);
    bool hasFineMouse       = isAliveActiveTeam && g_Player[client].hasActed && (mouse[0] != 0 || mouse[1] != 0);
    bool hasWeaponSelect    = isAliveActiveTeam && (weapon != 0);
    bool hasFreshInput      = (effectiveButtons != effectivePrevBtns) || (impulse != 0) || hasWeaponSelect || hasDeliberateMouse;
    /* Require actual input transitions (button press/release, impulse, or mouse
     * movement) so a static stuck/Alt-Tab key cannot refresh lastInputTime while AFK. */
    bool hasOngoingInput    = hasFreshInput || hasFineMouse;

    /* Only record active gameplay input while alive on an active team (team > 1);
     * Spectator camera-cycling buttons (team == 1) must not mark a player active
     * or bypass accidental slot9 protection. */
    /* Cache engine time once per tick; fake clients are already excluded above. */
    float nowEngine = GetEngineTime();
    if (hasFreshInput &&
        team >= 1 &&
        IsClientReadyForMenu(client))
    {
        /* Require a 5.0s settle window in Spectator (team == 1) so clicking to
         * dismiss the initial HTML MOTD VGUI screen does not falsely mark an AFK
         * spectator as actively present. */
        float requiredSettle = (team == 1) ? 5.0 : 1.0;
        if ((nowEngine - g_Player[client].readySinceTime) >= requiredSettle)
        {
            g_Player[client].sessionActed = true;
        }
    }

    if (hasOngoingInput &&
        isAliveActiveTeam &&
        IsClientReadyForMenu(client))
    {
        /* Track explicit weapon-select commands (number keys or scroll wheel) so
         * players actively switching weapons are not kicked by accidental slot9 hits. */
        if (hasWeaponSelect)
        {
            g_Player[client].lastWeaponSelectTime = nowEngine;
        }

        /* Extend active combat window when an alive player fires or uses secondary attack
         * so mid-map plugin reloads do not pop up radio panels during firefights. */
        /* isAliveActiveTeam is already guaranteed by the enclosing if-block. */
        if ((buttons & (IN_ATTACK | IN_ATTACK2)) != 0)
        {
            g_Player[client].ExtendCombatWindow(nowEngine + 3.0);
        }

        if ((nowEngine - g_Player[client].readySinceTime) >= 1.0)
        {
            if (!g_Player[client].hasActed && hasFreshInput)
            {
                g_Player[client].hasActed = true;
                g_Player[client].sessionActed = true;
                g_Player[client].actedSinceTime = nowEngine;
            }

            /* Continuously refresh lastInputTime so mid-map AFK transitions
             * are distinguished from players actively playing during a prompt. */
            if (g_Player[client].hasActed)
            {
                g_Player[client].lastInputTime = nowEngine;
            }
        }
    }

    return Plugin_Continue;
}

/* ============================================================================
 * ConVar & Event Callbacks
 * ============================================================================ */

/**
 * Callback invoked whenever one of the plugin's monitored ConVars changes.
 *
 * @param convar    Handle to the ConVar that changed.
 * @param oldValue  Previous value string before the change.
 * @param newValue  New value string after the change.
 */
public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (convar == g_cvMenuTime)
    {
        g_PluginState.menuTime = convar.IntValue;
    }
    else if (convar == g_cvDisplayAttempts)
    {
        int previousAttempts = g_PluginState.displayAttempts;
        g_PluginState.displayAttempts = convar.IntValue;

        /* Reset accumulated display retry counters if the maximum attempt threshold
         * was lowered live so players already in the retry queue are not kicked
         * immediately on the next attempt. */
        if (g_PluginState.displayAttempts < previousAttempts)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                g_Player[i].displayCount = 0;
            }
        }
    }
    else if (convar == g_cvExpiration)
    {
        g_PluginState.expiration = convar.IntValue * 3600;
    }
    else if (convar == g_cvEnabled)
    {
        g_PluginState.enabled = convar.BoolValue;
        LogMessage("[INFO] Plugin %s.", g_PluginState.enabled ? "enabled" : "disabled");

        if (!g_PluginState.enabled)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Clear all active prompt and pending kick state when disabled live. */
                g_Player[i].CancelPrompt();
            }
        }
    }
    else if (convar == g_cvShowOnJoin)
    {
        g_PluginState.showOnJoin = convar.BoolValue;
        LogMessage("[INFO] Rules on join %s.", g_PluginState.showOnJoin ? "enabled" : "disabled");

        /* Clear pending non-admin join prompts immediately if showOnJoin is disabled live
         * so players in the retry queue are not unexpectedly kicked after the ConVar change. */
        if (!g_PluginState.showOnJoin)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!g_Player[i].adminForced)
                {
                    /* Clear non-forced join prompt and pending kick state. */
                    g_Player[i].CancelPrompt();
                }
            }
        }
    }
    else if (convar == g_cvShowToAdmins)
    {
        g_PluginState.showToAdmins = convar.BoolValue;
        LogMessage("[INFO] Rules to admins %s.", g_PluginState.showToAdmins ? "enabled" : "disabled");

        /* Cancel pending non-forced prompts for exempt admins if showToAdmins is disabled live. */
        if (!g_PluginState.showToAdmins)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (IsClientInGame(i) &&
                    !g_Player[i].adminForced && IsClientRulesExempt(i))
                {
                    /* Clear non-forced prompt and kick state for exempt admins. */
                    g_Player[i].CancelPrompt();
                }
            }
        }
    }
    else if (convar == g_cvDisplayFailureKick)
    {
        g_PluginState.displayFailureKick = convar.BoolValue;
        LogMessage("[INFO] Display failure kick %s.", g_PluginState.displayFailureKick ? "enabled" : "disabled");

        /* Reset accumulated display retry counters if failure kicking is disabled live. */
        if (!g_PluginState.displayFailureKick)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                g_Player[i].displayCount = 0;
            }
        }
    }
    else if (convar == g_cvShowMenuOptions)
    {
        g_PluginState.showMenuOptions = convar.BoolValue;
        LogMessage("[INFO] Menu options %s.", g_PluginState.showMenuOptions ? "enabled" : "disabled");

        /* Clear mandatory enforcement and pending kicks immediately if Agree/Disagree
         * options are disabled live, and stop non-forced retry timers so queued prompts
         * do not linger and trigger kicks if options are re-enabled later. */
        if (!g_PluginState.showMenuOptions)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!g_Player[i].adminForced)
                {
                    delete g_Player[i].retryTimer;
                }

                /* Clear mandatory enforcement state while preserving adminForced if active. */
                g_Player[i].ClearPromptState(true);
            }
        }
    }
}

/**
 * Event callback invoked when a round starts. Clears intermission state and
 * resets prior-round input activity timestamps so players who went AFK during
 * round-end humiliation or round transitions must send fresh input in the new
 * round before timeout or display-failure kicks can trigger.
 *
 * @param event         Handle to the round_start event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_PluginState.intermissionCalled = false;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            g_Player[i].ResetActivityState(GetClientButtons(i));
        }
    }
}

/**
 * Event callback invoked when a TF2 round is won. Pauses mandatory kicks during
 * all round-win bonus/humiliation transitions, including multi-stage sub-rounds
 * (cleared automatically when the next round starts).
 *
 * @param event         Handle to the teamplay_round_win event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_RoundWin(Event event, const char[] name, bool dontBroadcast)
{
    /* Latch intermission state, cancel pending kicks, and reset HUD checks via shared helper. */
    LatchIntermissionState(true);
}

/**
 * Event callback invoked when a TF2 round ends. Sets the intermission state.
 *
 * @param event         Handle to the teamplay_game_over / tf_game_over event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_GameOver(Event event, const char[] name, bool dontBroadcast)
{
    /* Latch intermission state, cancel pending kicks, and reset HUD checks via shared helper. */
    LatchIntermissionState(true);
}

/**
 * Event callback invoked when a player takes damage. Marks both the victim
 * and attacker as in active combat for 4.0 seconds so automatic rules panels
 * do not pop up mid-fight on plugin late-load or live ConVar toggles.
 *
 * @param event         Handle to the player_hurt event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
    float combatExpiry = GetEngineTime() + 4.0;

    int victim = GetClientOfUserId(event.GetInt("userid"));
    if (victim > 0 && victim <= MaxClients && IsClientInGame(victim) && !IsFakeClient(victim))
    {
        /* Update combat expiry via helper to avoid duplicated comparison logic. */
        g_Player[victim].ExtendCombatWindow(combatExpiry);
    }

    int attacker = GetClientOfUserId(event.GetInt("attacker"));
    if (attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker) && !IsFakeClient(attacker))
    {
        /* Update combat expiry via helper to avoid duplicated comparison logic. */
        g_Player[attacker].ExtendCombatWindow(combatExpiry);
    }
}

/**
 * Entity output callback invoked when a map triggers game_end (EndGame) or
 * point_intermission (Activate). Marks intermission active so players viewing
 * the end-of-map scoreboard are not kicked on menu timeout.
 *
 * @param output    Name of the entity output/input triggered.
 * @param caller    Entity index of the caller.
 * @param activator Entity index of the activator.
 * @param delay     Delay in seconds before firing.
 */
public void EntityOutput_GameOver(const char[] output, int caller, int activator, float delay)
{
    /* Latch intermission state and cancel pending kicks via shared helper. */
    LatchIntermissionState(false);
}

/**
 * Server command listener for changelevel and mp_restartgame. Latches
 * intermission state immediately before level teardown or restart freezes
 * so menu cancellations during transition never trigger player kicks.
 *
 * @param client    Client index executing the command (0 for server console).
 * @param command   Command name ("changelevel", "map", "sm_map", or "mp_restartgame").
 * @param argc      Number of command arguments.
 * @return          Plugin_Continue.
 */
public Action CommandListener_MapTransition(int client, const char[] command, int argc)
{
    /* Ignore unauthorized client console invocations of changelevel or mp_restartgame
     * so non-admin players cannot spoof intermissionCalled to suppress kicks. */
    if (client > 0 && !CheckCommandAccess(client, "sm_map", ADMFLAG_CHANGEMAP))
    {
        return Plugin_Continue;
    }

    /* Ignore bare command queries (e.g., typing "changelevel" or "mp_restartgame"
     * with no arguments to view usage/value) or "mp_restartgame 0", as no map
     * transition or round restart will fire Event_RoundStart to clear the latch. */
    if (argc < 1)
    {
        return Plugin_Continue;
    }

    char arg[64];
    GetCmdArg(1, arg, sizeof(arg));
    TrimString(arg);
    if (arg[0] == '\0')
    {
        return Plugin_Continue;
    }
    else if (StrEqual(command, "mp_restartgame", false) ? (StringToInt(arg) <= 0) : !IsMapValid(arg))
    {
        return Plugin_Continue;
    }

    g_PluginState.intermissionCalled = true;
    CancelPendingKicks();
    return Plugin_Continue;
}

/**
 * Invalidates all pending delayed kick timers across all client slots so
 * kicks queued right before round end or intermission cannot execute if a
 * rapid round restart clears intermissionCalled within the 0.5s delay window.
 */
void CancelPendingKicks()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].CancelKick();
    }
}

/**
 * Latches intermission state, invalidates any pending delayed kick timers,
 * and optionally clears per-slot HUD verification state across all clients.
 *
 * @param clearHud  True to reset cl_showtextmsg verification state on all slots.
 */
void LatchIntermissionState(bool clearHud = true)
{
    g_PluginState.intermissionCalled = true;
    CancelPendingKicks();

    if (clearHud)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            g_Player[i].ClearHudState();
        }
    }
}

/**
 * Event callback invoked when a player spawns into the world. Marks the client
 * as having spawned and clears stale pre-death input activity flags when
 * spawning alive so players who went AFK while dead are not kicked on the
 * exact tick they respawn before sending fresh post-spawn input.
 *
 * @param event         Handle to the player_spawn event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client))
    {
        /* Only mark hasSpawned when spawning alive on an active team (team > 1);
         * Source games fire player_spawn for Unassigned/Spectator observer entities
         * on connect while the client is still viewing the MOTD or team-select UI. */
        if (GetClientTeam(client) > 1 && IsPlayerAlive(client))
        {
            g_Player[client].hasSpawned = true;
            /* Always reset stale pre-death activity flags on respawn so stuck or
             * Alt-Tabbed held keys across death cannot preserve pre-death timestamps
             * without fresh post-spawn input. */
            g_Player[client].ResetActivityState(GetClientButtons(client));
        }
    }
}

/**
 * Event callback invoked when a player dies. Clears pre-death input activity
 * timestamps immediately so players revived in-place without firing player_spawn
 * (e.g., TF2 MvM Medic revives or L4D2 defibrillators) must send fresh input
 * after revival before timeout or display-failure kicks can trigger.
 *
 * @param event         Handle to the player_death event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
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
 * Event callback invoked when a player changes teams. Resets prior-team
 * input activity flags and readiness timestamps on any team transition so
 * players swapped or auto-balanced between active teams, or moved to
 * Spectator by an AFK manager, are not kicked on timeout or display failure
 * due to stale inputs while selecting a class or respawning.
 *
 * @param event         Handle to the player_team event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    if (event.GetBool("disconnect"))
    {
        return;
    }

    int client = GetClientOfUserId(event.GetInt("userid"));
    int newTeam = event.GetInt("team");

    if (client > 0 && client <= MaxClients && IsClientInGame(client) && !IsFakeClient(client))
    {
        /* Clear stale prior-team input flags so the client must actively interact
         * on their new team before timeout or display-failure kicks can trigger. */
        g_Player[client].ResetActivityState(GetClientButtons(client));
        g_Player[client].ClearHudState();
        g_Player[client].readySinceTime = (newTeam >= 1) ? GetEngineTime() : 0.0;

        /* Cancel any pending implicit kick (timeout or display failure) if an AFK
         * manager, auto-balance, or manual team switch moved the client during the
         * 0.5s kick delay window, and re-queue the prompt on their new team.
         * Preserve explicit Disagree (slot 9) kicks so players cannot dodge them. */
        if (g_Player[client].kickPending && !g_Player[client].explicitDisagree)
        {
            g_Player[client].CancelKick();
            g_Player[client].StartRetryTimer(false);
        }
    }
}

/* ============================================================================
 * Commands & Listeners
 * ============================================================================ */

/**
 * Admin command callback for sm_showrules. Forces the rules menu to display
 * for matching target players.
 *
 * @param client    Client index executing the command (0 for server console).
 * @param args      Number of command arguments.
 * @return          Plugin_Handled.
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

    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];

        if (!IsClientInGame(target))
        {
            continue;
        }

        /* Only mark this display as non-kicking adminForced if automatic join
         * enforcement is disabled, the target is an exempt admin, or the target
         * already holds a valid agreement—so running sm_showrules on an unverified
         * new player cannot strip mandatory join-enforcement kicks. */
        bool requiresMandatoryJoin = (g_PluginState.enabled &&
                                      g_PluginState.showOnJoin &&
                                      !IsClientRulesExempt(target) &&
                                      !g_Player[target].HasValidAgreement(GetTime(), g_PluginState.expiration));
        g_Player[target].adminForced = !requiresMandatoryJoin;

        /* Cancel any pending join-enforcement kick flag if an admin manually
         * overrides the prompt with sm_showrules. */
        g_Player[target].CancelKick();
        g_Player[target].displayCount = 0;
        g_Player[target].currentPage = 0;
        g_Player[target].ClearHudState();

        if (GetClientMenu(target) == MenuSource_None || g_Player[target].mandatoryActive)
        {
            delete g_Player[target].retryTimer;
            g_Player[target].displayCount = 0;
            ShowRulesMenu(target, false);
        }
        else
        {
            g_Player[target].StartRetryTimer();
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
 * Chat command listener for !rules and /rules. Opens the rules panel in
 * voluntary read-only mode unless a mandatory rules prompt is active.
 *
 * @param client    Client index sending the chat message.
 * @param command   Command name ("say" or "say_team").
 * @param argc      Number of command arguments.
 * @return          Plugin_Handled to suppress slash commands, Plugin_Continue otherwise.
 */
public Action Command_PlayerShowRules(int client, const char[] command, int argc)
{
    if (!g_PluginState.enabled || client <= 0 || !IsClientInGame(client) || IsFakeClient(client) || argc < 1)
    {
        return Plugin_Continue;
    }

    /* Record recent chat activity so timeout kicks are deferred while chatting. */
    g_Player[client].lastChatTime = GetEngineTime();

    char text[32];
    GetCmdArgString(text, sizeof(text));
    StripQuotes(text);
    TrimString(text);

    if (StrEqual(text, "!rules", false) || StrEqual(text, "/rules", false))
    {
        if (g_Player[client].kickPending)
        {
            return (text[0] == '/') ? Plugin_Handled : Plugin_Continue;
        }

        /* Cache GetClientMenu() once instead of querying it twice per command. */
        MenuSource activeMenu = GetClientMenu(client);

        /* If a mandatory rules prompt is active or queued (e.g., player just enabled
         * cl_showtextmsg 1 after seeing the HUD warning), re-send the mandatory panel
         * directly so they can agree instead of being trapped until timeout. */
        /* Require IsClientReadyForMenu() when flushing a queued retryTimer so typing
         * !rules while still in MOTD or team/class VGUI screens does not send a radio
         * panel behind an active VGUI overlay. */
        if (g_Player[client].mandatoryActive || g_Player[client].retryTimer != null)
        {
            /* Only re-send when no menu is currently open on the client's HUD so
             * spamming !rules while the mandatory panel is already visible cannot
             * repeatedly reset menuShownTime and evade timeout enforcement. */
            if (activeMenu == MenuSource_None &&
                (g_Player[client].mandatoryActive || IsClientReadyForMenu(client)))
            {
                delete g_Player[client].retryTimer;
                g_Player[client].displayCount = 0;
                ShowRulesMenu(client, false);
            }
            return (text[0] == '/') ? Plugin_Handled : Plugin_Continue;
        }

        if (activeMenu != MenuSource_None)
        {
            return (text[0] == '/') ? Plugin_Handled : Plugin_Continue;
        }

        g_Player[client].currentPage = 0;
        ShowRulesMenu(client, true);
        return (text[0] == '/') ? Plugin_Handled : Plugin_Continue;
    }

    return Plugin_Continue;
}

/* ============================================================================
 * Sanitization Helpers
 * ============================================================================ */

/**
 * Copies and sanitizes an untrusted client display name in a single pass,
 * preserving UTF-8 character boundaries on truncation, replacing ASCII
 * control characters (0x01-0x1F, 0x7F), and neutralizing UTF-8 Unicode
 * bidirectional formatting overrides (U+202A-U+202E, U+2066-U+2069) with
 * spaces to prevent chat color spoofing, text reversal, and log injection.
 *
 * @param src       Source display name.
 * @param dest      Sanitized output buffer.
 * @param maxlen    Maximum length of output buffer.
 */
void SanitizeClientName(const char[] src, char[] dest, int maxlen)
{
    if (maxlen <= 0)
    {
        return;
    }

    int copiedLen = strcopy(dest, maxlen, src);

    if (copiedLen >= maxlen - 1)
    {
        TrimIncompleteUtf8(dest, 0, maxlen - 1);
    }

    for (int i = 0; dest[i] != '\0'; i++)
    {
        int b0 = view_as<int>(dest[i]) & 0xFF;

        if ((b0 > 0x00 && b0 < 0x20) || b0 == 0x7F)
        {
            dest[i] = ' ';
            continue;
        }

        if (b0 == 0xE2 && dest[i + 1] != '\0' && dest[i + 2] != '\0')
        {
            int b1 = view_as<int>(dest[i + 1]) & 0xFF;
            int b2 = view_as<int>(dest[i + 2]) & 0xFF;

            if ((b1 == 0x80 && b2 >= 0xAA && b2 <= 0xAE) ||
                (b1 == 0x81 && b2 >= 0xA6 && b2 <= 0xA9))
            {
                dest[i]     = ' ';
                dest[i + 1] = ' ';
                dest[i + 2] = ' ';
                i += 2;
            }
        }
    }
}

/**
 * Trims a trailing incomplete multi-byte UTF-8 sequence if truncation occurred
 * at endIdx, while preserving complete 2-, 3-, and 4-byte characters that
 * happen to end cleanly at the boundary.
 *
 * @param buffer    Null-terminated UTF-8 string buffer.
 * @param startIdx  Minimum index to inspect.
 * @param endIdx    Index of the null terminator.
 */
void TrimIncompleteUtf8(char[] buffer, int startIdx, int endIdx)
{
    if (endIdx <= startIdx)
    {
        return;
    }

    int i = endIdx - 1;
    while (i > startIdx && (view_as<int>(buffer[i]) & 0xC0) == 0x80)
    {
        i--;
    }

    int lead = view_as<int>(buffer[i]) & 0xFF;
    if ((lead & 0x80) == 0)
    {
        return;
    }

    int expectedLen = 1;
    if ((lead & 0xE0) == 0xC0)
    {
        expectedLen = 2;
    }
    else if ((lead & 0xF0) == 0xE0)
    {
        expectedLen = 3;
    }
    else if ((lead & 0xF8) == 0xF0)
    {
        expectedLen = 4;
    }

    if ((endIdx - i) < expectedLen)
    {
        buffer[i] = '\0';
    }
}

/**
 * Checks whether a connected client slot belongs to a human player rather than
 * a bot, SourceTV, or Replay entity.
 *
 * @param client    Client index.
 * @return          True if the client is a human player, false otherwise.
 */
bool IsValidHumanClient(int client)
{
    return (!IsFakeClient(client) && !IsClientSourceTV(client) && !IsClientReplay(client));
}

/* ============================================================================
 * Menu Display & Timers
 * ============================================================================ */

/**
 * Checks whether a client is ready to receive a radio menu panel without being
 * blocked by initial team/MOTD or TF2 class-selection VGUI screens.
 * Spectators (team 1) do not select a class and are considered ready once joined.
 *
 * @param client    Client index.
 * @return          True if the client is in-game on a team and has chosen a class
 *                  (or joined Spectator), false if still in MOTD/team/class UI.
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

    /* In Source mods without class-selection netprops (e.g., CS:S, L4D2, HL2DM),
     * players join an active team while still dismissing the HTML MOTD or model
     * selection VGUI. Allow a 5.0-second post-join settle window before reporting
     * readiness so VGUI overlays do not block initial panel delivery. */
    if (team > 1 && !hasClassNetProp && (nowEngine - g_Player[client].readySinceTime) < 5.0)
    {
        return false;
    }

    if (IsPlayerAlive(client))
    {
        g_Player[client].hasSpawned = true;
    }

    return true;
}

/**
 * Checks whether the client's movement and HUD controls are currently frozen
 * by the engine or map (such as during unhooked scoreboard intermissions,
 * round-end freezes, or scripted cutscenes).
 *
 * @param client    Client index.
 * @return          True if FL_FROZEN or FL_ATCONTROLS is set on the client.
 */
bool IsClientControlsFrozen(int client)
{
    if (!IsClientInGame(client))
    {
        return false;
    }

    return (GetEntityFlags(client) & (FL_FROZEN | FL_ATCONTROLS)) != 0;
}

/**
 * Determines whether a client has exited initial VGUI/MOTD screens long enough
 * that repeated panel.Send() failures should count toward display-failure kicks.
 * Only alive, actively playing clients qualify; Spectators and dead players are deferred.
 *
 * @param client    Client index.
 * @return          True if the client is alive and actively sending input, false otherwise.
 */
bool ShouldCountDisplayFailure(int client)
{
    if (!IsClientReadyForMenu(client) || IsClientControlsFrozen(client))
    {
        return false;
    }

    float nowEngine = GetEngineTime();
    /* Use unified chat deferral check to avoid duplicated window/cap logic. */
    if (g_Player[client].combatUntilTime > nowEngine || g_Player[client].ShouldDeferForChat(nowEngine))
    {
        return false;
    }

    bool recentlyActive = g_Player[client].hasActed &&
                          g_Player[client].lastInputTime > 0.0 &&
                          ((nowEngine - g_Player[client].lastInputTime) <= 15.0);

    /* Require either recent alive gameplay input (within 15.0s) or confirmed
     * map presence (sessionActed) so truly AFK spawn/MOTD clients are not
     * penalized, while active players or Spectators with cl_showtextmsg 0
     * cannot evade display-failure warnings and kicks between 3.0s timer ticks. */
    if (!recentlyActive && !g_Player[client].sessionActed)
    {
        return false;
    }

    if (IsPlayerAlive(client))
    {
        g_Player[client].hasSpawned = true;
    }

    return true;
}

/**
 * Builds and sends the translated rules panel to a client.
 *
 * @param client     Target client index.
 * @param voluntary  True if opened voluntarily via chat command (Close button only).
 */
void ShowRulesMenu(int client, bool voluntary = false)
{
    /* Never allow a voluntary read-only display to overwrite active, queued,
     * or pending-kick mandatory enforcement state on the same tick. */
    if (voluntary &&
        (g_Player[client].mandatoryActive ||
         g_Player[client].retryTimer != null ||
         g_Player[client].kickPending))
    {
        return;
    }

    char title[MAX_MENU_TEXT_LENGTH];
    char phrase[16];
    char ruleLines[MAX_RULE_LINES][MAX_RULE_LINE_LENGTH];
    char question[MAX_MENU_TEXT_LENGTH];
    char optionPrimary[MAX_MENU_TEXT_LENGTH];
    char optionSecondary[MAX_MENU_TEXT_LENGTH];
    char optionNext[MAX_MENU_TEXT_LENGTH];
    char optionBack[MAX_MENU_TEXT_LENGTH];

    bool showOptions = (g_PluginState.showMenuOptions && !voluntary);

    FormatEx(title, sizeof(title), "%T", "Rules menu title", client);
    FormatEx(optionNext, sizeof(optionNext), "%T", "Next", client);
    FormatEx(optionBack, sizeof(optionBack), "%T", "Back", client);

    /* Pre-format footer options and reserve their exact byte length (+ formatting
     * overhead for slot prefixes/newlines) so long
     * translation lines never overflow Source's 511-byte radio panel buffer or
     * silently clip rule text and Agree/Disagree options. */
    int baseReservedBytes = strlen(title) + 8;
    if (showOptions)
    {
        FormatEx(question,        sizeof(question),        "%T", "Agree Question", client);
        FormatEx(optionPrimary,   sizeof(optionPrimary),   "%T", "Yes Option",     client);
        FormatEx(optionSecondary, sizeof(optionSecondary), "%T", "No Option",      client);
        baseReservedBytes += strlen(question) + strlen(optionPrimary) + strlen(optionSecondary) + 28;
    }
    else
    {
        FormatEx(optionPrimary, sizeof(optionPrimary), "%T", "Close Option", client);
        baseReservedBytes += strlen(optionPrimary) + 12;
    }

    int singlePageBudget = MAX_PANEL_PAYLOAD - baseReservedBytes;
    int navOverhead      = strlen(optionNext) + strlen(optionBack) + 16;
    int pageBudget       = singlePageBudget - navOverhead;
    if (pageBudget < 64)
    {
        pageBudget = 64;
    }

    /* Partition non-empty translated rule lines across pages based on each line's
     * formatted byte footprint so multi-paragraph rules paginate cleanly instead
     * of truncating mid-sentence at the 511-byte ShowMenu usermessage limit. */
    int pageStartLine[MAX_PANEL_PAGES];
    int pageEndLine[MAX_PANEL_PAGES];
    int totalPages = 0;
    int currentBytes = 0;
    int totalRuleBytes = 0;
    bool hasLineOnPage = false;

    for (int i = 1; i <= MAX_RULE_LINES; i++)
    {
        FormatEx(phrase, sizeof(phrase), "Rule Line %d", i);
        FormatEx(ruleLines[i - 1], MAX_RULE_LINE_LENGTH, "%T", phrase, client);
        if (ruleLines[i - 1][0] != '\0' && ruleLines[i - 1][1] != '\0')
        {
            totalRuleBytes += strlen(ruleLines[i - 1]) + 4;
        }
    }

    /* If all rule lines fit within singlePageBudget without Back/Next items,
     * use singlePageBudget so single-page rule sets do not split unnecessarily. */
    if (totalRuleBytes <= singlePageBudget)
    {
        pageBudget = singlePageBudget;
    }

    for (int i = 1; i <= MAX_RULE_LINES; i++)
    {
        if (ruleLines[i - 1][0] != '\0' && ruleLines[i - 1][1] != '\0')
        {
            /* Account for SourceMod Panel.DrawText() formatting prefix and newline overhead. */
            int lineLen = strlen(ruleLines[i - 1]) + 4;
            if (lineLen > pageBudget)
            {
                int safeCut = pageBudget - 4;
                ruleLines[i - 1][safeCut] = '\0';
                TrimIncompleteUtf8(ruleLines[i - 1], 0, safeCut);
                lineLen = strlen(ruleLines[i - 1]) + 4;
            }

            if (!hasLineOnPage)
            {
                if (totalPages >= MAX_PANEL_PAGES)
                {
                    break;
                }
                pageStartLine[totalPages] = i - 1;
                pageEndLine[totalPages]   = i - 1;
                currentBytes              = lineLen;
                hasLineOnPage             = true;
            }
            else if ((currentBytes + lineLen) <= pageBudget)
            {
                pageEndLine[totalPages] = i - 1;
                currentBytes           += lineLen;
            }
            else
            {
                totalPages++;
                if (totalPages >= MAX_PANEL_PAGES)
                {
                    hasLineOnPage = false;
                    break;
                }
                pageStartLine[totalPages] = i - 1;
                pageEndLine[totalPages]   = i - 1;
                currentBytes              = lineLen;
                hasLineOnPage             = true;
            }
        }
    }

    if (hasLineOnPage)
    {
        totalPages++;
    }

    if (totalPages <= 0)
    {
        totalPages = 1;
        pageStartLine[0] = 0;
        pageEndLine[0]   = -1;
    }

    if (g_Player[client].currentPage < 0 || g_Player[client].currentPage >= totalPages)
    {
        g_Player[client].currentPage = 0;
    }

    int activePage = g_Player[client].currentPage;
    Panel panel = new Panel();

    if (totalPages > 1)
    {
        char pagedTitle[MAX_MENU_TEXT_LENGTH];
        FormatEx(pagedTitle, sizeof(pagedTitle), "%s (%d/%d)", title, activePage + 1, totalPages);
        panel.SetTitle(pagedTitle);
    }
    else
    {
        panel.SetTitle(title);
    }

    for (int lineIdx = pageStartLine[activePage]; lineIdx <= pageEndLine[activePage]; lineIdx++)
    {
        if (ruleLines[lineIdx][0] != '\0' && ruleLines[lineIdx][1] != '\0')
        {
            panel.DrawText(ruleLines[lineIdx]);
        }
    }

    if (showOptions)
    {
        panel.DrawText(question);
        panel.CurrentKey = 4;
        panel.DrawItem(optionPrimary);

        if (activePage > 0)
        {
            panel.CurrentKey = 6;
            panel.DrawItem(optionBack);
        }

        if ((activePage + 1) < totalPages)
        {
            panel.CurrentKey = 7;
            panel.DrawItem(optionNext);
        }

        /* Place Disagree on key 9 instead of 5 to avoid accidental kicks from
         * common gameplay weapon/PDA/disguise/bomb slot 5 keypresses. */
        panel.CurrentKey = 9;
        panel.DrawItem(optionSecondary);
    }
    else
    {
        panel.CurrentKey = 4;
        panel.DrawItem(optionPrimary);

        if (activePage > 0)
        {
            panel.CurrentKey = 6;
            panel.DrawItem(optionBack);
        }

        if ((activePage + 1) < totalPages)
        {
            panel.CurrentKey = 7;
            panel.DrawItem(optionNext);
        }
    }

    /* Set mandatory tracking state prior to panel.Send() when sending a mandatory
     * prompt so any synchronous MenuCancel_NoDisplay callback inside panel.Send()
     * is captured accurately instead of being ignored. Unconditionally mark
     * replacingPanel true during panel.Send() so closing any prior rules panel
     * (including voluntary !rules panels) does not trigger MenuCancel_Interrupted
     * against the newly assigned mandatory state. */
    g_Player[client].replacingPanel  = true;
    g_Player[client].mandatoryActive = showOptions;
    g_Player[client].optionsActive   = showOptions;
    g_Player[client].panelHadOptions = showOptions;
    /* Cache engine time once instead of calling GetEngineTime() twice on the same tick. */
    float nowEngine = GetEngineTime();
    if (showOptions && g_Player[client].firstPromptTime <= 0.0)
    {
        g_Player[client].firstPromptTime = nowEngine;
    }
    g_Player[client].menuShownTime   = nowEngine;
    g_Player[client].panelDisplayTime = g_PluginState.menuTime;

    bool sent = panel.Send(client, MenuHandler_RulesPanel, g_PluginState.menuTime);
    /* Always clear replacingPanel immediately after synchronous panel.Send()
     * so future legitimate MenuCancel_Interrupted events are never suppressed. */
    g_Player[client].replacingPanel  = false;
    delete panel;

    if (!voluntary)
    {
        if (sent)
        {
            /* Cancel any stale implicit kick timer (timeout or display failure) when a
             * fresh rules panel is successfully delivered to the client. */
            if (g_Player[client].kickPending && !g_Player[client].explicitDisagree)
            {
                g_Player[client].CancelKick();
            }

            /* Do not reset displayCount here: panel.Send() only queues the network
             * usermessage and asynchronous MenuCancel_NoDisplay callbacks may still
             * fire on the next frame. displayCount resets upon confirmed client interaction. */
        }
        else if (!g_PluginState.intermissionCalled && IsServerProcessing())
        {
            /* Clear mandatoryActive on send failure; if a synchronous MenuCancel_NoDisplay
             * already handled retry scheduling, avoid double-incrementing displayCount. */
            bool alreadyHandled = (showOptions && !g_Player[client].mandatoryActive);
            g_Player[client].ClearActivePanelState();

            if (alreadyHandled)
            {
                return;
            }

            /* Delegate display-failure retry/warning/kick logic to shared helper. */
            HandleMenuDisplayFailure(client, showOptions);
        }
        else
        {
            /* Clear active mandatory flags if send failed during intermission,
             * while preserving adminForced and resetting stale pre-intermission
             * retry attempts before re-queuing for the next round. */
            g_Player[client].ClearActivePanelState();
            g_Player[client].StartRetryTimer(true);
        }
    }
}

/**
 * Checks whether a client is exempt from mandatory rules enforcement via
 * admin bypass privileges while sm_showrules_showtoadmins is disabled.
 *
 * @param client    Client index to evaluate.
 * @return          True if the client is exempt from join rules enforcement.
 */
bool IsClientRulesExempt(int client)
{
    return (!g_PluginState.showToAdmins && CheckCommandAccess(client, "sm_showrules_bypass", ADMFLAG_GENERIC, true));
}

/**
 * Re-displays a mandatory rules panel immediately if at least 1.0 second has
 * elapsed since the previous display and no competing menu is open; otherwise
 * defers to the 3.0-second retry timer to prevent usermessage flooding.
 *
 * @param client    Client index to re-prompt.
 */
void RequeueMandatoryPrompt(int client)
{
    if ((GetEngineTime() - g_Player[client].menuShownTime) >= 1.0 && GetClientMenu(client) == MenuSource_None)
    {
        ShowRulesMenu(client, false);
    }
    else
    {
        g_Player[client].StartRetryTimer(false);
    }
}

/**
 * Re-queues the retry timer if a cancelled panel required mandatory options
 * during active gameplay or was admin-forced during intermission; otherwise
 * clears the transient adminForced flag.
 *
 * @param client          Client index.
 * @param hadOptions      True if the cancelled panel required Agree/Disagree options.
 * @param wasAdminForced  True if the prompt was manually triggered via sm_showrules.
 */
void RequeueAfterCancel(int client, bool hadOptions, bool wasAdminForced)
{
    if ((!g_PluginState.intermissionCalled && hadOptions) || (g_PluginState.intermissionCalled && wasAdminForced))
    {
        g_Player[client].StartRetryTimer(false);
    }
    else
    {
        g_Player[client].adminForced = false;
    }
}

/**
 * Broadcasts a sanitized public chat notice when a player declines the rules.
 *
 * @param client    Client index who declined the rules.
 */
void AnnouncePublicDisagreement(int client)
{
    char rawClientName[MAX_NAME_LENGTH];
    char safeClientName[MAX_NAME_LENGTH];
    GetClientName(client, rawClientName, sizeof(rawClientName));
    SanitizeClientName(rawClientName, safeClientName, sizeof(safeClientName));

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            PrintToChat(i, "[SM] %s %t", safeClientName, "Player disagreed public");
        }
    }
}

/**
 * Records a valid rules agreement timestamp in memory and ClientPrefs storage
 * and notifies the client in chat.
 *
 * @param client    Client index who agreed to the rules.
 * @param now       Current Unix timestamp from GetTime().
 */
void RecordClientAgreement(int client, int now)
{
    g_Player[client].agreedTimestamp = now;

    if (g_PluginState.cookie != null && AreClientCookiesCached(client))
    {
        g_PluginState.cookie.SetInt(client, now);
    }

    PrintToChat(client, "[SM] %t", "Player agrees to rules");
}

/**
 * Dispatches an asynchronous QueryClientConVar check for cl_showtextmsg and
 * falls back safely if the engine rejects the query.
 *
 * @param client    Client index to query.
 */
void QueryClientHudTextMsg(int client)
{
    g_Player[client].hudChecked = false;
    g_Player[client].awaitingHudQuery = true;
    if (QueryClientConVar(client, "cl_showtextmsg", OnQueryShowTextMsg) == QUERYCOOKIE_FAILED)
    {
        /* SourceMod will not invoke OnQueryShowTextMsg when the query fails
         * to dispatch; clear awaitingHudQuery and treat cl_showtextmsg as
         * unsupported so the state machine never stalls waiting for a callback. */
        g_Player[client].awaitingHudQuery = false;
        g_Player[client].hudChecked = true;
        g_Player[client].hudSuppressed = false;
    }
}

/**
 * Handles both synchronous panel.Send() failures and asynchronous
 * MenuCancel_NoDisplay cancellations using a single unified retry, HUD ConVar
 * verification, and display-failure kick state machine.
 *
 * @param client               Client index whose rules panel failed to display.
 * @param hadOptions           True if the failed panel required Agree/Disagree options.
 * @param checkValidAgreement  True to abort retries if a non-forced client already holds
 *                             a valid agreement (used on asynchronous NoDisplay callbacks).
 */
void HandleMenuDisplayFailure(int client, bool hadOptions, bool checkValidAgreement = false)
{
    /**
     * Defer display-failure retries/kicks while ClientPrefs cookies are
     * still loading so returning players with a stored agreement are
     * evaluated cleanly once cached.
     */
    if (g_PluginState.cookie != null && !g_Player[client].cookiesCached)
    {
        g_Player[client].StartRetryTimer(false);
        return;
    }

    /**
     * Abort retries and prevent display-failure kicks if the client holds
     * admin bypass privileges while sm_showrules_showtoadmins is disabled.
     */
    if (IsClientRulesExempt(client))
    {
        g_Player[client].ClearRetryTimerRef();
        g_Player[client].adminForced = false;
        return;
    }

    /**
     * Stop retrying and prevent display-failure kicks if automatic join
     * enforcement was disabled live and this prompt was not admin-forced.
     */
    if (!g_PluginState.showOnJoin && !g_Player[client].adminForced)
    {
        g_Player[client].ClearRetryTimerRef();
        g_Player[client].adminForced = false;
        return;
    }

    /* Stop retrying or kicking if a non-forced client now holds a valid
     * agreement (e.g., sm_showrules_expiration increased live). */
    if (checkValidAgreement &&
        !g_Player[client].adminForced &&
        g_Player[client].HasValidAgreement(GetTime(), g_PluginState.expiration))
    {
        g_Player[client].ClearRetryTimerRef();
        return;
    }

    /* Do not penalize displayCount or kick if the client is still in initial
     * team/class selection, within the VGUI/MOTD settle window, or if another
     * menu superseded the slot on the exact tick panel.Send() ran. */
    if (!g_PluginState.intermissionCalled && IsServerProcessing() &&
        (!ShouldCountDisplayFailure(client) || GetClientMenu(client) != MenuSource_None))
    {
        g_Player[client].StartRetryTimer(false);
        return;
    }

    if (!g_PluginState.intermissionCalled)
    {
        g_Player[client].displayCount++;

        int requiredAttempts = (g_Player[client].hudWarningSent && g_PluginState.displayAttempts < 3)
                               ? 3
                               : g_PluginState.displayAttempts;
        if (g_Player[client].displayCount >= requiredAttempts)
        {
            if (!g_Player[client].hudWarningSent)
            {
                /* Warn the player once in chat and grant one full retry cycle to fix
                 * cl_showtextmsg or use !rules, resetting hudChecked/hudSuppressed so
                 * a fresh post-warning ConVar query verifies whether HUD text remains
                 * suppressed after the grace cycle. */
                g_Player[client].displayCount = 0;
                g_Player[client].hudWarningSent = true;
                g_Player[client].hudSuppressed = false;
                QueryClientHudTextMsg(client);

                if (IsClientInGame(client))
                {
                    PrintToChat(client, "[SM] %t", "Rules display failed warning");
                }

                g_Player[client].StartRetryTimer(false);
            }
            else if (g_Player[client].awaitingHudQuery)
            {
                /* Wait for the in-flight cl_showtextmsg query to finish before deciding. */
                g_Player[client].StartRetryTimer(false);
            }
            else if (!g_Player[client].hudChecked || !g_Player[client].hudSuppressed)
            {
                /* Re-verify cl_showtextmsg before kicking on send failure: if the client
                 * has cl_showtextmsg 1 enabled (or just re-enabled it after the warning),
                 * a transient VGUI/buy-menu overlay blocked the panel rather than HUD
                 * suppression—keep retrying without kicking. */
                g_Player[client].displayCount = 0;
                QueryClientHudTextMsg(client);
                g_Player[client].StartRetryTimer(false);
            }
            else
            {
                g_Player[client].ClearRetryTimerRef();
                bool wasAdminForcedSend = g_Player[client].adminForced;
                g_Player[client].adminForced = false;

                if (g_PluginState.displayFailureKick && hadOptions && g_PluginState.showMenuOptions && !wasAdminForcedSend && !IsClientRulesExempt(client))
                {
                    g_Player[client].ScheduleKick(0.5, false, true);
                }
            }
        }
        else
        {
            g_Player[client].StartRetryTimer(false);
        }
    }
    else if (g_Player[client].adminForced)
    {
        /* Preserve admin-forced prompts triggered during intermission so they
         * display once the next round starts rather than being silently dropped. */
        g_Player[client].StartRetryTimer(true);
    }
    else
    {
        g_Player[client].adminForced = false;
    }
}

/**
 * Menu callback handling selections and cancellations on the rules panel.
 * Expects slot 4 for Agree/Close and slot 9 for Disagree.
 *
 * @param menu      Menu/Panel handle.
 * @param action    MenuAction type.
 * @param param1    Client index.
 * @param param2    Selected item position or MenuCancel reason.
 * @return          0.
 */
public int MenuHandler_RulesPanel(Menu menu, MenuAction action, int param1, int param2)
{
    if (param1 <= 0 || param1 > MaxClients || !g_PluginState.enabled)
    {
        return 0;
    }

    /* Ignore synchronous MenuCancel_Interrupted callbacks triggered when ShowRulesMenu()
     * directly replaces an already-open rules panel with a refreshed panel. */
    if (g_Player[param1].replacingPanel && action == MenuAction_Cancel && param2 == MenuCancel_Interrupted)
    {
        return 0;
    }

    /* Ignore callbacks if the client is no longer in-game (e.g., disconnected on
     * the same frame as a timeout or map transition). */
    if (!IsClientInGame(param1))
    {
        g_Player[param1].mandatoryActive = false;
        return 0;
    }

    /* Abort mandatory enforcement if the client gained admin bypass privileges
     * asynchronously (e.g., SQL Admins) or if showToAdmins was disabled live. */
    if (!g_Player[param1].adminForced && IsClientRulesExempt(param1))
    {
        g_Player[param1].mandatoryActive = false;
        return 0;
    }

    /* Handle page navigation (slot 6 = Back, slot 7 = Next) on voluntary panels
     * when mandatoryActive is false so players reading !rules can browse all pages. */
    if (!g_Player[param1].mandatoryActive && action == MenuAction_Select && (param2 == 6 || param2 == 7))
    {
        g_Player[param1].currentPage += (param2 == 7) ? 1 : -1;
        if (g_Player[param1].currentPage < 0)
        {
            g_Player[param1].currentPage = 0;
        }
        else if (g_Player[param1].currentPage >= MAX_PANEL_PAGES)
        {
            g_Player[param1].currentPage = MAX_PANEL_PAGES - 1;
        }
        ShowRulesMenu(param1, true);
        return 0;
    }

    /* Allow a late Agree selection (slot 4) to cancel a pending timeout kick or
     * record agreement if the client clicked Agree after a live ConVar toggle
     * cleared mandatoryActive while the panel was still open on their HUD. */
    /* Require panelHadOptions so clicking "Close" (slot 4) on a voluntary !rules
     * panel or a sm_showrules_showmenuoptions 0 close-only panel never falsely
     * records a rules agreement timestamp or persists a ClientPrefs cookie. */
    if (!g_Player[param1].mandatoryActive)
    {
        int now = GetTime();
        bool panelOfferedAgree = g_Player[param1].panelHadOptions;
        g_Player[param1].panelHadOptions = false;

        if (action == MenuAction_Select && param2 == 4 && panelOfferedAgree &&
            (g_Player[param1].kickPending || !g_PluginState.showMenuOptions ||
             !g_Player[param1].HasValidAgreement(now, g_PluginState.expiration)))
        {
            /* Player actively selected Agree; mark input as confirmed. */
            float nowEngine = GetEngineTime();
            g_Player[param1].hasActed = true;
            g_Player[param1].sessionActed = true;
            g_Player[param1].actedSinceTime = nowEngine;
            g_Player[param1].lastInputTime = nowEngine;

            /* Persist agreement timestamp and notify player via shared helper. */
            RecordClientAgreement(param1, now);
            g_Player[param1].CancelKick();
            g_Player[param1].adminForced     = false;
        }

        return 0;
    }

    if (action == MenuAction_Select)
    {
        /* Any menu slot selection proves the client is actively at their keyboard. */
        bool hadPriorActed       = g_Player[param1].hasActed;
        float priorLastInputTime = g_Player[param1].lastInputTime;
        float nowEngine = GetEngineTime();
        g_Player[param1].hasActed = true;
        g_Player[param1].sessionActed = true;
        g_Player[param1].lastInputTime = nowEngine;
        if (g_Player[param1].actedSinceTime <= 0.0)
        {
            g_Player[param1].actedSinceTime = nowEngine;
        }

        /* Handle page navigation (slot 6 = Back, slot 7 = Next) while preserving
         * mandatory enforcement state and original prompt timestamps. */
        if (param2 == 6 || param2 == 7)
        {
            g_Player[param1].currentPage += (param2 == 7) ? 1 : -1;
            if (g_Player[param1].currentPage < 0)
            {
                g_Player[param1].currentPage = 0;
            }
            else if (g_Player[param1].currentPage >= MAX_PANEL_PAGES)
            {
                g_Player[param1].currentPage = MAX_PANEL_PAGES - 1;
            }
            g_Player[param1].displayCount = 0;
            ShowRulesMenu(param1, false);
            return 0;
        }

        bool hadOptions     = g_Player[param1].optionsActive;
        bool wasAdminForced = g_Player[param1].adminForced;
        g_Player[param1].mandatoryActive = false;
        g_Player[param1].optionsActive = false;
        g_Player[param1].panelHadOptions = false;
        g_Player[param1].adminForced = false;

        /* A menu selection confirms the panel rendered on the client; clear any
         * prior display failure streak and HUD suppression flag. */
        g_Player[param1].displayCount  = 0;
        g_Player[param1].hudSuppressed = false;

        if (!hadOptions)
        {
            if (param2 == 4)
            {
                return 0;
            }
        }
        else if (param2 == 4)
        {
            /* Persist agreement timestamp and notify player via shared helper. */
            RecordClientAgreement(param1, GetTime());
            return 0;
        }
        else if (param2 == 9)
        {
            /* Ignore Disagree presses during round-end/map-end intermission or while
             * player controls are frozen by the engine/map (e.g., end-of-map overlays). */
            if (g_PluginState.intermissionCalled || IsClientControlsFrozen(param1))
            {
                g_Player[param1].adminForced = wasAdminForced;
                return 0;
            }

            /* Guard against accidental slot9 keypresses within 1.5s of display,
             * while actively engaged in combat or movement/action inputs, before
             * confirmed recent alive input (or after going AFK/opening an overlay),
             * while viewing the scoreboard (IN_SCORE), right after chatting, or while
             * dead/spectating (where slot9 camera/HUD binds are common) by re-showing
             * the panel once instead of kicking. Also defer if the client is not yet
             * fully clear of team/class VGUI readiness checks. */
            /* Reuse nowEngine captured at the top of MenuAction_Select on the same tick. */
            int activeActionButtons = (IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT |
                                       IN_JUMP | IN_DUCK | IN_USE | IN_RELOAD |
                                       IN_SPEED | IN_WALK | IN_ATTACK | IN_ATTACK2 |
                                       IN_ATTACK3 | IN_ALT1 | IN_ALT2 | IN_ZOOM |
                                       IN_WEAPON1 | IN_WEAPON2 | IN_GRENADE1 |
                                       IN_GRENADE2 | IN_SCORE);
            /* Require confirmed live input within 1.5s prior to slot 9 so players
             * returning from Steam Overlay, console, or VGUI screens are re-prompted
             * rather than unintentionally kicked on a stray keypress. */
            bool hasRecentPriorInput = (hadPriorActed &&
                                        priorLastInputTime > 0.0 &&
                                        (nowEngine - priorLastInputTime) <= 1.5);
            bool isLikelyAccidentalSlot9 = ((nowEngine - g_Player[param1].menuShownTime) < 2.0 ||
                                            (!wasAdminForced && g_Player[param1].combatUntilTime > nowEngine) ||
                                            (!wasAdminForced && g_Player[param1].lastWeaponSelectTime > 0.0 && (nowEngine - g_Player[param1].lastWeaponSelectTime) <= 1.5) ||
                                            (!wasAdminForced && (GetClientButtons(param1) & activeActionButtons) != 0) ||
                                            (!wasAdminForced && g_Player[param1].lastChatTime > 0.0 && (nowEngine - g_Player[param1].lastChatTime) <= 2.0) ||
                                            (!wasAdminForced && (GetClientTeam(param1) <= 1 || !IsPlayerAlive(param1))) ||
                                            (!wasAdminForced && !IsClientReadyForMenu(param1)) ||
                                            (!wasAdminForced && !hasRecentPriorInput));
            if (isLikelyAccidentalSlot9 && (wasAdminForced || g_Player[param1].exitDismissCount < 3))
            {
                g_Player[param1].exitDismissCount++;
                g_Player[param1].adminForced = wasAdminForced;
                RequeueMandatoryPrompt(param1);
                return 0;
            }

            bool isExemptAdmin = IsClientRulesExempt(param1);

            /* Only announce disagreement or enforce kicks if Agree/Disagree options
             * and join enforcement (or an admin-forced prompt) are still active. */
            if (!isExemptAdmin && g_PluginState.showMenuOptions && (g_PluginState.showOnJoin || wasAdminForced))
            {
                AnnouncePublicDisagreement(param1);
            }

            /* Do not kick players when the rules panel was triggered manually
             * via sm_showrules rather than automatic join enforcement. */
            if (!wasAdminForced && !isExemptAdmin && g_PluginState.showOnJoin && g_PluginState.showMenuOptions)
            {
                g_Player[param1].ScheduleKick(0.5, true);
            }
            return 0;
        }

        /* Re-display the mandatory panel without penalizing displayCount if an
         * unexpected menu slot selection arrived (e.g., stale keypress race).
         * Always restore adminForced so sm_showrules prompts never lose their
         * non-kicking protection even if showmenuoptions or intermission changed live. */
        g_Player[param1].adminForced = wasAdminForced;
        if (!g_PluginState.intermissionCalled && hadOptions)
        {
            /* Count unexpected menuselect slots toward exitDismissCount so players
             * cannot send menuselect 1-8 to dismiss the panel indefinitely without
             * reaching timeout or triggering slot 0/9 enforcement. */
            if (wasAdminForced || g_Player[param1].exitDismissCount < 3)
            {
                g_Player[param1].exitDismissCount++;
                RequeueMandatoryPrompt(param1);
            }
            else
            {
                g_Player[param1].adminForced = false;
                if (!IsClientRulesExempt(param1) && g_PluginState.showMenuOptions && g_PluginState.showOnJoin)
                {
                    AnnouncePublicDisagreement(param1);
                    g_Player[param1].ScheduleKick(0.5, true);
                }
            }
        }
    }
    else if (action == MenuAction_Cancel)
    {
        bool hadOptions = g_Player[param1].optionsActive;
        bool wasAdminForced = g_Player[param1].adminForced;
        g_Player[param1].mandatoryActive = false;
        g_Player[param1].optionsActive = false;

        switch (param2)
        {
            case MenuCancel_Disconnected:
            {
                g_Player[param1].panelHadOptions = false;
                g_Player[param1].adminForced = false;
                return 0;
            }
            case MenuCancel_Timeout:
            {
                /* Do not kick players when Agree/Disagree options or automatic join
                 * enforcement are disabled, or when an admin-forced panel times out. */
                if (!g_PluginState.intermissionCalled &&
                    IsServerProcessing() &&
                    hadOptions &&
                    g_PluginState.showMenuOptions &&
                    g_PluginState.showOnJoin &&
                    !g_Player[param1].adminForced)
                {
                    /**
                     * Abort timeout enforcement immediately if the client holds
                     * admin bypass privileges while sm_showrules_showtoadmins is disabled.
                     */
                    if (IsClientRulesExempt(param1))
                    {
                        g_Player[param1].panelHadOptions = false;
                        g_Player[param1].displayCount = 0;
                        g_Player[param1].ClearHudState();
                        return 0;
                    }

                    /**
                     * Defer timeout kicks if ClientPrefs cookies have not finished
                     * caching yet so returning players with a stored agreement are
                     * never kicked due to database latency.
                     */
                    if (g_PluginState.cookie != null && !g_Player[param1].cookiesCached)
                    {
                        /* Defer timeout enforcement while ClientPrefs cookies finish loading. */
                        g_Player[param1].DeferMandatoryPrompt();
                        return 0;
                    }

                    /* Abort timeout enforcement if the client now holds a valid,
                     * unexpired agreement (e.g., sm_showrules_expiration raised live). */
                    if (g_Player[param1].HasValidAgreement(GetTime(), g_PluginState.expiration))
                    {
                        g_Player[param1].panelHadOptions = false;
                        g_Player[param1].displayCount = 0;
                        g_Player[param1].adminForced = false;
                        return 0;
                    }

                    int team = GetClientTeam(param1);

                    /* Defer timeout kicks and re-queue if the client is currently in an
                     * unready team/class VGUI screen, is in Spectator (team 1, where camera
                     * switching and Spectator VGUI overlays can mask radio panels), has not
                     * yet sent any control input after becoming ready, has frozen controls
                     * (e.g., unhooked end-of-map scoreboard intermission), went AFK or opened
                     * an input-capturing overlay (Steam Overlay, console, or chat) mid-prompt
                     * without sending fresh input within the last 5.0 seconds, was shown the
                     * panel for less than 10.0 seconds (e.g., ultra-low menutime), or if an
                     * active-team player is currently dead. */
                    float nowEngine = GetEngineTime();
                    bool recentlyActive = (g_Player[param1].lastInputTime > 0.0 &&
                                           (nowEngine - g_Player[param1].lastInputTime) <= 5.0);

                    /* Enforce a 10.0s absolute floor and the maximum of the live
                     * sm_showrules_menutime and the duration active when the panel was sent
                     * so live ConVar changes never shorten an already-displayed prompt. */
                    int effectiveMenuTime = (g_PluginState.menuTime > g_Player[param1].panelDisplayTime)
                                            ? g_PluginState.menuTime
                                            : g_Player[param1].panelDisplayTime;
                    float minRequiredDisplay = (effectiveMenuTime > 10) ? float(effectiveMenuTime) : 10.0;
                    float elapsedPromptTime = (g_Player[param1].firstPromptTime > 0.0)
                                              ? (nowEngine - g_Player[param1].firstPromptTime)
                                              : (nowEngine - g_Player[param1].menuShownTime);
                    /* Once a player has confirmed active presence this map (sessionActed),
                     * do not allow camping in Spectator, self-killing, or pausing movement
                     * for 5s right before timeout to defer mandatory rules enforcement forever. */
                    bool activeGameplayReady = (team > 1 && IsPlayerAlive(param1) &&
                                                g_Player[param1].hasActed && recentlyActive);
                    if (elapsedPromptTime < minRequiredDisplay ||
                        !IsClientReadyForMenu(param1) ||
                        IsClientControlsFrozen(param1) ||
                        g_Player[param1].combatUntilTime > nowEngine ||
                        /* Evaluate chat deferral before checking activity so chatDeferCount increments properly. */
                        g_Player[param1].ShouldDeferForChat(nowEngine) ||
                        (!g_Player[param1].sessionActed && !activeGameplayReady))
                    {
                        /* Re-queue prompt cleanly via unified deferral helper. */
                        g_Player[param1].DeferMandatoryPrompt();
                        return 0;
                    }

                    /* Query cl_showtextmsg before enforcing a timeout kick if the client
                     * has not yet been warned or previously had HUD text suppressed, so
                     * toggled cl_showtextmsg settings are re-verified accurately. */
                    if (!g_Player[param1].hudChecked || g_Player[param1].hudSuppressed)
                    {
                        g_Player[param1].panelHadOptions = false;

                        /* If the player was already warned in chat and still has confirmed
                         * HUD text suppression (cl_showtextmsg 0) after the full grace
                         * cycle, enforce the kick or stop cleanly instead of looping
                         * indefinitely across repeated menu timeouts. */
                        if (g_Player[param1].hudWarningSent &&
                            g_Player[param1].hudChecked &&
                            g_Player[param1].hudSuppressed &&
                            !g_Player[param1].awaitingHudQuery)
                        {
                            g_Player[param1].ClearRetryTimerRef();
                            g_Player[param1].ClearHudState();
                            g_Player[param1].adminForced = false;

                            if (g_PluginState.displayFailureKick)
                            {
                                g_Player[param1].ScheduleKick(0.5, false, true);
                            }
                            return 0;
                        }

                        g_Player[param1].displayCount = 0;
                        bool wasHudChecked = g_Player[param1].hudChecked;
                        /* Clear stale hudChecked state before dispatching a fresh query so
                         * concurrent NoDisplay retries wait for the new ConVar response. */
                        QueryClientHudTextMsg(param1);

                        /* On the first check, query cl_showtextmsg and grant one full retry cycle;
                         * if already checked and still suppressed, re-queue only if failure kicks
                         * are enabled so sm_showrules_displayfailurekick 0 stops cleanly. */
                        if (!wasHudChecked || g_PluginState.displayFailureKick)
                        {
                            g_Player[param1].StartRetryTimer(false);
                        }
                        else
                        {
                            g_Player[param1].ClearRetryTimerRef();
                            g_Player[param1].adminForced = false;
                        }
                        return 0;
                    }

                    /* Reset hudChecked and hudWarningSent after a non-suppressed timeout pass
                     * so future prompts still re-verify cl_showtextmsg if changed later. */
                    g_Player[param1].ClearHudState();
                    g_Player[param1].displayCount = 0;
                    g_Player[param1].ScheduleKick();
                }
                else if (g_PluginState.intermissionCalled && hadOptions)
                {
                    /* Re-queue the mandatory prompt for the next round if it timed out
                     * during round-end/intermission rather than dropping enforcement. */
                    /* Re-queue prompt cleanly for the next round via unified deferral helper. */
                    g_Player[param1].DeferMandatoryPrompt();
                    return 0;
                }
                g_Player[param1].panelHadOptions = false;
                g_Player[param1].adminForced = false;
            }
            case MenuCancel_Interrupted:
            {
                /* Another server menu/vote (e.g., MapChooser/RTV) superseded the rules panel.
                 * Preserve displayCount so competing menus do not erase accumulated display-failure
                 * attempts on clients with cl_showtextmsg 0,
                 * while preserving HUD suppression/warning tracking so competing menus do not
                 * desynchronize hudChecked and hudSuppressed state.
                 * and re-queue cleanly so competing server menus do not kick players. */
                g_Player[param1].panelHadOptions = false;
                /* Only re-queue if the interrupted panel required mandatory Agree/Disagree options. */
                /* Also preserve and re-queue admin-forced prompts interrupted during
                 * intermission so sm_showrules requests are not silently dropped. */
                /* Re-queue or clear adminForced via shared cancellation helper. */
                RequeueAfterCancel(param1, hadOptions, wasAdminForced);
            }
            case MenuCancel_ExitBack:
            {
                /* Panels do not use ExitBack navigation; re-queue cleanly if received
                 * rather than treating it as an explicit rules refusal. */
                g_Player[param1].panelHadOptions = false;
                g_Player[param1].displayCount = 0;
                /* Re-queue or clear adminForced via shared cancellation helper. */
                RequeueAfterCancel(param1, hadOptions, wasAdminForced);
            }
            case MenuCancel_Exit:
            {
                g_Player[param1].panelHadOptions = false;
                g_Player[param1].displayCount = 0;

                /* Key 0 (slot10) is widely used across Source games to dismiss VGUI/MOTD
                 * overlays, buy menus, and built-in voice/radio menus. Re-display the
                 * mandatory panel instead of treating MenuCancel_Exit as an explicit
                 * refusal so players are only kicked if they explicitly choose Disagree
                 * (slot 9) or allow the mandatory prompt to time out, unless join
                 * enforcement was disabled live or a valid agreement already exists. */
                if (!g_PluginState.intermissionCalled &&
                    hadOptions &&
                    g_PluginState.showMenuOptions &&
                    (g_PluginState.showOnJoin || wasAdminForced) &&
                    (wasAdminForced || !g_Player[param1].HasValidAgreement(GetTime(), g_PluginState.expiration)))
                {
                    /* Allow up to 3 slot 0 dismissals per prompt cycle for closing VGUI/buy
                     * overlays; treat repeated dismissals beyond that as an explicit refusal
                     * so players cannot indefinitely evade the rules by pressing 0. */
                    if (wasAdminForced || g_Player[param1].exitDismissCount < 3)
                    {
                        g_Player[param1].exitDismissCount++;
                        g_Player[param1].adminForced = wasAdminForced;
                        RequeueMandatoryPrompt(param1);
                    }
                    else
                    {
                        g_Player[param1].adminForced = false;
                        if (!IsClientRulesExempt(param1) && g_PluginState.showMenuOptions && g_PluginState.showOnJoin)
                        {
                            AnnouncePublicDisagreement(param1);
                            g_Player[param1].ScheduleKick(0.5, true);
                        }
                    }
                    return 0;
                }

                g_Player[param1].adminForced = false;
            }
            case MenuCancel_NoDisplay:
            {
                g_Player[param1].panelHadOptions = false;
                /* Delegate asynchronous MenuCancel_NoDisplay handling to shared helper. */
                HandleMenuDisplayFailure(param1, hadOptions, true);
            }
        }
    }

    return 0;
}

/**
 * QueryClientConVar callback inspecting cl_showtextmsg on clients whose rules
 * panel timed out without interaction. Warns the player in chat if radio/HUD
 * text messages are disabled so they can re-enable them or use !rules.
 *
 * @param cookie    Query cookie handle.
 * @param client    Client index.
 * @param result    ConVar query result status.
 * @param cvarName  Queried ConVar name ("cl_showtextmsg").
 * @param cvarValue Client's current ConVar value string.
 */
public void OnQueryShowTextMsg(QueryCookie cookie, int client, ConVarQueryResult result, const char[] cvarName, const char[] cvarValue)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return;
    }

    /* Ignore stale ConVar query callbacks from a prior connection in this slot
     * or after the player has already agreed to the rules. */
    if (!g_Player[client].awaitingHudQuery ||
        g_Player[client].HasValidAgreement(GetTime(), g_PluginState.expiration))
    {
        g_Player[client].awaitingHudQuery = false;
        return;
    }
    g_Player[client].awaitingHudQuery = false;

    if (result == ConVarQuery_Okay)
    {
        bool suppressed = (StringToInt(cvarValue) == 0);
        g_Player[client].hudSuppressed = suppressed;

        if (suppressed && g_Player[client].hudWarningSent && !g_PluginState.displayFailureKick)
        {
            /* Client was already warned and still has cl_showtextmsg 0 while
             * sm_showrules_displayfailurekick is disabled; cancel pending retries. */
            delete g_Player[client].retryTimer;
            g_Player[client].ClearRetryTimerRef();
            g_Player[client].adminForced = false;
            return;
        }

        /* Mark the HUD ConVar check complete without setting hudWarningSent unless
         * cl_showtextmsg is actually 0, so later MenuCancel_NoDisplay retries still
         * receive their full warning grace cycle before any display-failure kick. */
        g_Player[client].hudChecked = true;
        if (!suppressed)
        {
            /* Clear prior warning state once cl_showtextmsg is confirmed enabled so
             * a future suppression event still grants a chat warning grace cycle. */
            g_Player[client].hudWarningSent = false;
        }
        if (suppressed && !g_Player[client].hudWarningSent)
        {
            /* Reset displayCount when issuing the initial HUD suppression warning
             * so the client always gets a full retry grace cycle to re-enable HUD text. */
            g_Player[client].displayCount = 0;
            g_Player[client].hudWarningSent = true;
            PrintToChat(client, "[SM] %t", "Rules display failed warning");
        }
    }
    else
    {
        /* Do not treat missing or unsupported ConVars (ConVarQuery_NotFound /
         * ConVarQuery_Protected) as HUD suppression, as mods without cl_showtextmsg
         * would otherwise kick legitimate players whose panels were only transiently
         * blocked by VGUI overlays. */
        g_Player[client].hudChecked = true;
        g_Player[client].hudSuppressed = false;
    }
}

/**
 * Repeating timer callback that polls until a client has selected a team
 * (including Spectator) with no competing menus open, then displays the
 * rules panel.
 *
 * @param timer     Repeating timer handle.
 * @param userid    Target client UserID.
 * @return          Plugin_Continue to keep polling, or Plugin_Stop when finished.
 */
public Action Timer_CheckForMenu(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);

    if (client <= 0 || !IsClientInGame(client))
    {
        if (client > 0)
        {
            g_Player[client].ClearRetryTimerRef();
        }
        return Plugin_Stop;
    }

    if (!g_PluginState.enabled)
    {
        g_Player[client].ClearRetryTimerRef();
        g_Player[client].adminForced = false;
        return Plugin_Stop;
    }

    /* Keep polling quietly through round-end/intermission transitions without
     * losing adminForced state or dropping queued prompts before the next round. */
    if (g_PluginState.intermissionCalled)
    {
        return Plugin_Continue;
    }

    /* Stop polling if automatic join prompts or Agree/Disagree options were disabled
     * live and this prompt was not manually triggered by an admin via sm_showrules. */
    if ((!g_PluginState.showOnJoin || !g_PluginState.showMenuOptions) &&
        !g_Player[client].adminForced)
    {
        g_Player[client].ClearRetryTimerRef();
        g_Player[client].adminForced = false;
        return Plugin_Stop;
    }

    /* Stop polling and do not kick if the client is an exempt admin (handles
     * late SQL admin loading or live changes to sm_showrules_showtoadmins). */
    if (IsClientRulesExempt(client))
    {
        g_Player[client].ClearRetryTimerRef();
        g_Player[client].adminForced = false;
        return Plugin_Stop;
    }

    /* Stop polling if a non-forced client's prior agreement became valid again
     * (e.g., sm_showrules_expiration was raised live while queued). */
    if (!g_Player[client].adminForced &&
        g_Player[client].HasValidAgreement(GetTime(), g_PluginState.expiration))
    {
        g_Player[client].ClearRetryTimerRef();
        return Plugin_Stop;
    }

    /* Wait without incrementing displayCount while the player is still reading the MOTD,
     * selecting a team/class, or interacting with another plugin's menu. */
    if (!IsClientReadyForMenu(client) || GetClientMenu(client) != MenuSource_None)
    {
        return Plugin_Continue;
    }

    /* Defer automatic join/late-load prompts while an alive player is actively
     * fighting so radio menu keys do not interrupt combat or cause accidental clicks. */
    if (!g_Player[client].adminForced &&
        GetClientTeam(client) > 1 &&
        IsPlayerAlive(client) &&
        g_Player[client].combatUntilTime > GetEngineTime())
    {
        return Plugin_Continue;
    }

    g_Player[client].retryTimer = null;
    ShowRulesMenu(client, false);
    return Plugin_Stop;
}

/**
 * Delayed timer callback that kicks a client who declined, timed out on, or
 * blocked the mandatory rules menu.
 *
 * @param timer     One-shot timer handle.
 * @param pack      DataPack containing full 32-bit client UserID and kickSerial.
 * @return          Plugin_Stop.
 */
public Action Timer_KickPlayer(Handle timer, DataPack pack)
{
    pack.Reset();
    int userid = pack.ReadCell();
    int expectedSerial = pack.ReadCell();
    int client = GetClientOfUserId(userid);

    if (client > 0)
    {
        /* Ignore stale kick timers whose pending flag or generation serial was
         * invalidated by a live ConVar toggle, admin override, or late Agree. */
        if (!g_Player[client].kickPending || g_Player[client].kickSerial != expectedSerial)
        {
            return Plugin_Stop;
        }

        bool wasExplicitDisagree = g_Player[client].explicitDisagree;
        bool wasDisplayFailureKick = g_Player[client].displayFailureKickPending;
        g_Player[client].kickPending = false;
        g_Player[client].explicitDisagree = false;
        g_Player[client].displayFailureKickPending = false;

        /* Clear accumulated display failure count and stale HUD suppression status
         * so if this implicit kick is deferred and re-queued below, cl_showtextmsg
         * is re-verified before another display-failure kick can be scheduled. */
        if (wasDisplayFailureKick)
        {
            g_Player[client].displayCount = 0;
            g_Player[client].hudChecked = false;
        }

        /* Do not kick if the plugin was disabled, map intermission began,
         * Agree/Disagree enforcement was turned off, or the prompt was admin-forced
         * during the 0.5-second kick delay window. */
        if (!g_PluginState.enabled ||
            !IsServerProcessing() ||
            g_PluginState.intermissionCalled ||
            !g_PluginState.showMenuOptions ||
            g_Player[client].adminForced)
        {
            return Plugin_Stop;
        }

        /* Abort kick if automatic join enforcement was disabled live while the
         * 0.5-second kick delay timer was pending. */
        if (!g_PluginState.showOnJoin)
        {
            return Plugin_Stop;
        }

        /* Abort kick if a display-failure kick was queued but sm_showrules_displayfailurekick
         * was disabled live during the 0.5-second kick delay window. */
        if (wasDisplayFailureKick && !g_PluginState.displayFailureKick)
        {
            return Plugin_Stop;
        }

        /**
         * Abort kick and re-queue if ClientPrefs cookies are still uncached
         * (e.g., database stall) unless the player explicitly disagreed.
         */
        if (!wasExplicitDisagree && g_PluginState.cookie != null && !g_Player[client].cookiesCached)
        {
            g_Player[client].StartRetryTimer(false);
            return Plugin_Stop;
        }

        /**
         * Abort kick and re-queue if the client's controls became frozen
         * (such as entering an unhooked scoreboard intermission) during the kick delay.
         */
        if (!wasExplicitDisagree && IsClientControlsFrozen(client))
        {
            g_Player[client].StartRetryTimer(false);
            return Plugin_Stop;
        }

        /**
         * Abort implicit kicks if a cl_showtextmsg query is still in flight or if a
         * display-failure kick was queued when HUD suppression is no longer confirmed.
         */
        if (!wasExplicitDisagree &&
            (g_Player[client].awaitingHudQuery || (wasDisplayFailureKick && !g_Player[client].hudSuppressed)))
        {
            g_Player[client].StartRetryTimer(false);
            return Plugin_Stop;
        }

        /**
         * For implicit timeout or display-failure kicks, re-verify that the
         * client is still ready, alive on an active team, and has confirmed
         * post-transition input so Spectators, players killed or interrupted by
         * another menu, or players whose activity reset across a round start or
         * respawn during the 0.5s kick delay window are deferred rather than kicked.
         */
        if (!wasExplicitDisagree &&
            IsClientInGame(client) &&
            (!IsClientReadyForMenu(client) ||
             (!g_Player[client].sessionActed && (GetClientTeam(client) <= 1 || !IsPlayerAlive(client) || !g_Player[client].hasActed)) ||
             GetClientMenu(client) != MenuSource_None))
        {
            g_Player[client].StartRetryTimer(false);
            return Plugin_Stop;
        }

        /**
         * Abort implicit kicks and re-queue if the client entered active combat,
         * sent a chat message, or ceased live input (e.g., opened Steam Overlay
         * or console) during the 0.5-second kick delay window.
         */
        float nowEngine = GetEngineTime();
        bool stillRecentlyActive = (g_Player[client].lastInputTime > 0.0 &&
                                    (nowEngine - g_Player[client].lastInputTime) <= 5.5);
        if (!wasExplicitDisagree &&
            /* Evaluate chat deferral via unified helper. */
            (g_Player[client].combatUntilTime > nowEngine ||
             g_Player[client].ShouldDeferForChat(nowEngine) ||
             (!g_Player[client].sessionActed && !stillRecentlyActive)))
        {
            g_Player[client].StartRetryTimer(false);
            return Plugin_Stop;
        }

        /* Abort kick if the client already holds a valid, unexpired agreement
         * (guards against timeout/selection race conditions during the kick delay). */
        if (g_Player[client].HasValidAgreement(GetTime(), g_PluginState.expiration))
        {
            return Plugin_Stop;
        }

        /* Abort kick if the client gained admin bypass privileges or admin
         * enforcement was disabled live during the kick delay window. */
        if (IsClientInGame(client) && IsClientRulesExempt(client))
        {
            return Plugin_Stop;
        }

        if (IsClientInGame(client))
        {
            char rawClientName[MAX_NAME_LENGTH];
            char safeClientName[MAX_NAME_LENGTH];
            GetClientName(client, rawClientName, sizeof(rawClientName));
            SanitizeClientName(rawClientName, safeClientName, sizeof(safeClientName));

            LogAction(0, client, "Kicked \"%L\" (rules agreement declined or timed out)", client);
            KickClient(client, "%t", "Player disagrees to rules");
            LogMessage("%t %s", "Log kick message", safeClientName);
        }
    }

    return Plugin_Stop;
}

/**
 * Evaluates whether a newly connected (or late-loaded) client requires the
 * mandatory rules prompt once both admin checks and cookies are ready.
 *
 * @param client    Client index.
 */
void EvaluateClientJoinRules(int client)
{
    /* Skip bots, SourceTV, and Replay clients via unified helper. */
    if (!IsValidHumanClient(client))
    {
        return;
    }

    /* Mark the initial join evaluation complete for this connection so subsequent
     * map transitions do not re-trigger mandatory join enforcement on connected players,
     * even if sm_showrules_enabled or sm_showrules_showonjoin was disabled at join time. */
    g_Player[client].hasCompletedJoinCheck = true;

    if (!g_PluginState.enabled || !g_PluginState.showOnJoin)
    {
        return;
    }

    if (IsClientRulesExempt(client))
    {
        return;
    }

    /* Never overwrite an admin-forced sm_showrules session with an automatic join
     * enforcement prompt if ClientPrefs cookies or admin checks finish loading late,
     * regardless of whether showmenuoptions is 0 (Close-only) or 1 (Agree/Disagree). */
    if (g_Player[client].adminForced)
    {
        return;
    }

    /* Skip prompt if the client already holds a valid, unexpired agreement. */
    if (g_Player[client].HasValidAgreement(GetTime(), g_PluginState.expiration))
    {
        return;
    }

    g_Player[client].adminForced = false;
    g_Player[client].currentPage = 0;
    g_Player[client].StartRetryTimer();
}
