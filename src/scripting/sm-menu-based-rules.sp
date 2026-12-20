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
 * @version     2.4.0
 * @copyright   Radioactive Gaming
 * @license     GPL-3.0-or-later
 */


#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <clientprefs>

/** @def MAX_RULE_LINES Maximum number of translatable rule lines supported per panel. */
#define MAX_RULE_LINES        10

/** @def MAX_RULE_LINE_LENGTH Maximum byte buffer length for a single translated rule line. */
#define MAX_RULE_LINE_LENGTH  256

/** @def MAX_CACHED_LANGUAGES Maximum number of distinct language IDs cached for disagree broadcasts. */
#define MAX_CACHED_LANGUAGES  32

/**
 * @def MAX_PANEL_PAYLOAD
 * Fallback text byte budget used when the active menu style reports no byte cap
 * (`Panel.TextRemaining < 0`), keeping payloads safely within ~512-byte limits.
 */
#define MAX_PANEL_PAYLOAD     448

/** @def PLUGIN_AUTHORS Plugin author list registered in myinfo. */
#define PLUGIN_AUTHORS       "XARiUS, X8ETr1x, TheOGCaptainUndies"

/** @def PLUGIN_DESCRIPTION Short plugin description registered in myinfo. */
#define PLUGIN_DESCRIPTION   "Display menu of rules to clients when they join a server, or by console command."

/** @def PLUGIN_NAME Display name of the plugin registered in myinfo. */
#define PLUGIN_NAME          "Menu Based Rules"

/** @def PLUGIN_URL Project repository URL registered in myinfo. */
#define PLUGIN_URL           "https://github.com/Radioactive-Gaming/sm-menu-based-rules/"

/** @def PLUGIN_VERSION Semantic version string registered in myinfo and sm_showrules_version. */
#define PLUGIN_VERSION       "2.4.0"

/* ============================================================================
 * Data Structures
 * ============================================================================ */

/**
 * @brief Per-client rules evaluation state, panel status, and retry timer tracking.
 */
enum struct Player
{
    int index;               /**< Client slot index (1 to MaxClients). */
    int userId;              /**< Cached client UserID for fast timer creation without native calls. */
    int agreedTimestamp;     /**< Unix timestamp of the client's last valid rules agreement (0 if none). */
    bool adminChecked;       /**< True once OnClientPostAdminCheck has completed for the slot. */
    bool cookiesCached;      /**< True once ClientPrefs cookies have finished caching for the slot. */
    bool joinRulesEvaluated; /**< True once join-time rules evaluation has executed for this session. */
    bool mandatoryActive;    /**< True while a mandatory rules panel is actively displayed to the slot. */
    bool voluntaryActive;    /**< True while a voluntary read-only (!rules) panel is actively displayed to the slot. */
    bool panelHasOptions;    /**< True if the active mandatory panel rendered Agree/Disagree options. */
    bool forceOptions;       /**< True when an admin forced the rules prompt to require Agree/Disagree options. */
    bool kickPending;        /**< True once a delayed kick timer has been queued for the slot. */
    bool kickFromFailure;    /**< True when the pending kick was triggered by exhausting display attempts. */
    bool fastRetry;          /**< True when retryTimer was scheduled with a sub-second fast-reprompt interval. */
    bool deferredGraceTick;  /**< True when an admin-forced prompt was queued while the target was busy, granting one initial non-penalized poll tick. */
    bool safeNameCached;     /**< True once safeName has been populated and sanitized for the client's current name. */
    char safeName[MAX_NAME_LENGTH]; /**< Cached UTF-8 and control-character sanitized client display name. */
    int displayCount;        /**< Number of consecutive menu display retry attempts for the slot. */
    int activePanelGen;      /**< Generation ID of the currently displayed panel to ignore stale MenuAction_End callbacks. */
    int expectedEndGen;      /**< Generation ID expected by the next MenuAction_End callback for this slot. */
    Handle retryTimer;       /**< Active repeating timer handle awaiting an unobstructed menu slot. */
    Handle kickTimer;        /**< Active one-shot delayed kick timer handle for the slot. */

    /**
     * @brief Resets all per-client state fields to default zero values.
     *
     * Closes any active retry or kick timer handles while preserving the
     * client slot index.
     *
     * @return          None.
     */
    void Reset()
    {
        int savedIndex = this.index;
        delete this.retryTimer;
        delete this.kickTimer;

        Player def;
        this = def;
        this.index = savedIndex;
    }

    /**
     * @brief Clears map-scoped panel state, flags, and auto-closed timer references.
     *
     * Invoked during OnMapStart() and OnMapEnd() where TIMER_FLAG_NO_MAPCHANGE
     * timers are automatically destroyed by SourceMod, preserving persistent
     * session data (index, userId, agreedTimestamp, adminChecked, cookiesCached).
     *
     * @return          None.
     */
    void ResetMapState()
    {
        this.ClearRetryTimerRef();
        /* TIMER_FLAG_NO_MAPCHANGE auto-closes kickTimer across map transitions. */
        this.kickTimer = null;
        this.mandatoryActive = false;
        this.voluntaryActive = false;
        this.panelHasOptions = false;
        this.forceOptions = false;
        this.kickPending = false;
        this.kickFromFailure = false;
        this.joinRulesEvaluated = false;
    }

    /**
     * @brief Invalidates the cached sanitized client display name.
     *
     * Called when a client triggers the `player_changename` event so the next
     * log entry or chat announcement refreshes `safeName` on demand.
     *
     * @return          None.
     */
    void InvalidateSafeName()
    {
        this.safeNameCached = false;
    }

    /**
     * @brief Ensures the client's UserID is cached for fast timer creation.
     *
     * Queries GetClientUserId() only when userId is not yet cached and the
     * slot is currently connected.
     *
     * @return          Cached positive UserID, or 0 if unavailable.
     */
    int EnsureUserId()
    {
        if (this.userId <= 0 && this.index > 0 && IsClientConnected(this.index))
        {
            this.userId = GetClientUserId(this.index);
        }
        return this.userId;
    }

    /**
     * @brief Closes any active delayed kick timer and resets kick tracking flags.
     *
     * @return          None.
     */
    void CancelKick()
    {
        delete this.kickTimer;
        this.kickPending = false;
        this.kickFromFailure = false;
    }

    /**
     * @brief Validates a parsed cookie integer against expiration and current server time.
     *
     * Replaces the nested ternary expression in LoadCookieTimestamp() with clear
     * sequential guards while avoiding GetTime() when expiration is disabled.
     *
     * @param[in] parsed         Parsed integer value from cookie string.
     * @param[in] bytesConsumed  Number of bytes consumed by StringToIntEx().
     * @param[in] trimmedLen     Total trimmed byte length of cookie string.
     * @param[in] expiration     Agreement expiration window in seconds (0 = never expires).
     * @return                   True if the timestamp is valid and non-future, false otherwise.
     */
    bool IsParsedCookieValid(int parsed, int bytesConsumed, int trimmedLen, int expiration)
    {
        if (bytesConsumed != trimmedLen || parsed <= 0)
        {
            return false;
        }

        /* Accept immediately when expiration is disabled (0 = never expires), otherwise guard future timestamps. */
        return (expiration <= 0 || parsed <= GetTime());
    }

    /**
     * @brief Reads, validates, and caches the client's stored rules agreement timestamp.
     *
     * Normalizes corrupted, non-numeric, or clock-skewed future timestamps to `0`
     * in both memory and ClientPrefs storage.
     *
     * @param[in] cookie      Registered ClientPrefs Cookie handle (or null if unavailable).
     * @param[in] expiration  Agreement expiration window in seconds (0 = never expires).
     * @return                None.
     */
    void LoadCookieTimestamp(Cookie cookie, int expiration)
    {
        this.cookiesCached = true;
        int cookieTimestamp = 0;

        if (cookie != null)
        {
            char cookieValue[32];
            cookie.Get(this.index, cookieValue, sizeof(cookieValue));
            int trimmedLen = TrimString(cookieValue);

            if (trimmedLen > 0)
            {
                int parsed = 0;
                int bytesConsumed = StringToIntEx(cookieValue, parsed);

                /* Dispatch cookie parsing and timestamp validation into mutually exclusive cases:
                 *   case 1: Valid positive integer and non-future timestamp -> accept timestamp.
                 *   default: Non-numeric/corrupted string, non-positive value, or clock-skewed future timestamp -> reset cookie to 0. */
                switch (view_as<int>(this.IsParsedCookieValid(parsed, bytesConsumed, trimmedLen, expiration)))
                {
                    case 1:
                    {
                        cookieTimestamp = parsed;
                    }
                    default:
                    {
                        cookie.SetInt(this.index, 0);
                    }
                }
            }
        }

        this.agreedTimestamp = cookieTimestamp;
    }

    /**
     * @brief Starts or restarts the repeating menu display retry timer.
     *
     * @param[in] resetAttempts  True to reset displayCount to 0 (new prompt), false
     *                           to preserve cumulative attempts across re-queues.
     * @param[in] interval       Delay in seconds before the first timer tick.
     * @return               None.
     */
    void StartRetryTimer(bool resetAttempts = true, float interval = 3.0)
    {
        delete this.retryTimer;
        /* Close any residual delayed kick timer and clear kickPending when re-arming a prompt. */
        this.CancelKick();
        this.fastRetry = (interval < 3.0);
        /* Always clear deferredGraceTick whenever re-arming or backing off a retry timer. */
        this.deferredGraceTick = false;

        if (resetAttempts)
        {
            this.displayCount = 0;
        }

        /* Dispatch retry timer creation by UserID validity:
         *   case 1: Positive UserID cached -> arm repeating retry timer.
         *   default: Invalid/disconnected slot -> clear forced-option flags. */
        switch (view_as<int>(this.EnsureUserId() > 0))
        {
            case 1:
            {
                this.retryTimer = CreateTimer(interval, Timer_CheckForMenu, this.userId, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
            }
            default:
            {
                this.forceOptions = false;
                this.deferredGraceTick = false;
            }
        }
    }

    /**
     * @brief Clears cached timer handles without closing them.
     *
     * Used inside Timer_CheckForMenu immediately before returning Plugin_Stop,
     * or after map transitions when TIMER_FLAG_NO_MAPCHANGE timers auto-close.
     * Does not null kickTimer so an active delayed kick handle is never orphaned.
     *
     * @param[in] resetAttempts  True to also reset displayCount to 0.
     * @return               None.
     */
    void ClearRetryTimerRef(bool resetAttempts = true)
    {
        this.retryTimer = null;
        this.fastRetry = false;
        this.deferredGraceTick = false;

        if (resetAttempts)
        {
            this.displayCount = 0;
        }
    }

    /**
     * @brief Stops and closes any active retry timer and clears admin-forced option state.
     *
     * @return          None.
     */
    void StopRetryAndClearForce()
    {
        this.forceOptions = false;
        delete this.retryTimer;
        this.ClearRetryTimerRef();
    }

    /**
     * @brief Records a valid rules agreement timestamp in memory and ClientPrefs storage.
     *
     * Clears any active retry timer and forced-option flag before persisting
     * the current Unix timestamp when positive (guarding against Year 2038 /
     * clock-skew wraparound).
     *
     * @param[in] cookie    Registered ClientPrefs Cookie handle (or null if unavailable).
     * @return              None.
     */
    void RecordAgreement(Cookie cookie)
    {
        this.StopRetryAndClearForce();

        int now = GetTime();
        if (now > 0)
        {
            this.agreedTimestamp = now;
            if (cookie != null && this.cookiesCached)
            {
                cookie.SetInt(this.index, now);
            }
        }
    }

    /**
     * @brief Dismisses active or queued rules prompts and cancels any pending plugin kick.
     *
     * @param[in] includeVoluntary  True to also dismiss an open read-only (!rules) panel
     *                              (used when disabling the plugin globally).
     * @param[in] markEvaluated     Value assigned to joinRulesEvaluated after dismissal.
     * @return                      None.
     */
    void DismissPrompt(bool includeVoluntary = false, bool markEvaluated = false)
    {
        bool wasActive = this.mandatoryActive || (includeVoluntary && this.voluntaryActive);
        delete this.retryTimer;
        this.CancelKick();
        this.ClearRetryTimerRef();
        this.mandatoryActive = false;
        if (includeVoluntary)
        {
            this.voluntaryActive = false;
        }
        this.panelHasOptions = false;
        this.forceOptions = false;
        this.joinRulesEvaluated = markEvaluated;

        if (wasActive && IsClientInGame(this.index))
        {
            this.activePanelGen++;
            this.CancelPanelIfOpen();
        }
    }

    /**
     * @brief Schedules a single delayed kick timer for this client.
     *
     * Prevents duplicate timer allocations and log entries if a kick is
     * already pending for this slot.
     *
     * @param[in] delay             Delay in seconds before executing Timer_KickPlayer.
     * @param[in] fromDisplayFail   True if triggered by exhausting display attempts rather than explicit decline/timeout.
     * @return                  None.
     */
    void ScheduleKick(float delay = 0.5, bool fromDisplayFail = false)
    {
        if (this.kickPending)
        {
            return;
        }

        if (this.EnsureUserId() > 0)
        {
            /* Ensure any residual kickTimer handle is closed before assigning a new one
             * so handle table entries can never leak across state transitions. */
            delete this.kickTimer;
            this.kickPending = true;
            this.kickFromFailure = fromDisplayFail;
            this.kickTimer = CreateTimer(delay, Timer_KickPlayer, this.userId, TIMER_FLAG_NO_MAPCHANGE);
        }
    }

    /**
     * @brief Classifies a failed display attempt into discrete retry/kick outcomes.
     *
     * @param[in] maxAttempts   Maximum allowed display attempts before failing.
     * @param[in] restartTimer  True to start/restart the retry timer when attempts remain.
     * @return                  0 if attempt threshold reached, 1 if timer should restart,
     *                            or 2 if existing repeating timer continues polling.
     */
    int ClassifyDisplayAttemptFailure(int maxAttempts, bool restartTimer)
    {
        /* Encode (displayCount >= maxAttempts) and restartTimer into a 2-bit state
         * so discrete retry/kick classification dispatches via a single switch table:
         *   bit 1 (2): attempt limit reached -> return 0 (regardless of restartTimer)
         *   bit 0 (1): attempts remain and restartTimer is true -> return 1
         *   0:         attempts remain and restartTimer is false -> return 2 */
        int stateBits = (view_as<int>(this.displayCount >= maxAttempts) << 1) | view_as<int>(restartTimer);
        switch (stateBits)
        {
            case 2, 3:
            {
                return 0;
            }
            case 1:
            {
                return 1;
            }
        }
        return 2;
    }

    /**
     * @brief Records a failed or dismissed mandatory rules prompt attempt.
     *
     * Increments the display retry counter and schedules a kick once the
     * configured display attempt limit is reached, or re-queues the retry
     * timer otherwise.
     *
     * @param[in] maxAttempts     Maximum allowed display attempts before failing.
     * @param[in] kickOnFailure   True to schedule a kick once maxAttempts is reached.
     * @param[in] restartTimer    True to start/restart the retry timer when attempts remain.
     * @param[in] retryInterval   Delay in seconds before the next retry attempt when restarting.
     * @return                None.
     */
    void HandleDisplayAttemptFailed(int maxAttempts, bool kickOnFailure, bool restartTimer = true, float retryInterval = 3.0)
    {
        this.displayCount++;

        /* Dispatch retry failure outcomes into discrete mutually exclusive states:
         *   0: Display attempt threshold reached -> clear retry timer and optionally kick.
         *   1: Attempts remain and caller requested timer re-arm -> start/restart retry timer.
         *   default: Attempts remain and existing repeating timer continues polling. */
        switch (this.ClassifyDisplayAttemptFailure(maxAttempts, restartTimer))
        {
            case 0:
            {
                this.ClearRetryTimerRef();
                this.forceOptions = false;

                if (kickOnFailure)
                {
                    this.ScheduleKick(0.5, true);
                }
            }
            case 1:
            {
                this.StartRetryTimer(false, retryInterval);
            }
            default:
            {
                /* Active repeating retryTimer remains armed for subsequent polling ticks. */
            }
        }
    }

    /**
     * @brief Retrieves the client's Steam2 AuthID with cached and pending fallbacks.
     *
     * Dispatches backend-validated Steam2 lookup first, falling back to engine-cached
     * Steam2 lookup during Steam maintenance or LAN sessions before emitting
     * `"STEAM_ID_PENDING"`.
     *
     * @param[out] authId  Output buffer receiving the formatted Steam2 ID string.
     * @param[in]  maxlen  Capacity of authId in bytes.
     * @return             None.
     */
    void GetSteam2AuthId(char[] authId, int maxlen)
    {
        switch (view_as<int>(GetClientAuthId(this.index, AuthId_Steam2, authId, maxlen, true)))
        {
            case 0:
            {
                switch (view_as<int>(GetClientAuthId(this.index, AuthId_Steam2, authId, maxlen, false)))
                {
                    case 0:
                    {
                        strcopy(authId, maxlen, "STEAM_ID_PENDING");
                    }
                }
            }
        }
    }

    /**
     * @brief Validates and executes a queued delayed kick for this client.
     *
     * Clears `kickTimer` and pending kick flags before verifying that the
     * client is still in-game, not already in the engine kick queue, and that
     * the plugin remains enabled outside map intermission.
     *
     * @param[in] userid     Target client UserID passed from Timer_KickPlayer.
     * @param[in] state      Global PluginState configuration struct.
     * @param[in] cache      Cached translation phrase metadata.
     * @param[in] sanitizer  UTF-8 and client/panel text sanitizer helper.
     * @return               None.
     */
    void ExecutePendingKick(int userid, PluginState state, TranslationCache cache, TextSanitizer sanitizer)
    {
        this.kickTimer = null;
        bool wasFromFailure = this.kickFromFailure;
        this.kickPending = false;
        this.kickFromFailure = false;

        if (wasFromFailure && !state.displayFailureKick)
        {
            return;
        }

        /* Abort any pending delayed kick if map-end intermission started during the 0.5s delay window. */
        if (IsClientInGame(this.index) && !IsClientInKickQueue(this.index) && state.enabled && !state.intermissionCalled)
        {
            char safeClientName[MAX_NAME_LENGTH];
            bool nameReady = false;
            sanitizer.FormatSafeClientName(this.index, this, safeClientName, sizeof(safeClientName), nameReady);

            char authId[32];
            this.GetSteam2AuthId(authId, sizeof(authId));
            LogAction(0, this.index, "Kicked \"%s<%d><%s>\" (rules agreement declined or timed out)", safeClientName, userid, authId);

            /* Bound and UTF-8 sanitize the translated kick reason within Source's
             * ~255-byte SVC_Disconnect message limit before disconnecting the client. */
            char kickReason[250];
            sanitizer.FormatSanitizedPhrase(kickReason, sizeof(kickReason), "Player disagrees to rules", this.index);
            KickClient(this.index, "%s", kickReason);

            /* Dispatch kick log formatting by translation phrase availability:
             *   case 1: "Log kick message" phrase exists -> emit localized %t log message.
             *   default: Phrase missing -> emit built-in English fallback log message. */
            switch (view_as<int>(cache.logKickPhraseExists))
            {
                case 1:
                {
                    LogMessage("%t %s", "Log kick message", safeClientName);
                }
                default:
                {
                    LogMessage("Kicked player %s (disagreed with rules).", safeClientName);
                }
            }
        }
    }

    /**
     * @brief Cancels this client's active menu only when a standard panel/menu is open.
     *
     * Guards CancelClientMenu() with GetClientMenu() == MenuSource_Normal so
     * stale mandatoryActive flags cannot dismiss unrelated non-panel HUD states
     * or no-op across the native boundary when no menu is displayed.
     *
     * @param[in] verifyMenuSource  True to query GetClientMenu() before cancelling;
     *                              false when the caller has already verified MenuSource_Normal.
     * @return          None.
     */
    void CancelPanelIfOpen(bool verifyMenuSource = true)
    {
        /* Skip querying GetClientMenu() when the caller already confirmed
         * MenuSource_Normal, avoiding a redundant C++ native call. */
        if (!verifyMenuSource || GetClientMenu(this.index) == MenuSource_Normal)
        {
            CancelClientMenu(this.index, true);
        }
    }
}

/**
 * @brief Indexed identifiers for monitored plugin ConVars used in switch dispatch.
 */
enum MonitoredConVarId
{
    ConVarId_Invalid = -1,       /**< Sentinel returned when an unrecognized ConVar handle is queried. */
    ConVarId_Enabled = 0,        /**< Index for sm_showrules_enabled. */
    ConVarId_MenuTime,           /**< Index for sm_showrules_menutime. */
    ConVarId_ShowOnJoin,         /**< Index for sm_showrules_showonjoin. */
    ConVarId_ShowToAdmins,       /**< Index for sm_showrules_showtoadmins. */
    ConVarId_DisplayAttempts,    /**< Index for sm_showrules_displayattempts. */
    ConVarId_DisplayFailureKick, /**< Index for sm_showrules_displayfailurekick. */
    ConVarId_ShowMenuOptions,    /**< Index for sm_showrules_showmenuoptions. */
    ConVarId_Expiration,         /**< Index for sm_showrules_expiration. */
    ConVarId_DisagreeFlag,       /**< Index for sm_showrules_disagreeflag. */
    ConVarId_Count               /**< Total number of monitored ConVars. */
};

/**
 * @brief Global cached ConVar settings and runtime plugin state.
 */
enum struct PluginState
{
    bool enabled;            /**< Cached boolean state of sm_showrules_enabled. */
    bool showOnJoin;         /**< Cached boolean state of sm_showrules_showonjoin. */
    bool showToAdmins;       /**< Cached boolean state of sm_showrules_showtoadmins. */
    bool displayFailureKick; /**< Cached boolean state of sm_showrules_displayfailurekick. */
    bool showMenuOptions;    /**< Cached boolean state of sm_showrules_showmenuoptions. */
    bool intermissionCalled; /**< True while the game is in round-end/map-end intermission. */
    bool lateLoaded;         /**< True on initial load so OnConfigsExecuted evaluates connected clients once. */

    int menuTime;            /**< Cached duration in seconds of sm_showrules_menutime. */
    int displayAttempts;     /**< Cached retry limit of sm_showrules_displayattempts. */
    int expiration;          /**< Cached agreement expiration window in seconds. */
    int disagreeFlags;       /**< Cached admin flag bitmask for sm_showrules_disagreeflag (0 = broadcast to all). */

    ConVar convars[ConVarId_Count]; /**< Indexed array of monitored ConVar handles for switch dispatch. */
    Cookie cookie;           /**< ClientPrefs cookie handle storing agreement Unix timestamps. */
    Handle lateLoadTimer;    /**< One-shot fallback timer handle for late-load evaluation. */

    /**
     * @brief Frees owned handles and resets all global plugin state fields.
     *
     * @return          None.
     */
    void Reset()
    {
        delete this.cookie;
        delete this.lateLoadTimer;
        /* ConVar handles are engine-managed and non-closeable; zeroing via default struct is safe. */

        PluginState def;
        this = def;
    }

    /**
     * @brief Updates the active map-end / round-end intermission state flag.
     *
     * @param[in] active  True when intermission begins, false when a new round starts.
     * @return            None.
     */
    void SetIntermission(bool active)
    {
        this.intermissionCalled = active;
    }

    /**
     * @brief Gates join-time evaluation and arms the one-shot late-load fallback timer.
     *
     * Shared by OnPluginStart() and OnMapStart() so late-load timer creation
     * and lateLoaded gating follow a single code path.
     *
     * @param[in] callback  Timer callback invoked if OnConfigsExecuted does not fire first.
     * @return              None.
     */
    void ArmLateLoad(Timer callback)
    {
        this.lateLoaded = true;
        delete this.lateLoadTimer;
        this.lateLoadTimer = CreateTimer(0.1, callback, _, TIMER_FLAG_NO_MAPCHANGE);
    }

    /**
     * @brief Prepares global state and arms the late-load fallback timer at map start.
     *
     * @param[in] callback  Timer callback invoked if OnConfigsExecuted does not fire first.
     * @return              None.
     */
    void OnMapStart(Timer callback)
    {
        this.intermissionCalled = false;
        this.ArmLateLoad(callback);
    }

    /**
     * @brief Clears map-scoped intermission and timer references at map end.
     *
     * @note   TIMER_FLAG_NO_MAPCHANGE automatically closes lateLoadTimer across
     *         map transitions, so the handle reference is nulled without delete.
     *
     * @return None.
     */
    void OnMapEnd()
    {
        this.intermissionCalled = false;
        this.lateLoadTimer = null;
    }

    /**
     * @brief Registers the ClientPrefs cookie used to persist rules agreement timestamps.
     *
     * Logs an error if ClientPrefs registration fails so callers fall back cleanly
     * to in-memory session tracking.
     *
     * @return          None.
     */
    void RegisterCookies()
    {
        this.cookie = RegClientCookie("showrules", "Rules Agreement Timestamp", CookieAccess_Protected);
        if (this.cookie == null)
        {
            LogError("Failed to register 'showrules' ClientPrefs cookie; rule agreements will not persist across sessions.");
        }
    }

    /**
     * @brief Converts expiration hours to seconds with 32-bit overflow clamping.
     *
     * @note   SourcePawn 1.12 `int` cells are strictly 32-bit signed integers
     *         (`INT_MAX = 2,147,483,647`), even on 64-bit `spcomp64` builds.
     *         Clamping at `596523` (`596523 * 3600 = 2,147,482,800`) prevents
     *         signed overflow if an admin forces `sm_showrules_expiration` past
     *         its ConVar upper bound via `sm_cvar`.
     *
     * @param[in] hours  Expiration window in hours (0 = never expires).
     * @return       None.
     */
    void SetExpirationHours(int hours)
    {
        /* Encode disabled expiration (hours <= 0) and 32-bit signed overflow ceiling
         * (hours >= 596523) into a 2-bit state for switch dispatch:
         *   bit 1 (2..3): hours <= 0 -> disable expiration (0)
         *   bit 0 (1):    hours >= 596523 -> clamp to 2,147,482,800 seconds
         *   0:            valid positive range -> multiply hours * 3600 */
        int rangeBits = (view_as<int>(hours <= 0) << 1) | view_as<int>(hours >= 596523);
        switch (rangeBits)
        {
            case 2, 3:
            {
                this.expiration = 0;
            }
            case 1:
            {
                this.expiration = 2147482800;
            }
            default:
            {
                this.expiration = hours * 3600;
            }
        }
    }

    /**
     * @brief Parses and caches admin flag characters from sm_showrules_disagreeflag.
     *
     * Empty strings set disagreeFlags to 0 (broadcast to all players). Non-empty
     * strings with no valid SourceMod flag characters fail closed to ADMFLAG_GENERIC
     * so configuration typos never leak restricted notices to public chat.
     *
     * @param[in] flagStr  Admin flag string (empty string broadcasts to all clients).
     * @return         None.
     */
    void SetDisagreeFlags(const char[] flagStr)
    {
        char trimmed[32];
        strcopy(trimmed, sizeof(trimmed), flagStr);
        if (TrimString(trimmed) == 0)
        {
            this.disagreeFlags = 0;
            return;
        }

        int flags = ReadFlagString(trimmed);
        if (flags == 0)
        {
            /* Fail closed to ADMFLAG_GENERIC ('b') rather than 0 (public broadcast)
             * so an admin flag typo cannot inadvertently expose disagree notices publicly. */
            flags = ADMFLAG_GENERIC;
            LogError("Invalid admin flag string \"%s\" in sm_showrules_disagreeflag; defaulting to generic admin flag ('b').", trimmed);
        }
        this.disagreeFlags = flags;
    }

    /**
     * @brief Registers all plugin ConVars, caches their initial values, and hooks live updates.
     *
     * @param[in] callback  ConVarChanged callback invoked when any monitored ConVar updates.
     * @return              None.
     */
    void InitConVars(ConVarChanged callback)
    {
        CreateConVar(
            "sm_showrules_version",
            PLUGIN_VERSION,
            "Menu Rules Version",
            FCVAR_SPONLY | FCVAR_REPLICATED | FCVAR_NOTIFY | FCVAR_DONTRECORD
        ).SetString(PLUGIN_VERSION);

        this.convars[ConVarId_Enabled] = CreateConVar("sm_showrules_enabled", "1", "Enable this plugin. (1 = Enabled, 0 = Disabled)", FCVAR_NONE, true, 0.0, true, 1.0);
        this.convars[ConVarId_MenuTime] = CreateConVar("sm_showrules_menutime", "120", "Time in seconds to display rules menu to client before dissolving (and kicking them).", FCVAR_NONE, true, 1.0, true, 3600.0);
        this.convars[ConVarId_ShowOnJoin] = CreateConVar("sm_showrules_showonjoin", "1", "Display Rules menu to clients automatically upon joining the server. (1 = Yes, 0 = No)", FCVAR_NONE, true, 0.0, true, 1.0);
        this.convars[ConVarId_ShowToAdmins] = CreateConVar("sm_showrules_showtoadmins", "0", "On join, display menu to admins. (1 = Yes, 0 = No)", FCVAR_NONE, true, 0.0, true, 1.0);
        this.convars[ConVarId_DisplayAttempts] = CreateConVar("sm_showrules_displayattempts", "20", "Number of times to attempt to display the rules menu. (3 second intervals)", FCVAR_NONE, true, 1.0, true, 200.0);
        this.convars[ConVarId_DisplayFailureKick] = CreateConVar("sm_showrules_displayfailurekick", "1", "Kick the client if the rules cannot be displayed after defined display attempts. (1 = Yes, 0 = No)", FCVAR_NONE, true, 0.0, true, 1.0);
        this.convars[ConVarId_ShowMenuOptions] = CreateConVar("sm_showrules_showmenuoptions", "1", "Shows agree/disagree options instead of a single option to close the rules menu. (1 = Agree/Disagree, 0 = Close only)", FCVAR_NONE, true, 0.0, true, 1.0);
        this.convars[ConVarId_Expiration] = CreateConVar("sm_showrules_expiration", "24", "Number of hours before the previous terms agreement expires. (0 = Never expires)", FCVAR_NONE, true, 0.0, true, 87600.0);
        this.convars[ConVarId_DisagreeFlag] = CreateConVar("sm_showrules_disagreeflag", "", "Admin flag(s) required to see disagree chat announcements. (Empty = broadcast to all players)", FCVAR_NONE);

        this.enabled = this.convars[ConVarId_Enabled].BoolValue;
        int initMenuTime = this.convars[ConVarId_MenuTime].IntValue;
        this.menuTime = (initMenuTime > 0) ? initMenuTime : 1;
        this.showOnJoin = this.convars[ConVarId_ShowOnJoin].BoolValue;
        this.showToAdmins = this.convars[ConVarId_ShowToAdmins].BoolValue;
        int initAttempts = this.convars[ConVarId_DisplayAttempts].IntValue;
        this.displayAttempts = (initAttempts > 0) ? initAttempts : 1;
        this.displayFailureKick = this.convars[ConVarId_DisplayFailureKick].BoolValue;
        this.showMenuOptions = this.convars[ConVarId_ShowMenuOptions].BoolValue;
        this.SetExpirationHours(this.convars[ConVarId_Expiration].IntValue);

        char flagBuf[32];
        this.convars[ConVarId_DisagreeFlag].GetString(flagBuf, sizeof(flagBuf));
        this.SetDisagreeFlags(flagBuf);

        for (int i = 0; i < view_as<int>(ConVarId_Count); i++)
        {
            this.convars[i].AddChangeHook(callback);
        }
    }

    /**
     * @brief Resolves a ConVar handle to its MonitoredConVarId enum index.
     *
     * @param[in] convar  ConVar handle to identify.
     * @return            Matching MonitoredConVarId, or ConVarId_Invalid if unknown.
     */
    MonitoredConVarId ResolveConVarId(ConVar convar)
    {
        for (int i = 0; i < view_as<int>(ConVarId_Count); i++)
        {
            if (this.convars[i] == convar)
            {
                return view_as<MonitoredConVarId>(i);
            }
        }
        return ConVarId_Invalid;
    }

    /**
     * @brief Applies live updates for sm_showrules_displayattempts across active retry timers.
     *
     * @param[in]     newAttempts  New maximum display attempt threshold.
     * @param[in,out] players      Global per-slot Player state array.
     * @return                     None.
     */
    void HandleDisplayAttemptsChange(int newAttempts, Player[] players)
    {
        this.displayAttempts = (newAttempts > 0) ? newAttempts : 1;

        if (!this.enabled)
        {
            return;
        }

        for (int i = 1; i <= MaxClients; i++)
        {
            if (players[i].retryTimer == null ||
                players[i].deferredGraceTick ||
                players[i].kickPending ||
                players[i].displayCount < this.displayAttempts)
            {
                continue;
            }

            if (!IsClientConnected(i) || IsFakeClient(i))
            {
                continue;
            }

            bool hadForceOptions = players[i].forceOptions;
            delete players[i].retryTimer;
            players[i].ClearRetryTimerRef();
            players[i].forceOptions = false;

            /* Dispatch post-threshold action into mutually exclusive outcomes:
             *   case 1: Failure kick enabled and prompt had Agree/Disagree options -> queue delayed kick.
             *   default: Close-only prompt or failure kick disabled -> clear evaluation flag for re-check. */
            switch (view_as<int>(this.displayFailureKick && (this.showMenuOptions || hadForceOptions)))
            {
                case 1:
                {
                    /* Queue delayed kick after exhausting the lowered display attempt threshold. */
                    players[i].ScheduleKick(0.5, true);
                }
                default:
                {
                    /* Allow join-time rules evaluation to re-run without kicking the client. */
                    players[i].joinRulesEvaluated = false;
                }
            }
        }
    }

    /**
     * @brief Applies live updates for sm_showrules_displayfailurekick across pending kicks.
     *
     * @param[in]     newKickOnFail  New boolean state of sm_showrules_displayfailurekick.
     * @param[in,out] players        Global per-slot Player state array.
     * @return                       None.
     */
    void HandleDisplayFailureKickChange(bool newKickOnFail, Player[] players)
    {
        this.displayFailureKick = newKickOnFail;
        LogMessage("[INFO] Display failure kick %s.", this.displayFailureKick ? "enabled" : "disabled");

        if (!this.displayFailureKick)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (players[i].kickPending && players[i].kickFromFailure && IsClientConnected(i) && !IsFakeClient(i))
                {
                    players[i].CancelKick();
                }
            }
        }
    }

    /**
     * @brief Applies live updates for sm_showrules_expiration across connected clients.
     *
     * @param[in]     hours       New expiration window in hours.
     * @param[in,out] players     Global per-slot Player state array.
     * @param[in]     controller  Stateless rules evaluation controller.
     * @return                    None.
     */
    void HandleExpirationChange(int hours, Player[] players, RulesController controller)
    {
        this.SetExpirationHours(hours);

        if (!this.enabled || !this.showOnJoin || this.lateLoaded)
        {
            return;
        }

        int now = 0;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || IsFakeClient(i) || players[i].kickPending)
            {
                continue;
            }

            if (!players[i].adminChecked || !players[i].cookiesCached)
            {
                continue;
            }

            int agreedTimestamp = players[i].agreedTimestamp;
            if (now == 0 && agreedTimestamp > 0 && this.expiration > 0)
            {
                now = GetTime();
            }

            /* Dispatch live expiration update by active prompt state:
             *   case 1: Mandatory prompt is open or retry timer is polling -> dismiss unforced prompt if newly valid.
             *   default: No prompt active or queued -> reset evaluation flag and re-check join eligibility. */
            switch (view_as<int>(players[i].mandatoryActive || players[i].retryTimer != null))
            {
                case 1:
                {
                    if (!players[i].forceOptions &&
                        agreedTimestamp > 0 &&
                        (this.expiration <= 0 || (agreedTimestamp <= now && (now - agreedTimestamp) < this.expiration)))
                    {
                        players[i].DismissPrompt(false, true);
                    }
                }
                default:
                {
                    players[i].joinRulesEvaluated = false;
                    controller.EvaluateJoinRules(i, players[i], this, now);
                }
            }
        }
    }

    /**
     * @brief Applies live updates for sm_showrules_enabled across connected clients.
     *
     * @param[in]     newEnabled  New boolean state of sm_showrules_enabled.
     * @param[in,out] players     Global per-slot Player state array.
     * @param[in]     controller  Stateless rules evaluation controller.
     * @return                    None.
     */
    void HandleEnabledChange(bool newEnabled, Player[] players, RulesController controller)
    {
        bool wasEnabled = this.enabled;
        this.enabled = newEnabled;
        LogMessage("[INFO] Plugin %s.", this.enabled ? "enabled" : "disabled");

        /* Dispatch live plugin toggle into discrete enabled/disabled state paths
         * via switch rather than chaining boolean if/else if conditions. */
        switch (view_as<int>(this.enabled))
        {
            case 0:
            {
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (!IsClientConnected(i) || IsFakeClient(i))
                    {
                        continue;
                    }

                    players[i].DismissPrompt(true, false);
                }
            }
            default:
            {
                if (!wasEnabled && !this.lateLoaded)
                {
                    for (int i = 1; i <= MaxClients; i++)
                    {
                        if (!IsClientInGame(i) || IsFakeClient(i))
                        {
                            continue;
                        }

                        if (players[i].adminChecked && players[i].cookiesCached)
                        {
                            players[i].joinRulesEvaluated = false;
                            controller.EvaluateJoinRules(i, players[i], this);
                        }
                    }
                }
            }
        }
    }

    /**
     * @brief Applies live updates for sm_showrules_showonjoin across connected clients.
     *
     * @param[in]     newShowOnJoin  New boolean state of sm_showrules_showonjoin.
     * @param[in,out] players        Global per-slot Player state array.
     * @param[in]     controller     Stateless rules evaluation controller.
     * @return                       None.
     */
    void HandleShowOnJoinChange(bool newShowOnJoin, Player[] players, RulesController controller)
    {
        this.showOnJoin = newShowOnJoin;
        LogMessage("[INFO] Rules on join %s.", this.showOnJoin ? "enabled" : "disabled");

        /* Dispatch live showonjoin toggle into discrete enabled/disabled state paths
         * via switch rather than chaining boolean if/else if conditions. */
        switch (view_as<int>(this.showOnJoin))
        {
            case 0:
            {
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (!IsClientConnected(i) || IsFakeClient(i))
                    {
                        continue;
                    }

                    if (!players[i].forceOptions)
                    {
                        players[i].DismissPrompt(false, false);
                    }
                }
            }
            default:
            {
                if (this.enabled && !this.lateLoaded)
                {
                    for (int i = 1; i <= MaxClients; i++)
                    {
                        if (!IsClientInGame(i) || IsFakeClient(i) || players[i].kickPending)
                        {
                            continue;
                        }

                        if (players[i].adminChecked && players[i].cookiesCached &&
                            !players[i].mandatoryActive && players[i].retryTimer == null)
                        {
                            players[i].joinRulesEvaluated = false;
                            controller.EvaluateJoinRules(i, players[i], this);
                        }
                    }
                }
            }
        }
    }

    /**
     * @brief Applies live updates for sm_showrules_showtoadmins across connected clients.
     *
     * @param[in]     newShowToAdmins  New boolean state of sm_showrules_showtoadmins.
     * @param[in,out] players          Global per-slot Player state array.
     * @param[in]     controller       Stateless rules evaluation controller.
     * @return                         None.
     */
    void HandleShowToAdminsChange(bool newShowToAdmins, Player[] players, RulesController controller)
    {
        this.showToAdmins = newShowToAdmins;
        LogMessage("[INFO] Rules to admins %s.", this.showToAdmins ? "enabled" : "disabled");

        if (!this.enabled || !this.showOnJoin || this.lateLoaded)
        {
            return;
        }

        int now = 0;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || IsFakeClient(i) || !players[i].adminChecked || !players[i].cookiesCached)
            {
                continue;
            }

            switch (view_as<int>(this.showToAdmins))
            {
                case 0:
                {
                    if (players[i].forceOptions ||
                        (!players[i].mandatoryActive && players[i].retryTimer == null &&
                         !players[i].kickPending && !players[i].joinRulesEvaluated))
                    {
                        continue;
                    }

                    if (CheckCommandAccess(i, "sm_showrules_bypass", ADMFLAG_GENERIC, true))
                    {
                        /* Preserve joinRulesEvaluated=true when the admin already holds a recorded
                         * agreement timestamp so subsequent ConVar toggles do not re-evaluate them. */
                        players[i].DismissPrompt(false, players[i].agreedTimestamp > 0);
                    }
                }
                default:
                {
                    /* Evaluate both previously-skipped admins (joinRulesEvaluated == true) and
                     * admins who have not yet been evaluated during this session. */
                    if (players[i].kickPending ||
                        players[i].mandatoryActive ||
                        players[i].retryTimer != null)
                    {
                        continue;
                    }

                    int agreedTimestamp = players[i].agreedTimestamp;
                    if (agreedTimestamp > 0)
                    {
                        if (this.expiration <= 0)
                        {
                            continue;
                        }

                        if (now == 0)
                        {
                            now = GetTime();
                        }
                        if (agreedTimestamp <= now && (now - agreedTimestamp) < this.expiration)
                        {
                            continue;
                        }
                    }

                    if (CheckCommandAccess(i, "sm_showrules_bypass", ADMFLAG_GENERIC, true))
                    {
                        players[i].joinRulesEvaluated = false;
                        controller.EvaluateJoinRules(i, players[i], this, now);
                    }
                }
            }
        }
    }

    /**
     * @brief Classifies post-cancellation handling when showmenuoptions updates live.
     *
     * @param[in] player  Target client Player state struct.
     * @return            0 if prompt active and attempts reached limit, 1 if prompt active
     *                    and attempts remain, or 2 if prompt should abort.
     */
    int ClassifyMenuOptionsCancelState(Player player)
    {
        /* Encode abort condition (!showOnJoin && !forceOptions) and attempt-limit
         * condition (displayCount >= displayAttempts) into a 2-bit integer so
         * post-cancellation state classification dispatches via a single switch:
         *   bit 1 (2): neither showOnJoin nor forceOptions active -> return 2 (abort)
         *   bit 0 (1): prompt active and attempts reached limit -> return 0 (limit reached)
         *   0:         prompt active and attempts remain -> return 1 (restart retry) */
        int stateBits = (view_as<int>(!this.showOnJoin && !player.forceOptions) << 1) |
                        view_as<int>(player.displayCount >= this.displayAttempts);
        switch (stateBits)
        {
            case 2, 3:
            {
                return 2;
            }
            case 1:
            {
                return 0;
            }
        }
        return 1;
    }

    /**
     * @brief Applies live updates for sm_showrules_showmenuoptions across active mandatory panels.
     *
     * @param[in]     newShowOptions  New boolean state of sm_showrules_showmenuoptions.
     * @param[in,out] players         Global per-slot Player state array.
     * @return                        None.
     */
    void HandleShowMenuOptionsChange(bool newShowOptions, Player[] players)
    {
        this.showMenuOptions = newShowOptions;
        LogMessage("[INFO] Menu options %s.", this.showMenuOptions ? "enabled" : "disabled");

        /* Defer client panel rebuilds until OnConfigsExecuted() lifts the lateLoaded gate. */
        if (!this.enabled || this.lateLoaded)
        {
            return;
        }

        for (int i = 1; i <= MaxClients; i++)
        {
            if (!players[i].mandatoryActive || players[i].kickPending || !IsClientInGame(i) || IsFakeClient(i))
            {
                continue;
            }

            /* Determine whether the active mandatory panel's option mode no longer
             * matches the updated ConVar (unless pinned by an admin force-prompt). */
            bool needsUpgradeToOptions = (this.showMenuOptions && !players[i].panelHasOptions);
            bool needsDowngradeToClose = (!this.showMenuOptions && players[i].panelHasOptions && !players[i].forceOptions);

            if (!needsUpgradeToOptions && !needsDowngradeToClose)
            {
                continue;
            }

            players[i].mandatoryActive = false;
            players[i].panelHasOptions = false;
            players[i].activePanelGen++;
            players[i].CancelPanelIfOpen();

            /* Dispatch post-cancellation prompt handling into three mutually exclusive states:
             *   0: Prompt remains active and display attempts reached limit -> stop retries and kick or reset evaluation.
             *   1: Prompt remains active and display attempts remain -> restart retry timer.
             *   default: showOnJoin is disabled and prompt was not admin-forced -> abort and reset evaluation. */
            switch (this.ClassifyMenuOptionsCancelState(players[i]))
            {
                case 0:
                {
                    bool hadForceOptions = players[i].forceOptions;
                    players[i].StopRetryAndClearForce();
                    /* Dispatch post-limit action into mutually exclusive outcomes:
                     *   case 1: Failure kick enabled and prompt had Agree/Disagree options -> queue delayed kick.
                     *   default: Close-only prompt or failure kick disabled -> clear evaluation flag for re-check. */
                    switch (view_as<int>(this.displayFailureKick && (this.showMenuOptions || hadForceOptions)))
                    {
                        case 1:
                        {
                            /* Queue delayed kick after reaching displayAttempts during option-mode rebuild. */
                            players[i].ScheduleKick(0.5, true);
                        }
                        default:
                        {
                            /* Allow join-time rules evaluation to re-run without kicking the client. */
                            players[i].joinRulesEvaluated = false;
                        }
                    }
                }
                case 1:
                {
                    players[i].StartRetryTimer(false);
                }
                default:
                {
                    /* Ensure any active retryTimer and forceOptions state are fully stopped
                     * when aborting a mid-prompt panel while showOnJoin is disabled. */
                    players[i].StopRetryAndClearForce();
                    players[i].joinRulesEvaluated = false;
                }
            }
        }
    }

    /**
     * @brief Dispatches any monitored ConVar update to its corresponding live handler.
     *
     * @param[in]     convar      Handle to the ConVar that changed.
     * @param[in]     newValue    New value string after the change.
     * @param[in,out] players     Global per-slot Player state array.
     * @param[in]     controller  Stateless rules evaluation controller.
     * @return                    None.
     */
    void OnConVarChanged(ConVar convar, const char[] newValue, Player[] players, RulesController controller)
    {
        switch (this.ResolveConVarId(convar))
        {
            case ConVarId_Enabled:
            {
                this.HandleEnabledChange(convar.BoolValue, players, controller);
            }
            case ConVarId_MenuTime:
            {
                /* Clamp menuTime >= 1 so forcing 0 via sm_cvar cannot turn timed panels
                 * into MENU_TIME_FOREVER (0) panels that never expire. */
                int newMenuTime = convar.IntValue;
                this.menuTime = (newMenuTime > 0) ? newMenuTime : 1;
            }
            case ConVarId_ShowOnJoin:
            {
                this.HandleShowOnJoinChange(convar.BoolValue, players, controller);
            }
            case ConVarId_ShowToAdmins:
            {
                this.HandleShowToAdminsChange(convar.BoolValue, players, controller);
            }
            case ConVarId_DisplayAttempts:
            {
                this.HandleDisplayAttemptsChange(convar.IntValue, players);
            }
            case ConVarId_DisplayFailureKick:
            {
                this.HandleDisplayFailureKickChange(convar.BoolValue, players);
            }
            case ConVarId_ShowMenuOptions:
            {
                this.HandleShowMenuOptionsChange(convar.BoolValue, players);
            }
            case ConVarId_Expiration:
            {
                this.HandleExpirationChange(convar.IntValue, players, controller);
            }
            case ConVarId_DisagreeFlag:
            {
                this.SetDisagreeFlags(newValue);
            }
        }
    }
}

/**
 * @brief Single rule-line phrase key and translation availability entry.
 */
enum struct RuleLineEntry
{
    bool exists;     /**< True if the rule line phrase exists in loaded translations. */
    char phrase[16]; /**< Pre-formatted translation phrase key ("Rule Line 1".."Rule Line 10"). */
}

/**
 * @brief Per-language cached disagree announcement string and generation stamp.
 */
enum struct CachedLangMsg
{
    char msg[240]; /**< Formatted and sanitized chat announcement (240 bytes leaves room for SayText2 framing within 255-byte usermessages). */
    int gen;       /**< Broadcast generation ID when msg was last populated. */
}

/**
 * @brief Cached translation phrase availability flags and per-language broadcast buffers.
 */
enum struct TranslationCache
{
    RuleLineEntry ruleLines[MAX_RULE_LINES + 1];           /**< Per-line translation phrase keys and availability flags. */
    bool logKickPhraseExists;                              /**< Cached availability flag for "Log kick message". */
    bool cmdSuccessPhraseExists;                           /**< Cached availability flag for "Client Command Success". */
    bool disagreePublicPhraseExists;                       /**< Cached availability flag for "Player disagreed public". */
    bool agreePhraseExists;                                /**< Cached availability flag for "Player agrees to rules". */
    CachedLangMsg langCache[MAX_CACHED_LANGUAGES];         /**< Reusable per-language formatted chat buffers and generation stamps. */
    int disagreeBroadcastGen;                              /**< Monotonic generation counter incremented on each disagree broadcast. */
    int cachedLangLimit;                                   /**< Cached number of server languages clamped to MAX_CACHED_LANGUAGES. */

    /**
     * @brief Pre-formats static rule line translation keys and refreshes phrase availability.
     *
     * @return          None.
     */
    void Init()
    {
        for (int i = 1; i <= MAX_RULE_LINES; i++)
        {
            FormatEx(this.ruleLines[i].phrase, sizeof(RuleLineEntry::phrase), "Rule Line %d", i);
        }
        this.Refresh();
    }

    /**
     * @brief Re-queries TranslationPhraseExists() and server language count.
     *
     * Called on plugin start and map transitions so edits applied via
     * sm_reload_translations take effect without reloading the plugin.
     *
     * @return          None.
     */
    void Refresh()
    {
        for (int i = 1; i <= MAX_RULE_LINES; i++)
        {
            this.ruleLines[i].exists = TranslationPhraseExists(this.ruleLines[i].phrase);
        }

        this.logKickPhraseExists = TranslationPhraseExists("Log kick message");
        this.cmdSuccessPhraseExists = TranslationPhraseExists("Client Command Success");
        this.disagreePublicPhraseExists = TranslationPhraseExists("Player disagreed public");
        /* Cache optional agree chat confirmation phrase so missing phrases never trigger translation errors or empty SayText2 packets. */
        this.agreePhraseExists = TranslationPhraseExists("Player agrees to rules");

        this.cachedLangLimit = GetLanguageCount();
        if (this.cachedLangLimit > MAX_CACHED_LANGUAGES)
        {
            this.cachedLangLimit = MAX_CACHED_LANGUAGES;
        }
    }

    /**
     * @brief Advances and returns a non-zero generation ID for disagree broadcasts.
     *
     * @return          Non-zero monotonic broadcast generation ID.
     */
    int NextBroadcastGen()
    {
        if (++this.disagreeBroadcastGen == 0)
        {
            this.disagreeBroadcastGen = 1;
        }
        return this.disagreeBroadcastGen;
    }
}

/**
 * @brief Stateless UTF-8 boundary and control-character sanitization helpers.
 */
enum struct TextSanitizer
{
    int dummy; /**< Required placeholder field for SourcePawn 1.12 enum struct compliance. */

    /**
     * @brief Trims a trailing incomplete multi-byte UTF-8 sequence at endIdx.
     *
     * Preserves complete 2-, 3-, and 4-byte UTF-8 characters that end cleanly
     * at the buffer boundary while null-terminating truncated multi-byte
     * sequences, returning the resulting byte length without rescanning.
     *
     * @param[in,out] buffer    Null-terminated UTF-8 string buffer to validate and trim.
     * @param[in]     startIdx  Minimum index to inspect.
     * @param[in]     endIdx    Index of the null terminator.
     * @return                  Resulting byte length of buffer after any truncation.
     */
    int TrimIncompleteUtf8(char[] buffer, int startIdx, int endIdx)
    {
        if (endIdx <= startIdx)
        {
            return (endIdx > 0) ? endIdx : 0;
        }

        /* Fast-path pure ASCII trailing byte (high bit 0x80 clear -> 0x00..0x7F):
         * a single-byte ASCII code point cannot be truncated. */
        if ((buffer[endIdx - 1] & 0x80) == 0)
        {
            return endIdx;
        }

        /* Walk backward past any UTF-8 continuation bytes (top 2 bits 0xC0 == 0x80 -> 10xxxxxx / 0x80..0xBF)
         * to locate the leading byte of the final multi-byte code point sequence. */
        int i = endIdx - 1;
        while (i > startIdx && (buffer[i] & 0xC0) == 0x80)
        {
            i--;
        }

        /* Mask signed Pawn cell to unsigned byte (0x00..0xFF). If the earliest inspected byte
         * is still a continuation byte (10xxxxxx / 0x80..0xBF), no valid lead byte exists
         * within [startIdx, endIdx); strip the orphaned continuation byte. */
        int lead = buffer[i] & 0xFF;
        if ((lead & 0xC0) == 0x80)
        {
            buffer[i] = '\0';
            return i;
        }

        /* Single-byte ASCII (high bit 0x80 clear -> 0xxxxxxx) requires no trailing continuation bytes. */
        if ((lead & 0x80) == 0)
        {
            return endIdx;
        }

        /* Decode expected total UTF-8 sequence length from the leading byte's
         * top-5-bit prefix mask (0xF8 = 11111000b) per RFC 3629:
         * 110xxxxx (0xC0..0xD8) = 2 bytes, 1110xxxx (0xE0..0xE8) = 3 bytes, 11110xxx (0xF0) = 4 bytes. */
        int expectedLen = 1;
        switch (lead & 0xF8)
        {
            /* 2-byte sequence lead (0xC0..0xDF -> top 5 bits 0xC0..0xD8). */
            case 0xC0, 0xC8, 0xD0, 0xD8:
            {
                /* Reject overlong 2-byte lead bytes 0xC0 and 0xC1 per RFC 3629. */
                if (lead < 0xC2)
                {
                    buffer[i] = '\0';
                    return i;
                }
                expectedLen = 2;
            }
            /* 3-byte sequence lead (0xE0..0xEF -> top 5 bits 0xE0..0xE8). */
            case 0xE0, 0xE8:
            {
                expectedLen = 3;
            }
            /* 4-byte sequence lead (0xF0..0xF7 -> top 5 bits 0xF0). */
            case 0xF0:
            {
                /* Reject invalid 4-byte lead bytes > 0xF4 (U+10FFFF ceiling) per RFC 3629. */
                if (lead > 0xF4)
                {
                    buffer[i] = '\0';
                    return i;
                }
                expectedLen = 4;
            }
            default:
            {
                /* Reject invalid lead bytes 0xF8..0xFF. */
                buffer[i] = '\0';
                return i;
            }
        }

        /* Validate second byte (masked with 0xFF) against RFC 3629 invalid ranges when present:
         * - 0xE0 with b1 < 0xA0: overlong 3-byte sequence (< U+0800)
         * - 0xED with b1 >= 0xA0: UTF-16 surrogate halves (U+D800..U+DFFF)
         * - 0xF0 with b1 < 0x90: overlong 4-byte sequence (< U+10000)
         * - 0xF4 with b1 >= 0x90: out-of-range scalar values (> U+10FFFF) */
        if ((i + 1) < endIdx)
        {
            int b1 = buffer[i + 1] & 0xFF;
            /* Dispatch second-byte RFC 3629 boundary validation by lead byte value:
             *   0xE0: Reject overlong 3-byte sequences (< U+0800: b1 < 0xA0).
             *   0xED: Reject UTF-16 surrogate halves (U+D800..U+DFFF: b1 >= 0xA0).
             *   0xF0: Reject overlong 4-byte sequences (< U+10000: b1 < 0x90).
             *   0xF4: Reject out-of-range scalar values (> U+10FFFF: b1 >= 0x90). */
            switch (lead)
            {
                case 0xE0:
                {
                    if (b1 < 0xA0)
                    {
                        buffer[i] = '\0';
                        return i;
                    }
                }
                case 0xED:
                {
                    if (b1 >= 0xA0)
                    {
                        buffer[i] = '\0';
                        return i;
                    }
                }
                case 0xF0:
                {
                    if (b1 < 0x90)
                    {
                        buffer[i] = '\0';
                        return i;
                    }
                }
                case 0xF4:
                {
                    if (b1 >= 0x90)
                    {
                        buffer[i] = '\0';
                        return i;
                    }
                }
            }
        }

        /* If fewer bytes remain from the lead byte to endIdx than the code point
         * requires, null-terminate at the lead byte to prevent split UTF-8 output. */
        if ((endIdx - i) < expectedLen)
        {
            buffer[i] = '\0';
            return i;
        }

        return endIdx;
    }

    /**
     * @brief Strips ASCII control characters from translated panel strings in place.
     *
     * Replaces embedded newlines, carriage returns, tabs, and chat color control
     * bytes (`0x01`-`0x1F`, `0x7F`) with spaces so malformed or multi-line
     * translation entries cannot disrupt Radio menu line counts or item keys.
     *
     * @param[in,out] buffer    Null-terminated UTF-8 string buffer to sanitize.
     * @param[in]     len       Current byte length of buffer.
     * @return                  Resulting byte length after sanitization.
     */
    int SanitizePanelText(char[] buffer, int len)
    {
        if (len <= 0)
        {
            return 0;
        }

        /* Callers supply exact byte length from FormatEx/TrimIncompleteUtf8; iterate directly to len. */
        for (int i = 0; i < len; i++)
        {
            int b = buffer[i] & 0xFF;
            /* Replace ASCII C0 control bytes (0x01..0x1F) and DEL (0x7F) with a plain space. */
            if ((b > 0x00 && b < 0x20) || b == 0x7F)
            {
                buffer[i] = ' ';
            }
        }

        return len;
    }

    /**
     * @brief Checks whether a raw chat argument string matches `!rules` or `/rules`.
     *
     * Performs zero-native-call ASCII prefix/suffix validation in Pawn, ignoring
     * surrounding quotes and whitespace while rejecting multi-word payloads.
     *
     * @param[in]  text      Raw chat argument string returned by GetCmdArgString().
     * @param[in]  len       Byte length of text.
     * @param[out] isSlash   Set to true if matched command used a `/` prefix.
     * @return               True if text matches `!rules` or `/rules`, false otherwise.
     */
    bool TryParseRulesCommand(const char[] text, int len, bool &isSlash)
    {
        int firstIdx = 0;
        /* Skip leading whitespace, quotes, and CR/LF bytes so console-injected `say "\n/rules"`
         * payloads cannot bypass slash-command chat suppression. */
        while (firstIdx < len && (text[firstIdx] == ' ' || text[firstIdx] == '\t' || text[firstIdx] == '\r' || text[firstIdx] == '\n' || text[firstIdx] == '"'))
        {
            firstIdx++;
        }

        if (firstIdx + 6 > len)
        {
            return false;
        }

        char prefix = text[firstIdx];
        if ((prefix != '!' && prefix != '/') ||
            (text[firstIdx + 1] != 'r' && text[firstIdx + 1] != 'R'))
        {
            return false;
        }

        /* Fold ASCII uppercase letters to lowercase via bitwise OR 0x20 to match "ules"
         * without allocating temporary strings or invoking StrEqual(). */
        if (((text[firstIdx + 2] | 0x20) != 'u') ||
            ((text[firstIdx + 3] | 0x20) != 'l') ||
            ((text[firstIdx + 4] | 0x20) != 'e') ||
            ((text[firstIdx + 5] | 0x20) != 's'))
        {
            return false;
        }

        /* Reject messages with extra trailing words (e.g., "!rules are broken"). */
        for (int i = firstIdx + 6; i < len; i++)
        {
            char ch = text[i];
            if (ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' && ch != '"')
            {
                return false;
            }
        }

        isSlash = (prefix == '/');
        return true;
    }

    /**
     * @brief Classifies a 3-byte UTF-8 sequence sanitization category.
     *
     * @param[in] isInvisibleFiller  True if code point is an invisible filler/directional control.
     * @param[in] isStackingMark     True if code point is a stacking combining mark/variation selector.
     * @param[in] isBmpNonChar       True if code point is a BMP Unicode non-character.
     * @return                       0 for invisible filler, 1 for stacking mark, 2 for non-char,
     *                               or 3 for a valid 3-byte code point.
     */
    int ClassifyThreeByteUtf8(bool isInvisibleFiller, bool isStackingMark, bool isBmpNonChar)
    {
        /* Encode the three mutually exclusive 3-byte classification flags into a
         * 3-bit integer so dispatch uses a single jump table rather than sequential if checks:
         *   bit 2 (4..7): invisible filler / directional control -> return 0
         *   bit 1 (2..3): stacking combining mark / variation selector -> return 1
         *   bit 0 (1):    BMP Unicode non-character -> return 2
         *   0:            valid 3-byte code point -> return 3 */
        int stateBits = (view_as<int>(isInvisibleFiller) << 2) |
                        (view_as<int>(isStackingMark) << 1) |
                        view_as<int>(isBmpNonChar);
        switch (stateBits)
        {
            case 4, 5, 6, 7:
            {
                return 0;
            }
            case 2, 3:
            {
                return 1;
            }
            case 1:
            {
                return 2;
            }
        }
        return 3;
    }

    /**
     * @brief Formats, UTF-8 boundary-trims, and control-sanitizes a translation phrase.
     *
     * Consolidates FormatEx("%T", ...), TrimIncompleteUtf8(), and SanitizePanelText()
     * so panel labels, titles, and rule lines share identical UTF-8 safety guarantees.
     *
     * @param[out] buffer    Output sanitized string buffer.
     * @param[in]  maxlen    Capacity of buffer in bytes.
     * @param[in]  phrase    Translation phrase key to format.
     * @param[in]  client    Target client index (or LANG_SERVER) for translation lookup.
     * @return               Resulting byte length of buffer after sanitization (0 if empty).
     */
    int FormatSanitizedPhrase(char[] buffer, int maxlen, const char[] phrase, int client)
    {
        if (maxlen <= 0)
        {
            return 0;
        }

        int len = FormatEx(buffer, maxlen, "%T", phrase, client);
        if (len > 0 && buffer[0] != '\0')
        {
            len = this.TrimIncompleteUtf8(buffer, 0, len);
            len = this.SanitizePanelText(buffer, len);
            return len;
        }

        buffer[0] = '\0';
        return 0;
    }

    /**
     * @brief Lazily retrieves, sanitizes, and caches a client's display name on first use.
     *
     * Stores the sanitized result inside `player.safeName` until invalidated by
     * `OnClientConnected()` or `player_changename`, avoiding repeated C++
     * `GetClientName()` native calls and multi-byte UTF-8 scans across logs/chat.
     *
     * @param[in]     client    Client index.
     * @param[in,out] player    Target client Player state struct holding the name cache.
     * @param[out]    buffer    Output sanitized name buffer.
     * @param[in]     maxlen    Maximum length of output buffer.
     * @param[in,out] ready     State flag preventing repeated native queries within a call.
     * @return                  None.
     */
    void FormatSafeClientName(int client, Player player, char[] buffer, int maxlen, bool &ready)
    {
        if (!ready)
        {
            if (!player.safeNameCached)
            {
                char rawName[MAX_NAME_LENGTH];
                GetClientName(client, rawName, sizeof(rawName));
                this.SanitizeClientName(rawName, player.safeName, sizeof(Player::safeName));
                player.safeNameCached = true;
            }
            strcopy(buffer, maxlen, player.safeName);
            ready = true;
        }
    }

    /**
     * @brief Copies and sanitizes an untrusted client display name in a single pass.
     *
     * @param[in]  src       Source display name.
     * @param[out] dest      Sanitized output buffer.
     * @param[in]  maxlen    Maximum length of output buffer.
     * @return               None.
     */
    void SanitizeClientName(const char[] src, char[] dest, int maxlen)
    {
        if (maxlen <= 0)
        {
            return;
        }

        int maxInput = maxlen - 1;
        int writeIdx = 0;
        int lastNonSpaceEnd = 0;
        bool seenNonSpace = false;

        for (int i = 0; writeIdx < maxInput && src[i] != '\0'; i++)
        {
            /* Mask signed Pawn cell to unsigned byte (0x00..0xFF) for UTF-8 inspection. */
            int b0 = src[i] & 0xFF;

            /* Fast-path safe printable ASCII bytes (0x21 '!' .. 0x7E '~'), excluding
             * 0x22 ('"'), 0x25 ('%'), and 0x5C ('\') which require special handling below. */
            if (b0 > 0x20 && b0 < 0x7F && b0 != 0x22 && b0 != 0x25 && b0 != 0x5C)
            {
                dest[writeIdx++] = src[i];
                seenNonSpace = true;
                lastNonSpaceEnd = writeIdx;
                continue;
            }

            /* Dispatch exact single-byte delimiters and invalid UTF-8 lead bytes via switch. */
            switch (b0)
            {
                /* ASCII space (0x20): collapse consecutive whitespace. */
                case 0x20:
                {
                    if (seenNonSpace && dest[writeIdx - 1] != ' ')
                    {
                        dest[writeIdx++] = ' ';
                    }
                    continue;
                }
                /* Double quote (0x22): convert to single quote so log delimiters cannot be spoofed. */
                case 0x22:
                {
                    dest[writeIdx++] = '\'';
                    seenNonSpace = true;
                    lastNonSpaceEnd = writeIdx;
                    continue;
                }
                /* Replace format specifier '%' (0x25), backslash '\' (0x5C), ASCII DEL (0x7F),
                 * and RFC 3629 overlong 2-byte UTF-8 lead bytes (0xC0, 0xC1) with a single space. */
                case 0x25, 0x5C, 0x7F, 0xC0, 0xC1:
                {
                    if (seenNonSpace && dest[writeIdx - 1] != ' ')
                    {
                        dest[writeIdx++] = ' ';
                    }
                    continue;
                }
                /* Normalize ASCII C0 control bytes (0x01..0x1F), orphaned UTF-8 continuation
                 * bytes (0x80..0xBF), and invalid UTF-8 lead bytes > U+10FFFF (0xF5..0xFF)
                 * into a single space so control codes cannot corrupt logs or chat. */
                case 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
                     0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E, 0x1F,
                     0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F,
                     0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F,
                     0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF,
                     0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF,
                     0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF:
                {
                    if (seenNonSpace && dest[writeIdx - 1] != ' ')
                    {
                        dest[writeIdx++] = ' ';
                    }
                    continue;
                }
            }

            /* Dispatch valid multi-byte UTF-8 lead ranges via top-5-bit prefix mask (0xF8 = 11111000b):
             * 110xxxxx (0xC0..0xD8) = 2-byte, 1110xxxx (0xE0..0xE8) = 3-byte, 11110xxx (0xF0) = 4-byte. */
            switch (b0 & 0xF8)
            {
                /* Handle 2-byte UTF-8 sequences (lead byte 0xC2..0xDF). */
                case 0xC0, 0xC8, 0xD0, 0xD8:
            {
                /* Verify trailing byte is a valid UTF-8 continuation byte (10xxxxxx / 0x80..0xBF). */
                if (src[i + 1] != '\0' && (src[i + 1] & 0xC0) == 0x80)
                {
                    int b1 = src[i + 1] & 0xFF;
                    switch (b0)
                    {
                        /* Lead byte 0xC2 covers U+0080..U+00BF (C1 controls and Latin-1 punctuation). */
                        case 0xC2:
                        {
                            /* Normalize C1 controls (U+0080..U+009F: 0xC2 0x80..0x9F), No-Break Space
                             * (U+00A0: 0xC2 0xA0), and Soft Hyphen (U+00AD: 0xC2 0xAD) into a single space. */
                            if (b1 <= 0xA0 || b1 == 0xAD)
                            {
                                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                                {
                                    dest[writeIdx++] = ' ';
                                }
                                i += 1;
                                continue;
                            }
                        }
                        /* Strip Cyrillic combining marks (U+0483..U+0489: 0xD2 0x83..0x89)
                         * to prevent vertical Zalgo text stacking in Source chat/logs. */
                        case 0xD2:
                        {
                            if (b1 >= 0x83 && b1 <= 0x89)
                            {
                                i += 1;
                                continue;
                            }
                        }
                        /* Strip Hebrew combining points/cantillation marks (U+0591..U+05C7:
                         * 0xD6 0x91..0xBF, 0xD7 0x81..0x87) that can stack vertically. */
                        case 0xD6:
                        {
                            if (b1 >= 0x91)
                            {
                                i += 1;
                                continue;
                            }
                        }
                        case 0xD7:
                        {
                            /* Dispatch Hebrew cantillation/point byte handling via switch table:
                             *   0x81 (U+05C1), 0x82 (U+05C2), 0x84 (U+05C4), 0x85 (U+05C5),
                             *   0x87 (U+05C7) -> strip combining mark to prevent vertical stacking. */
                            switch (b1)
                            {
                                case 0x81, 0x82, 0x84, 0x85, 0x87:
                                {
                                    i += 1;
                                    continue;
                                }
                            }
                        }
                        /* Strip U+061C (Arabic Letter Mark: 0xD8 0x9C) and Arabic combining
                         * marks (U+0610..U+061A: 0xD8 0x90..0x9A) that spoof direction or stack. */
                        case 0xD8:
                        {
                            /* Dispatch 0xD8 trailing byte handling via switch table:
                             *   0x9C: U+061C Arabic Letter Mark -> normalize invisible control to space.
                             *   0x90..0x9A: U+0610..U+061A Arabic combining signs -> strip completely. */
                            switch (b1)
                            {
                                case 0x9C:
                                {
                                    if (seenNonSpace && dest[writeIdx - 1] != ' ')
                                    {
                                        dest[writeIdx++] = ' ';
                                    }
                                    i += 1;
                                    continue;
                                }
                                case 0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A:
                                {
                                    i += 1;
                                    continue;
                                }
                            }
                        }
                        /* Strip Arabic combining harakat/marks (U+064B..U+065F, U+0670, U+06D6..U+06ED)
                         * to prevent vertical stacking exploits in Source VGUI chat. */
                        case 0xD9:
                        {
                            /* Dispatch Arabic harakat/mark byte handling via switch table:
                             *   0x8B..0x9F (U+064B..U+065F) and 0xB0 (U+0670 Superscript Alef)
                             *   -> strip combining mark to prevent vertical VGUI chat stacking. */
                            switch (b1)
                            {
                                case 0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91, 0x92, 0x93, 0x94,
                                     0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E,
                                     0x9F, 0xB0:
                                {
                                    i += 1;
                                    continue;
                                }
                            }
                        }
                        case 0xDB:
                        {
                            /* U+06D6..U+06ED (0xDB 0x96..0xAD): Arabic small high/low Quranic marks. */
                            if (b1 >= 0x96 && b1 <= 0xAD)
                            {
                                i += 1;
                                continue;
                            }
                        }
                        /* Strip Combining Diacritical Marks block (U+0300..U+036F:
                         * 0xCC 0x80..0xBF = U+0300..U+033F, 0xCD 0x80..0xAF = U+0340..U+036F)
                         * to prevent Latin Zalgo text stacking. */
                        case 0xCC, 0xCD:
                        {
                            if (b0 == 0xCC || b1 <= 0xAF)
                            {
                                i += 1;
                                continue;
                            }
                        }
                    }
                    if (writeIdx + 2 > maxInput)
                    {
                        break;
                    }
                    dest[writeIdx++] = src[i];
                    dest[writeIdx++] = src[i + 1];
                    seenNonSpace = true;
                    lastNonSpaceEnd = writeIdx;
                    i += 1;
                    continue;
                }
                /* Malformed/truncated 2-byte UTF-8 sequence; replace orphaned lead byte with space. */
                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                {
                    dest[writeIdx++] = ' ';
                }
                continue;
            }
                /* Handle 3-byte UTF-8 sequences (lead byte 0xE0..0xEF). */
                case 0xE0, 0xE8:
            {
                /* Verify both trailing bytes are valid UTF-8 continuation bytes (10xxxxxx / 0x80..0xBF). */
                if (src[i + 1] != '\0' && src[i + 2] != '\0' && (src[i + 1] & 0xC0) == 0x80 && (src[i + 2] & 0xC0) == 0x80)
                {
                    int b1 = src[i + 1] & 0xFF;
                    int b2 = src[i + 2] & 0xFF;

                    /* Reject RFC 3629 overlong 3-byte sequences (< U+0800: 0xE0 0x80..0x9F)
                     * and UTF-16 surrogate halves (U+D800..U+DFFF: 0xED 0xA0..0xBF),
                     * replacing them with a single space. */
                    switch (b0)
                    {
                        case 0xE0:
                        {
                            /* Reject overlong 3-byte sequences (< U+0800: 0xE0 0x80..0x9F). */
                            if (b1 < 0xA0)
                            {
                                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                                {
                                    dest[writeIdx++] = ' ';
                                }
                                i += 2;
                                continue;
                            }
                        }
                        case 0xED:
                        {
                            /* Reject UTF-16 surrogate halves (U+D800..U+DFFF: 0xED 0xA0..0xBF). */
                            if (b1 >= 0xA0)
                            {
                                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                                {
                                    dest[writeIdx++] = ' ';
                                }
                                i += 2;
                                continue;
                            }
                        }
                    }

                    /* Normalize invisible formatting, directional, and blank filler code points to space:
                     * - U+115F..U+1160 (0xE1 0x85 0x9F..0xA0): Hangul Choseong/Jungseong Fillers
                     * - U+180E (0xE1 0xA0 0x8E): Mongolian Vowel Separator
                     * - U+2000..U+200F (0xE2 0x80 0x80..0x8F): Unicode spaces, ZWSP/ZWNJ/ZWJ, LRM/RLM
                     * - U+2028..U+202E (0xE2 0x80 0xA8..0xAE): Line/Paragraph Separators & Bidi overrides
                     * - U+2060..U+2064, U+2066..U+2069 (0xE2 0x81 0xA0..0xA4, 0xA6..0xA9): Word Joiner & Bidi isolates
                     * - U+2800 (0xE2 0xA0 0x80): Braille Pattern Blank
                     * - U+3164 (0xE3 0x85 0xA4): Hangul Filler
                     * - U+FEFF (0xEF 0xBB 0xBF): Byte Order Mark / Zero-Width No-Break Space
                     * - U+FFA0 (0xEF 0xBE 0xA0), U+FFF9..U+FFFC (0xEF 0xBF 0xB9..0xBC): Halfwidth Filler & Specials */
                    bool isInvisibleFiller = false;
                    switch (b0)
                    {
                        case 0xE1:
                        {
                            /* U+115F..U+1160 (0xE1 0x85 0x9F..0xA0) and U+180E (0xE1 0xA0 0x8E). */
                            isInvisibleFiller = ((b1 == 0x85 && (b2 == 0x9F || b2 == 0xA0)) ||
                                                 (b1 == 0xA0 && b2 == 0x8E));
                        }
                        case 0xE2:
                        {
                            /* U+2000..U+200F, U+2028..U+202E, U+2060..U+2064, U+2066..U+2069, and U+2800. */
                            isInvisibleFiller = ((b1 == 0x80 && (b2 <= 0x8F || (b2 >= 0xA8 && b2 <= 0xAE))) ||
                                                 (b1 == 0x81 && ((b2 >= 0xA0 && b2 <= 0xA4) || (b2 >= 0xA6 && b2 <= 0xA9))) ||
                                                 (b1 == 0xA0 && b2 == 0x80));
                        }
                        case 0xE3:
                        {
                            /* U+3164 (0xE3 0x85 0xA4): Hangul Filler. */
                            isInvisibleFiller = (b1 == 0x85 && b2 == 0xA4);
                        }
                        case 0xEF:
                        {
                            /* U+FEFF (0xEF 0xBB 0xBF), U+FFA0 (0xEF 0xBE 0xA0), U+FFF9..U+FFFC (0xEF 0xBF 0xB9..0xBC). */
                            isInvisibleFiller = ((b1 == 0xBB && b2 == 0xBF) ||
                                                 (b1 == 0xBE && b2 == 0xA0) ||
                                                 (b1 == 0xBF && b2 >= 0xB9 && b2 <= 0xBC));
                        }
                    }

                    /* Strip stacking non-Latin combining marks and invisible variation selectors:
                     * - U+1AB0..U+1AFF (0xE1 0xAA 0xB0..0xE1 0xAB 0xBF): Combining Diacritical Marks Extended
                     * - U+180B..U+180D (0xE1 0xA0 0x8B..0x8D): Mongolian Free Variation Selectors
                     * - U+1DC0..U+1DFF (0xE1 0xB7 0x80..0xBF): Combining Diacritical Marks Supplement
                     * - U+20D0..U+20FF (0xE2 0x83 0x90..0xE2 0x84 0x8F): Combining Diacritical Marks for Symbols
                     * - U+0E31, U+0E34..U+0E3A, U+0E47..U+0E4E (0xE0 0xB8 0xB1/0xB4..0xBA, 0xE0 0xB9 0x87..0x8E): Thai vowels/tones
                     * - U+FE00..U+FE0F, U+FE20..U+FE2F (0xEF 0xB8 0x80..0x8F, 0xA0..0xAF): Variation Selectors & Combining Half Marks */
                    bool isStackingMark = false;
                    switch (b0)
                    {
                        case 0xE0:
                        {
                            /* Thai combining vowels/tones: U+0E31, U+0E34..U+0E3A, U+0E47..U+0E4E. */
                            isStackingMark = ((b1 == 0xB8 && (b2 == 0xB1 || (b2 >= 0xB4 && b2 <= 0xBA))) ||
                                              (b1 == 0xB9 && b2 >= 0x87 && b2 <= 0x8E));
                        }
                        case 0xE1:
                        {
                            /* Mongolian FVS (U+180B..U+180D), Combining Extended (U+1AB0..U+1AFF), Supplement (U+1DC0..U+1DFF). */
                            isStackingMark = ((b1 == 0xAA && b2 >= 0xB0) || (b1 == 0xAB && b2 <= 0xBF) ||
                                              (b1 == 0xA0 && b2 >= 0x8B && b2 <= 0x8D) ||
                                              (b1 == 0xB7 && b2 >= 0x80));
                        }
                        case 0xE2:
                        {
                            /* Combining Diacritical Marks for Symbols (U+20D0..U+20FF). */
                            isStackingMark = ((b1 == 0x83 && b2 >= 0x90) || (b1 == 0x84 && b2 <= 0x8F));
                        }
                        case 0xEF:
                        {
                            /* Variation Selectors (U+FE00..U+FE0F) & Combining Half Marks (U+FE20..U+FE2F). */
                            isStackingMark = (b1 == 0xB8 && (b2 <= 0x8F || (b2 >= 0xA0 && b2 <= 0xAF)));
                        }
                    }

                    /* Detect BMP Unicode non-characters (U+FDD0..U+FDEF: 0xEF 0xB7 0x90..0xAF
                     * and U+FFFE..U+FFFF: 0xEF 0xBF 0xBE..0xBF) to normalize into a single space. */
                    bool isBmpNonChar = (b0 == 0xEF &&
                        ((b1 == 0xB7 && b2 >= 0x90 && b2 <= 0xAF) || (b1 == 0xBF && b2 >= 0xBE)));

                    /* Dispatch 3-byte UTF-8 sanitization into four mutually exclusive outcomes:
                     *   0: Invisible filler / directional control -> replace with a single space.
                     *   1: Non-Latin stacking combining mark / variation selector -> strip completely.
                     *   2: BMP Unicode non-character -> replace with a single space.
                     *   default: Valid 3-byte code point -> copy verbatim to destination buffer. */
                    switch (this.ClassifyThreeByteUtf8(isInvisibleFiller, isStackingMark, isBmpNonChar))
                    {
                        case 0:
                        {
                            if (seenNonSpace && dest[writeIdx - 1] != ' ')
                            {
                                dest[writeIdx++] = ' ';
                            }
                            i += 2;
                            continue;
                        }
                        case 1:
                        {
                            i += 2;
                            continue;
                        }
                        case 2:
                        {
                            if (seenNonSpace && dest[writeIdx - 1] != ' ')
                            {
                                dest[writeIdx++] = ' ';
                            }
                            i += 2;
                            continue;
                        }
                        default:
                        {
                            /* Valid 3-byte UTF-8 sequence; copy bytes below if buffer space allows. */
                        }
                    }

                    if (writeIdx + 3 > maxInput)
                    {
                        break;
                    }
                    dest[writeIdx++] = src[i];
                    dest[writeIdx++] = src[i + 1];
                    dest[writeIdx++] = src[i + 2];
                    seenNonSpace = true;
                    lastNonSpaceEnd = writeIdx;
                    i += 2;
                    continue;
                }
                /* Malformed/truncated 3-byte UTF-8 sequence; replace orphaned lead byte with space. */
                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                {
                    dest[writeIdx++] = ' ';
                }
                continue;
            }
                /* Handle 4-byte UTF-8 sequences (lead byte 0xF0..0xF4). */
                case 0xF0:
            {
                /* Verify all three trailing bytes are valid UTF-8 continuation bytes (10xxxxxx / 0x80..0xBF). */
                if (src[i + 1] != '\0' &&
                    src[i + 2] != '\0' &&
                    src[i + 3] != '\0' &&
                    (src[i + 1] & 0xC0) == 0x80 &&
                    (src[i + 2] & 0xC0) == 0x80 &&
                    (src[i + 3] & 0xC0) == 0x80)
                {
                    int b1 = src[i + 1] & 0xFF;
                    int b2 = src[i + 2] & 0xFF;
                    int b3 = src[i + 3] & 0xFF;

                    /* Detect astral-plane Unicode non-characters ending in 0xFFFE or 0xFFFF
                     * (U+1FFFE..U+1FFFF through U+10FFFE..U+10FFFF). */
                    bool isNonChar = ((b1 & 0x0F) == 0x0F && b2 == 0xBF && b3 >= 0xBE);
                    /* Detect Unicode Tag characters (U+E0000..U+E007F: 0xF3 0xA0 0x80..0x81), which render invisibly. */
                    bool isTagChar = (b0 == 0xF3 && b1 == 0xA0 && (b2 == 0x80 || b2 == 0x81));
                    /* Strip Plane-14 Variation Selectors Supplement (U+E0100..U+E01EF: 0xF3 0xA0 0x84..0x87). */
                    bool isVarSelSupp = (b0 == 0xF3 && b1 == 0xA0 && (b2 >= 0x84 && b2 <= 0x87));
                    /* Classify overlong 4-byte sequences (0xF0 0x80..0x8F), out-of-range scalar values
                     * (> U+10FFFF: 0xF4 0x90..0xBF), astral non-characters, tags, and variation selectors. */
                    bool isRejectedFourByte = ((b0 == 0xF0 && b1 < 0x90) ||
                                               (b0 == 0xF4 && b1 >= 0x90) ||
                                               isNonChar || isTagChar || isVarSelSupp);

                    /* Dispatch 4-byte UTF-8 sanitization into mutually exclusive outcomes:
                     *   case 1: Overlong, > U+10FFFF, non-char, tag, or variation selector -> replace with space.
                     *   default: Valid 4-byte scalar value within U+10000..U+10FFFF -> copy verbatim. */
                    switch (view_as<int>(isRejectedFourByte))
                    {
                        case 1:
                        {
                            if (seenNonSpace && dest[writeIdx - 1] != ' ')
                            {
                                dest[writeIdx++] = ' ';
                            }
                            i += 3;
                            continue;
                        }
                        default:
                        {
                            if (writeIdx + 4 > maxInput)
                            {
                                break;
                            }
                            dest[writeIdx++] = src[i];
                            dest[writeIdx++] = src[i + 1];
                            dest[writeIdx++] = src[i + 2];
                            dest[writeIdx++] = src[i + 3];
                            seenNonSpace = true;
                            lastNonSpaceEnd = writeIdx;
                            i += 3;
                            continue;
                        }
                    }
                }
                /* Malformed/truncated 4-byte UTF-8 sequence; replace orphaned lead byte with space. */
                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                {
                    dest[writeIdx++] = ' ';
                }
                continue;
            }
            }
        }

        if (!seenNonSpace)
        {
            strcopy(dest, maxlen, "Unnamed");
            return;
        }

        dest[lastNonSpaceEnd] = '\0';
    }
}

/**
 * @brief Stateless helper encapsulating bounded UTF-8 panel title and rule-line rendering.
 */
enum struct RulesPanelRenderer
{
    int dummy; /**< Required placeholder field for SourcePawn 1.12 enum struct compliance. */

    /**
     * @brief Formats and sanitizes a translated selectable option label with fallback.
     *
     * @param[out] buffer       Output sanitized option label buffer.
     * @param[in]  maxlen       Capacity of buffer.
     * @param[in]  phrase       Translation phrase key ("Yes Option", "No Option", "Close Option").
     * @param[in]  fallback     English fallback string used when translation resolves empty.
     * @param[in]  fallbackLen  Byte length of fallback.
     * @param[in]  client       Target client index for translation formatting.
     * @param[in]  sanitizer    UTF-8 and panel text sanitizer helper.
     * @return                  Byte length of formatted option label.
     */
    int FormatOptionLabel(char[] buffer, int maxlen, const char[] phrase, const char[] fallback, int fallbackLen, int client, TextSanitizer sanitizer)
    {
        int len = sanitizer.FormatSanitizedPhrase(buffer, maxlen, phrase, client);
        if (len == 0 || buffer[0] == '\0')
        {
            strcopy(buffer, maxlen, fallback);
            return fallbackLen;
        }
        return len;
    }

    /**
     * @brief Formats and applies a UTF-8 safe panel title bounded to preserve footer buttons.
     *
     * @param[in]     panel             Target Panel handle.
     * @param[in]     client            Target client index for translation formatting.
     * @param[in]     hasByteLimit      True if the active menu style enforces a payload byte cap.
     * @param[in]     initialRemaining  Initial Panel.TextRemaining capacity before drawing title.
     * @param[in]     reservedBytes     Minimum byte budget required for selectable footer options.
     * @param[in]     sanitizer         UTF-8 and panel text sanitizer helper.
     * @param[in,out] textBuffer        Scratch buffer for translated title formatting.
     * @param[in]     textBufferLen     Capacity of textBuffer.
     * @return                          Exact byte footprint written to the panel (0 if skipped).
     */
    int SetBoundedTitle(Panel panel, int client, bool hasByteLimit, int initialRemaining, int reservedBytes, TextSanitizer sanitizer, char[] textBuffer, int textBufferLen)
    {
        int titleLen = sanitizer.FormatSanitizedPhrase(textBuffer, textBufferLen, "Rules menu title", client);

        if (hasByteLimit)
        {
            /* Account for SetTitle() trailing newline (+1 byte) and minimum button reserve. */
            int maxTitleBytes = initialRemaining - reservedBytes - 1;
            if (maxTitleBytes < 0)
            {
                maxTitleBytes = 0;
            }
            if (titleLen > maxTitleBytes)
            {
                textBuffer[maxTitleBytes] = '\0';
                titleLen = sanitizer.TrimIncompleteUtf8(textBuffer, 0, maxTitleBytes);
            }
        }

        /* Avoid calling SetTitle() with an empty string so SourceMod does not append
         * a superfluous newline byte to the Radio menu ShowMenu usermessage buffer. */
        if (titleLen > 0 && textBuffer[0] != '\0')
        {
            /* Panel.SetTitle() takes a literal string (non-variadic) plus an optional onlyIfEmpty bool. */
            panel.SetTitle(textBuffer);
            /* SetTitle() writes titleLen bytes plus a trailing newline (+1 byte) in Radio menus. */
            return titleLen + 1;
        }
        return 0;
    }

    /**
     * @brief Logs a payload budget overflow when panel header/options exceed style capacity.
     *
     * Isolated into a cold-path helper so SendToClient() avoids zero-initializing
     * a 128-byte name buffer on the Pawn VM stack during normal panel renders.
     *
     * @param[in] client          Target client index.
     * @param[in,out] player      Target client Player state struct.
     * @param[in] footerBytes     Calculated header/options byte footprint.
     * @param[in] styleRemaining  Remaining ShowMenu payload capacity in bytes.
     * @param[in] sanitizer       UTF-8 and client name sanitizer helper.
     * @return                    None.
     */
    void LogHeaderOverflow(int client, Player player, int footerBytes, int styleRemaining, TextSanitizer sanitizer)
    {
        char safeClientName[MAX_NAME_LENGTH];
        bool clientNameReady = false;
        sanitizer.FormatSafeClientName(client, player, safeClientName, sizeof(safeClientName), clientNameReady);
        LogError("Rules panel header/options exceed payload budget (%d > %d bytes) for client \"%s\"; truncating question/rules to preserve menu options.", footerBytes, styleRemaining, safeClientName);
    }

    /**
     * @brief Logs a rule-line truncation warning when remaining ShowMenu payload space runs out.
     *
     * @param[in] client    Target client index.
     * @param[in,out] player Target client Player state struct.
     * @param[in] ruleLine  1-based rule line index where truncation occurred.
     * @param[in] sanitizer UTF-8 and client name sanitizer helper.
     * @return              None.
     */
    void LogPayloadTruncation(int client, Player player, int ruleLine, TextSanitizer sanitizer)
    {
        char safeClientName[MAX_NAME_LENGTH];
        bool clientNameReady = false;
        sanitizer.FormatSafeClientName(client, player, safeClientName, sizeof(safeClientName), clientNameReady);
        LogError("Rules panel payload limit reached at Rule Line %d for client \"%s\"; truncating remaining rule lines to preserve menu options.", ruleLine, safeClientName);
    }

    /**
     * @brief Classifies remaining ShowMenu payload capacity into discrete outcome codes.
     *
     * Evaluates remaining ShowMenu byte capacity via sequential guards shared across
     * DrawRuleLines(), DrawOptionsLayout(), and DrawCloseOnlyLayout().
     *
     * @param[in] hasByteLimit    True if the active menu style enforces a payload byte cap.
     * @param[in] remainingBytes  Remaining byte budget inside the ShowMenu limit.
     * @return                  0 if budget overflowed (< 0), 1 if too small for a line (0..2),
     *                            or 2 if unlimited or >= 3 bytes remain.
     */
    int ClassifyPayloadBudget(bool hasByteLimit, int remainingBytes)
    {
        /* Encode style-ready (!hasByteLimit || remainingBytes >= 3) and overflow
         * (remainingBytes < 0) conditions into a 2-bit integer for switch dispatch:
         *   bit 1 (2): unlimited style or >= 3 bytes remain -> return 2
         *   bit 0 (1): bounded style and remainingBytes < 0 -> return 0 (overflow)
         *   0:         bounded style and 0..2 bytes remain -> return 1 (too small) */
        int stateBits = (view_as<int>(!hasByteLimit || remainingBytes >= 3) << 1) |
                        view_as<int>(remainingBytes < 0);
        switch (stateBits)
        {
            case 2, 3:
            {
                return 2;
            }
            case 1:
            {
                return 0;
            }
        }
        return 1;
    }

    /**
     * @brief Reconciles remaining ShowMenu payload bytes after Panel.DrawText().
     *
     * Replaces the compound ternary in DrawRuleLines() with a discrete 2-bit
     * switch dispatch so style-enforced escaping overhead clamps the tracked
     * byte budget cleanly.
     *
     * @param[in] postDrawRemaining  Live Panel.TextRemaining reported after DrawText().
     * @param[in] expectedRemaining  Tracked remaining bytes minus raw lineCost.
     * @return                       Tighter valid byte budget between live and expected counts.
     */
    int SyncPostDrawRemaining(int postDrawRemaining, int expectedRemaining)
    {
        /* Encode valid live report (postDrawRemaining >= 0) and tighter live cap
         * (postDrawRemaining < expectedRemaining) into a 2-bit state for switch dispatch:
         *   3 (11b): live report valid and smaller than expected -> clamp to postDrawRemaining
         *   default: style reported negative/unlimited or >= expected -> keep expectedRemaining */
        int stateBits = (view_as<int>(postDrawRemaining >= 0) << 1) |
                        view_as<int>(postDrawRemaining < expectedRemaining);
        switch (stateBits)
        {
            case 3:
            {
                return postDrawRemaining;
            }
        }

        return expectedRemaining;
    }

    /**
     * @brief Formats and appends translated rule lines into a Panel within payload limits.
     *
     * @param[in]     panel             Target Panel handle.
     * @param[in]     client            Target client index for translation formatting.
     * @param[in,out] player            Target client Player state struct.
     * @param[in]     hasByteLimit      True if the active menu style enforces a payload byte cap.
     * @param[in,out] remainingBytes    Mutable remaining byte budget inside ShowMenu limit.
     * @param[in]     cache             Cached translation phrase metadata.
     * @param[in]     sanitizer         UTF-8 and panel text sanitizer helper.
     * @param[in,out] textBuffer        Scratch buffer for translated line formatting.
     * @param[in]     textBufferLen     Capacity of textBuffer.
     * @return                          None.
     */
    void DrawRuleLines(Panel panel, int client, Player player, bool hasByteLimit, int &remainingBytes, TranslationCache cache, TextSanitizer sanitizer, char[] textBuffer, int textBufferLen)
    {
        for (int i = 1; i <= MAX_RULE_LINES; i++)
        {
            if (!cache.ruleLines[i].exists)
            {
                continue;
            }

            /* Reuse remainingBytes tracked from initial budget and post-DrawText() syncs
             * to avoid redundant C++ Panel.TextRemaining native calls on every loop tick. */
            int liveRemaining = remainingBytes;
            /* Dispatch per-line payload budget state into mutually exclusive outcomes:
             *   0: Header/footer already exhausted budget (< 0 bytes) -> exit silently (LogHeaderOverflow already logged).
             *   1: Remaining budget is 0..2 bytes (too small for any line + newline) -> log truncation and exit.
             *   default: Unlimited style or >= 3 bytes available -> format and draw rule line. */
            bool budgetExhausted = false;
            switch (this.ClassifyPayloadBudget(hasByteLimit, liveRemaining))
            {
                case 0:
                {
                    budgetExhausted = true;
                    break;
                }
                case 1:
                {
                    this.LogPayloadTruncation(client, player, i, sanitizer);
                    budgetExhausted = true;
                    break;
                }
                default:
                {
                    /* Sufficient payload capacity remains for at least a 1-byte line plus newline. */
                }
            }
            if (budgetExhausted)
            {
                break;
            }

            int lineLen = sanitizer.FormatSanitizedPhrase(textBuffer, textBufferLen, cache.ruleLines[i].phrase, client);

            if (lineLen > 0 && textBuffer[0] != '\0')
            {
                /* DrawText appends a trailing newline (+1 byte) inside Radio menus. */
                int lineCost = lineLen + 1;
                bool payloadTruncated = false;

                /* Dispatch bounded-style line fitting and post-draw budget sync via a 2-bit switch:
                 *   bit 1 (2..3): !hasByteLimit -> draw rule line without byte-budget tracking
                 *   bit 0 (1):    hasByteLimit and lineCost > liveRemaining -> log truncation and exit loop
                 *   0:            hasByteLimit and lineCost <= liveRemaining -> draw line and sync budget */
                int fitBits = (view_as<int>(!hasByteLimit) << 1) | view_as<int>(lineCost > liveRemaining);
                switch (fitBits)
                {
                    case 2, 3:
                    {
                        /* Active menu style reports no byte cap; draw rule line directly. */
                        panel.DrawText(textBuffer);
                    }
                    case 1:
                    {
                        /* Remaining ShowMenu payload cannot fit this line + newline; preserve footer buttons. */
                        this.LogPayloadTruncation(client, player, i, sanitizer);
                        payloadTruncated = true;
                    }
                    default:
                    {
                        /* Draw line and re-sync remainingBytes from Panel.TextRemaining for style overhead. */
                        panel.DrawText(textBuffer);
                        int expectedRemaining = remainingBytes - lineCost;
                        remainingBytes = this.SyncPostDrawRemaining(panel.TextRemaining, expectedRemaining);
                    }
                }
                if (payloadTruncated)
                {
                    break;
                }
            }
        }
    }

    /**
     * @brief Renders the mandatory Agree/Disagree panel layout and question footer.
     *
     * @param[in]     panel             Target Panel handle.
     * @param[in]     client            Target client index.
     * @param[in,out] player            Target client Player state struct.
     * @param[in]     hasByteLimit      True if the active menu style enforces a payload byte cap.
     * @param[in]     initialRemaining  Initial Panel.TextRemaining capacity before drawing title.
     * @param[in]     cache             Cached translation phrase metadata.
     * @param[in]     sanitizer         UTF-8 and panel text sanitizer helper.
     * @param[in,out] textBuffer        Scratch buffer for translated line formatting.
     * @param[in]     textBufferLen     Capacity of textBuffer.
     * @return                          None.
     */
    void DrawOptionsLayout(Panel panel, int client, Player player, bool hasByteLimit, int initialRemaining, TranslationCache cache, TextSanitizer sanitizer, char[] textBuffer, int textBufferLen)
    {
        char yesBuffer[64];
        char noBuffer[64];

        int yLen = this.FormatOptionLabel(yesBuffer, sizeof(yesBuffer), "Yes Option", "Yes", 3, client, sanitizer);
        int nLen = this.FormatOptionLabel(noBuffer, sizeof(noBuffer), "No Option", "No", 2, client, sanitizer);

        int fixedOptionsBytes = yLen + nLen + 18;
        int titleCost = this.SetBoundedTitle(panel, client, hasByteLimit, initialRemaining, fixedOptionsBytes, sanitizer, textBuffer, textBufferLen);
        int styleRemaining = hasByteLimit ? (initialRemaining - titleCost) : -1;

        int qLen = 0;
        /* Dispatch Agree Question formatting based on whether the active menu style
         * enforces a byte cap and retains room beyond the fixed option buttons. */
        switch (view_as<int>(!hasByteLimit || styleRemaining > fixedOptionsBytes))
        {
            case 1:
            {
                qLen = sanitizer.FormatSanitizedPhrase(textBuffer, textBufferLen, "Agree Question", client);
            }
            default:
            {
                /* Style payload cap already exceeded by title and fixed options; leave qLen = 0. */
            }
        }

        int footerBytes = fixedOptionsBytes + qLen;
        int remainingBytes = hasByteLimit ? (styleRemaining - footerBytes) : MAX_PANEL_PAYLOAD;

        /* Dispatch rule-line rendering by remaining ShowMenu payload budget:
         *   0: Header/question overflowed style capacity (< 0 bytes) -> clamp question and log error.
         *   1: Budget is valid (0..2 bytes) but too small for any rule line -> skip rule lines.
         *   default: Unlimited style or >= 3 bytes available -> draw rule lines and refresh question text. */
        switch (this.ClassifyPayloadBudget(hasByteLimit, remainingBytes))
        {
            case 0:
            {
                int maxQuestionBytes = styleRemaining - fixedOptionsBytes;
                if (maxQuestionBytes < 0)
                {
                    maxQuestionBytes = 0;
                }
                if (qLen > maxQuestionBytes)
                {
                    textBuffer[maxQuestionBytes] = '\0';
                    qLen = sanitizer.TrimIncompleteUtf8(textBuffer, 0, maxQuestionBytes);
                }
                footerBytes = fixedOptionsBytes + qLen;
                this.LogHeaderOverflow(client, player, footerBytes, styleRemaining, sanitizer);
                remainingBytes = styleRemaining - footerBytes;
            }
            case 1:
            {
                /* Insufficient remaining bytes (< 3) to render a rule line; preserve footer question. */
            }
            default:
            {
                this.DrawRuleLines(panel, client, player, hasByteLimit, remainingBytes, cache, sanitizer, textBuffer, textBufferLen);
                /* Dispatch post-rule-line question buffer refresh by whether a valid question was previously formatted:
                 *   case 1: qLen > 0 -> re-populate textBuffer overwritten by DrawRuleLines() with "Agree Question".
                 *   default: qLen == 0 -> skip redundant translation lookup and sanitization. */
                switch (view_as<int>(qLen > 0))
                {
                    case 1:
                    {
                        qLen = sanitizer.FormatSanitizedPhrase(textBuffer, qLen + 1, "Agree Question", client);
                    }
                    default:
                    {
                        /* No question text was formatted prior to DrawRuleLines(); leave qLen = 0. */
                    }
                }
            }
        }

        if (qLen > 0 && textBuffer[0] != '\0')
        {
            panel.DrawText(textBuffer);
        }
        panel.CurrentKey = 4;
        panel.DrawItem(yesBuffer);
        panel.DrawItem(noBuffer);
    }

    /**
     * @brief Renders the single-button Close-only panel layout.
     *
     * @param[in]     panel             Target Panel handle.
     * @param[in]     client            Target client index.
     * @param[in,out] player            Target client Player state struct.
     * @param[in]     hasByteLimit      True if the active menu style enforces a payload byte cap.
     * @param[in]     initialRemaining  Initial Panel.TextRemaining capacity before drawing title.
     * @param[in]     cache             Cached translation phrase metadata.
     * @param[in]     sanitizer         UTF-8 and panel text sanitizer helper.
     * @param[in,out] textBuffer        Scratch buffer for translated line formatting.
     * @param[in]     textBufferLen     Capacity of textBuffer.
     * @return                          None.
     */
    void DrawCloseOnlyLayout(Panel panel, int client, Player player, bool hasByteLimit, int initialRemaining, TranslationCache cache, TextSanitizer sanitizer, char[] textBuffer, int textBufferLen)
    {
        char optionBuffer[64];
        int cLen = this.FormatOptionLabel(optionBuffer, sizeof(optionBuffer), "Close Option", "Close", 5, client, sanitizer);

        int footerBytes = cLen + 10;
        int titleCost = this.SetBoundedTitle(panel, client, hasByteLimit, initialRemaining, footerBytes, sanitizer, textBuffer, textBufferLen);
        int styleRemaining = hasByteLimit ? (initialRemaining - titleCost) : -1;
        int remainingBytes = hasByteLimit ? (styleRemaining - footerBytes) : MAX_PANEL_PAYLOAD;

        /* Dispatch rule-line rendering by remaining ShowMenu payload budget:
         *   0: Header/close option overflowed style capacity (< 0 bytes) -> log overflow error.
         *   1: Budget is valid (0..2 bytes) but too small for any rule line -> skip rule lines.
         *   default: Unlimited style or >= 3 bytes available -> draw rule lines. */
        switch (this.ClassifyPayloadBudget(hasByteLimit, remainingBytes))
        {
            case 0:
            {
                this.LogHeaderOverflow(client, player, footerBytes, styleRemaining, sanitizer);
            }
            case 1:
            {
                /* Insufficient remaining bytes (< 3) to render a rule line; preserve Close option. */
            }
            default:
            {
                this.DrawRuleLines(panel, client, player, hasByteLimit, remainingBytes, cache, sanitizer, textBuffer, textBufferLen);
            }
        }

        panel.CurrentKey = 4;
        panel.DrawItem(optionBuffer);
    }

    /**
     * @brief Validates client state, intermission status, and menu-slot readiness before rendering.
     *
     * Replaces the nested multi-native ternary chain in SendToClient() with sequential
     * guard checks that short-circuit before querying team or menu natives.
     *
     * @param[in] client           Target client index.
     * @param[in] player           Target client Player state struct.
     * @param[in] state            Global PluginState configuration struct.
     * @param[in] voluntary        True if opened voluntarily via chat command.
     * @param[in] skipClientCheck  True when caller already verified client validity, team != 0,
     *                             and unobstructed menu slot.
     * @return                     0 to abort and clear forceOptions, 1 to record a failed display
     *                             attempt, or 2 when client and menu slot are ready.
     */
    int ValidatePanelPreflight(int client, Player player, PluginState state, bool voluntary, bool skipClientCheck)
    {
        bool invalidClient = (!skipClientCheck &&
            (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client) || IsClientInKickQueue(client)));
        bool mandatoryBlocked = (!voluntary && (state.intermissionCalled || player.kickPending));
        /* Short-circuit GetClientTeam/GetClientMenu native calls when client is invalid,
         * prompt is voluntary, or caller already verified slot readiness. */
        bool slotObstructed = (!invalidClient && !skipClientCheck && !voluntary &&
            (GetClientTeam(client) == 0 || GetClientMenu(client) != MenuSource_None));

        /* Encode invalidClient, mandatoryBlocked, and slotObstructed into a 3-bit integer
         * so pre-flight panel validation dispatches via a single switch table:
         *   bit 2 (4..7): invalid or disconnecting client -> return 0 (abort)
         *   bit 1 (2..3): mandatory prompt blocked by intermission/kick -> return 0 (abort)
         *   bit 0 (1):    unassigned team or competing menu active -> return 1 (failed attempt)
         *   0:            client and menu slot ready -> return 2 (proceed) */
        int stateBits = (view_as<int>(invalidClient) << 2) |
                        (view_as<int>(mandatoryBlocked) << 1) |
                        view_as<int>(slotObstructed);
        switch (stateBits)
        {
            case 2, 3, 4, 5, 6, 7:
            {
                return 0;
            }
            case 1:
            {
                return 1;
            }
        }

        return 2;
    }

    /**
     * @brief Builds and sends the translated rules panel to a client.
     *
     * @param[in]     client           Target client index.
     * @param[in,out] player           Target client Player state struct.
     * @param[in]     state            Global PluginState configuration struct.
     * @param[in]     cache            Cached translation phrase metadata.
     * @param[in]     sanitizer        UTF-8 and panel text sanitizer helper.
     * @param[in]     voluntary        True if opened voluntarily via chat command (Close button only).
     * @param[in]     skipClientCheck  True when caller already verified client validity, team != 0,
     *                                 and unobstructed menu slot.
     * @return                         None.
     */
    void SendToClient(int client, Player player, PluginState state, TranslationCache cache, TextSanitizer sanitizer, bool voluntary = false, bool skipClientCheck = false)
    {
        /* Dispatch pre-flight client and menu-slot validation into discrete outcomes:
         *   0: Invalid client, disconnecting, intermission active, or kick pending -> clear forceOptions and abort.
         *   1: Unassigned team (0) or competing menu active -> record failed display attempt and return.
         *   default: Client and menu slot are ready -> build and send panel below. */
        switch (this.ValidatePanelPreflight(client, player, state, voluntary, skipClientCheck))
        {
            case 0:
            {
                /* Clear any pending admin-forced option flag when aborting early on an invalid/disconnecting client. */
                player.forceOptions = false;
                return;
            }
            case 1:
            {
                bool kickOnFail = state.displayFailureKick && (state.showMenuOptions || player.forceOptions);
                player.HandleDisplayAttemptFailed(state.displayAttempts, kickOnFail, player.retryTimer == null);
                return;
            }
            default:
            {
                /* Client eligibility and unobstructed menu slot confirmed; proceed to panel construction. */
            }
        }

        Panel panel = new Panel();
        int initialRemaining = panel.TextRemaining;
        bool hasByteLimit = (initialRemaining >= 0);
        bool hasOptions = (!voluntary && (state.showMenuOptions || player.forceOptions));
        char textBuffer[MAX_RULE_LINE_LENGTH];

        /* Dispatch panel layout rendering by selectable option mode:
         *   case 1: Mandatory Agree/Disagree prompt with "Agree Question" footer.
         *   default: Single "Close" button layout (voluntary !rules or showmenuoptions = 0). */
        switch (view_as<int>(hasOptions))
        {
            case 1:
            {
                this.DrawOptionsLayout(panel, client, player, hasByteLimit, initialRemaining, cache, sanitizer, textBuffer, sizeof(textBuffer));
            }
            default:
            {
                this.DrawCloseOnlyLayout(panel, client, player, hasByteLimit, initialRemaining, cache, sanitizer, textBuffer, sizeof(textBuffer));
            }
        }

        this.DispatchPanel(panel, client, player, state, voluntary, hasOptions);
    }

    /**
     * @brief Classifies the post-send panel state transition.
     *
     * @param[in] sent       True if Panel.Send() succeeded.
     * @param[in] voluntary  True if opened voluntarily via chat command.
     * @return               0 if sent, 1 if voluntary send failed, or 2 if mandatory send failed.
     */
    int ClassifyPanelSendOutcome(bool sent, bool voluntary)
    {
        /* Encode sent and voluntary into a 2-bit integer for switch dispatch:
         *   bit 1 (2..3): sent is true -> return 0 (panel sent successfully)
         *   bit 0 (1):    sent is false and voluntary is true -> return 1 (voluntary send failed)
         *   0:            sent is false and voluntary is false -> return 2 (mandatory send failed) */
        int stateBits = (view_as<int>(sent) << 1) | view_as<int>(voluntary);
        switch (stateBits)
        {
            case 2, 3:
            {
                return 0;
            }
            case 1:
            {
                return 1;
            }
            default:
            {
                return 2;
            }
        }
    }

    /**
     * @brief Dispatches a populated Panel handle and updates per-client tracking state.
     *
     * @param[in]     panel       Populated Panel handle (closed automatically).
     * @param[in]     client      Target client index.
     * @param[in,out] player      Target client Player state struct.
     * @param[in]     state       Global PluginState configuration struct.
     * @param[in]     voluntary   True if opened voluntarily via chat command.
     * @param[in]     hasOptions  True if Agree/Disagree items were rendered.
     * @return                    None.
     */
    void DispatchPanel(Panel panel, int client, Player player, PluginState state, bool voluntary, bool hasOptions)
    {
        bool prevVoluntaryActive = player.voluntaryActive;
        player.mandatoryActive = false;
        player.voluntaryActive = false;
        player.panelHasOptions = false;

        int sentGen = ++player.activePanelGen;
        if (sentGen == 0)
        {
            sentGen = ++player.activePanelGen;
        }
        bool sent = panel.Send(client, MenuHandler_RulesPanel, state.menuTime);
        delete panel;

        /* Dispatch post-send panel state transitions:
         *   0: Panel sent successfully -> update generation & active mode flags.
         *   1: Voluntary panel failed to send -> restore prior voluntary flag.
         *   default: Mandatory panel failed to send -> record failed attempt or clear forceOptions. */
        switch (this.ClassifyPanelSendOutcome(sent, voluntary))
        {
            case 0:
            {
                player.expectedEndGen = sentGen;
                player.panelHasOptions = hasOptions;

                /* Encode hasOptions and voluntary into a 2-bit integer so post-send panel
                 * mode flags dispatch via a single jump table:
                 *   bit 1 (2..3): hasOptions is true -> mandatory panel with Agree/Disagree options
                 *   bit 0 (1):    hasOptions is false and voluntary is true -> voluntary Close-only panel
                 *   0:            hasOptions is false and voluntary is false -> mandatory Close-only panel */
                int modeBits = (view_as<int>(hasOptions) << 1) | view_as<int>(voluntary);
                switch (modeBits)
                {
                    case 2, 3:
                    {
                        player.mandatoryActive = true;
                    }
                    case 1:
                    {
                        player.voluntaryActive = true;
                        player.forceOptions = false;
                    }
                    default:
                    {
                        player.mandatoryActive = true;
                        player.forceOptions = false;
                    }
                }
            }
            case 1:
            {
                player.voluntaryActive = prevVoluntaryActive;
                player.forceOptions = false;
            }
            default:
            {
                player.voluntaryActive = prevVoluntaryActive;
                if (!state.intermissionCalled)
                {
                    bool kickOnFail = state.displayFailureKick && (state.showMenuOptions || player.forceOptions);
                    player.HandleDisplayAttemptFailed(state.displayAttempts, kickOnFail, player.retryTimer == null);
                }
                else
                {
                    player.forceOptions = false;
                }
            }
        }
    }
}

/**
 * @brief Stateless helper encapsulating localized rules agreement and disagreement chat notices.
 */
enum struct ChatNotifier
{
    int dummy; /**< Required placeholder field for SourcePawn 1.12 enum struct compliance. */

    /**
     * @brief Broadcasts a translated rules-disagreement notice to eligible connected players.
     *
     * Isolated from MenuHandler_RulesPanel() so common Agree/Cancel callbacks do not
     * zero-initialize 378 bytes of broadcast formatting buffers on the Pawn VM stack.
     *
     * @param[in]     targetClient  Client index of the player who selected Disagree.
     * @param[in,out] targetPlayer  Player state struct for the player who selected Disagree.
     * @param[in]     state         Global PluginState configuration struct.
     * @param[in,out] cache         Cached translation phrase metadata and language buffers.
     * @param[in]     sanitizer     UTF-8 and client/panel text sanitizer helper.
     * @return                      None.
     */
    void Broadcast(int targetClient, Player targetPlayer, PluginState state, TranslationCache cache, TextSanitizer sanitizer)
    {
        /* Skip formatting and SayText2 usermessages when "Player disagreed public"
         * is absent from loaded translation files. */
        if (!cache.disagreePublicPhraseExists || !IsClientInGame(targetClient))
        {
            return;
        }

        int requiredFlags = state.disagreeFlags;
        char safeClientName[MAX_NAME_LENGTH];
        bool nameReady = false;

        /* Cache formatted messages per language ID so FormatEx() and
         * TrimIncompleteUtf8() execute once per distinct active language
         * using a global generation-stamped buffer to avoid 8 KB VM stack zero-fills. */
        int langCount = cache.cachedLangLimit;
        int broadcastGen = cache.NextBroadcastGen();

        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i))
            {
                /* When sm_showrules_disagreeflag is configured, restrict disagree
                 * notices to clients holding the required flag(s) or command override. */
                if (requiredFlags != 0 && !CheckCommandAccess(i, "sm_showrules_disagree_notify", requiredFlags, true))
                {
                    continue;
                }

                int langId = GetClientLanguage(i);
                /* Dispatch per-language formatting path:
                 *   case 1: Language ID fits inside the generation-stamped cache array.
                 *   default: High/uncached language ID -> format via cold fallback helper. */
                switch (view_as<int>(langId >= 0 && langId < langCount))
                {
                    case 1:
                    {
                        if (cache.langCache[langId].gen != broadcastGen)
                        {
                            sanitizer.FormatSafeClientName(targetClient, targetPlayer, safeClientName, sizeof(safeClientName), nameReady);
                            /* Format the localized phrase alone first so admins who set
                             * "Player disagreed public" to "" do not broadcast blank "[SM] <name> " chat packets. */
                            char phraseBuf[192];
                            int phraseLen = FormatEx(phraseBuf, sizeof(phraseBuf), "%T", "Player disagreed public", i);
                            /* Dispatch per-language cache population by translated phrase availability:
                             *   case 1: Non-empty localized phrase resolved -> format, sanitize, and cache message.
                             *   default: Empty phrase -> store empty string so blank "[SM] <name> " notices are skipped. */
                            switch (view_as<int>(phraseLen > 0 && phraseBuf[0] != '\0'))
                            {
                                case 1:
                                {
                                    int msgLen = FormatEx(
                                        cache.langCache[langId].msg,
                                        sizeof(CachedLangMsg::msg),
                                        "[SM] %s %s",
                                        safeClientName,
                                        phraseBuf
                                    );
                                    msgLen = sanitizer.TrimIncompleteUtf8(cache.langCache[langId].msg, 0, msgLen);
                                    sanitizer.SanitizePanelText(cache.langCache[langId].msg, msgLen);
                                }
                                default:
                                {
                                    cache.langCache[langId].msg[0] = '\0';
                                }
                            }
                            cache.langCache[langId].gen = broadcastGen;
                        }
                        if (cache.langCache[langId].msg[0] != '\0')
                        {
                            PrintToChat(i, "%s", cache.langCache[langId].msg);
                        }
                    }
                    default:
                    {
                        /* Cold-path helper keeps 250-byte fallback buffer off the main stack frame. */
                        sanitizer.FormatSafeClientName(targetClient, targetPlayer, safeClientName, sizeof(safeClientName), nameReady);
                        this.SendFallbackChat(i, safeClientName, sanitizer);
                    }
                }
            }
        }
    }

    /**
     * @brief Formats and sends the recipient-localized disagree announcement for high language IDs.
     *
     * @param[in] recipient       Recipient client index.
     * @param[in] safeClientName  Pre-sanitized display name of the disagreeing player.
     * @param[in] sanitizer       UTF-8 and panel text sanitizer helper.
     * @return                    None.
     */
    void SendFallbackChat(int recipient, const char[] safeClientName, TextSanitizer sanitizer)
    {
        char phraseBuf[192];
        int phraseLen = FormatEx(phraseBuf, sizeof(phraseBuf), "%T", "Player disagreed public", recipient);
        if (phraseLen <= 0 || phraseBuf[0] == '\0')
        {
            return;
        }

        /* Keep fallback message within 240 bytes so SayText2 usermessage framing never truncates UTF-8 output. */
        char fallbackChatMsg[240];
        int msgLen = FormatEx(fallbackChatMsg, sizeof(fallbackChatMsg), "[SM] %s %s", safeClientName, phraseBuf);
        msgLen = sanitizer.TrimIncompleteUtf8(fallbackChatMsg, 0, msgLen);
        sanitizer.SanitizePanelText(fallbackChatMsg, msgLen);
        PrintToChat(recipient, "%s", fallbackChatMsg);
    }

    /**
     * @brief Sends a localized confirmation message to a client who agreed to the rules.
     *
     * Isolated from MenuHandler_RulesPanel() so Close-only panel dismissals and
     * servers without the optional "Player agrees to rules" phrase avoid
     * zero-initializing a 250-byte buffer on the Pawn VM stack.
     *
     * @param[in] client     Client index of the player who selected Agree.
     * @param[in] cache      Cached translation phrase metadata.
     * @param[in] sanitizer  UTF-8 and panel text sanitizer helper.
     * @return               None.
     */
    void SendAgreeConfirmation(int client, TranslationCache cache, TextSanitizer sanitizer)
    {
        if (!cache.agreePhraseExists || !IsClientInGame(client))
        {
            return;
        }

        /* Format "[SM] %T" directly into a single 240-byte buffer (within SayText2's
         * 255-byte usermessage payload limit) so the Pawn VM avoids zero-initializing
         * a second 240-byte stack buffer and running UTF-8/control sanitization twice. */
        char agreeMsg[240];
        int msgLen = FormatEx(agreeMsg, sizeof(agreeMsg), "[SM] %T", "Player agrees to rules", client);
        if (msgLen <= 5 || agreeMsg[5] == '\0')
        {
            return;
        }

        msgLen = sanitizer.TrimIncompleteUtf8(agreeMsg, 0, msgLen);
        sanitizer.SanitizePanelText(agreeMsg, msgLen);
        PrintToChat(client, "%s", agreeMsg);
    }
}

/**
 * @brief Stateless controller encapsulating join-time rules eligibility evaluation.
 */
enum struct RulesController
{
    int dummy; /**< Required placeholder field for SourcePawn 1.12 enum struct compliance. */

    /**
     * @brief Classifies a client's stored rules agreement timestamp against expiration rules.
     *
     * Replaces the nested ternary expression in EvaluateJoinRules() with explicit
     * sequential checks.
     *
     * @param[in] agreedTimestamp  Stored Unix timestamp of last agreement (> 0).
     * @param[in] expiration       Configured expiration window in seconds (<= 0 = never expires).
     * @param[in] now              Current Unix timestamp (only evaluated when expiration > 0).
     * @return                     0 if never expires, 1 if clock-skewed future timestamp,
     *                             2 if valid and unexpired, or 3 if expired.
     */
    int ClassifyAgreementStatus(int agreedTimestamp, int expiration, int now)
    {
        /* Encode expiration-disabled (expiration <= 0), clock-skewed future timestamp
         * (agreedTimestamp > now), and unexpired window ((now - agreedTimestamp) < expiration)
         * into a 3-bit integer so agreement status dispatches via a single switch table:
         *   bit 2 (4..7): expiration disabled -> return 0 (never expires)
         *   bit 1 (2..3): timestamp ahead of server clock -> return 1 (clock skew)
         *   bit 0 (1):    within expiration window -> return 2 (valid)
         *   0:            window elapsed -> return 3 (expired) */
        int stateBits = (view_as<int>(expiration <= 0) << 2) |
                        (view_as<int>(agreedTimestamp > now) << 1) |
                        view_as<int>((now - agreedTimestamp) < expiration);
        switch (stateBits)
        {
            case 4, 5, 6, 7:
            {
                return 0;
            }
            case 2, 3:
            {
                return 1;
            }
            case 1:
            {
                return 2;
            }
        }
        return 3;
    }

    /**
     * @brief Evaluates join-time rules prompt eligibility for a client.
     *
     * Runs once both admin checks and ClientPrefs cookies are ready for a
     * newly connected or late-loaded client.
     *
     * @param[in]     client       Client index.
     * @param[in,out] player       Target client Player state struct.
     * @param[in]     state        Global PluginState configuration struct.
     * @param[in]     currentTime  Optional pre-fetched Unix timestamp (0 to query GetTime() on demand).
     * @return                     None.
     */
    void EvaluateJoinRules(int client, Player player, PluginState state, int currentTime = 0)
    {
        /* All callers already guarantee IsClientConnected(client) / IsClientInGame(client). */
        if (state.lateLoaded ||
            player.joinRulesEvaluated ||
            !state.enabled ||
            !state.showOnJoin ||
            state.intermissionCalled ||
            IsFakeClient(client))
        {
            return;
        }

        /* Mark join evaluation complete so duplicate triggers do not reset active retry timers */
        player.joinRulesEvaluated = true;

        /* Check whether the player holds a valid, unexpired rules agreement timestamp
         * before calling CheckCommandAccess(): pure Pawn integer comparisons exempt
         * previously agreed players on map transitions without crossing the C++ native
         * boundary for admin flag lookups. */
        int agreedTimestamp = player.agreedTimestamp;
        if (agreedTimestamp > 0)
        {
            /* Encode expiration-disabled (state.expiration <= 0) and caller-supplied
             * timestamp availability (currentTime > 0) into a 2-bit integer so timestamp
             * resolution dispatches via a single switch without nested ternaries:
             *   bit 1 (2..3): expiration disabled -> keep now = 0 without calling GetTime()
             *   bit 0 (1):    expiration active and caller provided currentTime -> reuse currentTime
             *   0:            expiration active and no currentTime supplied -> query GetTime() */
            int now = 0;
            int timeSourceBits = (view_as<int>(state.expiration <= 0) << 1) |
                                 view_as<int>(currentTime > 0);
            switch (timeSourceBits)
            {
                case 2, 3:
                {
                    now = 0;
                }
                case 1:
                {
                    now = currentTime;
                }
                default:
                {
                    now = GetTime();
                }
            }

            /* Dispatch stored agreement timestamp validity:
             *   0: Expiration disabled (0 = never expires) -> exempt player without GetTime().
             *   1: Future/clock-skewed timestamp -> clear in memory and cookie storage.
             *   2: Valid unexpired agreement -> exempt player from join prompt.
             *   default: Expired agreement -> proceed to admin bypass / prompt queuing. */
            switch (this.ClassifyAgreementStatus(agreedTimestamp, state.expiration, now))
            {
                case 0:
                {
                    return;
                }
                case 1:
                {
                    player.agreedTimestamp = 0;
                    if (state.cookie != null && player.cookiesCached)
                    {
                        state.cookie.SetInt(client, 0);
                    }
                }
                case 2:
                {
                    return;
                }
                default:
                {
                    /* Agreement has expired; continue evaluating join rules below. */
                }
            }
        }

        /* Respect sm_showrules_showtoadmins (0 = exempt admins/players with sm_showrules_bypass)
         * after cookie timestamp checks so previously agreed players exit in pure Pawn without
         * crossing the C++ native boundary for admin flag lookups. */
        if (!state.showToAdmins && CheckCommandAccess(client, "sm_showrules_bypass", ADMFLAG_GENERIC, true))
        {
            return;
        }

        /* Queue the repeating display timer to present the rules panel once an unobstructed menu slot is ready */
        player.StartRetryTimer();
    }

    /**
     * @brief Initializes client slot indices across all MAXPLAYERS entries.
     *
     * @param[in,out] players  Global per-slot Player state array.
     * @return                 None.
     */
    void InitPlayerSlots(Player[] players)
    {
        for (int i = 1; i <= MAXPLAYERS; i++)
        {
            players[i].index = i;
        }
    }

    /**
     * @brief Clears map-scoped panel and timer state across all MAXPLAYERS slots.
     *
     * @param[in,out] players  Global per-slot Player state array.
     * @return                 None.
     */
    void ResetAllMapStates(Player[] players)
    {
        for (int i = 1; i <= MAXPLAYERS; i++)
        {
            players[i].ResetMapState();
        }
    }

    /**
     * @brief Coordinates translation cache refresh, global state reset, and per-slot cleanup on map start.
     *
     * @param[in,out] players   Global per-slot Player state array.
     * @param[in,out] state     Global PluginState configuration struct.
     * @param[in,out] cache     Global TranslationCache metadata struct.
     * @param[in]     callback  Late-load fallback timer callback.
     * @return                  None.
     */
    void OnMapStart(Player[] players, PluginState state, TranslationCache cache, Timer callback)
    {
        /* Re-sync cached phrase flags in case sm_reload_translations ran since last map. */
        cache.Refresh();
        state.OnMapStart(callback);
        this.ResetAllMapStates(players);
    }

    /**
     * @brief Coordinates global state reset and per-slot map cleanup when a map ends.
     *
     * @param[in,out] players  Global per-slot Player state array.
     * @param[in,out] state    Global PluginState configuration struct.
     * @return                 None.
     */
    void OnMapEnd(Player[] players, PluginState state)
    {
        state.OnMapEnd();
        this.ResetAllMapStates(players);
    }

    /**
     * @brief Closes all active timers and resets every slot across MAXPLAYERS.
     *
     * @param[in,out] players  Global per-slot Player state array.
     * @return                 None.
     */
    void ResetAllPlayers(Player[] players)
    {
        for (int i = 1; i <= MAXPLAYERS; i++)
        {
            players[i].Reset();
        }
    }

    /**
     * @brief Initializes per-slot session state when a client connects.
     *
     * @param[in]     client  Client index (1..MAXPLAYERS).
     * @param[in,out] player  Target client Player state struct.
     * @return                None.
     */
    void OnClientConnected(int client, Player player)
    {
        /* Wipe any residual state from a previous occupant; Reset() preserves this.index. */
        player.Reset();

        /* Skip GetClientUserId() native calls for bots/Replay/SourceTV slots ignored by this plugin. */
        if (!IsFakeClient(client))
        {
            player.EnsureUserId();
        }
    }

    /**
     * @brief Resolves a player_changename UserID and invalidates that slot's cached display name.
     *
     * @param[in]     userid   Client UserID from the player_changename event.
     * @param[in,out] players  Global per-slot Player state array.
     * @return                 None.
     */
    void OnPlayerChangeName(int userid, Player[] players)
    {
        int client = GetClientOfUserId(userid);
        if (client > 0 && client <= MaxClients)
        {
            players[client].InvalidateSafeName();
        }
    }

    /**
     * @brief Processes cookie readiness for a client and evaluates join rules if admin checks completed.
     *
     * @param[in]     client  Client index (1..MAXPLAYERS).
     * @param[in,out] player  Target client Player state struct.
     * @param[in]     state   Global PluginState configuration struct.
     * @return                None.
     */
    void OnClientCookiesReady(int client, Player player, PluginState state)
    {
        player.LoadCookieTimestamp(state.cookie, state.expiration);

        /* Trigger join-rules evaluation if admin verification already completed. */
        if (player.adminChecked)
        {
            this.EvaluateJoinRules(client, player, state);
        }
    }

    /**
     * @brief Marks admin verification complete and evaluates join rules once cookies are ready.
     *
     * @param[in]     client  Client index (1..MAXPLAYERS).
     * @param[in,out] player  Target client Player state struct.
     * @param[in]     state   Global PluginState configuration struct.
     * @return                None.
     */
    void OnClientAdminChecked(int client, Player player, PluginState state)
    {
        player.EnsureUserId();
        player.adminChecked = true;

        /* Dispatch join-rules evaluation by ClientPrefs cookie cache readiness:
         *   case 0: Cookies not yet cached -> fall back immediately if registration failed or cache just completed.
         *   default: Cookies already cached -> evaluate join-time rules immediately. */
        switch (view_as<int>(player.cookiesCached))
        {
            case 0:
            {
                /* Fall back immediately when cookie registration failed so join rules still enforce in-memory. */
                if (state.cookie == null || AreClientCookiesCached(client))
                {
                    this.OnClientCookiesReady(client, player, state);
                }
            }
            default:
            {
                this.EvaluateJoinRules(client, player, state);
            }
        }
    }

    /**
     * @brief Clears the late-load gate and evaluates all already-connected human clients.
     *
     * Encapsulated inside RulesController so late-load and map-start client sweeps
     * share the same controller scope as EvaluateJoinRules().
     *
     * @param[in,out] players  Global per-slot Player state array.
     * @param[in,out] state    Global PluginState configuration struct.
     * @return                 None.
     */
    void FinalizeLateLoad(Player[] players, PluginState state)
    {
        /* Close any pending fallback timer if OnConfigsExecuted() ran first. */
        delete state.lateLoadTimer;

        /* Lift the late-load gate so normal connection callbacks and loops can evaluate clients */
        state.lateLoaded = false;

        for (int i = 1; i <= MaxClients; i++)
        {
            /* Ignore empty slots and non-human clients (bots, Replay, SourceTV) */
            if (!IsClientConnected(i) || IsFakeClient(i))
            {
                continue;
            }

            /* Cache the client's UserID if not yet populated during connection */
            players[i].EnsureUserId();

            /* Dispatch ClientPrefs cookie readiness by cached state to mirror OnClientAdminChecked():
             *   case 0: Cookies not yet cached -> fall back immediately if registration failed or cache just completed.
             *   default: Cookies already cached -> proceed directly to admin verification dispatch below. */
            switch (view_as<int>(players[i].cookiesCached))
            {
                case 0:
                {
                    /* Fall back immediately when cookie registration failed so late-loaded clients are still evaluated. */
                    if (state.cookie == null || AreClientCookiesCached(i))
                    {
                        this.OnClientCookiesReady(i, players[i], state);
                    }
                }
                default:
                {
                }
            }

            /* Dispatch late-load join evaluation by admin verification state
             * rather than repeating adminChecked checks across if/else if branches. */
            switch (view_as<int>(players[i].adminChecked))
            {
                case 0:
                {
                    /* Only synthesize admin check on late-load if the client is
                     * already fully in-game and authorized, ensuring SourceMod's admin cache
                     * pass has completed rather than firing prematurely during connection. */
                    if (IsClientInGame(i) && IsClientAuthorized(i))
                    {
                        this.OnClientAdminChecked(i, players[i], state);
                    }
                }
                default:
                {
                    /* Encode cookiesCached and !joinRulesEvaluated into a 2-bit state
                     * so late-load eligibility dispatches via switch without nesting if:
                     *   3 (11b): cookiesCached and !joinRulesEvaluated -> evaluate join rules.
                     *   default: cookies still pending or join rules already evaluated -> skip. */
                    int evalBits = (view_as<int>(players[i].cookiesCached) << 1) |
                                   view_as<int>(!players[i].joinRulesEvaluated);
                    switch (evalBits)
                    {
                        case 3:
                        {
                            this.EvaluateJoinRules(i, players[i], state);
                        }
                        default:
                        {
                        }
                    }
                }
            }
        }
    }

    /**
     * @brief Validates and executes the one-shot late-load fallback timer callback.
     *
     * @param[in]     timer    One-shot timer handle.
     * @param[in,out] players  Global per-slot Player state array.
     * @param[in,out] state    Global PluginState configuration struct.
     * @return                 Plugin_Stop.
     */
    Action OnLateLoadTimer(Handle timer, Player[] players, PluginState state)
    {
        if (state.lateLoadTimer != timer)
        {
            return Plugin_Stop;
        }

        state.lateLoadTimer = null;
        if (state.lateLoaded)
        {
            this.FinalizeLateLoad(players, state);
        }

        return Plugin_Stop;
    }

    /**
     * @brief Classifies obstructed or unassigned menu retry tick behavior.
     *
     * @param[in] fastRetry   True if timer is running at a sub-second fast-reprompt interval.
     * @param[in] clientTeam  Client's current team index (0 = unassigned).
     * @return                0 for fast-retry on team 0, 1 for fast-retry on active team,
     *                        or 2 for standard 3.0s polling tick.
     */
    int ClassifyObstructedRetryTick(bool fastRetry, int clientTeam)
    {
        /* Encode !fastRetry and (clientTeam == 0) into a 2-bit integer for switch dispatch:
         *   bit 1 (2..3): !fastRetry -> return 2 (standard 3.0s polling tick)
         *   bit 0 (1):    fastRetry is true and clientTeam == 0 -> return 0 (fast-retry on team 0)
         *   0:            fastRetry is true and clientTeam != 0 -> return 1 (fast-retry on active team) */
        int stateBits = (view_as<int>(!fastRetry) << 1) | view_as<int>(clientTeam == 0);
        switch (stateBits)
        {
            case 2, 3:
            {
                return 2;
            }
            case 1:
            {
                return 0;
            }
            default:
            {
                return 1;
            }
        }
    }

    /**
     * @brief Advances one polling tick of a client's repeating menu-display retry timer.
     *
     * Checks whether the client has selected a team with an unobstructed menu slot
     * (or our own voluntary `!rules` panel), dispatches the mandatory panel when
     * ready, or records a failed display attempt and manages fast-retry backoff.
     *
     * @param[in]     timer      Active repeating timer handle passed from Timer_CheckForMenu.
     * @param[in]     client     Validated in-game client index.
     * @param[in,out] player     Target client Player state struct.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in]     renderer   Stateless bounded panel renderer helper.
     * @param[in]     cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and panel text sanitizer helper.
     * @return                   Plugin_Continue to keep polling, or Plugin_Stop when finished.
     */
    Action ProcessMenuRetryTick(Handle timer, int client, Player player, PluginState state, RulesPanelRenderer renderer, TranslationCache cache, TextSanitizer sanitizer)
    {
        if (!state.enabled || state.intermissionCalled)
        {
            player.ClearRetryTimerRef();
            player.forceOptions = false;
            return Plugin_Stop;
        }

        int clientTeam = GetClientTeam(client);
        MenuSource currentMenu = MenuSource_None;
        /* Dispatch active menu lookup by client team assignment:
         *   case 0: Unassigned team -> skip GetClientMenu() native call and treat as None.
         *   default: Assigned team (Spectator or playing team) -> query active MenuSource. */
        switch (clientTeam)
        {
            case 0:
            {
                currentMenu = MenuSource_None;
            }
            default:
            {
                currentMenu = GetClientMenu(client);
            }
        }
        if (clientTeam != 0 &&
            (currentMenu == MenuSource_None || (currentMenu == MenuSource_Normal && player.voluntaryActive)))
        {
            player.deferredGraceTick = false;
            renderer.SendToClient(client, player, state, cache, sanitizer, false, true);

            /* Dispatch post-send timer lifecycle based on whether the mandatory panel opened:
             *   case 1: Panel is now active -> clear timer reference and stop polling.
             *   default: Send failed or re-armed -> keep polling only if this timer is still active. */
            switch (view_as<int>(player.mandatoryActive))
            {
                case 1:
                {
                    player.ClearRetryTimerRef();
                    return Plugin_Stop;
                }
                default:
                {
                    return (player.retryTimer == timer) ? Plugin_Continue : Plugin_Stop;
                }
            }
        }

        /* Consume the one-time grace tick for deferred admin prompts without incrementing displayCount. */
        if (player.deferredGraceTick)
        {
            player.deferredGraceTick = false;
            return Plugin_Continue;
        }

        /* Dispatch obstructed/unassigned retry tick handling into three mutually exclusive states:
         *   0: Fast-reprompt timer while player is on team 0 -> back off to 3.0s without counting an attempt.
         *   1: Fast-reprompt timer while obstructed on a valid team -> record failed attempt and back off to 3.0s.
         *   default: Standard 3.0s retry timer -> record failed attempt and continue polling if still armed. */
        switch (this.ClassifyObstructedRetryTick(player.fastRetry, clientTeam))
        {
            case 0:
            {
                player.StartRetryTimer(false, 3.0);
                return Plugin_Stop;
            }
            case 1:
            {
                bool kickOnFail = state.displayFailureKick && (state.showMenuOptions || player.forceOptions);
                player.HandleDisplayAttemptFailed(state.displayAttempts, kickOnFail, false);
                /* Dispatch fast-retry backoff by whether this timer handle is still active:
                 *   case 1: Timer still armed -> back off interval to 3.0s and stop old timer.
                 *   default: Attempt limit reached and timer cleared -> stop immediately. */
                switch (view_as<int>(player.retryTimer == timer))
                {
                    case 1:
                    {
                        player.StartRetryTimer(false, 3.0);
                    }
                    default:
                    {
                        /* Retry timer was already cleared upon reaching displayAttempts. */
                    }
                }
                return Plugin_Stop;
            }
            default:
            {
                bool kickOnFail = state.displayFailureKick && (state.showMenuOptions || player.forceOptions);
                player.HandleDisplayAttemptFailed(state.displayAttempts, kickOnFail, false);
                return (player.retryTimer == timer) ? Plugin_Continue : Plugin_Stop;
            }
        }
    }

    /**
     * @brief Validates a repeating retry timer callback before advancing its polling tick.
     *
     * @param[in]     timer      Active repeating timer handle.
     * @param[in]     userid     Target client UserID.
     * @param[in,out] players    Global per-slot Player state array.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in]     renderer   Stateless bounded panel renderer helper.
     * @param[in]     cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and panel text sanitizer helper.
     * @return                   Plugin_Continue to keep polling, or Plugin_Stop when finished.
     */
    Action OnMenuRetryTimer(Handle timer, int userid, Player[] players, PluginState state, RulesPanelRenderer renderer, TranslationCache cache, TextSanitizer sanitizer)
    {
        int client = GetClientOfUserId(userid);
        if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsClientInKickQueue(client))
        {
            return Plugin_Stop;
        }

        if (players[client].retryTimer != timer)
        {
            return Plugin_Stop;
        }

        return this.ProcessMenuRetryTick(timer, client, players[client], state, renderer, cache, sanitizer);
    }

    /**
     * @brief Validates and dispatches a delayed kick timer callback.
     *
     * @param[in]     timer      One-shot kick timer handle.
     * @param[in]     userid     Target client UserID.
     * @param[in,out] players    Global per-slot Player state array.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in]     cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and client/panel text sanitizer helper.
     * @return                   Plugin_Stop.
     */
    Action OnKickTimer(Handle timer, int userid, Player[] players, PluginState state, TranslationCache cache, TextSanitizer sanitizer)
    {
        int client = GetClientOfUserId(userid);
        if (client <= 0 || client > MaxClients || players[client].kickTimer != timer)
        {
            return Plugin_Stop;
        }

        players[client].ExecutePendingKick(userid, state, cache, sanitizer);
        return Plugin_Stop;
    }
}

/**
 * @brief Stateless handler encapsulating admin commands, chat commands, and panel callbacks.
 */
enum struct RulesCommandHandler
{
    int dummy; /**< Required placeholder field for SourcePawn 1.12 enum struct compliance. */

    /**
     * @brief Processes `say` and `say_team` listeners for voluntary `!rules` / `/rules` requests.
     *
     * @param[in]     client     Client index sending the chat message.
     * @param[in]     argc       Number of command arguments.
     * @param[in,out] players    Global per-slot Player state array.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in]     renderer   Stateless bounded panel renderer helper.
     * @param[in]     cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and client/panel text sanitizer helper.
     * @return                   Plugin_Handled to suppress slash commands, Plugin_Continue otherwise.
     */
    Action HandleChatCommand(int client, int argc, Player[] players, PluginState state, RulesPanelRenderer renderer, TranslationCache cache, TextSanitizer sanitizer)
    {
        if (!state.enabled || argc < 1 || client <= 0 || client > MaxClients)
        {
            return Plugin_Continue;
        }

        char text[192];
        int len = GetCmdArgString(text, sizeof(text));
        if (len < 6 || len >= sizeof(text) - 1)
        {
            return Plugin_Continue;
        }

        bool isSlash = false;
        if (!sanitizer.TryParseRulesCommand(text, len, isSlash))
        {
            return Plugin_Continue;
        }

        if (!IsClientInGame(client) || IsFakeClient(client))
        {
            return Plugin_Continue;
        }

        bool slotBlocked = (state.intermissionCalled ||
            players[client].mandatoryActive ||
            players[client].voluntaryActive ||
            players[client].retryTimer != null ||
            players[client].kickPending ||
            GetClientTeam(client) == 0 ||
            GetClientMenu(client) != MenuSource_None);

        /* Encode slotBlocked and isSlash into a 2-bit integer so voluntary panel
         * launch and slash-command chat suppression dispatch via a single switch table:
         *   bit 1 (2..3): slotBlocked is true -> skip panel, suppress '/' (3) or pass '!' (2)
         *   bit 0 (1):    slotBlocked is false and isSlash is true -> open panel & suppress chat
         *   0:            slotBlocked is false and isSlash is false -> open panel & allow chat */
        int chatBits = (view_as<int>(slotBlocked) << 1) | view_as<int>(isSlash);
        switch (chatBits)
        {
            case 3:
            {
                return Plugin_Handled;
            }
            case 2:
            {
                return Plugin_Continue;
            }
            case 1:
            {
                renderer.SendToClient(client, players[client], state, cache, sanitizer, true, true);
                return Plugin_Handled;
            }
        }

        renderer.SendToClient(client, players[client], state, cache, sanitizer, true, true);
        return Plugin_Continue;
    }

    /**
     * @brief Classifies a MenuAction_Select slot choice on an active mandatory rules panel.
     *
     * @param[in] slot                Selected item slot position.
     * @param[in] hadOptions          True if Agree/Disagree options were rendered.
     * @param[in] intermissionCalled  True if map/round intermission is currently active.
     * @return                        0 for Agree/Close, 1 for Disagree, 2 for unexpected slot
     *                                outside intermission, or 3 for unexpected slot during intermission.
     */
    int ClassifyPanelSelection(int slot, bool hadOptions, bool intermissionCalled)
    {
        /* Dispatch menu slot selection into discrete outcome codes via switch:
         *   case 4: Agree / Close button -> return 0
         *   case 5: Disagree button (when Agree/Disagree options were shown) -> return 1
         *   default: Any unexpected slot -> return 3 during intermission, or 2 otherwise */
        switch (slot)
        {
            case 4:
            {
                return 0;
            }
            case 5:
            {
                switch (view_as<int>(hadOptions))
                {
                    case 1:
                    {
                        return 1;
                    }
                }
            }
        }
        switch (view_as<int>(intermissionCalled))
        {
            case 1:
            {
                return 3;
            }
        }
        return 2;
    }

    /**
     * @brief Handles `MenuAction_Select` choices on an active mandatory rules panel.
     *
     * @param[in]     client      Client index (1..MaxClients).
     * @param[in]     slot        Selected item slot position.
     * @param[in]     hadOptions  True if Agree/Disagree options were rendered.
     * @param[in,out] player      Target client Player state struct.
     * @param[in]     state       Global PluginState configuration struct.
     * @param[in,out] cache       Cached translation phrase metadata.
     * @param[in]     sanitizer   UTF-8 and client/panel text sanitizer helper.
     * @param[in]     notifier    Stateless localized chat notification helper.
     * @return                    None.
     */
    void HandlePanelSelection(int client, int slot, bool hadOptions, Player player, PluginState state, TranslationCache cache, TextSanitizer sanitizer, ChatNotifier notifier)
    {
        /* Dispatch panel item selection into four mutually exclusive outcomes:
         *   0: Slot 4 (Agree / Close) -> record agreement and optionally confirm in chat.
         *   1: Slot 5 with Agree/Disagree options -> broadcast disagreement and queue kick.
         *   2: Unexpected slot outside intermission -> count as failed attempt and fast-reprompt.
         *   default: Unexpected slot during intermission -> clear retry and forced-option state. */
        switch (this.ClassifyPanelSelection(slot, hadOptions, state.intermissionCalled))
        {
            case 0:
            {
                player.RecordAgreement(state.cookie);
                /* Dispatch optional agreement chat confirmation by panel option mode:
                 *   case 1: Panel presented Agree/Disagree choices -> send localized chat confirmation.
                 *   default: Close-only panel -> skip chat confirmation. */
                switch (view_as<int>(hadOptions))
                {
                    case 1:
                    {
                        notifier.SendAgreeConfirmation(client, cache, sanitizer);
                    }
                    default:
                    {
                        /* Close-only panel dismissal does not emit an agreement chat confirmation. */
                    }
                }
            }
            case 1:
            {
                player.StopRetryAndClearForce();
                notifier.Broadcast(client, player, state, cache, sanitizer);
                player.ScheduleKick();
            }
            case 2:
            {
                bool kickOnFail = (hadOptions && state.displayFailureKick);
                player.HandleDisplayAttemptFailed(state.displayAttempts, kickOnFail, true, 0.1);
            }
            default:
            {
                player.StopRetryAndClearForce();
            }
        }
    }

    /**
     * @brief Classifies panel timeout/exit handling when not suppressed by intermission or pending kick.
     *
     * @param[in] suppress    True if intermission is active (or kick is pending on exit).
     * @param[in] hadOptions  True if Agree/Disagree options were rendered.
     * @return                0 if suppressed, 1 if Agree/Disagree options active, or 2 if Close-only.
     */
    int ClassifyPanelDismissal(bool suppress, bool hadOptions)
    {
        /* Encode suppress and hadOptions into a 2-bit integer for switch dispatch:
         *   bit 1 (2..3): suppress is true -> return 0 (suppressed by intermission/pending kick)
         *   bit 0 (1):    suppress is false and hadOptions is true -> return 1 (Agree/Disagree options active)
         *   0:            suppress is false and hadOptions is false -> return 2 (Close-only panel) */
        int stateBits = (view_as<int>(suppress) << 1) | view_as<int>(hadOptions);
        switch (stateBits)
        {
            case 2, 3:
            {
                return 0;
            }
            case 1:
            {
                return 1;
            }
            default:
            {
                return 2;
            }
        }
    }

    /**
     * @brief Handles `MenuAction_Cancel` reasons on an active mandatory rules panel.
     *
     * @param[in]     client      Client index (1..MaxClients).
     * @param[in]     reason      `MenuCancel` reason code.
     * @param[in]     hadOptions  True if Agree/Disagree options were rendered.
     * @param[in,out] player      Target client Player state struct.
     * @param[in]     state       Global PluginState configuration struct.
     * @return                    None.
     */
    void HandlePanelCancel(int client, int reason, bool hadOptions, Player player, PluginState state)
    {
        switch (reason)
        {
            case MenuCancel_Disconnected:
            {
                player.StopRetryAndClearForce();
                player.CancelKick();
            }
            case MenuCancel_Timeout:
            {
                /* Dispatch timeout handling into three mutually exclusive states:
                 *   0: Intermission active -> stop retries and allow re-evaluation next round.
                 *   1: Mandatory Agree/Disagree panel timed out -> queue delayed kick.
                 *   default: Close-only panel timed out -> treat as implicit agreement. */
                switch (this.ClassifyPanelDismissal(state.intermissionCalled, hadOptions))
                {
                    case 0:
                    {
                        player.StopRetryAndClearForce();
                        player.joinRulesEvaluated = false;
                    }
                    case 1:
                    {
                        player.StopRetryAndClearForce();
                        player.ScheduleKick();
                    }
                    default:
                    {
                        player.RecordAgreement(state.cookie);
                    }
                }
            }
            case MenuCancel_Exit:
            {
                /* Dispatch exit handling into three mutually exclusive states:
                 *   0: Intermission active or kick already pending -> stop retry timers and clear forced options.
                 *   1: Mandatory Agree/Disagree panel exited -> count as failed attempt and re-prompt shortly.
                 *   default: Close-only panel exited -> record implicit rules agreement. */
                switch (this.ClassifyPanelDismissal(state.intermissionCalled || player.kickPending, hadOptions))
                {
                    case 0:
                    {
                        player.StopRetryAndClearForce();
                    }
                    case 1:
                    {
                        player.HandleDisplayAttemptFailed(state.displayAttempts, state.displayFailureKick, true, 0.1);
                    }
                    default:
                    {
                        player.RecordAgreement(state.cookie);
                    }
                }
            }
            case MenuCancel_Interrupted, MenuCancel_ExitBack, MenuCancel_NoDisplay:
            {
                /* Dispatch interruption/no-display cancellation into mutually exclusive outcomes:
                 *   case 1: Intermission active, kick already queued, or unforced prompt while showOnJoin is off -> stop retries.
                 *   default: Prompt remains active -> count failed attempt and re-arm retry timer. */
                switch (view_as<int>(state.intermissionCalled || player.kickPending ||
                    (!state.showOnJoin && (!hadOptions || !player.forceOptions))))
                {
                    case 1:
                    {
                        player.StopRetryAndClearForce();
                    }
                    default:
                    {
                        float retryDelay = 3.0;
                        /* Dispatch retry interval selection by cancellation reason:
                         *   MenuCancel_Interrupted: Fast-reprompt (0.5s) when client is in-game on a valid team.
                         *   default (MenuCancel_ExitBack / MenuCancel_NoDisplay): Use standard 3.0s retry delay. */
                        switch (reason)
                        {
                            case MenuCancel_Interrupted:
                            {
                                /* Dispatch fast-reprompt eligibility by in-game and assigned-team state:
                                 *   case 1: Client is in-game on an assigned team -> fast-reprompt in 0.5s.
                                 *   default: Client disconnected or unassigned -> retain 3.0s standard delay. */
                                switch (view_as<int>(IsClientInGame(client) && GetClientTeam(client) != 0))
                                {
                                    case 1:
                                    {
                                        retryDelay = 0.5;
                                    }
                                    default:
                                    {
                                    }
                                }
                            }
                            default:
                            {
                                retryDelay = 3.0;
                            }
                        }
                        bool kickOnFail = (hadOptions && state.displayFailureKick);
                        player.HandleDisplayAttemptFailed(state.displayAttempts, kickOnFail, true, retryDelay);
                    }
                }
            }
        }
    }

    /**
     * @brief Dispatches `MenuAction_Select` and `MenuAction_Cancel` for a rules panel.
     *
     * @param[in]     action     MenuAction type (already filtered to Select/Cancel).
     * @param[in]     client     Validated client index (1..MaxClients).
     * @param[in]     param2     Selected item slot or MenuCancel reason.
     * @param[in,out] player     Target client Player state struct.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in,out] cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and client/panel text sanitizer helper.
     * @param[in]     notifier   Stateless localized chat notification helper.
     * @return                   0.
     */
    int HandlePanelAction(MenuAction action, int client, int param2, Player player, PluginState state, TranslationCache cache, TextSanitizer sanitizer, ChatNotifier notifier)
    {
        /* Encode stale generation (expectedEndGen != activePanelGen) and active mandatory state
         * (mandatoryActive) into a 2-bit integer for switch dispatch:
         *   bit 1 (2..3): stale panel generation -> return 0 without clearing current voluntaryActive.
         *   bit 0 (1):    generation matches and mandatoryActive is true -> clear flags and dispatch action.
         *   0:            generation matches and mandatoryActive is false (voluntary panel) -> clear voluntaryActive and return 0. */
        int panelStateBits = (view_as<int>(player.expectedEndGen != player.activePanelGen) << 1) |
                             view_as<int>(player.mandatoryActive);
        switch (panelStateBits)
        {
            case 1:
            {
                player.voluntaryActive = false;
            }
            case 0:
            {
                player.voluntaryActive = false;
                return 0;
            }
            default:
            {
                return 0;
            }
        }

        bool hadOptions = player.panelHasOptions;
        player.mandatoryActive = false;
        player.panelHasOptions = false;

        switch (action)
        {
            case MenuAction_Select:
            {
                this.HandlePanelSelection(client, param2, hadOptions, player, state, cache, sanitizer, notifier);
            }
            case MenuAction_Cancel:
            {
                this.HandlePanelCancel(client, param2, hadOptions, player, state);
            }
        }
        return 0;
    }

    /**
     * @brief Validates raw MenuHandler_RulesPanel callback arguments before dispatching to a client slot.
     *
     * Filters out non-client lifecycle actions (such as MenuAction_End where param1
     * carries a MenuEnd reason rather than a client index) and guards array bounds.
     *
     * @param[in]     action     MenuAction type.
     * @param[in]     param1     Client index (for Select/Cancel) or MenuEnd reason (for End).
     * @param[in]     param2     Selected item slot or MenuCancel reason.
     * @param[in,out] players    Global per-slot Player state array.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in,out] cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and client/panel text sanitizer helper.
     * @param[in]     notifier   Stateless localized chat notification helper.
     * @return                   0.
     */
    int DispatchPanelCallback(MenuAction action, int param1, int param2, Player[] players, PluginState state, TranslationCache cache, TextSanitizer sanitizer, ChatNotifier notifier)
    {
        /* Consolidate MenuAction filtering into a single switch before indexing players[]:
         * for Panel.Send(), MenuAction_End passes the MenuEnd reason in param1 rather than
         * a client index, so non-client actions must return immediately. */
        switch (action)
        {
            case MenuAction_Select, MenuAction_Cancel:
            {
                /* Valid client-scoped lifecycle actions; proceed to client & generation validation below. */
            }
            default:
            {
                return 0;
            }
        }

        if (param1 <= 0 || param1 > MaxClients || !state.enabled)
        {
            return 0;
        }

        return this.HandlePanelAction(action, param1, param2, players[param1], state, cache, sanitizer, notifier);
    }

    /**
     * @brief Forces a mandatory rules prompt onto a single validated target client.
     *
     * @param[in]     adminClient  Invoking admin client index (0 for console or disconnected admin).
     * @param[in]     target       Target client index.
     * @param[in,out] player       Target client Player state struct.
     * @param[in]     state        Global PluginState configuration struct.
     * @param[in]     renderer     Stateless bounded panel renderer helper.
     * @param[in]     cache        Cached translation phrase metadata.
     * @param[in]     sanitizer    UTF-8 and client/panel text sanitizer helper.
     * @return                     True if prompt was displayed or queued, false if skipped/kicked.
     */
    bool ForceRulesOnTarget(int adminClient, int target, Player player, PluginState state, RulesPanelRenderer renderer, TranslationCache cache, TextSanitizer sanitizer)
    {
        if (!IsClientInGame(target) || IsClientInKickQueue(target))
        {
            return false;
        }

        player.EnsureUserId();
        bool wasPluginPanelOpen = (player.mandatoryActive || player.voluntaryActive);
        int targetTeam = GetClientTeam(target);
        MenuSource currentMenu = MenuSource_None;
        /* Dispatch active menu lookup by target team assignment to avoid calling
         * GetClientMenu() on unassigned (team 0) clients and match ProcessMenuRetryTick(). */
        switch (targetTeam)
        {
            case 0:
            {
                currentMenu = MenuSource_None;
            }
            default:
            {
                currentMenu = GetClientMenu(target);
            }
        }
        bool slotUnobstructed = (targetTeam != 0 && (currentMenu == MenuSource_None || (currentMenu == MenuSource_Normal && wasPluginPanelOpen)));

        player.joinRulesEvaluated = true;
        player.forceOptions = true;

        /* Clear any existing plugin panel state once before branching on slot readiness
         * so neither branch duplicates panel-flag resets or CancelPanelIfOpen() logic. */
        switch (view_as<int>(wasPluginPanelOpen))
        {
            case 1:
            {
                player.mandatoryActive = false;
                player.voluntaryActive = false;
                player.panelHasOptions = false;
                player.activePanelGen++;
                if (targetTeam != 0 && currentMenu == MenuSource_Normal)
                {
                    player.CancelPanelIfOpen(false);
                }
            }
        }

        /* Dispatch admin-forced rules presentation:
         *   case 1: Target has an active team and unobstructed menu slot -> display panel immediately.
         *   default: Target is on team 0 or viewing a competing menu -> queue retry timer with initial grace tick. */
        switch (view_as<int>(slotUnobstructed))
        {
            case 1:
            {
                delete player.retryTimer;
                player.ClearRetryTimerRef();
                player.CancelKick();
                player.deferredGraceTick = false;

                renderer.SendToClient(target, player, state, cache, sanitizer, false, true);
                if (player.kickPending)
                {
                    return false;
                }
            }
            default:
            {
                player.StartRetryTimer();
                player.deferredGraceTick = true;
            }
        }

        char safeTargetName[MAX_NAME_LENGTH];
        char targetAuth[32];
        bool targetNameReady = false;
        sanitizer.FormatSafeClientName(target, player, safeTargetName, sizeof(safeTargetName), targetNameReady);
        player.GetSteam2AuthId(targetAuth, sizeof(targetAuth));

        LogAction(adminClient, target, "forced rules menu on \"%s<%d><%s>\"", safeTargetName, player.userId, targetAuth);
        return true;
    }

    /**
     * @brief Executes the `sm_showrules` admin command against resolved targets.
     *
     * @param[in]     client     Invoking client index (0 for server console).
     * @param[in]     args       Number of command arguments.
     * @param[in,out] players    Global per-slot Player state array.
     * @param[in]     state      Global PluginState configuration struct.
     * @param[in]     renderer   Stateless bounded panel renderer helper.
     * @param[in]     cache      Cached translation phrase metadata.
     * @param[in]     sanitizer  UTF-8 and client/panel text sanitizer helper.
     * @return                   Plugin_Handled.
     */
    Action HandleAdminCommand(int client, int args, Player[] players, PluginState state, RulesPanelRenderer renderer, TranslationCache cache, TextSanitizer sanitizer)
    {
        if (!state.enabled)
        {
            ReplyToCommand(client, "[SM] Menu Based Rules is currently disabled.");
            return Plugin_Handled;
        }

        /* Dispatch argument count validation via switch for consistency with
         * other discrete state checks in RulesCommandHandler. */
        switch (args)
        {
            case 0:
            {
                ReplyToCommand(client, "[SM] Usage: sm_showrules <#userid|name>");
                return Plugin_Handled;
            }
            default:
            {
                /* At least one target argument was supplied; proceed to target resolution. */
            }
        }

        char arg[65];
        GetCmdArg(1, arg, sizeof(arg));

        char targetName[MAX_TARGET_LENGTH];
        int targetList[MAXPLAYERS];
        bool tnIsMl;

        int targetCount = ProcessTargetString(arg, client, targetList, sizeof(targetList), COMMAND_FILTER_CONNECTED | COMMAND_FILTER_NO_BOTS, targetName, sizeof(targetName), tnIsMl);
        /* Encode target resolution failure (targetCount <= 0) and active intermission
         * (state.intermissionCalled) into a 2-bit state for switch dispatch:
         *   bit 1 (2..3): targetCount <= 0 -> report target resolution error via ReplyToTargetError().
         *   bit 0 (1):    valid targets resolved but intermission is active -> reject command.
         *   0:            valid targets resolved outside intermission -> proceed to ForceRulesOnTarget(). */
        int targetStateBits = (view_as<int>(targetCount <= 0) << 1) |
                              view_as<int>(state.intermissionCalled);
        switch (targetStateBits)
        {
            case 2, 3:
            {
                ReplyToTargetError(client, targetCount);
                return Plugin_Handled;
            }
            case 1:
            {
                ReplyToCommand(client, "[SM] Cannot force rules menu during map intermission.");
                return Plugin_Handled;
            }
            default:
            {
            }
        }

        int successCount = 0;
        int adminClient = (client > 0 && IsClientInGame(client)) ? client : 0;
        for (int i = 0; i < targetCount; i++)
        {
            int target = targetList[i];
            if (this.ForceRulesOnTarget(adminClient, target, players[target], state, renderer, cache, sanitizer))
            {
                successCount++;
            }
        }

        if (successCount == 0)
        {
            ReplyToCommand(client, "[SM] No eligible players available to display the rules menu.");
            return Plugin_Handled;
        }

        char resolvedTarget[MAX_TARGET_LENGTH];
        /* Dispatch target label sanitization based on ProcessTargetString's ML flag:
         *   case 1: targetName is a multi-lingual translation phrase -> translate for invoking client first.
         *   default: targetName is a literal player/group name -> sanitize directly. */
        switch (view_as<int>(tnIsMl))
        {
            case 1:
            {
                char rawTarget[MAX_TARGET_LENGTH];
                FormatEx(rawTarget, sizeof(rawTarget), "%T", targetName, client);
                sanitizer.SanitizeClientName(rawTarget, resolvedTarget, sizeof(resolvedTarget));
            }
            default:
            {
                sanitizer.SanitizeClientName(targetName, resolvedTarget, sizeof(resolvedTarget));
            }
        }

        /* Dispatch admin reply formatting by translation phrase availability:
         *   case 1: "Client Command Success" phrase exists -> emit localized %T reply.
         *   default: Phrase missing -> emit built-in English fallback reply. */
        switch (view_as<int>(cache.cmdSuccessPhraseExists))
        {
            case 1:
            {
                ReplyToCommand(client, "[SM] %T %s", "Client Command Success", client, resolvedTarget);
            }
            default:
            {
                ReplyToCommand(client, "[SM] Displayed rules menu to %s.", resolvedTarget);
            }
        }
        return Plugin_Handled;
    }
}

/**
 * @brief Root runtime container aggregating all per-client slots, state, caches, and stateless helpers.
 *
 * Consolidates the plugin's runtime instances into a single struct so every
 * SourceMod forward and callback can delegate through `this` without referencing
 * scattered global variables.
 */
enum struct RulesPluginRuntime
{
    Player players[MAXPLAYERS + 1];     /**< Per-client rules state and retry timer tracking (1..MAXPLAYERS). */
    PluginState state;                  /**< Cached ConVar settings and runtime plugin state. */
    TranslationCache cache;             /**< Cached translation phrase metadata and per-language broadcast buffers. */
    TextSanitizer sanitizer;            /**< Stateless UTF-8 and control-character sanitization helper. */
    RulesPanelRenderer renderer;        /**< Stateless bounded panel rendering helper. */
    ChatNotifier notifier;              /**< Stateless localized chat notification helper. */
    RulesController controller;         /**< Stateless join-time and timer evaluation controller. */
    RulesCommandHandler commandHandler; /**< Stateless command and menu callback handler. */

    /**
     * @brief Initializes ConVars, translation caches, ClientPrefs cookies, and client slots at startup.
     *
     * @param[in] convarCallback    ConVarChanged callback attached to monitored ConVars.
     * @param[in] lateLoadCallback  Fallback one-shot timer callback for late-load evaluation.
     * @return                      None.
     */
    void OnPluginStart(ConVarChanged convarCallback, Timer lateLoadCallback)
    {
        this.state.InitConVars(convarCallback);
        this.cache.Init();
        this.state.RegisterCookies();
        this.controller.InitPlayerSlots(this.players);
        this.state.ArmLateLoad(lateLoadCallback);
    }

    /**
     * @brief Coordinates translation cache refresh, global state reset, and per-slot cleanup on map start.
     *
     * @param[in] lateLoadCallback  Fallback one-shot timer callback for late-load evaluation.
     * @return                      None.
     */
    void OnMapStart(Timer lateLoadCallback)
    {
        this.controller.OnMapStart(this.players, this.state, this.cache, lateLoadCallback);
    }

    /**
     * @brief Coordinates global state reset and per-slot map cleanup when a map ends.
     *
     * @return          None.
     */
    void OnMapEnd()
    {
        this.controller.OnMapEnd(this.players, this.state);
    }

    /**
     * @brief Cleans up active client timers and resets all runtime state on plugin unload.
     *
     * @return          None.
     */
    void OnPluginEnd()
    {
        this.controller.ResetAllPlayers(this.players);
        this.state.Reset();
    }

    /**
     * @brief Lifts the late-load gate and evaluates all already-connected human clients.
     *
     * @return          None.
     */
    void OnConfigsExecuted()
    {
        this.controller.FinalizeLateLoad(this.players, this.state);
    }

    /**
     * @brief Validates and executes the one-shot late-load fallback timer callback.
     *
     * @param[in] timer     One-shot timer handle.
     * @return              Plugin_Stop.
     */
    Action OnLateLoadTimer(Handle timer)
    {
        return this.controller.OnLateLoadTimer(timer, this.players, this.state);
    }

    /**
     * @brief Initializes per-slot session state when a client connects.
     *
     * @param[in] client    Client index (1..MAXPLAYERS).
     * @return              None.
     */
    void OnClientConnected(int client)
    {
        this.controller.OnClientConnected(client, this.players[client]);
    }

    /**
     * @brief Marks admin verification complete and evaluates join rules once cookies are ready.
     *
     * @param[in] client    Client index (1..MAXPLAYERS).
     * @return              None.
     */
    void OnClientPostAdminCheck(int client)
    {
        this.controller.OnClientAdminChecked(client, this.players[client], this.state);
    }

    /**
     * @brief Processes cookie readiness for a client and evaluates join rules if admin checks completed.
     *
     * @param[in] client    Client index (1..MAXPLAYERS).
     * @return              None.
     */
    void OnClientCookiesCached(int client)
    {
        this.controller.OnClientCookiesReady(client, this.players[client], this.state);
    }

    /**
     * @brief Resets all cached state and stops active timers for a disconnecting client slot.
     *
     * @param[in] client    Client index (1..MAXPLAYERS).
     * @return              None.
     */
    void OnClientDisconnect(int client)
    {
        this.players[client].Reset();
    }

    /**
     * @brief Dispatches any monitored ConVar update to its live handler.
     *
     * @param[in] convar    Handle to the ConVar that changed.
     * @param[in] newValue  New value string after the change.
     * @return              None.
     */
    void OnConVarChanged(ConVar convar, const char[] newValue)
    {
        this.state.OnConVarChanged(convar, newValue, this.players, this.controller);
    }

    /**
     * @brief Updates the active map-end / round-end intermission state flag.
     *
     * @param[in] active    True when intermission begins, false when a new round starts.
     * @return              None.
     */
    void SetIntermission(bool active)
    {
        this.state.SetIntermission(active);
    }

    /**
     * @brief Resolves a player_changename UserID and invalidates that slot's cached display name.
     *
     * @param[in] userid    Client UserID from the player_changename event.
     * @return              None.
     */
    void OnPlayerChangeName(int userid)
    {
        this.controller.OnPlayerChangeName(userid, this.players);
    }

    /**
     * @brief Executes the `sm_showrules` admin command against resolved targets.
     *
     * @param[in] client    Invoking client index (0 for server console).
     * @param[in] args      Number of command arguments.
     * @return              Plugin_Handled.
     */
    Action HandleAdminCommand(int client, int args)
    {
        return this.commandHandler.HandleAdminCommand(client, args, this.players, this.state, this.renderer, this.cache, this.sanitizer);
    }

    /**
     * @brief Processes `say` and `say_team` listeners for voluntary `!rules` / `/rules` requests.
     *
     * @param[in] client    Client index sending the chat message.
     * @param[in] argc      Number of command arguments.
     * @return              Plugin_Handled to suppress slash commands, Plugin_Continue otherwise.
     */
    Action HandleChatCommand(int client, int argc)
    {
        return this.commandHandler.HandleChatCommand(client, argc, this.players, this.state, this.renderer, this.cache, this.sanitizer);
    }

    /**
     * @brief Validates and dispatches MenuHandler_RulesPanel callbacks.
     *
     * @param[in] action    MenuAction type.
     * @param[in] param1    Client index (for Select/Cancel) or MenuEnd reason (for End).
     * @param[in] param2    Selected item slot or MenuCancel reason.
     * @return              0.
     */
    int DispatchPanelCallback(MenuAction action, int param1, int param2)
    {
        return this.commandHandler.DispatchPanelCallback(action, param1, param2, this.players, this.state, this.cache, this.sanitizer, this.notifier);
    }

    /**
     * @brief Validates and advances a repeating menu-display retry timer tick.
     *
     * @param[in] timer     Active repeating timer handle.
     * @param[in] userid    Target client UserID.
     * @return              Plugin_Continue to keep polling, or Plugin_Stop when finished.
     */
    Action OnMenuRetryTimer(Handle timer, int userid)
    {
        return this.controller.OnMenuRetryTimer(timer, userid, this.players, this.state, this.renderer, this.cache, this.sanitizer);
    }

    /**
     * @brief Validates and dispatches a delayed kick timer callback.
     *
     * @param[in] timer     One-shot kick timer handle.
     * @param[in] userid    Target client UserID.
     * @return              Plugin_Stop.
     */
    Action OnKickTimer(Handle timer, int userid)
    {
        return this.controller.OnKickTimer(timer, userid, this.players, this.state, this.cache, this.sanitizer);
    }
}

/* ============================================================================
 * Plugin Metadata
 * ============================================================================ */

/**
 * @brief SourceMod plugin registration metadata.
 * @var myinfo Global Plugin struct consumed by SourceMod core on load.
 */
public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHORS,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

/* ============================================================================
 * Globals
 * ============================================================================ */

/**
 * @brief Single root runtime instance encapsulating all plugin state, player slots, and helpers.
 * @var g_Runtime Global RulesPluginRuntime singleton struct.
 */
RulesPluginRuntime g_Runtime;

/* ============================================================================
 * Global Forwards
 * ============================================================================ */

/**
 * @brief Called when the plugin is loaded.
 *
 * Registers ConVars, hooks change events, registers cookies and translations,
 * and initializes late-loaded clients.
 *
 * @return          None.
 */
public void OnPluginStart()
{
    /* Register admin commands and chat command listeners */
    RegAdminCmd("sm_showrules", Command_AdminShowRules, ADMFLAG_KICK, "sm_showrules <#userid|name>");
    AddCommandListener(Command_PlayerShowRules, "say");
    AddCommandListener(Command_PlayerShowRules, "say_team");

    /* Hook TF2 round/game state and generic player name change events */
    HookEventEx("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("teamplay_game_over", Event_GameOver, EventHookMode_PostNoCopy);
    HookEventEx("tf_game_over", Event_GameOver, EventHookMode_PostNoCopy);
    HookEventEx("player_changename", Event_PlayerChangeName, EventHookMode_Post);

    /* Load core and plugin-specific translation phrase files */
    LoadTranslations("common.phrases");
    LoadTranslations("showrules.phrases");
    LoadTranslations("showrulesdata.phrases");

    AutoExecConfig(true, "plugin.sm-menu-based-rules");

    /* Initialize ConVars, translation cache, ClientPrefs cookie, client slots,
     * and late-load fallback timer inside the root runtime struct. */
    g_Runtime.OnPluginStart(OnConVarChanged, Timer_FinalizeLateLoad);
    LogMessage("[INFO] Plugin loaded.");
}

/**
 * @brief Called when the map starts.
 *
 * Ensures intermission tracking state and any stale map-scoped timer references
 * are cleared even if the previous map ended abruptly via console changelevel.
 *
 * @return          None.
 */
public void OnMapStart()
{
    g_Runtime.OnMapStart(Timer_FinalizeLateLoad);
}

/**
 * @brief Called after all configuration files (including AutoExecConfig) have executed.
 *
 * Evaluates already-connected clients on plugin late-load and after every map
 * transition once server and per-map ConVar overrides are active.
 *
 * @note            Lifts the `lateLoaded` evaluation gate so subsequent join-time
 *                  and ConVar-change checks can evaluate connected clients.
 * @return          None.
 */
public void OnConfigsExecuted()
{
    g_Runtime.OnConfigsExecuted();
}

/**
 * @brief Timer fallback to finalize late-load evaluation if OnConfigsExecuted does not fire.
 *
 * @param[in] timer     One-shot timer handle.
 * @return              Plugin_Stop.
 */
public Action Timer_FinalizeLateLoad(Handle timer)
{
    return g_Runtime.OnLateLoadTimer(timer);
}

/**
 * @brief Called when a client connects to the server.
 *
 * Resets any residual slot state and caches the client's UserID for
 * human players to avoid unnecessary native calls on bot connections.
 *
 * @param[in] client    Client index.
 * @return              None.
 * @note                Safely ignores out-of-bounds indices and skips UserID queries for bots.
 */
public void OnClientConnected(int client)
{
    if (client <= 0 || client > MAXPLAYERS)
    {
        return;
    }

    g_Runtime.OnClientConnected(client);
}

/**
 * @brief Called when the map ends.
 *
 * Resets intermission tracking state and clears stale timer references
 * auto-destroyed by TIMER_FLAG_NO_MAPCHANGE.
 *
 * @return          None.
 */
public void OnMapEnd()
{
    g_Runtime.OnMapEnd();
}

/**
 * @brief Called when the plugin is unloaded.
 *
 * Cleans up active client retry timers and resets global plugin state.
 *
 * @return          None.
 */
public void OnPluginEnd()
{
    g_Runtime.OnPluginEnd();
}

/**
 * @brief Called once a client has connected and passed admin checks.
 *
 * Evaluates eligibility and cookie expiration before scheduling rules
 * display.
 *
 * @param[in] client    Client index.
 * @return              None.
 * @note                Safely ignores out-of-bounds indices and non-human clients.
 */
public void OnClientPostAdminCheck(int client)
{
    /* Guard against out-of-bounds client indices before indexing g_Runtime.players. */
    if (client <= 0 || client > MAXPLAYERS || !IsClientConnected(client) || IsFakeClient(client))
    {
        return;
    }

    g_Runtime.OnClientPostAdminCheck(client);
}

/**
 * @brief Called when a client's ClientPrefs cookies have loaded from storage.
 *
 * Falls back cleanly to in-memory session agreement state if cookie
 * registration failed during plugin startup.
 *
 * @param[in] client    Client index.
 * @return              None.
 * @note                Normalizes corrupted/non-numeric cookie strings to `0`.
 */
public void OnClientCookiesCached(int client)
{
    /* Guard against out-of-bounds client indices before indexing g_Runtime.players. */
    if (client <= 0 || client > MAXPLAYERS || !IsClientConnected(client) || IsFakeClient(client))
    {
        return;
    }

    g_Runtime.OnClientCookiesCached(client);
}

/**
 * @brief Called when a client disconnects from the server.
 *
 * Resets all cached state and stops any active retry or kick timer for
 * the slot.
 *
 * @param[in] client    Client index.
 * @return              None.
 * @note                Safely ignores out-of-bounds client indices.
 */
public void OnClientDisconnect(int client)
{
    /* Guard against out-of-bounds client indices before indexing g_Runtime.players. */
    if (client <= 0 || client > MAXPLAYERS)
    {
        return;
    }

    g_Runtime.OnClientDisconnect(client);
}

/* ============================================================================
 * ConVar & Event Callbacks
 * ============================================================================ */

/**
 * @brief Callback invoked whenever one of the monitored ConVars changes.
 *
 * @param[in] convar    Handle to the ConVar that changed.
 * @param[in] oldValue  Previous value string before the change.
 * @param[in] newValue  New value string after the change.
 * @return              None.
 */
public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_Runtime.OnConVarChanged(convar, newValue);
}

/**
 * @brief Event callback invoked when a TF2 round starts.
 *
 * @param[in] event         Handle to the teamplay_round_start event.
 * @param[in] name          Event name string.
 * @param[in] dontBroadcast True if the event was not broadcast to clients.
 * @return                  None.
 */
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_Runtime.SetIntermission(false);
}

/**
 * @brief Event callback invoked when a TF2 round ends.
 *
 * Marks intermission active so active prompts and pending delayed kicks are suppressed.
 *
 * @param[in] event         Handle to the teamplay_game_over / tf_game_over event.
 * @param[in] name          Event name string.
 * @param[in] dontBroadcast True if the event was not broadcast to clients.
 * @return                  None.
 */
public void Event_GameOver(Event event, const char[] name, bool dontBroadcast)
{
    g_Runtime.SetIntermission(true);
}

/**
 * @brief Event callback invoked when a client changes their display name.
 *
 * Invalidates the cached sanitized name for the slot so subsequent log entries
 * or chat broadcasts re-sanitize the updated display name on demand.
 *
 * @param[in] event         Handle to the player_changename event.
 * @param[in] name          Event name string.
 * @param[in] dontBroadcast True if the event was not broadcast to clients.
 * @return                  None.
 */
public void Event_PlayerChangeName(Event event, const char[] name, bool dontBroadcast)
{
    g_Runtime.OnPlayerChangeName(event.GetInt("userid"));
}

/* ============================================================================
 * Commands & Listeners
 * ============================================================================ */

/**
 * @brief Admin command callback for sm_showrules.
 *
 * @param[in] client    Client index executing the command (0 for server console).
 * @param[in] args      Number of command arguments.
 * @return              Plugin_Handled.
 */
public Action Command_AdminShowRules(int client, int args)
{
    return g_Runtime.HandleAdminCommand(client, args);
}

/**
 * @brief Chat command listener for !rules and /rules.
 *
 * Opens the rules panel in voluntary read-only mode unless a mandatory
 * rules prompt or competing menu is active.
 *
 * @param[in] client    Client index sending the chat message.
 * @param[in] command   Command name ("say" or "say_team").
 * @param[in] argc      Number of command arguments.
 * @return              Plugin_Handled to suppress slash commands, Plugin_Continue otherwise.
 */
public Action Command_PlayerShowRules(int client, const char[] command, int argc)
{
    return g_Runtime.HandleChatCommand(client, argc);
}

/* ============================================================================
 * Menu Display & Timers
 * ============================================================================ */

/**
 * @brief Menu callback handling selections and cancellations on the rules panel.
 *
 * @param[in] menu      Menu/Panel handle.
 * @param[in] action    MenuAction type.
 * @param[in] param1    Client index (for MenuAction_Select/Cancel) or MenuEnd reason (for MenuAction_End).
 * @param[in] param2    Selected item position or MenuCancel reason.
 * @return              0.
 * @warning             For `Panel.Send()`, `MenuAction_End` passes a `MenuEnd` reason
 *                      in `param1` rather than a client slot index; this callback must
 *                      return immediately on `MenuAction_End` before indexing `players`.
 */
public int MenuHandler_RulesPanel(Menu menu, MenuAction action, int param1, int param2)
{
    return g_Runtime.DispatchPanelCallback(action, param1, param2);
}

/**
 * @brief Repeating timer callback polling for an unobstructed menu slot.
 *
 * Waits until the client has selected a team (including Spectator) with
 * no competing menus open, then displays the rules panel.
 *
 * @param[in] timer     Repeating timer handle.
 * @param[in] userid    Target client UserID.
 * @return              Plugin_Continue to keep polling, or Plugin_Stop when finished.
 * @note                Created with `TIMER_FLAG_NO_MAPCHANGE`; map transitions
 *                      automatically close the underlying timer handle.
 */
public Action Timer_CheckForMenu(Handle timer, int userid)
{
    return g_Runtime.OnMenuRetryTimer(timer, userid);
}

/**
 * @brief Delayed timer callback kicking a client who declined or timed out.
 *
 * @param[in] timer     One-shot timer handle.
 * @param[in] userid    Target client UserID.
 * @return              Plugin_Stop.
 */
public Action Timer_KickPlayer(Handle timer, int userid)
{
    return g_Runtime.OnKickTimer(timer, userid);
}
