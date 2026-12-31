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
 * @file        src/scripting/rules_state.inc
 * @brief       Per-client state machine, activity tracking, and cached ConVar
 *              configuration structures for Menu Based Rules v3.0.0.
 *
 * @version     3.0.0
 * @copyright   Radioactive Gaming
 * License:     GPL-3.0-or-later
 */

#if defined _rules_state_included
    #endinput
#endif
#define _rules_state_included /**< Include guard for rules_state.inc. */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dbi>

#define MAX_RULE_LINES       10
/**< Maximum number of translated rule lines supported per panel. */
#define MAX_RULE_LINE_LENGTH 512
/**< Maximum byte buffer size for a single translated rule line. */
#define MAX_MENU_TEXT_LENGTH 128
/**< Maximum byte buffer size for panel titles, questions, and option labels. */
#define MAX_PANEL_PAGES      5
/**< Maximum number of paginated rules panel pages. */
#define MAX_PANEL_PAYLOAD    440
/**< Safe byte payload budget per radio panel page inside Source's 511-byte limit. */

/**
 * @brief Explicit lifecycle phases for each client's rules prompt state machine.
 */
enum RulePhase
{
    Phase_Idle = 0,     /**< No mandatory prompt queued, open, or pending kick. */
    Phase_Queued,       /**< Waiting for team/class readiness, combat/chat settle, or menu slot. */
    Phase_PanelOpen,    /**< Mandatory rules panel is currently displayed on the client's HUD. */
    Phase_HudVerify,    /**< Panel failed to render; querying cl_showtextmsg and running grace cycle. */
    Phase_KickPending   /**< 0.5-second final kick delay active before executing KickClient. */
};

/**
 * @brief Reason classification for a scheduled mandatory rules kick.
 */
enum KickReason
{
    Kick_None = 0,      /**< No kick pending. */
    Kick_Disagree,      /**< Player explicitly chose Disagree (slot 9) or exhausted dismissal caps. */
    Kick_Timeout,       /**< Mandatory rules panel timed out while player was active. */
    Kick_DisplayFailure /**< Panel failed to display after warning grace cycle with cl_showtextmsg 0. */
};

/**
 * @brief Active SQL driver dialect for SteamID64 agreement persistence.
 */
enum StorageDriver
{
    Driver_None = 0,    /**< Storage backend not yet connected. */
    Driver_SQLite,      /**< Local SQLite3 database (WAL mode, sidecar-sync friendly). */
    Driver_MySQL,       /**< Remote MariaDB / MySQL server (least-privilege DML). */
    Driver_PgSQL        /**< Remote PostgreSQL server (least-privilege DML). */
};

/**
 * @brief Per-client runtime state machine and input activity tracker.
 */
enum struct PlayerRuleState
{
    int index;                    /**< Client slot index (1 to MaxClients). */
    int userId;                   /**< Cached client UserID for fast validation. */
    int agreedTimestamp;          /**< Unix timestamp of last valid rules agreement (0 if none). */
    char steamId64[32];           /**< Validated 64-bit SteamID64 string (7656119...). */

    RulePhase phase;              /**< Current state machine phase for this client slot. */
    KickReason kickReason;        /**< Active kick reason when phase == Phase_KickPending. */

    float nextPollTime;           /**< Earliest engine time to attempt showing a queued panel. */
    float firstPromptTime;        /**< Engine time when the current mandatory prompt cycle began. */
    float menuShownTime;          /**< Engine time when the active mandatory rules panel was sent. */
    float kickExecuteTime;        /**< Engine time when a pending kick should execute. */
    float readySinceTime;         /**< Engine time when the client first passed team/class readiness. */
    float lastInputTime;          /**< Engine time of the client's most recent confirmed input tick. */
    float lastChatTime;           /**< Engine time of the client's most recent say/say_team message. */
    float combatUntilTime;        /**< Engine time until which an alive player is in active combat. */
    float lastWeaponSelectTime;   /**< Engine time of the client's most recent weapon-select command. */

    bool adminChecked;            /**< True once OnClientPostAdminCheck has completed for the slot. */
    bool storageLoaded;           /**< True once SteamID64 agreement lookup completed (or failed open). */
    bool hasCompletedJoinCheck;   /**< True once initial join-rules evaluation ran this connection. */
    bool replacingPanel;          /**< True while panel.Send() replaces an open rules panel. */
    bool panelHadOptions;         /**< True if the last sent panel rendered Agree/Disagree options. */
    bool adminForced;             /**< True when triggered manually via sm_showrules (non-kicking). */
    bool hudWarningSent;          /**< True once chat notice was sent for cl_showtextmsg 0. */
    bool hudChecked;              /**< True once cl_showtextmsg has been queried this cycle. */
    bool hudSuppressed;           /**< True when cl_showtextmsg is confirmed 0 on the client. */
    bool awaitingHudQuery;        /**< True while an in-flight QueryClientConVar is pending. */
    bool hasActed;                /**< True once the client sent confirmed input this round/life. */
    bool sessionActed;            /**< True once the client confirmed live presence this map. */

    QueryCookie hudQueryCookie;   /**< Cookie fencing stale cl_showtextmsg QueryClientConVar replies. */
    int displayCount;             /**< Consecutive panel display failure attempts this cycle. */
    int chatDeferCount;           /**< Number of times recent chat deferred enforcement this cycle. */
    int exitDismissCount;         /**< Number of times slot 0 / invalid keys dismissed the prompt. */
    int currentPage;              /**< Zero-based page index displayed in paginated rules panel. */
    int panelDisplayTime;         /**< Duration in seconds configured when active panel was sent. */
    int lastButtons;              /**< Previous tick's IN_* button bitmask to detect transitions. */

    /**
     * Resets all per-client state fields to default zero values while preserving slot index.
     */
    void Reset()
    {
        int savedIndex = this.index;

        PlayerRuleState def;
        this = def;
        this.index = savedIndex;
        this.hudQueryCookie = QUERYCOOKIE_FAILED;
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
        this.hudQueryCookie   = QUERYCOOKIE_FAILED;
    }

    /**
     * Resets transient per-round or per-life input and combat tracking fields.
     *
     * @param currentButtons  Current IN_* button bitmask (0 on map start).
     */
    void ResetActivityState(int currentButtons = 0)
    {
        this.hasActed             = false;
        this.lastInputTime        = 0.0;
        this.combatUntilTime      = 0.0;
        this.lastWeaponSelectTime = 0.0;
        this.lastButtons          = currentButtons;
    }

    /**
     * Cancels any pending kick and transitions out of Phase_KickPending to Phase_Idle.
     */
    void CancelKick()
    {
        this.kickReason      = Kick_None;
        this.kickExecuteTime = 0.0;
        if (this.phase == Phase_KickPending)
        {
            this.phase = Phase_Idle;
        }
    }

    /**
     * Transitions the client to Phase_Idle and clears all transient prompt, HUD, and kick state.
     *
     * @param keepAdminForced  True to preserve adminForced across state clear.
     */
    void ResetPrompt(bool keepAdminForced = false)
    {
        this.phase            = Phase_Idle;
        this.kickReason       = Kick_None;
        this.kickExecuteTime  = 0.0;
        this.nextPollTime     = 0.0;
        this.firstPromptTime  = 0.0;
        this.menuShownTime    = 0.0;
        this.displayCount     = 0;
        this.chatDeferCount   = 0;
        this.exitDismissCount = 0;
        this.currentPage      = 0;
        this.panelDisplayTime = 0;
        this.replacingPanel   = false;
        this.panelHadOptions  = false;
        if (!keepAdminForced)
        {
            this.adminForced = false;
        }
        this.ClearHudState();
    }

    /**
     * Places the client into Phase_Queued with an optional delay before the next send attempt.
     *
     * @param delay          Seconds to wait before polling menu delivery.
     * @param resetAttempts  True to reset displayCount to 0.
     */
    void QueuePrompt(float delay = 0.0, bool resetAttempts = true)
    {
        this.phase           = Phase_Queued;
        this.kickReason      = Kick_None;
        this.kickExecuteTime = 0.0;
        this.panelHadOptions = false;
        this.nextPollTime    = GetEngineTime() + delay;
        if (resetAttempts)
        {
            this.displayCount = 0;
        }
    }

    /**
     * Transitions the client into Phase_KickPending with a short execution delay.
     *
     * @param reason  Classification of the mandatory kick.
     * @param delay   Delay in seconds before executing KickClient.
     */
    void ScheduleKick(KickReason reason, float delay = 0.5)
    {
        if (this.phase == Phase_KickPending)
        {
            return;
        }

        this.phase           = Phase_KickPending;
        this.kickReason      = reason;
        this.kickExecuteTime = GetEngineTime() + delay;
    }

    /**
     * Lazily caches and returns the client's UserID.
     *
     * @return  Positive client UserID.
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
     * Extends the active combat protection window if expiryTime is later.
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
     * Returns true if recent chat activity (within 5.0s, capped at 3 deferrals)
     * should temporarily defer enforcement, incrementing chatDeferCount.
     *
     * @param nowEngine  Current engine timestamp from GetEngineTime().
     * @return           True if enforcement should defer for active chat.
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
     * Checks whether this client holds a valid, unexpired rules agreement timestamp.
     *
     * @param now                Current Unix timestamp from GetTime().
     * @param expirationSeconds  Agreement validity duration in seconds (0 = never expires).
     * @return                   True if the client holds a valid agreement.
     */
    bool HasValidAgreement(int now, int expirationSeconds)
    {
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

/**
 * @brief Global cached ConVar settings, intermission latch, and storage state.
 */
enum struct PluginConfig
{
    bool enabled;              /**< Cached sm_showrules_enabled value. */
    bool showOnJoin;           /**< Cached sm_showrules_showonjoin value. */
    bool showToAdmins;         /**< Cached sm_showrules_showtoadmins value. */
    bool displayFailureKick;   /**< Cached sm_showrules_displayfailurekick value. */
    bool showMenuOptions;      /**< Cached sm_showrules_showmenuoptions value. */
    bool intermissionCalled;   /**< True while the game is in round-end/map-end intermission. */
    bool dbReady;              /**< True once the active database handle passed schema/probe checks. */
    bool storageDegraded;      /**< True when storage failed and plugin is operating fail-open. */

    int menuTime;              /**< Cached sm_showrules_menutime duration in seconds. */
    int displayAttempts;       /**< Cached sm_showrules_displayattempts retry threshold. */
    int expiration;            /**< Cached agreement expiration window in seconds. */
    float lastStorageAlertTime;/**< Engine time of the most recent admin storage failure alert. */

    char storageMode[16];      /**< Cached sm_showrules_storage backend ("sqlite" or "sql"). */
    char sqliteDbName[64];     /**< Cached sm_showrules_sqlite_db filename stem. */
    char dbConfigName[64];     /**< Cached sm_showrules_db_config entry in databases.cfg. */
    char serverId[64];         /**< Cached sm_showrules_server_id or auto-resolved server SteamID64. */
    char auditLogPath[PLATFORM_MAX_PATH]; /**< Relative path under addons/sourcemod/ for NDJSON audit log. */

    StorageDriver dbDriver;    /**< Active SQL dialect (SQLite, MySQL/MariaDB, or PostgreSQL). */
    Database db;               /**< Active Database handle for SteamID64 agreement storage. */

    /**
     * Closes the active Database handle and resets all global configuration fields.
     */
    void Reset()
    {
        delete this.db;

        PluginConfig def;
        this = def;
    }
}
