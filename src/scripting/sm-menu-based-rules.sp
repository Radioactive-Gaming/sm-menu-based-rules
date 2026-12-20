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
 * @version     2.4.1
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
#define PLUGIN_VERSION       "2.4.1"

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
        delete this.kickTimer;
        this.kickPending = false;
        this.kickFromFailure = false;
        this.fastRetry = (interval < 3.0);

        if (resetAttempts)
        {
            this.displayCount = 0;
            this.deferredGraceTick = false;
        }

        /* Lazily populate the cached UserID if StartRetryTimer() was invoked before OnClientConnected(). */
        if (this.userId <= 0 && this.index > 0 && IsClientConnected(this.index))
        {
            this.userId = GetClientUserId(this.index);
        }

        if (this.userId > 0)
        {
            this.retryTimer = CreateTimer(interval, Timer_CheckForMenu, this.userId, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
        }
        else
        {
            this.forceOptions = false;
            this.deferredGraceTick = false;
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

        /* Lazily populate the cached UserID so the delayed kick timer never targets an invalid slot. */
        if (this.userId <= 0 && this.index > 0 && IsClientConnected(this.index))
        {
            this.userId = GetClientUserId(this.index);
        }

        if (this.userId > 0)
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

        if (this.displayCount >= maxAttempts)
        {
            this.ClearRetryTimerRef();
            this.forceOptions = false;

            if (kickOnFailure)
            {
                this.ScheduleKick(0.5, true);
            }
        }
        else if (restartTimer)
        {
            this.StartRetryTimer(false, retryInterval);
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

    ConVar cvEnabled;            /**< ConVar handle for sm_showrules_enabled. */
    ConVar cvMenuTime;           /**< ConVar handle for sm_showrules_menutime. */
    ConVar cvShowOnJoin;         /**< ConVar handle for sm_showrules_showonjoin. */
    ConVar cvShowToAdmins;       /**< ConVar handle for sm_showrules_showtoadmins. */
    ConVar cvDisplayAttempts;    /**< ConVar handle for sm_showrules_displayattempts. */
    ConVar cvDisplayFailureKick; /**< ConVar handle for sm_showrules_displayfailurekick. */
    ConVar cvShowMenuOptions;    /**< ConVar handle for sm_showrules_showmenuoptions. */
    ConVar cvExpiration;         /**< ConVar handle for sm_showrules_expiration. */
    ConVar cvDisagreeFlag;       /**< ConVar handle for sm_showrules_disagreeflag. */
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
        if (hours <= 0)
        {
            this.expiration = 0;
        }
        else if (hours >= 596523)
        {
            this.expiration = 2147482800;
        }
        else
        {
            this.expiration = hours * 3600;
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
    char msg[250]; /**< Formatted and sanitized chat announcement for this language ID. */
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

/* ============================================================================
 * Globals
 * ============================================================================ */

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

        /* Fast-path pure ASCII trailing byte: a single-byte 0x00..0x7F code point cannot be truncated. */
        if ((buffer[endIdx - 1] & 0x80) == 0)
        {
            return endIdx;
        }

        /* Walk backward past any UTF-8 continuation bytes (10xxxxxx / 0x80..0xBF)
         * to locate the leading byte of the final code point sequence. */
        int i = endIdx - 1;
        while (i > startIdx && (buffer[i] & 0xC0) == 0x80)
        {
            i--;
        }

        /* If the earliest inspected byte is still a continuation byte (10xxxxxx),
         * there is no valid leading byte within [startIdx, endIdx); strip the orphan. */
        int lead = buffer[i] & 0xFF;
        if ((lead & 0xC0) == 0x80)
        {
            buffer[i] = '\0';
            return i;
        }

        /* Single-byte ASCII (0xxxxxxx) requires no trailing continuation bytes. */
        if ((lead & 0x80) == 0)
        {
            return endIdx;
        }

        /* Decode expected total UTF-8 sequence length from the leading byte's
         * high bit prefix per RFC 3629 (110xxxxx = 2, 1110xxxx = 3, 11110xxx = 4). */
        int expectedLen = 1;
        switch (lead & 0xF8)
        {
            /* 2-byte sequence lead (0xC0..0xDF -> top 5 bits 0xC0..0xD8). */
            case 0xC0, 0xC8, 0xD0, 0xD8:
            {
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
                expectedLen = 4;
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
     * @brief Lazily retrieves and sanitizes a client's display name on first error/log use.
     *
     * @param[in]     client    Client index.
     * @param[out]    buffer    Output sanitized name buffer.
     * @param[in]     maxlen    Maximum length of output buffer.
     * @param[in,out] ready     State flag preventing repeated native queries within a call.
     * @return                  None.
     */
    void FormatSafeClientName(int client, char[] buffer, int maxlen, bool &ready)
    {
        if (!ready)
        {
            char rawName[MAX_NAME_LENGTH];
            GetClientName(client, rawName, sizeof(rawName));
            this.SanitizeClientName(rawName, buffer, maxlen);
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
            int b0 = src[i] & 0xFF;

            /* Fast-path safe printable ASCII bytes (0x21..0x7E except '"', '%', '\'). */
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
                /* Format specifier '%', escape '\', DEL, and overlong UTF-8 leads (0xC0, 0xC1). */
                case 0x25, 0x5C, 0x7F, 0xC0, 0xC1:
                {
                    if (seenNonSpace && dest[writeIdx - 1] != ' ')
                    {
                        dest[writeIdx++] = ' ';
                    }
                    continue;
                }
                /* Strip ASCII C0 controls (0x01..0x1F), orphaned continuations (0x80..0xBF), and invalid leads (0xF5..0xFF). */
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

            /* Dispatch valid multi-byte UTF-8 lead ranges via top-5-bit prefix mask. */
            switch (b0 & 0xF8)
            {
                /* Handle 2-byte UTF-8 sequences (lead byte 0xC2..0xDF). */
                case 0xC0, 0xC8, 0xD0, 0xD8:
            {
                if (src[i + 1] != '\0' && (src[i + 1] & 0xC0) == 0x80)
                {
                    int b1 = src[i + 1] & 0xFF;
                    if (b0 == 0xC2 && (b1 <= 0xA0 || b1 == 0xAD))
                    {
                        if (seenNonSpace && dest[writeIdx - 1] != ' ')
                        {
                            dest[writeIdx++] = ' ';
                        }
                        i += 1;
                        continue;
                    }
                    if (b0 == 0xCC || (b0 == 0xCD && b1 <= 0xAF))
                    {
                        i += 1;
                        continue;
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
                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                {
                    dest[writeIdx++] = ' ';
                }
                continue;
            }
                /* Handle 3-byte UTF-8 sequences (lead byte 0xE0..0xEF). */
                case 0xE0, 0xE8:
            {
                if (src[i + 1] != '\0' && src[i + 2] != '\0' && (src[i + 1] & 0xC0) == 0x80 && (src[i + 2] & 0xC0) == 0x80)
                {
                    int b1 = src[i + 1] & 0xFF;
                    int b2 = src[i + 2] & 0xFF;

                    if ((b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 >= 0xA0))
                    {
                        if (seenNonSpace && dest[writeIdx - 1] != ' ')
                        {
                            dest[writeIdx++] = ' ';
                        }
                        i += 2;
                        continue;
                    }

                    if ((b0 == 0xE1 && ((b1 == 0x85 && (b2 == 0x9F || b2 == 0xA0)) || (b1 == 0xA0 && b2 == 0x8E))) ||
                        (b0 == 0xE2 && ((b1 == 0x80 && (b2 <= 0x8F || (b2 >= 0xA8 && b2 <= 0xAE))) ||
                                        (b1 == 0x81 && ((b2 >= 0xA0 && b2 <= 0xA4) || (b2 >= 0xA6 && b2 <= 0xA9))) ||
                                        (b1 == 0xA0 && b2 == 0x80))) ||
                        (b0 == 0xE3 && b1 == 0x85 && b2 == 0xA4) ||
                        (b0 == 0xEF && ((b1 == 0xBB && b2 == 0xBF) ||
                                        (b1 == 0xBE && b2 == 0xA0) ||
                                        (b1 == 0xBF && b2 >= 0xB9 && b2 <= 0xBC))))
                    {
                        if (seenNonSpace && dest[writeIdx - 1] != ' ')
                        {
                            dest[writeIdx++] = ' ';
                        }
                        i += 2;
                        continue;
                    }

                    if ((b0 == 0xE1 && ((b1 == 0xAA && b2 >= 0xB0) || (b1 == 0xAB && b2 <= 0xBF) ||
                                        (b1 == 0xB7 && b2 >= 0x80))) ||
                        (b0 == 0xE2 && ((b1 == 0x83 && b2 >= 0x90) || (b1 == 0x84 && b2 <= 0x8F))) ||
                        (b0 == 0xEF && b1 == 0xB8 && (b2 <= 0x8F || (b2 >= 0xA0 && b2 <= 0xAF))))
                    {
                        i += 2;
                        continue;
                    }

                    if (b0 == 0xEF && ((b1 == 0xB7 && b2 >= 0x90 && b2 <= 0xAF) ||
                                       (b1 == 0xBF && b2 >= 0xBE)))
                    {
                        if (seenNonSpace && dest[writeIdx - 1] != ' ')
                        {
                            dest[writeIdx++] = ' ';
                        }
                        i += 2;
                        continue;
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
                if (seenNonSpace && dest[writeIdx - 1] != ' ')
                {
                    dest[writeIdx++] = ' ';
                }
                continue;
            }
                /* Handle 4-byte UTF-8 sequences (lead byte 0xF0..0xF4). */
                case 0xF0:
            {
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

                    bool isNonChar = ((b1 & 0x0F) == 0x0F && b2 == 0xBF && b3 >= 0xBE);
                    bool isTagChar = (b0 == 0xF3 && b1 == 0xA0 && (b2 == 0x80 || b2 == 0x81));
                    if (!((b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 >= 0x90) || isNonChar || isTagChar))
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

                    if (seenNonSpace && dest[writeIdx - 1] != ' ')
                    {
                        dest[writeIdx++] = ' ';
                    }
                    i += 3;
                    continue;
                }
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
 * @brief Per-client rules state and retry timer tracking indexed by client slot (1..MAXPLAYERS).
 * @var g_Player Global per-slot Player state array.
 */
Player g_Player[MAXPLAYERS + 1];

/**
 * @brief Global cached ConVar settings and runtime plugin state.
 * @var g_PluginState Global PluginState singleton struct.
 */
PluginState g_PluginState;

/**
 * @brief Global cached translation phrase metadata and per-language broadcast buffers.
 * @var g_TranslationCache Global TranslationCache singleton struct.
 */
TranslationCache g_TranslationCache;

/**
 * @brief Global stateless UTF-8 and control-character sanitization helper instance.
 * @var g_Sanitizer Global TextSanitizer singleton struct.
 */
TextSanitizer g_Sanitizer;

/**
 * @brief Stateless helper encapsulating bounded UTF-8 panel title and rule-line rendering.
 */
enum struct RulesPanelRenderer
{
    int dummy; /**< Required placeholder field for SourcePawn 1.12 enum struct compliance. */

    /**
     * @brief Formats and applies a UTF-8 safe panel title bounded to preserve footer buttons.
     *
     * @param[in]     panel             Target Panel handle.
     * @param[in]     client            Target client index for translation formatting.
     * @param[in]     hasByteLimit      True if the active menu style enforces a payload byte cap.
     * @param[in]     initialRemaining  Initial Panel.TextRemaining capacity before drawing title.
     * @param[in]     reservedBytes     Minimum byte budget required for selectable footer options.
     * @param[in,out] textBuffer        Scratch buffer for translated title formatting.
     * @param[in]     textBufferLen     Capacity of textBuffer.
     * @return                          None.
     */
    void SetBoundedTitle(Panel panel, int client, bool hasByteLimit, int initialRemaining, int reservedBytes, char[] textBuffer, int textBufferLen)
    {
        int titleLen = FormatEx(textBuffer, textBufferLen, "%T", "Rules menu title", client);
        if (titleLen > 0)
        {
            titleLen = g_Sanitizer.TrimIncompleteUtf8(textBuffer, 0, titleLen);
            titleLen = g_Sanitizer.SanitizePanelText(textBuffer, titleLen);
        }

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
                titleLen = g_Sanitizer.TrimIncompleteUtf8(textBuffer, 0, maxTitleBytes);
            }
        }

        /* Avoid calling SetTitle() with an empty string so SourceMod does not append
         * a superfluous newline byte to the Radio menu ShowMenu usermessage buffer. */
        if (titleLen > 0 && textBuffer[0] != '\0')
        {
            panel.SetTitle(textBuffer);
        }
    }

    /**
     * @brief Logs a payload budget overflow when panel header/options exceed style capacity.
     *
     * Isolated into a cold-path helper so ShowRulesMenu() avoids zero-initializing
     * a 128-byte name buffer on the Pawn VM stack during normal panel renders.
     *
     * @param[in] client          Target client index.
     * @param[in] footerBytes     Calculated header/options byte footprint.
     * @param[in] styleRemaining  Remaining ShowMenu payload capacity in bytes.
     * @return                    None.
     */
    void LogHeaderOverflow(int client, int footerBytes, int styleRemaining)
    {
        char safeClientName[MAX_NAME_LENGTH];
        bool clientNameReady = false;
        g_Sanitizer.FormatSafeClientName(client, safeClientName, sizeof(safeClientName), clientNameReady);
        LogError("Rules panel header/options exceed payload budget (%d > %d bytes) for client \"%s\"; truncating question/rules to preserve menu options.", footerBytes, styleRemaining, safeClientName);
    }

    /**
     * @brief Logs a rule-line truncation warning when remaining ShowMenu payload space runs out.
     *
     * @param[in] client    Target client index.
     * @param[in] ruleLine  1-based rule line index where truncation occurred.
     * @return              None.
     */
    void LogPayloadTruncation(int client, int ruleLine)
    {
        char safeClientName[MAX_NAME_LENGTH];
        bool clientNameReady = false;
        g_Sanitizer.FormatSafeClientName(client, safeClientName, sizeof(safeClientName), clientNameReady);
        LogError("Rules panel payload limit reached at Rule Line %d for client \"%s\"; truncating remaining rule lines to preserve menu options.", ruleLine, safeClientName);
    }

    /**
     * @brief Formats and appends translated rule lines into a Panel within payload limits.
     *
     * @param[in]     panel             Target Panel handle.
     * @param[in]     client            Target client index for translation formatting.
     * @param[in]     hasByteLimit      True if the active menu style enforces a payload byte cap.
     * @param[in]     footerBytes       Exact byte count reserved for post-rule prompt items.
     * @param[in,out] remainingBytes    Mutable remaining byte budget inside ShowMenu limit.
     * @param[in,out] textBuffer        Scratch buffer for translated line formatting.
     * @param[in]     textBufferLen     Capacity of textBuffer.
     * @return                          None.
     */
    void DrawRuleLines(Panel panel, int client, bool hasByteLimit, int footerBytes, int &remainingBytes, char[] textBuffer, int textBufferLen)
    {
        for (int i = 1; i <= MAX_RULE_LINES; i++)
        {
            if (!g_TranslationCache.ruleLines[i].exists)
            {
                continue;
            }

            /* Reuse remainingBytes tracked from initial budget and post-DrawText() syncs
             * to avoid redundant C++ Panel.TextRemaining native calls on every loop tick. */
            int liveRemaining = remainingBytes;
            /* If the header/footer already exhausted the payload budget (liveRemaining < 0),
             * LogHeaderOverflow() already emitted an error; exit silently without duplicate log spam. */
            if (hasByteLimit && liveRemaining < 0)
            {
                break;
            }

            if (hasByteLimit && liveRemaining < 3)
            {
                this.LogPayloadTruncation(client, i);
                break;
            }

            int lineLen = FormatEx(textBuffer, textBufferLen, "%T", g_TranslationCache.ruleLines[i].phrase, client);
            /* Short-circuit empty translation strings ("") immediately without UTF-8 or control-byte scans. */
            if (lineLen > 0 && textBuffer[0] != '\0')
            {
                lineLen = g_Sanitizer.TrimIncompleteUtf8(textBuffer, 0, lineLen);
                lineLen = g_Sanitizer.SanitizePanelText(textBuffer, lineLen);
            }

            if (lineLen > 0 && textBuffer[0] != '\0')
            {
                /* DrawText appends a trailing newline (+1 byte) inside Radio menus. */
                int lineCost = lineLen + 1;
                if (hasByteLimit && lineCost > liveRemaining)
                {
                    this.LogPayloadTruncation(client, i);
                    break;
                }

                panel.DrawText(textBuffer);
                if (hasByteLimit)
                {
                    remainingBytes = panel.TextRemaining - footerBytes;
                }
            }
        }
    }

    /**
     * @brief Builds and sends the translated rules panel to a client.
     *
     * @param[in] client           Target client index.
     * @param[in] voluntary        True if opened voluntarily via chat command (Close button only).
     * @param[in] skipClientCheck  True when caller already verified IsClientInGame / !IsFakeClient / !IsClientInKickQueue.
     * @return                     None.
     */
    void SendToClient(int client, bool voluntary = false, bool skipClientCheck = false)
    {
        if (!skipClientCheck && (!IsClientInGame(client) || IsFakeClient(client) || IsClientInKickQueue(client)))
        {
            return;
        }

        if (!voluntary && (g_PluginState.intermissionCalled || g_Player[client].kickPending))
        {
            g_Player[client].forceOptions = false;
            return;
        }

        if (!voluntary && (GetClientTeam(client) == 0 || GetClientMenu(client) != MenuSource_None))
        {
            if (!g_PluginState.intermissionCalled)
            {
                bool kickOnFail = g_PluginState.displayFailureKick && (g_PluginState.showMenuOptions || g_Player[client].forceOptions);
                g_Player[client].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, kickOnFail, g_Player[client].retryTimer == null);
            }
            return;
        }

        Panel panel = new Panel();
        int initialRemaining = panel.TextRemaining;
        bool hasByteLimit = (initialRemaining >= 0);
        bool hasOptions = (!voluntary && (g_PluginState.showMenuOptions || g_Player[client].forceOptions));
        char textBuffer[MAX_RULE_LINE_LENGTH];

        if (hasOptions)
        {
            char questionBuffer[MAX_RULE_LINE_LENGTH];
            char yesBuffer[64];
            char noBuffer[64];

            int qLen = FormatEx(questionBuffer, sizeof(questionBuffer), "%T", "Agree Question", client);
            if (qLen > 0)
            {
                qLen = g_Sanitizer.TrimIncompleteUtf8(questionBuffer, 0, qLen);
                qLen = g_Sanitizer.SanitizePanelText(questionBuffer, qLen);
            }

            int yLen = FormatEx(yesBuffer, sizeof(yesBuffer), "%T", "Yes Option", client);
            if (yLen > 0)
            {
                yLen = g_Sanitizer.TrimIncompleteUtf8(yesBuffer, 0, yLen);
                yLen = g_Sanitizer.SanitizePanelText(yesBuffer, yLen);
            }
            if (yLen == 0)
            {
                yesBuffer = "Yes";
                yLen = 3;
            }

            int nLen = FormatEx(noBuffer, sizeof(noBuffer), "%T", "No Option", client);
            if (nLen > 0)
            {
                nLen = g_Sanitizer.TrimIncompleteUtf8(noBuffer, 0, nLen);
                nLen = g_Sanitizer.SanitizePanelText(noBuffer, nLen);
            }
            if (nLen == 0)
            {
                noBuffer = "No";
                nLen = 2;
            }

            int footerBytes = qLen + yLen + nLen + 18;
            int minButtonsBytes = yLen + nLen + 18;
            this.SetBoundedTitle(panel, client, hasByteLimit, initialRemaining, minButtonsBytes, textBuffer, sizeof(textBuffer));

            int styleRemaining = hasByteLimit ? panel.TextRemaining : -1;
            int remainingBytes = hasByteLimit ? (styleRemaining - footerBytes) : MAX_PANEL_PAYLOAD;

            if (hasByteLimit && remainingBytes < 0)
            {
                int fixedOptionsBytes = yLen + nLen + 18;
                int maxQuestionBytes = styleRemaining - fixedOptionsBytes;
                if (maxQuestionBytes < 0)
                {
                    maxQuestionBytes = 0;
                }
                if (qLen > maxQuestionBytes)
                {
                    questionBuffer[maxQuestionBytes] = '\0';
                    qLen = g_Sanitizer.TrimIncompleteUtf8(questionBuffer, 0, maxQuestionBytes);
                }
                footerBytes = fixedOptionsBytes + qLen;
                this.LogHeaderOverflow(client, footerBytes, styleRemaining);
                remainingBytes = styleRemaining - footerBytes;
            }

            this.DrawRuleLines(panel, client, hasByteLimit, footerBytes, remainingBytes, textBuffer, sizeof(textBuffer));

            if (qLen > 0 && questionBuffer[0] != '\0')
            {
                panel.DrawText(questionBuffer);
            }
            panel.CurrentKey = 4;
            panel.DrawItem(yesBuffer);
            panel.DrawItem(noBuffer);
        }
        else
        {
            char closeBuffer[64];
            int cLen = FormatEx(closeBuffer, sizeof(closeBuffer), "%T", "Close Option", client);
            if (cLen > 0)
            {
                cLen = g_Sanitizer.TrimIncompleteUtf8(closeBuffer, 0, cLen);
                cLen = g_Sanitizer.SanitizePanelText(closeBuffer, cLen);
            }
            if (cLen == 0)
            {
                closeBuffer = "Close";
                cLen = 5;
            }

            int footerBytes = cLen + 10;
            this.SetBoundedTitle(panel, client, hasByteLimit, initialRemaining, footerBytes, textBuffer, sizeof(textBuffer));

            int styleRemaining = hasByteLimit ? panel.TextRemaining : -1;
            int remainingBytes = hasByteLimit ? (styleRemaining - footerBytes) : MAX_PANEL_PAYLOAD;

            if (hasByteLimit && remainingBytes < 0)
            {
                this.LogHeaderOverflow(client, footerBytes, styleRemaining);
            }

            this.DrawRuleLines(panel, client, hasByteLimit, footerBytes, remainingBytes, textBuffer, sizeof(textBuffer));

            panel.CurrentKey = 4;
            panel.DrawItem(closeBuffer);
        }

        this.DispatchPanel(panel, client, voluntary, hasOptions);
    }

    /**
     * @brief Dispatches a populated Panel handle and updates per-client tracking state.
     *
     * @param[in] panel       Populated Panel handle (closed automatically).
     * @param[in] client      Target client index.
     * @param[in] voluntary   True if opened voluntarily via chat command.
     * @param[in] hasOptions  True if Agree/Disagree items were rendered.
     * @return                None.
     */
    void DispatchPanel(Panel panel, int client, bool voluntary, bool hasOptions)
    {
        bool prevVoluntaryActive = g_Player[client].voluntaryActive;
        g_Player[client].mandatoryActive = false;
        g_Player[client].voluntaryActive = false;
        g_Player[client].panelHasOptions = false;

        int sentGen = ++g_Player[client].activePanelGen;
        if (sentGen == 0)
        {
            sentGen = ++g_Player[client].activePanelGen;
        }
        bool sent = panel.Send(client, MenuHandler_RulesPanel, g_PluginState.menuTime);
        delete panel;

        if (sent)
        {
            g_Player[client].expectedEndGen = sentGen;
            g_Player[client].panelHasOptions = hasOptions;
            if (!hasOptions)
            {
                g_Player[client].forceOptions = false;
            }
            if (voluntary)
            {
                g_Player[client].voluntaryActive = true;
                g_Player[client].forceOptions = false;
            }
            else
            {
                g_Player[client].mandatoryActive = true;
            }
        }
        else if (voluntary)
        {
            g_Player[client].voluntaryActive = prevVoluntaryActive;
            g_Player[client].forceOptions = false;
        }
        else
        {
            g_Player[client].voluntaryActive = prevVoluntaryActive;
            if (!g_PluginState.intermissionCalled)
            {
                bool kickOnFail = g_PluginState.displayFailureKick && (g_PluginState.showMenuOptions || g_Player[client].forceOptions);
                g_Player[client].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, kickOnFail, g_Player[client].retryTimer == null);
            }
            else
            {
                g_Player[client].forceOptions = false;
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
     * @param[in] targetClient  Client index of the player who selected Disagree.
     * @return                  None.
     */
    void Broadcast(int targetClient)
    {
        /* Skip formatting and SayText2 usermessages when "Player disagreed public"
         * is absent from loaded translation files. */
        if (!g_TranslationCache.disagreePublicPhraseExists || !IsClientInGame(targetClient))
        {
            return;
        }

        int requiredFlags = g_PluginState.disagreeFlags;
        char safeClientName[MAX_NAME_LENGTH];
        bool nameReady = false;

        /* Cache formatted messages per language ID so FormatEx() and
         * TrimIncompleteUtf8() execute once per distinct active language
         * using a global generation-stamped buffer to avoid 8 KB VM stack zero-fills. */
        int langCount = g_TranslationCache.cachedLangLimit;
        int broadcastGen = g_TranslationCache.NextBroadcastGen();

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
                if (langId >= 0 && langId < langCount)
                {
                    if (g_TranslationCache.langCache[langId].gen != broadcastGen)
                    {
                        g_Sanitizer.FormatSafeClientName(targetClient, safeClientName, sizeof(safeClientName), nameReady);
                        /* Format the localized phrase alone first so admins who set
                         * "Player disagreed public" to "" do not broadcast blank "[SM] <name> " chat packets. */
                        char phraseBuf[192];
                        int phraseLen = FormatEx(phraseBuf, sizeof(phraseBuf), "%T", "Player disagreed public", i);
                        if (phraseLen > 0 && phraseBuf[0] != '\0')
                        {
                            int msgLen = FormatEx(
                                g_TranslationCache.langCache[langId].msg,
                                sizeof(CachedLangMsg::msg),
                                "[SM] %s %s",
                                safeClientName,
                                phraseBuf
                            );
                            msgLen = g_Sanitizer.TrimIncompleteUtf8(g_TranslationCache.langCache[langId].msg, 0, msgLen);
                            g_Sanitizer.SanitizePanelText(g_TranslationCache.langCache[langId].msg, msgLen);
                        }
                        else
                        {
                            g_TranslationCache.langCache[langId].msg[0] = '\0';
                        }
                        g_TranslationCache.langCache[langId].gen = broadcastGen;
                    }
                    if (g_TranslationCache.langCache[langId].msg[0] != '\0')
                    {
                        PrintToChat(i, "%s", g_TranslationCache.langCache[langId].msg);
                    }
                }
                else
                {
                    /* Cold-path helper keeps 250-byte fallback buffer off the main stack frame. */
                    g_Sanitizer.FormatSafeClientName(targetClient, safeClientName, sizeof(safeClientName), nameReady);
                    this.SendFallbackChat(i, safeClientName);
                }
            }
        }
    }

    /**
     * @brief Formats and sends the LANG_SERVER disagree announcement for high language IDs.
     *
     * @param[in] recipient       Recipient client index.
     * @param[in] safeClientName  Pre-sanitized display name of the disagreeing player.
     * @return                    None.
     */
    void SendFallbackChat(int recipient, const char[] safeClientName)
    {
        char phraseBuf[192];
        int phraseLen = FormatEx(phraseBuf, sizeof(phraseBuf), "%T", "Player disagreed public", LANG_SERVER);
        if (phraseLen <= 0 || phraseBuf[0] == '\0')
        {
            return;
        }

        char fallbackChatMsg[250];
        int msgLen = FormatEx(fallbackChatMsg, sizeof(fallbackChatMsg), "[SM] %s %s", safeClientName, phraseBuf);
        msgLen = g_Sanitizer.TrimIncompleteUtf8(fallbackChatMsg, 0, msgLen);
        g_Sanitizer.SanitizePanelText(fallbackChatMsg, msgLen);
        PrintToChat(recipient, "%s", fallbackChatMsg);
    }

    /**
     * @brief Sends a localized confirmation message to a client who agreed to the rules.
     *
     * Isolated from MenuHandler_RulesPanel() so Close-only panel dismissals and
     * servers without the optional "Player agrees to rules" phrase avoid
     * zero-initializing a 250-byte buffer on the Pawn VM stack.
     *
     * @param[in] client  Client index of the player who selected Agree.
     * @return            None.
     */
    void SendAgreeConfirmation(int client)
    {
        if (!g_TranslationCache.agreePhraseExists || !IsClientInGame(client))
        {
            return;
        }

        char phraseBuf[240];
        int phraseLen = FormatEx(phraseBuf, sizeof(phraseBuf), "%T", "Player agrees to rules", client);
        if (phraseLen <= 0 || phraseBuf[0] == '\0')
        {
            return;
        }

        char agreeMsg[250];
        int msgLen = FormatEx(agreeMsg, sizeof(agreeMsg), "[SM] %s", phraseBuf);
        msgLen = g_Sanitizer.TrimIncompleteUtf8(agreeMsg, 0, msgLen);
        g_Sanitizer.SanitizePanelText(agreeMsg, msgLen);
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
     * @brief Evaluates join-time rules prompt eligibility for a client.
     *
     * Runs once both admin checks and ClientPrefs cookies are ready for a
     * newly connected or late-loaded client.
     *
     * @param[in] client      Client index.
     * @param[in] currentTime Optional pre-fetched Unix timestamp (0 to query GetTime() on demand).
     * @return                None.
     */
    void EvaluateJoinRules(int client, int currentTime = 0)
    {
        /* All callers already guarantee IsClientConnected(client) / IsClientInGame(client). */
        if (g_PluginState.lateLoaded ||
            g_Player[client].joinRulesEvaluated ||
            !g_PluginState.enabled ||
            !g_PluginState.showOnJoin ||
            g_PluginState.intermissionCalled ||
            IsFakeClient(client))
        {
            return;
        }

        /* Mark join evaluation complete so duplicate triggers do not reset active retry timers */
        g_Player[client].joinRulesEvaluated = true;

        /* Skip automatic join prompt and timestamp checks for admins when sm_showrules_showtoadmins is disabled */
        if (!g_PluginState.showToAdmins && CheckCommandAccess(client, "sm_showrules_bypass", ADMFLAG_GENERIC, true))
        {
            return;
        }

        /* Check whether the player holds a valid, unexpired rules agreement timestamp */
        int agreedTimestamp = g_Player[client].agreedTimestamp;
        if (agreedTimestamp > 0)
        {
            /* When expiration is disabled (0 = never expires), skip GetTime() native calls
             * because OnClientCookiesCached() already rejected future timestamps on load. */
            if (g_PluginState.expiration <= 0)
            {
                return;
            }

            /* Reuse caller-supplied timestamp when iterating over multiple clients. */
            int now = (currentTime > 0) ? currentTime : GetTime();
            if (agreedTimestamp > now)
            {
                g_Player[client].agreedTimestamp = 0;
                if (g_PluginState.cookie != null && g_Player[client].cookiesCached)
                {
                    g_PluginState.cookie.SetInt(client, 0);
                }
            }
            else if ((now - agreedTimestamp) < g_PluginState.expiration)
            {
                return;
            }
        }

        /* Queue the repeating display timer to present the rules panel once an unobstructed menu slot is ready */
        g_Player[client].StartRetryTimer();
    }

    /**
     * @brief Clears the late-load gate and evaluates all already-connected human clients.
     *
     * Encapsulated inside RulesController so late-load and map-start client sweeps
     * share the same controller scope as EvaluateJoinRules().
     *
     * @return          None.
     */
    void FinalizeLateLoad()
    {
        /* Close any pending fallback timer if OnConfigsExecuted() ran first. */
        delete g_PluginState.lateLoadTimer;

        /* Lift the late-load gate so normal connection callbacks and loops can evaluate clients */
        g_PluginState.lateLoaded = false;

        for (int i = 1; i <= MaxClients; i++)
        {
            /* Ignore empty slots and non-human clients (bots, Replay, SourceTV) */
            if (!IsClientConnected(i) || IsFakeClient(i))
            {
                continue;
            }

            /* Cache the client's UserID if not yet populated during connection */
            if (g_Player[i].userId <= 0)
            {
                g_Player[i].userId = GetClientUserId(i);
            }

            /* Fall back immediately when cookie registration failed so late-loaded clients are still evaluated. */
            if (!g_Player[i].cookiesCached && (g_PluginState.cookie == null || AreClientCookiesCached(i)))
            {
                OnClientCookiesCached(i);
            }

            /* Only synthesize OnClientPostAdminCheck on late-load if the client is
             * already fully in-game and authorized, ensuring SourceMod's admin cache
             * pass has completed rather than firing prematurely during connection. */
            if (!g_Player[i].adminChecked && IsClientInGame(i) && IsClientAuthorized(i))
            {
                OnClientPostAdminCheck(i);
            }
            else if (g_Player[i].adminChecked && g_Player[i].cookiesCached && !g_Player[i].joinRulesEvaluated)
            {
                this.EvaluateJoinRules(i);
            }
        }
    }
}

/**
 * @brief Global stateless bounded panel rendering helper instance.
 * @var g_PanelRenderer Global RulesPanelRenderer singleton struct.
 */
RulesPanelRenderer g_PanelRenderer;

/**
 * @brief Global stateless localized chat notification helper instance.
 * @var g_ChatNotifier Global ChatNotifier singleton struct.
 */
ChatNotifier g_ChatNotifier;

/**
 * @brief Global stateless rules evaluation controller instance.
 * @var g_RulesController Global RulesController singleton struct.
 */
RulesController g_RulesController;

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
    /* Explicitly update the version string so live plugin reloads never retain a stale version ConVar. */
    /* Chain SetString() directly without retaining an unused local ConVar handle variable. */
    CreateConVar(
        "sm_showrules_version",
        PLUGIN_VERSION,
        "Menu Rules Version",
        FCVAR_SPONLY | FCVAR_REPLICATED | FCVAR_NOTIFY | FCVAR_DONTRECORD
    ).SetString(PLUGIN_VERSION);

    g_PluginState.cvEnabled = CreateConVar(
        "sm_showrules_enabled",
        "1",
        "Enable this plugin. (1 = Enabled, 0 = Disabled)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_PluginState.cvMenuTime = CreateConVar(
        "sm_showrules_menutime",
        "120",
        "Time in seconds to display rules menu to client before dissolving (and kicking them).",
        FCVAR_NONE,
        true,
        1.0,
        true,
        3600.0
    );

    g_PluginState.cvShowOnJoin = CreateConVar(
        "sm_showrules_showonjoin",
        "1",
        "Display Rules menu to clients automatically upon joining the server. (1 = Yes, 0 = No)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_PluginState.cvShowToAdmins = CreateConVar(
        "sm_showrules_showtoadmins",
        "0",
        "On join, display menu to admins. (1 = Yes, 0 = No)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_PluginState.cvDisplayAttempts = CreateConVar(
        "sm_showrules_displayattempts",
        "20",
        "Number of times to attempt to display the rules menu. (3 second intervals)",
        FCVAR_NONE,
        true,
        1.0,
        true,
        200.0
    );

    g_PluginState.cvDisplayFailureKick = CreateConVar(
        "sm_showrules_displayfailurekick",
        "1",
        "Kick the client if the rules cannot be displayed after defined display attempts. (1 = Yes, 0 = No)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_PluginState.cvShowMenuOptions = CreateConVar(
        "sm_showrules_showmenuoptions",
        "1",
        "Shows agree/disagree options instead of a single option to close the rules menu. (1 = Agree/Disagree, 0 = Close only)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_PluginState.cvExpiration = CreateConVar(
        "sm_showrules_expiration",
        "24",
        "Number of hours before the previous terms agreement expires. (0 = Never expires)",
        FCVAR_NONE,
        true,
        0.0,
        true,
        87600.0
    );

    g_PluginState.cvDisagreeFlag = CreateConVar(
        "sm_showrules_disagreeflag",
        "",
        "Admin flag(s) required to see disagree chat announcements. (Empty = broadcast to all players)",
        FCVAR_NONE
    );

    /* Initialize cached ConVar values immediately */
    g_PluginState.enabled            = g_PluginState.cvEnabled.BoolValue;
    int initMenuTime                 = g_PluginState.cvMenuTime.IntValue;
    g_PluginState.menuTime           = (initMenuTime > 0) ? initMenuTime : 1;
    g_PluginState.showOnJoin         = g_PluginState.cvShowOnJoin.BoolValue;
    g_PluginState.showToAdmins       = g_PluginState.cvShowToAdmins.BoolValue;
    int initAttempts                 = g_PluginState.cvDisplayAttempts.IntValue;
    g_PluginState.displayAttempts    = (initAttempts > 0) ? initAttempts : 1;
    g_PluginState.displayFailureKick = g_PluginState.cvDisplayFailureKick.BoolValue;
    g_PluginState.showMenuOptions    = g_PluginState.cvShowMenuOptions.BoolValue;
    g_PluginState.SetExpirationHours(g_PluginState.cvExpiration.IntValue);

    char flagBuf[32];
    g_PluginState.cvDisagreeFlag.GetString(flagBuf, sizeof(flagBuf));
    g_PluginState.SetDisagreeFlags(flagBuf);

    /* Hook live ConVar changes */
    g_PluginState.cvEnabled.AddChangeHook(OnConVarChanged);
    g_PluginState.cvMenuTime.AddChangeHook(OnConVarChanged);
    g_PluginState.cvShowOnJoin.AddChangeHook(OnConVarChanged);
    g_PluginState.cvShowToAdmins.AddChangeHook(OnConVarChanged);
    g_PluginState.cvDisplayAttempts.AddChangeHook(OnConVarChanged);
    g_PluginState.cvDisplayFailureKick.AddChangeHook(OnConVarChanged);
    g_PluginState.cvShowMenuOptions.AddChangeHook(OnConVarChanged);
    g_PluginState.cvExpiration.AddChangeHook(OnConVarChanged);
    g_PluginState.cvDisagreeFlag.AddChangeHook(OnConVarChanged);

    /* Register admin commands and chat command listeners */
    RegAdminCmd("sm_showrules", Command_AdminShowRules, ADMFLAG_KICK, "sm_showrules <#userid|name>");
    AddCommandListener(Command_PlayerShowRules, "say");
    AddCommandListener(Command_PlayerShowRules, "say_team");

    /* Hook TF2 round/game state events */
    HookEventEx("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEventEx("teamplay_game_over", Event_GameOver, EventHookMode_PostNoCopy);
    HookEventEx("tf_game_over", Event_GameOver, EventHookMode_PostNoCopy);

    /* Load core and plugin-specific translation phrase files */
    LoadTranslations("common.phrases");
    LoadTranslations("showrules.phrases");
    LoadTranslations("showrulesdata.phrases");

    /* Pre-format rule line keys once and populate cached phrase availability flags */
    g_TranslationCache.Init();

    /* Register ClientPrefs cookie for rule acceptance timestamps */
    g_PluginState.cookie = RegClientCookie("showrules", "Rules Agreement Timestamp", CookieAccess_Protected);
    if (g_PluginState.cookie == null)
    {
        LogError("Failed to register 'showrules' ClientPrefs cookie; rule agreements will not persist across sessions.");
    }

    /* Initialize client slot indices; defer late-load evaluation until OnConfigsExecuted */
    for (int i = 1; i <= MAXPLAYERS; i++)
    {
        g_Player[i].index = i;
    }

    /* Gate join-time checks until OnConfigsExecuted() loads AutoExecConfig and per-map overrides */
    g_PluginState.lateLoaded = true;

    AutoExecConfig(true, "plugin.sm-menu-based-rules");

    /* Fallback timer ensures lateLoaded is cleared and connected players are
     * evaluated even if the plugin is reloaded mid-map when OnConfigsExecuted()
     * has already fired for the current map cycle. */
    g_PluginState.lateLoadTimer = CreateTimer(0.1, Timer_FinalizeLateLoad, _, TIMER_FLAG_NO_MAPCHANGE);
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
    g_PluginState.intermissionCalled = false;

    /* Re-sync cached phrase flags in case sm_reload_translations ran since last map */
    g_TranslationCache.Refresh();

    /* Gate join-time evaluation across OnMapStart() transitions until
     * OnConfigsExecuted() (or Timer_FinalizeLateLoad) applies AutoExecConfig
     * and per-map ConVar overrides. */
    g_PluginState.lateLoaded = true;
    delete g_PluginState.lateLoadTimer;
    g_PluginState.lateLoadTimer = CreateTimer(0.1, Timer_FinalizeLateLoad, _, TIMER_FLAG_NO_MAPCHANGE);

    /* Iterate up to MAXPLAYERS so no slot can retain stale map-scoped flags or
     * timer handles if MaxClients changes between map transitions. */
    for (int i = 1; i <= MAXPLAYERS; i++)
    {
        g_Player[i].ResetMapState();
    }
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
    g_RulesController.FinalizeLateLoad();
}

/**
 * @brief Timer fallback to finalize late-load evaluation if OnConfigsExecuted does not fire.
 *
 * @param[in] timer     One-shot timer handle.
 * @return              Plugin_Stop.
 */
public Action Timer_FinalizeLateLoad(Handle timer)
{
    if (g_PluginState.lateLoadTimer != timer)
    {
        return Plugin_Stop;
    }

    g_PluginState.lateLoadTimer = null;
    if (g_PluginState.lateLoaded)
    {
        g_RulesController.FinalizeLateLoad();
    }

    return Plugin_Stop;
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

    /* Wipe any residual state from a previous occupant; Reset() preserves this.index. */
    g_Player[client].Reset();

    /* Skip GetClientUserId() native calls for bots/Replay/SourceTV slots ignored by this plugin. */
    if (!IsFakeClient(client))
    {
        g_Player[client].userId = GetClientUserId(client);
    }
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
    g_PluginState.intermissionCalled = false;
    /* TIMER_FLAG_NO_MAPCHANGE auto-closes lateLoadTimer across map transitions. */
    g_PluginState.lateLoadTimer = null;

    /* Iterate up to MAXPLAYERS to guarantee full array cleanup across map boundaries. */
    for (int i = 1; i <= MAXPLAYERS; i++)
    {
        g_Player[i].ResetMapState();
    }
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
    /* Iterate up to MAXPLAYERS rather than MaxClients so all slots initialized
     * in OnPluginStart() are guaranteed to be cleaned up even if the plugin is
     * unloaded before OnMapStart() initializes MaxClients. */
    for (int i = 1; i <= MAXPLAYERS; i++)
    {
        g_Player[i].Reset();
    }

    g_PluginState.Reset();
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
    /* Guard against out-of-bounds client indices before indexing g_Player. */
    if (client <= 0 || client > MAXPLAYERS || !IsClientConnected(client) || IsFakeClient(client))
    {
        return;
    }

    /* Ensure UserID is cached before scheduling any retry or kick timers */
    if (g_Player[client].userId <= 0)
    {
        g_Player[client].userId = GetClientUserId(client);
    }

    /* Mark admin verification complete so CheckCommandAccess() can safely evaluate bypass flags */
    g_Player[client].adminChecked = true;

    /* Fall back immediately when cookie registration failed so join rules still enforce in-memory. */
    if (!g_Player[client].cookiesCached && (g_PluginState.cookie == null || AreClientCookiesCached(client)))
    {
        OnClientCookiesCached(client);
    }

    /* Proceed to join-rules evaluation once both admin checks and cookies are ready */
    if (g_Player[client].cookiesCached)
    {
        g_RulesController.EvaluateJoinRules(client);
    }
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
    /* Guard against out-of-bounds client indices before indexing g_Player. */
    if (client <= 0 || client > MAXPLAYERS || !IsClientConnected(client) || IsFakeClient(client))
    {
        return;
    }

    /* Mark ClientPrefs cookie loading complete for this session */
    g_Player[client].cookiesCached = true;

    int cookieTimestamp = 0;
    /* Only query ClientPrefs storage when the cookie handle registered successfully. */
    if (g_PluginState.cookie != null)
    {
        /* Read the stored Unix timestamp string and strip surrounding whitespace */
        char cookieValue[32];
        g_PluginState.cookie.Get(client, cookieValue, sizeof(cookieValue));
        int trimmedLen = TrimString(cookieValue);

        if (trimmedLen > 0)
        {
            /* Parse the entire trimmed string as a positive base-10 integer timestamp */
            int parsed = 0;
            int bytesConsumed = StringToIntEx(cookieValue, parsed);

            if (bytesConsumed == trimmedLen && parsed > 0)
            {
                /* When expiration is disabled (0 = never expires), accept any positive
                 * timestamp without invoking GetTime(); otherwise guard against future
                 * timestamps caused by server clock skew. */
                if (g_PluginState.expiration <= 0)
                {
                    cookieTimestamp = parsed;
                }
                else
                {
                    int now = GetTime();
                    if (parsed <= now)
                    {
                        cookieTimestamp = parsed;
                    }
                    else
                    {
                        /* Reset future timestamps caused by server clock skew so later
                         * changes to sm_showrules_expiration 0 cannot revive invalid cookies. */
                        g_PluginState.cookie.SetInt(client, 0);
                    }
                }
            }
            else
            {
                /* Normalize genuinely corrupted/non-numeric cookie values to 0 regardless of
                 * current plugin enable state so ClientPrefs storage stays clean. */
                g_PluginState.cookie.SetInt(client, 0);
            }
        }
    }

    g_Player[client].agreedTimestamp = cookieTimestamp;

    /* Trigger join-rules evaluation if OnClientPostAdminCheck() already completed */
    if (g_Player[client].adminChecked)
    {
        g_RulesController.EvaluateJoinRules(client);
    }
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
    /* Guard against out-of-bounds client indices before indexing g_Player. */
    if (client <= 0 || client > MAXPLAYERS)
    {
        return;
    }

    g_Player[client].Reset();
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
    if (convar == g_PluginState.cvMenuTime)
    {
        /* Clamp menuTime >= 1 so forcing 0 via sm_cvar cannot turn timed panels
         * into MENU_TIME_FOREVER (0) panels that never expire. */
        int newMenuTime = convar.IntValue;
        g_PluginState.menuTime = (newMenuTime > 0) ? newMenuTime : 1;
    }
    else if (convar == g_PluginState.cvDisplayAttempts)
    {
        int newAttempts = convar.IntValue;
        g_PluginState.displayAttempts = (newAttempts > 0) ? newAttempts : 1;

        /* Immediately enforce a lowered attempt limit on any client whose
         * accumulated retry count already meets or exceeds the new threshold. */
        if (g_PluginState.enabled)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Evaluate cheap Pawn state guards first to skip C++ native calls
                 * for idle players, bots, and empty slots. Preserve the one-time
                 * grace tick for deferred admin prompts (deferredGraceTick == true). */
                if (g_Player[i].retryTimer == null ||
                    g_Player[i].deferredGraceTick ||
                    g_Player[i].kickPending ||
                    g_Player[i].displayCount < g_PluginState.displayAttempts)
                {
                    continue;
                }

                if (!IsClientConnected(i) || IsFakeClient(i))
                {
                    continue;
                }

                bool hadForceOptions = g_Player[i].forceOptions;
                delete g_Player[i].retryTimer;
                g_Player[i].ClearRetryTimerRef();
                g_Player[i].forceOptions = false;

                /* Only kick on display-attempt exhaustion when Agree/Disagree options are required. */
                if (g_PluginState.displayFailureKick && (g_PluginState.showMenuOptions || hadForceOptions))
                {
                    g_Player[i].ScheduleKick(0.5, true);
                }
            }
        }
    }
    else if (convar == g_PluginState.cvExpiration)
    {
        g_PluginState.SetExpirationHours(convar.IntValue);

        /* Re-evaluate connected clients when the expiration window changes:
         * 1. Dismiss active or queued automatic join prompts if a newly lengthened
         *    expiration window (or 0 = never expires) makes a prior agreement valid again.
         * 2. Trigger join-rules evaluation for idle players whose prior agreement now
         *    falls outside a newly shortened expiration window. */
        if (g_PluginState.enabled && g_PluginState.showOnJoin && !g_PluginState.lateLoaded)
        {
            int now = 0;
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!IsClientInGame(i) || IsFakeClient(i) || g_Player[i].kickPending)
                {
                    continue;
                }

                if (!g_Player[i].adminChecked || !g_Player[i].cookiesCached)
                {
                    continue;
                }

                /* Query current server time lazily once an eligible client is found */
                if (now == 0)
                {
                    now = GetTime();
                }

                if (g_Player[i].mandatoryActive || g_Player[i].retryTimer != null)
                {
                    /* Dismiss active or pending automatic prompts if the updated expiration window now covers their prior agreement */
                    int agreedTimestamp = g_Player[i].agreedTimestamp;
                    if (!g_Player[i].forceOptions &&
                        agreedTimestamp > 0 &&
                        agreedTimestamp <= now &&
                        (g_PluginState.expiration <= 0 || (now - agreedTimestamp) < g_PluginState.expiration))
                    {
                        bool wasActive = g_Player[i].mandatoryActive;
                        delete g_Player[i].retryTimer;
                        g_Player[i].ClearRetryTimerRef();
                        g_Player[i].mandatoryActive = false;
                        g_Player[i].panelHasOptions = false;
                        g_Player[i].joinRulesEvaluated = true;

                        if (wasActive)
                        {
                            g_Player[i].activePanelGen++;
                            g_Player[i].CancelPanelIfOpen();
                        }
                    }
                }
                else
                {
                    /* Re-evaluate idle players in case a shortened expiration window invalidated their prior agreement */
                    g_Player[i].joinRulesEvaluated = false;
                    /* Pass cached timestamp to avoid redundant GetTime() native calls per player. */
                    g_RulesController.EvaluateJoinRules(i, now);
                }
            }
        }
    }
    else if (convar == g_PluginState.cvEnabled)
    {
        bool wasEnabled = g_PluginState.enabled;
        g_PluginState.enabled = convar.BoolValue;
        LogMessage("[INFO] Plugin %s.", g_PluginState.enabled ? "enabled" : "disabled");

        if (!g_PluginState.enabled)
        {
            /* Cancel all active panels, retry timers, and pending kicks immediately when disabled */
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Skip empty slots and bots immediately; disconnected slots are already reset in OnClientDisconnect(). */
                if (!IsClientConnected(i) || IsFakeClient(i))
                {
                    continue;
                }

                bool wasActive = g_Player[i].mandatoryActive;
                bool wasVoluntaryActive = g_Player[i].voluntaryActive;
                delete g_Player[i].retryTimer;
                delete g_Player[i].kickTimer;
                /* Reset retryTimer metadata (including fastRetry) cleanly via helper. */
                g_Player[i].ClearRetryTimerRef();
                g_Player[i].mandatoryActive = false;
                g_Player[i].voluntaryActive = false;
                g_Player[i].panelHasOptions = false;
                g_Player[i].forceOptions = false;
                g_Player[i].kickPending = false;
                g_Player[i].kickFromFailure = false;
                g_Player[i].joinRulesEvaluated = false;

                /* Loop guard above already verified !IsFakeClient(i). */
                /* Dismiss both mandatory and voluntary panels when disabling so an open
                 * voluntary (!rules) panel cannot be mistaken for a competing menu on re-enable. */
                if ((wasActive || wasVoluntaryActive) && IsClientInGame(i))
                {
                    g_Player[i].activePanelGen++;
                    g_Player[i].CancelPanelIfOpen();
                }
            }
        }
        else if (!wasEnabled && !g_PluginState.lateLoaded)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!IsClientInGame(i) || IsFakeClient(i))
                {
                    continue;
                }

                if (g_Player[i].adminChecked && g_Player[i].cookiesCached)
                {
                    /* Reset joinRulesEvaluated so re-enabling the plugin mid-map always performs
                     * a fresh eligibility and cookie expiration check for every connected player. */
                    g_Player[i].joinRulesEvaluated = false;
                    g_RulesController.EvaluateJoinRules(i);
                }
            }
        }
    }
    else if (convar == g_PluginState.cvShowOnJoin)
    {
        g_PluginState.showOnJoin = convar.BoolValue;
        LogMessage("[INFO] Rules on join %s.", g_PluginState.showOnJoin ? "enabled" : "disabled");

        if (!g_PluginState.showOnJoin)
        {
            /* Cancel automatic join prompts and pending kicks while preserving explicit admin-forced prompts */
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Skip empty slots and bots before touching per-client Pawn state. */
                if (!IsClientConnected(i) || IsFakeClient(i))
                {
                    continue;
                }

                if (!g_Player[i].forceOptions)
                {
                    bool wasActive = g_Player[i].mandatoryActive;
                    if (g_Player[i].retryTimer != null)
                    {
                        delete g_Player[i].retryTimer;
                        /* Use ClearRetryTimerRef() so fastRetry is also cleared alongside
                         * displayCount instead of leaving stale sub-second retry state. */
                        g_Player[i].ClearRetryTimerRef();
                    }
                    delete g_Player[i].kickTimer;
                    g_Player[i].kickPending = false;
                    g_Player[i].kickFromFailure = false;
                    g_Player[i].mandatoryActive = false;
                    /* Preserve voluntaryActive so an open read-only (!rules) panel stays tracked
                     * and can be cleanly dismissed if an admin later forces sm_showrules. */
                    g_Player[i].panelHasOptions = false;
                    g_Player[i].joinRulesEvaluated = false;

                    /* Loop guard above already verified !IsFakeClient(i). */
                    if (wasActive && IsClientInGame(i))
                    {
                        g_Player[i].activePanelGen++;
                        g_Player[i].CancelPanelIfOpen();
                    }
                }
            }
        }
        else if (g_PluginState.enabled && !g_PluginState.lateLoaded)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (!IsClientInGame(i) || IsFakeClient(i) || g_Player[i].kickPending)
                {
                    continue;
                }

                if (g_Player[i].adminChecked && g_Player[i].cookiesCached &&
                    !g_Player[i].mandatoryActive && g_Player[i].retryTimer == null)
                {
                    /* Reset joinRulesEvaluated so players previously marked evaluated
                     * (e.g., via admin prompt while showonjoin was 0) are re-checked. */
                    g_Player[i].joinRulesEvaluated = false;
                    g_RulesController.EvaluateJoinRules(i);
                }
            }
        }
    }
    else if (convar == g_PluginState.cvShowToAdmins)
    {
        g_PluginState.showToAdmins = convar.BoolValue;
        LogMessage("[INFO] Rules to admins %s.", g_PluginState.showToAdmins ? "enabled" : "disabled");

        if (g_PluginState.enabled && g_PluginState.showOnJoin && !g_PluginState.lateLoaded)
        {
            int now = 0;
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Do not skip kickPending here: if sm_showrules_showtoadmins is toggled off
                 * during the 0.5s delayed kick window of an automatic join prompt, bypass
                 * admins without an explicit admin-forced override should have the kick aborted. */
                if (!IsClientInGame(i) || IsFakeClient(i))
                {
                    continue;
                }

                if (!g_Player[i].adminChecked || !g_Player[i].cookiesCached)
                {
                    continue;
                }

                if (!g_PluginState.showToAdmins)
                {
                    /* Evaluate cheap Pawn state guards before invoking CheckCommandAccess()
                     * so unaffected or admin-forced players avoid C++ permission lookups. */
                    if (g_Player[i].forceOptions ||
                        (!g_Player[i].mandatoryActive && g_Player[i].retryTimer == null &&
                         !g_Player[i].kickPending && !g_Player[i].joinRulesEvaluated))
                    {
                        continue;
                    }

                    if (CheckCommandAccess(i, "sm_showrules_bypass", ADMFLAG_GENERIC, true))
                    {
                        bool wasActive = g_Player[i].mandatoryActive;
                        delete g_Player[i].retryTimer;
                        /* Abort any queued join-prompt kick timer alongside the retry timer,
                         * matching the behavior when sm_showrules_showonjoin is toggled off. */
                        delete g_Player[i].kickTimer;
                        g_Player[i].kickPending = false;
                        g_Player[i].kickFromFailure = false;
                        /* Reset retryTimer metadata (including fastRetry) cleanly via helper. */
                        g_Player[i].ClearRetryTimerRef();
                        g_Player[i].mandatoryActive = false;
                        /* Preserve voluntaryActive so an open read-only (!rules) panel stays tracked
                         * and can be cleanly dismissed if an admin later forces sm_showrules. */
                        g_Player[i].panelHasOptions = false;
                        g_Player[i].joinRulesEvaluated = false;

                        if (wasActive)
                        {
                            g_Player[i].activePanelGen++;
                            g_Player[i].CancelPanelIfOpen();
                        }
                    }
                }
                /* Only players previously skipped by EvaluateClientJoinRules (joinRulesEvaluated == true)
                 * need re-evaluation when sm_showrules_showtoadmins is toggled on. */
                else if (g_Player[i].joinRulesEvaluated &&
                         !g_Player[i].kickPending &&
                         !g_Player[i].mandatoryActive &&
                         g_Player[i].retryTimer == null)
                {
                    /* Skip C++ CheckCommandAccess() lookups for players who already hold a
                     * valid, unexpired rules agreement timestamp and would not be prompted. */
                    int agreedTimestamp = g_Player[i].agreedTimestamp;
                    if (agreedTimestamp > 0)
                    {
                        if (g_PluginState.expiration <= 0)
                        {
                            continue;
                        }

                        if (now == 0)
                        {
                            now = GetTime();
                        }
                        if (agreedTimestamp <= now && (now - agreedTimestamp) < g_PluginState.expiration)
                        {
                            continue;
                        }
                    }

                    /* Only check admin bypass access when the player is eligible for a fresh
                     * join-rules evaluation, avoiding redundant C++ native calls. */
                    if (CheckCommandAccess(i, "sm_showrules_bypass", ADMFLAG_GENERIC, true))
                    {
                        g_Player[i].joinRulesEvaluated = false;
                        g_RulesController.EvaluateJoinRules(i, now);
                    }
                }
            }
        }
    }
    else if (convar == g_PluginState.cvDisplayFailureKick)
    {
        /* Update cached toggle controlling whether exhausted display attempts trigger a kick */
        g_PluginState.displayFailureKick = convar.BoolValue;
        LogMessage("[INFO] Display failure kick %s.", g_PluginState.displayFailureKick ? "enabled" : "disabled");

        if (!g_PluginState.displayFailureKick)
        {
            /* Cancel any queued kicks that were triggered solely by display-attempt exhaustion */
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Check Pawn flags first so slots without a pending failure kick avoid C++ native calls. */
                if (g_Player[i].kickPending && g_Player[i].kickFromFailure && IsClientConnected(i) && !IsFakeClient(i))
                {
                    delete g_Player[i].kickTimer;
                    g_Player[i].kickPending = false;
                    g_Player[i].kickFromFailure = false;
                }
            }
        }
    }
    else if (convar == g_PluginState.cvShowMenuOptions)
    {
        g_PluginState.showMenuOptions = convar.BoolValue;
        LogMessage("[INFO] Menu options %s.", g_PluginState.showMenuOptions ? "enabled" : "disabled");

        if (g_PluginState.enabled)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                /* Short-circuit in Pawn when no mandatory panel is open or a kick is already queued,
                 * avoiding IsClientInGame() / IsFakeClient() C++ native calls for idle slots. */
                if (!g_Player[i].mandatoryActive || g_Player[i].kickPending || !IsClientInGame(i) || IsFakeClient(i))
                {
                    continue;
                }

                if (g_PluginState.showMenuOptions)
                {
                    /* Upgrade active Close-only mandatory panels to Agree/Disagree panels */
                    if (!g_Player[i].panelHasOptions)
                    {
                        g_Player[i].mandatoryActive = false;
                        g_Player[i].panelHasOptions = false;
                        /* Bump activePanelGen before cancelling so MenuHandler_RulesPanel ignores
                         * the synthetic MenuCancel_Interrupted callback and never triggers a
                         * premature kick when sm_showrules_displayattempts is set to 1. */
                        g_Player[i].activePanelGen++;
                        g_Player[i].CancelPanelIfOpen();
                        /* Only re-queue automatic prompts while sm_showrules_showonjoin remains enabled. */
                        if (g_PluginState.showOnJoin || g_Player[i].forceOptions)
                        {
                            if (g_Player[i].displayCount >= g_PluginState.displayAttempts)
                            {
                                g_Player[i].ClearRetryTimerRef();
                                g_Player[i].forceOptions = false;
                                if (g_PluginState.displayFailureKick)
                                {
                                    g_Player[i].ScheduleKick(0.5, true);
                                }
                            }
                            else
                            {
                                /* Preserve accumulated displayCount so toggling options does not forgive prior failures. */
                                g_Player[i].StartRetryTimer(false);
                            }
                        }
                        else
                        {
                            /* Clear any accumulated retry counter when not re-queuing the prompt. */
                            g_Player[i].ClearRetryTimerRef();
                            g_Player[i].joinRulesEvaluated = false;
                        }
                    }
                }
                else if (g_Player[i].panelHasOptions && !g_Player[i].forceOptions)
                {
                    /* Downgrade automatic Agree/Disagree panels to Close-only panels unless admin-forced */
                    g_Player[i].mandatoryActive = false;
                    g_Player[i].panelHasOptions = false;
                    /* Bump activePanelGen before cancelling so MenuHandler_RulesPanel ignores
                     * the synthetic MenuCancel_Interrupted callback cleanly. */
                    g_Player[i].activePanelGen++;
                    g_Player[i].CancelPanelIfOpen();
                    /* Only re-queue automatic prompts while sm_showrules_showonjoin remains enabled. */
                    if (g_PluginState.showOnJoin)
                    {
                        /* Preserve accumulated displayCount so toggling options does not forgive prior failures. */
                        g_Player[i].StartRetryTimer(false);
                    }
                    else
                    {
                        /* Clear any accumulated retry counter and reset joinRulesEvaluated when not re-queuing. */
                        g_Player[i].ClearRetryTimerRef();
                        g_Player[i].joinRulesEvaluated = false;
                    }
                }
            }
        }
    }
    else if (convar == g_PluginState.cvDisagreeFlag)
    {
        g_PluginState.SetDisagreeFlags(newValue);
    }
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
    g_PluginState.intermissionCalled = false;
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
    g_PluginState.intermissionCalled = true;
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
    if (!g_PluginState.enabled)
    {
        /* Reject admin force-prompts while the plugin is globally disabled */
        ReplyToCommand(client, "[SM] Menu Based Rules is currently disabled.");
        return Plugin_Handled;
    }

    if (args < 1)
    {
        /* Display command syntax when invoked without a target selector */
        ReplyToCommand(client, "[SM] Usage: sm_showrules <#userid|name>");
        return Plugin_Handled;
    }

    /* Resolve target filter (@all, @red, #userid, or partial name) excluding bots */
    char arg[65];
    GetCmdArg(1, arg, sizeof(arg));

    char targetName[MAX_TARGET_LENGTH];
    /* ProcessTargetString populates a 0-indexed array up to MAXPLAYERS entries. */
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

    if (g_PluginState.intermissionCalled)
    {
        /* Prevent forcing rules panels over the end-of-map scoreboard */
        ReplyToCommand(client, "[SM] Cannot force rules menu during map intermission.");
        return Plugin_Handled;
    }

    int successCount = 0;
    int adminUserId = 0;
    char safeAdminName[MAX_NAME_LENGTH];
    /* Leave adminAuth uninitialized on the VM stack; populated lazily only for in-game admins. */
    char adminAuth[32];
    bool adminInfoReady = false;
    /* Cache invoking admin client validity once before iterating targets. */
    bool validAdminClient = (client > 0 && IsClientInGame(client));
    /* Hoist per-target string buffers outside the loop so spcomp64 emits a single
     * VM stack allocation and zero-fill instead of re-zeroing 160 bytes per target
     * when matching multi-target filters such as @all or @blue. */
    char safeTargetName[MAX_NAME_LENGTH];
    char targetAuth[32];

    for (int i = 0; i < targetCount; i++)
    {
        int target = targetList[i];

        /* Skip targets still connecting or already queued for engine disconnect.
         * Do not skip g_Player[target].kickPending here: StartRetryTimer() cancels
         * any pending plugin kickTimer, allowing an admin force-prompt to rescue a player. */
        if (!IsClientInGame(target) || IsClientInKickQueue(target))
        {
            continue;
        }

        if (g_Player[target].userId <= 0)
        {
            g_Player[target].userId = GetClientUserId(target);
        }

        bool wasPluginPanelOpen = (g_Player[target].mandatoryActive || g_Player[target].voluntaryActive);
        /* Only query GetClientMenu() once the target has joined a team (including Spectator)
         * so unassigned players on team 0 skip a C++ native call during multi-target commands. */
        int targetTeam = GetClientTeam(target);
        MenuSource currentMenu = (targetTeam != 0) ? GetClientMenu(target) : MenuSource_None;
        bool slotUnobstructed = (targetTeam != 0 && (currentMenu == MenuSource_None || (currentMenu == MenuSource_Normal && wasPluginPanelOpen)));

        g_Player[target].joinRulesEvaluated = true;
        g_Player[target].forceOptions = true;

        if (slotUnobstructed)
        {
            /* Clear mandatory state before dispatching; preserve voluntaryActive until
             * ShowRulesMenu() confirms Panel.Send() succeeded so a failed send never
             * strands an open voluntary (!rules) panel as an unrecognized menu. */
            if (g_Player[target].mandatoryActive)
            {
                g_Player[target].mandatoryActive = false;
                g_Player[target].panelHasOptions = false;
                g_Player[target].activePanelGen++;
            }

            /* When ShowRulesMenu() sends immediately, Panel.Send() natively supersedes any
             * open plugin panel on the client without needing a separate CancelClientMenu()
             * ShowMenu usermessage over the network. */
            /* Clear any prior retry or pending kick state before immediate dispatch;
             * if ShowRulesMenu() fails synchronously, HandleDisplayAttemptFailed()
             * allocates retryTimer only when remaining attempts allow a retry. */
            delete g_Player[target].retryTimer;
            g_Player[target].ClearRetryTimerRef();
            delete g_Player[target].kickTimer;
            g_Player[target].kickPending = false;
            g_Player[target].kickFromFailure = false;

            g_PanelRenderer.SendToClient(target, false, true);

            /* If panel.Send() failed synchronously and sm_showrules_displayattempts is 1,
             * HandleDisplayAttemptFailed() already queued a kick; skip audit success
             * logging so the admin is not misled. */
            if (g_Player[target].kickPending)
            {
                continue;
            }
        }
        else
        {
            /* Target is on team 0 or viewing an external menu; explicitly dismiss any
             * lingering plugin panel and clear its tracking flags before queuing retries. */
            if (wasPluginPanelOpen)
            {
                g_Player[target].mandatoryActive = false;
                g_Player[target].voluntaryActive = false;
                g_Player[target].panelHasOptions = false;
                g_Player[target].activePanelGen++;
                if (targetTeam != 0 && currentMenu == MenuSource_Normal)
                {
                    /* Reuse CancelPanelIfOpen(false) since currentMenu is already verified. */
                    g_Player[target].CancelPanelIfOpen(false);
                }
            }
            g_Player[target].StartRetryTimer();
            /* Grant a single non-penalized poll tick when the target is on team 0 or
             * viewing a competing menu at command execution so sm_showrules_displayattempts 1
             * does not kick the player before the panel can ever be shown. */
            g_Player[target].deferredGraceTick = true;
        }

        /* Lazily resolve and sanitize invoking admin metadata only once at least
         * one eligible target is processed, avoiding wasted native calls on no-ops. */
        if (!adminInfoReady && validAdminClient)
        {
            adminUserId = (g_Player[client].userId > 0) ? g_Player[client].userId : GetClientUserId(client);
            g_Sanitizer.FormatSafeClientName(client, safeAdminName, sizeof(safeAdminName), adminInfoReady);
            /* GetClientAuthId(..., validate = true) enforces backend Steam ticket
             * validation internally without a separate IsClientAuthorized() native call. */
            if (!GetClientAuthId(client, AuthId_Steam2, adminAuth, sizeof(adminAuth), true))
            {
                adminAuth = "STEAM_ID_PENDING";
            }
            adminInfoReady = true;
        }

        bool targetNameReady = false;
        g_Sanitizer.FormatSafeClientName(target, safeTargetName, sizeof(safeTargetName), targetNameReady);
        /* Require backend Steam authorization (validate = true) directly via GetClientAuthId(). */
        if (!GetClientAuthId(target, AuthId_Steam2, targetAuth, sizeof(targetAuth), true))
        {
            targetAuth = "STEAM_ID_PENDING";
        }

        if (adminUserId > 0)
        {
            LogAction(
                client,
                target,
                "\"%s<%d><%s>\" forced rules menu on \"%s<%d><%s>\"",
                safeAdminName,
                adminUserId,
                adminAuth,
                safeTargetName,
                g_Player[target].userId,
                targetAuth
            );
        }
        else
        {
            LogAction(
                0,
                target,
                "\"Console<0><Console>\" forced rules menu on \"%s<%d><%s>\"",
                safeTargetName,
                g_Player[target].userId,
                targetAuth
            );
        }
        successCount++;
    }

    if (successCount == 0)
    {
        ReplyToCommand(client, "[SM] No eligible players available to display the rules menu.");
    }
    else
    {
        /* Format target display name (translating multi-target group phrases or sanitizing player names) */
        char resolvedTarget[MAX_TARGET_LENGTH];
        if (tnIsMl)
        {
            char rawTarget[MAX_TARGET_LENGTH];
            FormatEx(rawTarget, sizeof(rawTarget), "%T", targetName, client);
            g_Sanitizer.SanitizeClientName(rawTarget, resolvedTarget, sizeof(resolvedTarget));
        }
        else
        {
            g_Sanitizer.SanitizeClientName(targetName, resolvedTarget, sizeof(resolvedTarget));
        }

        if (g_TranslationCache.cmdSuccessPhraseExists)
        {
            ReplyToCommand(client, "[SM] %T %s", "Client Command Success", client, resolvedTarget);
        }
        else
        {
            ReplyToCommand(client, "[SM] Displayed rules menu to %s.", resolvedTarget);
        }
    }

    return Plugin_Handled;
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
    /* Short-circuit empty chat submissions (argc < 1) before allocating stack buffers or invoking GetCmdArgString(). */
    if (!g_PluginState.enabled || argc < 1 || client <= 0 || client > MaxClients)
    {
        return Plugin_Continue;
    }

    /* Use a 192-byte buffer (covering standard Source chat line lengths) so
     * whitespace-padded "!rules" / "/rules" messages are not prematurely dropped,
     * while still rejecting truncated multi-word payloads (len >= sizeof(text) - 1). */
    char text[192];
    int len = GetCmdArgString(text, sizeof(text));
    if (len < 6 || len >= sizeof(text) - 1)
    {
        return Plugin_Continue;
    }

    /* Inspect the first non-whitespace, non-quote byte in Pawn before calling
     * StripQuotes() / TrimString() natives so everyday short chat lines (e.g.
     * "medic!", "thanks", "gg wp!") exit with zero C++ native overhead. */
    int firstIdx = 0;
    while (firstIdx < len && (text[firstIdx] == ' ' || text[firstIdx] == '\t' || text[firstIdx] == '"'))
    {
        firstIdx++;
    }

    /* Also verify the first command letter is 'r'/'R' in Pawn so unrelated chat
     * triggers (!rtv, !nominate, !rank, /admin) skip StripQuotes/TrimString/StrEqual. */
    if (firstIdx + 1 >= len ||
        (text[firstIdx] != '!' && text[firstIdx] != '/') ||
        (text[firstIdx + 1] != 'r' && text[firstIdx + 1] != 'R'))
    {
        return Plugin_Continue;
    }

    /* Verify "rules" (case-insensitive) and trailing quotes/whitespace directly in
     * Pawn so !rules / /rules parsing requires zero StripQuotes/TrimString natives. */
    if (firstIdx + 6 > len)
    {
        return Plugin_Continue;
    }

    char prefix = text[firstIdx];
    /* Fold ASCII uppercase letters to lowercase via bitwise OR 0x20 to match "ules"
     * without allocating temporary strings or invoking StrEqual(). */
    if (((text[firstIdx + 2] | 0x20) == 'u') &&
        ((text[firstIdx + 3] | 0x20) == 'l') &&
        ((text[firstIdx + 4] | 0x20) == 'e') &&
        ((text[firstIdx + 5] | 0x20) == 's'))
    {
        /* Reject messages with extra trailing words (e.g., "!rules are broken") */
        for (int i = firstIdx + 6; i < len; i++)
        {
            char ch = text[i];
            if (ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' && ch != '"')
            {
                return Plugin_Continue;
            }
        }

        /* Defer C++ client validity checks until after the fast Pawn prefix match succeeds. */
        if (!IsClientInGame(client) || IsFakeClient(client))
        {
            return Plugin_Continue;
        }

        bool isSlash = (prefix == '/');
        /* Do not overlap team selection, intermission scoreboard, mandatory prompts, or competing menus */
        if (g_PluginState.intermissionCalled ||
            g_Player[client].mandatoryActive ||
            g_Player[client].retryTimer != null ||
            g_Player[client].kickPending ||
            GetClientTeam(client) == 0 ||
            GetClientMenu(client) != MenuSource_None)
        {
            return isSlash ? Plugin_Handled : Plugin_Continue;
        }

        /* Open the rules panel in voluntary read-only mode and suppress '/' command echo in chat */
        g_PanelRenderer.SendToClient(client, true, true);
        return isSlash ? Plugin_Handled : Plugin_Continue;
    }

    return Plugin_Continue;
}

/* ============================================================================
 * Menu Display & Timers
 * ============================================================================ */

/**
 * @brief Builds and sends the translated rules panel to a client.
 *
 * @param[in] client           Target client index.
 * @param[in] voluntary        True if opened voluntarily via chat command (Close button only).
 * @param[in] skipClientCheck  True when caller already verified IsClientInGame / !IsFakeClient / !IsClientInKickQueue.
 * @return                     None.
 * @note                       Increments `activePanelGen` prior to `Panel.Send()` so any
 *                             synchronous `MenuCancel_Interrupted` callback from a superseded
 *                             panel is ignored rather than clearing the new panel's state.
 */
void ShowRulesMenu(int client, bool voluntary = false, bool skipClientCheck = false)
{
    if (!skipClientCheck && (!IsClientInGame(client) || IsFakeClient(client) || IsClientInKickQueue(client)))
    {
        return;
    }

    if (!voluntary && (g_PluginState.intermissionCalled || g_Player[client].kickPending))
    {
        g_Player[client].forceOptions = false;
        return;
    }

    /* Avoid allocating a Panel handle or formatting up to 13 translation phrases
     * when a mandatory prompt cannot be displayed over an active competing menu. */
    if (!voluntary && (GetClientTeam(client) == 0 || GetClientMenu(client) != MenuSource_None))
    {
        if (!g_PluginState.intermissionCalled)
        {
            bool kickOnFail = g_PluginState.displayFailureKick && (g_PluginState.showMenuOptions || g_Player[client].forceOptions);
            g_Player[client].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, kickOnFail, g_Player[client].retryTimer == null);
        }
        return;
    }

    /* Construct Panel and allocate textBuffer after early-return guards so
     * obstructed retry ticks never zero-initialize 256 bytes on the Pawn stack. */
    Panel panel = new Panel();

    /* Query SourceMod's initial byte budget before drawing the title (511 bytes
     * for Radio menus, or -1 if unlimited such as Valve/VGUI menus) so an
     * oversized translated title cannot crowd out the selectable footer keys. */
    int initialRemaining = panel.TextRemaining;
    bool hasByteLimit = (initialRemaining >= 0);
    bool hasOptions = (!voluntary && (g_PluginState.showMenuOptions || g_Player[client].forceOptions));
    char textBuffer[MAX_RULE_LINE_LENGTH];

    if (hasOptions)
    {
        /* Scope option buffers locally so voluntary/close-only renders avoid
         * zero-initializing 384+ bytes of unused stack memory. */
        char questionBuffer[MAX_RULE_LINE_LENGTH];
        char yesBuffer[64];
        char noBuffer[64];

        /* Always run TrimIncompleteUtf8() because FormatEx() can stop 1-3 bytes
         * before (sizeof - 1) or leave a partial multi-byte sequence at buffer end. */
        int qLen = FormatEx(questionBuffer, sizeof(questionBuffer), "%T", "Agree Question", client);
        if (qLen > 0)
        {
            qLen = g_Sanitizer.TrimIncompleteUtf8(questionBuffer, 0, qLen);
            qLen = g_Sanitizer.SanitizePanelText(questionBuffer, qLen);
        }

        int yLen = FormatEx(yesBuffer, sizeof(yesBuffer), "%T", "Yes Option", client);
        if (yLen > 0)
        {
            yLen = g_Sanitizer.TrimIncompleteUtf8(yesBuffer, 0, yLen);
            yLen = g_Sanitizer.SanitizePanelText(yesBuffer, yLen);
        }
        /* Guarantee non-empty selectable item labels so misconfigured translation
         * phrases cannot render broken or unselectable menu slots. */
        if (yLen == 0)
        {
            yesBuffer = "Yes";
            yLen = 3;
        }

        int nLen = FormatEx(noBuffer, sizeof(noBuffer), "%T", "No Option", client);
        if (nLen > 0)
        {
            nLen = g_Sanitizer.TrimIncompleteUtf8(noBuffer, 0, nLen);
            nLen = g_Sanitizer.SanitizePanelText(noBuffer, nLen);
        }
        if (nLen == 0)
        {
            noBuffer = "No";
            nLen = 2;
        }

        /* Reserve exact byte overhead for footer items:
         * "\n" + questionBuffer + "\n->4. " + yesBuffer + "\n->5. " + noBuffer + "\n"
         * (18 bytes of SourceMod radio-menu markup/numbering + NUL safety margin). */
        int footerBytes = qLen + yLen + nLen + 18;
        int minButtonsBytes = yLen + nLen + 18;
        /* Delegate bounded UTF-8 title rendering to g_PanelRenderer. */
        g_PanelRenderer.SetBoundedTitle(panel, client, hasByteLimit, initialRemaining, minButtonsBytes, textBuffer, sizeof(textBuffer));

        /* Skip querying TextRemaining a second time when the menu style has no byte cap. */
        int styleRemaining = hasByteLimit ? panel.TextRemaining : -1;
        int remainingBytes = hasByteLimit ? (styleRemaining - footerBytes) : MAX_PANEL_PAYLOAD;

        if (hasByteLimit && remainingBytes < 0)
        {
            int fixedOptionsBytes = yLen + nLen + 18;
            int maxQuestionBytes = styleRemaining - fixedOptionsBytes;
            if (maxQuestionBytes < 0)
            {
                maxQuestionBytes = 0;
            }
            if (qLen > maxQuestionBytes)
            {
                questionBuffer[maxQuestionBytes] = '\0';
                qLen = g_Sanitizer.TrimIncompleteUtf8(questionBuffer, 0, maxQuestionBytes);
            }
            footerBytes = fixedOptionsBytes + qLen;

            g_PanelRenderer.LogHeaderOverflow(client, footerBytes, styleRemaining);
            /* Keep remainingBytes negative when footerBytes still exceeds styleRemaining so
             * DrawRuleLines() exits silently without emitting a duplicate truncation log. */
            remainingBytes = styleRemaining - footerBytes;
        }

        /* Append translated rule lines, prompt question, and slot 4/5 Agree/Disagree keys */
        g_PanelRenderer.DrawRuleLines(panel, client, hasByteLimit, footerBytes, remainingBytes, textBuffer, sizeof(textBuffer));

        /* Skip drawing an empty question line so an extra newline byte cannot erode the Radio menu button budget. */
        if (qLen > 0 && questionBuffer[0] != '\0')
        {
            panel.DrawText(questionBuffer);
        }
        panel.CurrentKey = 4;
        panel.DrawItem(yesBuffer);
        panel.DrawItem(noBuffer);
    }
    else
    {
        char closeBuffer[64];
        int cLen = FormatEx(closeBuffer, sizeof(closeBuffer), "%T", "Close Option", client);
        if (cLen > 0)
        {
            cLen = g_Sanitizer.TrimIncompleteUtf8(closeBuffer, 0, cLen);
            cLen = g_Sanitizer.SanitizePanelText(closeBuffer, cLen);
        }
        if (cLen == 0)
        {
            closeBuffer = "Close";
            cLen = 5;
        }

        /* Reserve exact byte overhead for "\n->4. " + closeBuffer + "\n" (10 bytes). */
        int footerBytes = cLen + 10;
        g_PanelRenderer.SetBoundedTitle(panel, client, hasByteLimit, initialRemaining, footerBytes, textBuffer, sizeof(textBuffer));

        /* Skip querying TextRemaining a second time when the menu style has no byte cap. */
        int styleRemaining = hasByteLimit ? panel.TextRemaining : -1;
        int remainingBytes = hasByteLimit ? (styleRemaining - footerBytes) : MAX_PANEL_PAYLOAD;

        if (hasByteLimit && remainingBytes < 0)
        {
            g_PanelRenderer.LogHeaderOverflow(client, footerBytes, styleRemaining);
            /* Preserve negative remainingBytes so DrawRuleLines() does not log a duplicate error. */
        }

        /* Append translated rule lines and slot 4 Close key for informational panels */
        g_PanelRenderer.DrawRuleLines(panel, client, hasByteLimit, footerBytes, remainingBytes, textBuffer, sizeof(textBuffer));

        panel.CurrentKey = 4;
        panel.DrawItem(closeBuffer);
    }

    /* Clear mandatoryActive before panel.Send() so any synchronous MenuCancel_Interrupted
     * callback from a superseded voluntary or mandatory panel is ignored. */
    bool prevVoluntaryActive = g_Player[client].voluntaryActive;
    g_Player[client].mandatoryActive = false;
    g_Player[client].voluntaryActive = false;
    g_Player[client].panelHasOptions = false;
    /* Increment generation ID so any delayed MenuAction_End from a superseded panel
     * cannot clear state belonging to this newly dispatched panel instance.
     * Keep activePanelGen monotonically increasing even if Panel.Send() fails so
     * expectedEndGen never accidentally matches a failed or superseded panel. */
    int sentGen = ++g_Player[client].activePanelGen;
    if (sentGen == 0)
    {
        sentGen = ++g_Player[client].activePanelGen;
    }
    bool sent = panel.Send(client, MenuHandler_RulesPanel, g_PluginState.menuTime);
    delete panel;

    if (sent)
    {
        g_Player[client].expectedEndGen = sentGen;
        g_Player[client].panelHasOptions = hasOptions;
        /* Ensure forceOptions is never retained when a Close-only panel is displayed,
         * preventing stale admin-override flags from leaking into later evaluations. */
        if (!hasOptions)
        {
            g_Player[client].forceOptions = false;
        }
        if (voluntary)
        {
            g_Player[client].voluntaryActive = true;
            /* Clear any stale forced-options flag if a voluntary panel was dispatched
             * so future state transitions cannot inherit an orphaned admin override. */
            g_Player[client].forceOptions = false;
        }
        else
        {
            g_Player[client].mandatoryActive = true;
            /* Do not reset displayCount here: if the client dismisses the rendered
             * panel via key 0 (MenuCancel_Exit) or an unbound menuselect slot,
             * HandleDisplayAttemptFailed() must accumulate attempts across re-renders
             * until the client explicitly agrees/closes or reaches displayAttempts. */
        }
    }
    else if (voluntary)
    {
        /* Restore voluntary state if Panel.Send() failed without superseding an
         * already-open panel, while keeping activePanelGen bumped. */
        g_Player[client].voluntaryActive = prevVoluntaryActive;
        /* Clear any stale forced-options flag even if a voluntary panel send fails. */
        g_Player[client].forceOptions = false;
    }
    else
    {
        g_Player[client].voluntaryActive = prevVoluntaryActive;
        if (!g_PluginState.intermissionCalled)
        {
            bool kickOnFail = g_PluginState.displayFailureKick && (g_PluginState.showMenuOptions || g_Player[client].forceOptions);
            g_Player[client].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, kickOnFail, g_Player[client].retryTimer == null);
        }
        else
        {
            g_Player[client].forceOptions = false;
        }
    }
}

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
 *                      return immediately on `MenuAction_End` before indexing `g_Player`.
 */
public int MenuHandler_RulesPanel(Menu menu, MenuAction action, int param1, int param2)
{
    /* For Panel.Send(), MenuAction_End passes the MenuEnd reason in param1 rather
     * than a client index; return immediately so MenuEnd integer values never
     * collide with valid client slot indices in g_Player[1..MaxClients]. */
    if (action == MenuAction_End)
    {
        return 0;
    }

    if (param1 <= 0 || param1 > MaxClients || !g_PluginState.enabled)
    {
        return 0;
    }

    /* Ignore lifecycle callbacks belonging to an older superseded panel generation. */
    if (g_Player[param1].expectedEndGen != g_Player[param1].activePanelGen)
    {
        return 0;
    }

    /* Clear voluntaryActive whenever our read-only (!rules) panel closes so stale
     * voluntary state cannot suppress genuine competing menus later. */
    if (g_Player[param1].voluntaryActive)
    {
        if (action == MenuAction_Select || action == MenuAction_Cancel)
        {
            g_Player[param1].voluntaryActive = false;
        }
    }

    if (!g_Player[param1].mandatoryActive)
    {
        return 0;
    }

    /* Dispatch selection vs cancellation via switch; MenuAction_Select returns
     * early so MenuAction_Cancel follows without deep nested indentation. */
    switch (action)
    {
        case MenuAction_Select:
        {
        /* Snapshot panelHasOptions and clear both active panel flags immediately so
         * panelHasOptions is never left stale after the panel closes. */
        bool hadOptions = g_Player[param1].panelHasOptions;
        g_Player[param1].mandatoryActive = false;
        g_Player[param1].panelHasOptions = false;

        switch (param2)
        {
            case 4:
            {
                /* Slot 4 is either "Agree" (hadOptions == true) or "Close" (!hadOptions):
                 * clear retry state and persist the acknowledgment timestamp so
                 * sm_showrules_expiration prevents re-prompting on subsequent maps. */
                g_Player[param1].forceOptions = false;
                delete g_Player[param1].retryTimer;
                /* Reset retryTimer metadata (fastRetry, deferredGraceTick, displayCount) cleanly. */
                g_Player[param1].ClearRetryTimerRef();

                int now = GetTime();
                /* Guard against negative/wrapped 32-bit signed timestamps (e.g. clock
                 * skew or Year 2038 overflow) so invalid values are never persisted. */
                if (now > 0)
                {
                    g_Player[param1].agreedTimestamp = now;

                    if (g_PluginState.cookie != null && g_Player[param1].cookiesCached)
                    {
                        g_PluginState.cookie.SetInt(param1, now);
                    }
                }

                /* Delegate optional SayText2 confirmation to g_ChatNotifier to keep stack frame lean. */
                if (hadOptions)
                {
                    g_ChatNotifier.SendAgreeConfirmation(param1);
                }
                return 0;
            }
            case 5:
            {
                /* Require hadOptions so manually sending `menuselect 5` on a Close-only panel cannot trigger a Disagree kick. */
                if (hadOptions)
                {
                    /* Client selected Disagree (slot 5): clear retry state, announce if enabled, and queue delayed kick */
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    /* Reset retryTimer metadata (fastRetry, deferredGraceTick, displayCount) cleanly. */
                    g_Player[param1].ClearRetryTimerRef();

                    /* Delegate localized disagree chat announcement to g_ChatNotifier. */
                    g_ChatNotifier.Broadcast(param1);
                    g_Player[param1].ScheduleKick();
                    return 0;
                }
            }
        }

        /* A client can manually send `menuselect <slot>` for an unbound key (e.g., 1-3 or 6-9),
         * which closes the client's radio HUD without selecting a valid option. Count this as a
         * failed display attempt and fast-reprompt (0.1s) so players cannot indefinitely bypass
         * mandatory rules prompts using console `menuselect` binds without reaching displayAttempts. */
        if (!g_PluginState.intermissionCalled)
        {
            /* Only kick on display-attempt exhaustion when Agree/Disagree options were required (hadOptions). */
            bool kickOnFail = (hadOptions && g_PluginState.displayFailureKick);
            g_Player[param1].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, kickOnFail, true, 0.1);
        }
        else
        {
            g_Player[param1].forceOptions = false;
            /* Ensure any active retryTimer is closed and cleared if intermission began mid-selection. */
            delete g_Player[param1].retryTimer;
            g_Player[param1].ClearRetryTimerRef();
        }
        return 0;
    }
    case MenuAction_Cancel:
    {
        /* Snapshot panelHasOptions and clear both active panel flags immediately. */
        bool hadOptions = g_Player[param1].panelHasOptions;
        g_Player[param1].mandatoryActive = false;
        g_Player[param1].panelHasOptions = false;

        switch (param2)
        {
            case MenuCancel_Disconnected:
            {
                /* Client disconnected while panel was open: clean up all active timers and flags */
                g_Player[param1].forceOptions = false;
                delete g_Player[param1].retryTimer;
                g_Player[param1].ClearRetryTimerRef();
                delete g_Player[param1].kickTimer;
                g_Player[param1].kickPending = false;
                g_Player[param1].kickFromFailure = false;
                return 0;
            }
            case MenuCancel_Timeout:
            {
                /* Mandatory Agree/Disagree panel expired without response: queue kick unless in intermission */
                if (hadOptions)
                {
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();

                    if (!g_PluginState.intermissionCalled)
                    {
                        g_Player[param1].ScheduleKick();
                    }
                    else
                    {
                        g_Player[param1].joinRulesEvaluated = false;
                    }
                }
                else if (g_PluginState.intermissionCalled)
                {
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();
                    g_Player[param1].joinRulesEvaluated = false;
                }
                else
                {
                    /* Informational panels (sm_showrules_showmenuoptions 0) have no Agree/Disagree
                     * requirement; once displayed, a timeout completes the prompt and records
                     * the acknowledgment timestamp so sm_showrules_expiration is respected. */
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();

                    int now = GetTime();
                    if (now > 0)
                    {
                        g_Player[param1].agreedTimestamp = now;

                        if (g_PluginState.cookie != null && g_Player[param1].cookiesCached)
                        {
                            g_PluginState.cookie.SetInt(param1, now);
                        }
                    }
                }
            }
            case MenuCancel_Exit:
            {
                if (!hadOptions)
                {
                    /* Informational panels (sm_showrules_showmenuoptions 0) have no Agree/Disagree
                     * requirement; dismissing the panel via key 0 (Exit) acknowledges the rules
                     * identically to pressing slot 4 (Close) or letting the panel time out. */
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();

                    if (!g_PluginState.intermissionCalled)
                    {
                        int now = GetTime();
                        if (now > 0)
                        {
                            g_Player[param1].agreedTimestamp = now;

                            if (g_PluginState.cookie != null && g_Player[param1].cookiesCached)
                            {
                                g_PluginState.cookie.SetInt(param1, now);
                            }
                        }
                    }
                }
                else if (!g_PluginState.intermissionCalled && !g_Player[param1].kickPending)
                {
                    /* Player explicitly pressed 0 (Exit) on a mandatory Agree/Disagree panel;
                     * count the attempt toward displayAttempts and re-display after 0.1s
                     * instead of giving a 3.0s gameplay window per dismissal. */
                    g_Player[param1].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, g_PluginState.displayFailureKick, true, 0.1);
                }
                else
                {
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();
                }
            }
            case MenuCancel_Interrupted:
            {
                if (!hadOptions)
                {
                    /* Informational panels (sm_showrules_showmenuoptions 0) interrupted by a
                     * competing menu should retry once the menu slot clears instead of being
                     * silently dropped, while never kicking on display-attempt exhaustion. */
                    if (g_PluginState.showOnJoin && !g_PluginState.intermissionCalled && !g_Player[param1].kickPending)
                    {
                        float retryDelay = (IsClientInGame(param1) && GetClientTeam(param1) != 0) ? 0.5 : 3.0;
                        g_Player[param1].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, false, true, retryDelay);
                    }
                    else
                    {
                        g_Player[param1].forceOptions = false;
                        delete g_Player[param1].retryTimer;
                        g_Player[param1].ClearRetryTimerRef();
                    }
                }
                else if (!g_PluginState.intermissionCalled && !g_Player[param1].kickPending)
                {
                    /* Count competing menu interruptions toward displayAttempts so repeated
                     * menu-opening plugins or commands cannot indefinitely suppress the
                     * mandatory rules prompt without triggering displayFailureKick. */
                    if (g_PluginState.showOnJoin || g_Player[param1].forceOptions)
                    {
                        /* Use a 0.5s initial retry when on an active team so transient menu interruptions
                         * reprompt promptly; Timer_CheckForMenu backs off to 3.0s if still obstructed. */
                        float retryDelay = (IsClientInGame(param1) && GetClientTeam(param1) != 0) ? 0.5 : 3.0;
                        g_Player[param1].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, g_PluginState.displayFailureKick, true, retryDelay);
                    }
                    else
                    {
                        g_Player[param1].forceOptions = false;
                        delete g_Player[param1].retryTimer;
                        g_Player[param1].ClearRetryTimerRef();
                    }
                }
                else
                {
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();
                }
            }
            case MenuCancel_ExitBack, MenuCancel_NoDisplay:
            {
                if (!hadOptions)
                {
                    /* Re-queue informational panels if the client engine could not display the
                     * panel yet, without scheduling a kick if display attempts are exhausted. */
                    if (g_PluginState.showOnJoin && !g_PluginState.intermissionCalled && !g_Player[param1].kickPending)
                    {
                        g_Player[param1].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, false);
                    }
                    else
                    {
                        g_Player[param1].forceOptions = false;
                        delete g_Player[param1].retryTimer;
                        g_Player[param1].ClearRetryTimerRef();
                    }
                }
                else if (!g_PluginState.intermissionCalled && !g_Player[param1].kickPending)
                {
                    /* Match MenuCancel_Interrupted: only retry or penalize automatic prompts while
                     * sm_showrules_showonjoin remains enabled, unless an admin forced the prompt. */
                    if (g_PluginState.showOnJoin || g_Player[param1].forceOptions)
                    {
                        g_Player[param1].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, g_PluginState.displayFailureKick);
                    }
                    else
                    {
                        g_Player[param1].forceOptions = false;
                        delete g_Player[param1].retryTimer;
                        g_Player[param1].ClearRetryTimerRef();
                    }
                }
                else
                {
                    g_Player[param1].forceOptions = false;
                    delete g_Player[param1].retryTimer;
                    g_Player[param1].ClearRetryTimerRef();
                }
            }
        }
        }
    }

    return 0;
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
    int client = GetClientOfUserId(userid);

    if (client <= 0 || !IsClientInGame(client) || IsClientInKickQueue(client))
    {
        return Plugin_Stop;
    }

    if (g_Player[client].retryTimer != timer)
    {
        return Plugin_Stop;
    }

    if (!g_PluginState.enabled || g_PluginState.intermissionCalled)
    {
        g_Player[client].ClearRetryTimerRef();
        g_Player[client].forceOptions = false;
        return Plugin_Stop;
    }

    /* Cache GetClientTeam() once per timer tick to avoid duplicate C++ native calls. */
    int clientTeam = GetClientTeam(client);

    /* Only query GetClientMenu() once the client has joined a team (including Spectator)
     * so unassigned players on team 0 do not incur a C++ native call every poll tick.
     * If the client is viewing our own voluntary (!rules) panel, dismiss it so the
     * mandatory prompt can take over immediately instead of counting failed attempts. */
    MenuSource currentMenu = (clientTeam != 0) ? GetClientMenu(client) : MenuSource_None;
    if (clientTeam != 0 &&
        (currentMenu == MenuSource_None || (currentMenu == MenuSource_Normal && g_Player[client].voluntaryActive)))
    {
        /* ShowRulesMenu() natively supersedes an active voluntary (!rules) panel on
         * Panel.Send() success while preserving voluntaryActive if Panel.Send() fails,
         * preventing subsequent timer ticks from misidentifying our own open panel. */
        g_Player[client].deferredGraceTick = false;
        g_PanelRenderer.SendToClient(client, false, true);

        /* If ShowRulesMenu() succeeded, mandatoryActive is now true. Stop the
         * repeating retry timer immediately so subsequent ticks do not mistake
         * our own active rules panel for a competing menu and kick the client. */
        if (g_Player[client].mandatoryActive)
        {
            g_Player[client].ClearRetryTimerRef();
            return Plugin_Stop;
        }

        return (g_Player[client].retryTimer == timer) ? Plugin_Continue : Plugin_Stop;
    }

    /* Consume the one-time grace tick for deferred admin prompts without incrementing displayCount. */
    if (g_Player[client].deferredGraceTick)
    {
        g_Player[client].deferredGraceTick = false;
        return Plugin_Continue;
    }

    /* If the player returned to the team-selection screen (team 0) during a 0.1s
     * fast-reprompt tick, switch back to the normal 3.0s polling interval before
     * counting a failed attempt so they are not kicked in 0.1s while picking a team. */
    if (g_Player[client].fastRetry && clientTeam == 0)
    {
        g_Player[client].StartRetryTimer(false, 3.0);
        return Plugin_Stop;
    }

    bool kickOnFail = g_PluginState.displayFailureKick && (g_PluginState.showMenuOptions || g_Player[client].forceOptions);
    g_Player[client].HandleDisplayAttemptFailed(g_PluginState.displayAttempts, kickOnFail, false);

    /* If this tick ran on a 0.1s fast-reprompt timer and the menu slot is busy,
     * reset the repeating interval back to the standard 3.0s polling cadence so
     * remaining attempts are not exhausted in sub-second bursts. */
    if (g_Player[client].retryTimer == timer && g_Player[client].fastRetry)
    {
        g_Player[client].StartRetryTimer(false, 3.0);
        return Plugin_Stop;
    }

    return (g_Player[client].retryTimer == timer) ? Plugin_Continue : Plugin_Stop;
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
    int client = GetClientOfUserId(userid);

    if (client <= 0 || client > MaxClients)
    {
        return Plugin_Stop;
    }

    /* Ignore stale timer callbacks if kickTimer was superseded or cleared. */
    if (g_Player[client].kickTimer != timer)
    {
        return Plugin_Stop;
    }

    g_Player[client].kickTimer = null;
    bool wasFromFailure = g_Player[client].kickFromFailure;
    g_Player[client].kickPending = false;
    g_Player[client].kickFromFailure = false;

    if (wasFromFailure && !g_PluginState.displayFailureKick)
    {
        return Plugin_Stop;
    }

    /* Abort any pending delayed kick if map-end intermission started during the 0.5s delay window. */
    if (IsClientInGame(client) && !IsClientInKickQueue(client) && g_PluginState.enabled && !g_PluginState.intermissionCalled)
    {
        /* Sanitize player name, resolve validated Steam2 ID, and record admin audit log entry */
        char safeClientName[MAX_NAME_LENGTH];
        bool nameReady = false;
        g_Sanitizer.FormatSafeClientName(client, safeClientName, sizeof(safeClientName), nameReady);

        /* Leave authId uninitialized on the VM stack; populated by GetClientAuthId or fallback. */
        char authId[32];
        /* GetClientAuthId(..., validate = true) checks backend Steam validation directly. */
        if (!GetClientAuthId(client, AuthId_Steam2, authId, sizeof(authId), true))
        {
            authId = "STEAM_ID_PENDING";
        }
        LogAction(0, client, "Kicked \"%s<%d><%s>\" (rules agreement declined or timed out)", safeClientName, userid, authId);
        /* Bound and UTF-8 sanitize the translated kick reason within Source's
         * ~255-byte SVC_Disconnect message limit before disconnecting the client. */
        char kickReason[250];
        int reasonLen = FormatEx(kickReason, sizeof(kickReason), "%T", "Player disagrees to rules", client);
        /* Always validate trailing UTF-8 byte boundaries so custom or truncated
         * translation phrases never send invalid UTF-8 in SVC_Disconnect. */
        if (reasonLen > 0)
        {
            reasonLen = g_Sanitizer.TrimIncompleteUtf8(kickReason, 0, reasonLen);
            g_Sanitizer.SanitizePanelText(kickReason, reasonLen);
        }
        KickClient(client, "%s", kickReason);
        if (g_TranslationCache.logKickPhraseExists)
        {
            LogMessage("%t %s", "Log kick message", safeClientName);
        }
        else
        {
            LogMessage("Kicked player %s (disagreed with rules).", safeClientName);
        }
    }

    return Plugin_Stop;
}
