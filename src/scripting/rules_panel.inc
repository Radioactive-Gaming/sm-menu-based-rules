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
 * @file        src/scripting/rules_panel.inc
 * @brief       Paginated radio-panel builder, HUD suppression verifier, and
 *              menu interaction handler for Menu Based Rules v3.0.0.
 *
 * @version     3.0.0
 * @copyright   Radioactive Gaming
 * License:     GPL-3.0-or-later
 */

#if defined _rules_panel_included
    #endinput
#endif
#define _rules_panel_included /**< Include guard for rules_panel.inc. */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <rg_utf8>
#include "rules_state.inc"

/**
 * Computes safe per-page line boundaries within Source's 511-byte radio panel budget.
 *
 * @param ruleLines         Translated rule strings indexed 0..MAX_RULE_LINES-1.
 * @param singlePageBudget  Available payload bytes when pagination items are omitted.
 * @param pagedBudget       Available payload bytes when Back/Next items are included.
 * @param pageStartLine     Output start line index per page.
 * @param pageEndLine       Output end line index per page.
 * @return                  Total number of pages (at least 1).
 */
int BuildPaginatedRules(
    char ruleLines[MAX_RULE_LINES][MAX_RULE_LINE_LENGTH],
    int singlePageBudget,
    int pagedBudget,
    int pageStartLine[MAX_PANEL_PAGES],
    int pageEndLine[MAX_PANEL_PAGES]
)
{
    int totalRuleBytes = 0;
    for (int i = 0; i < MAX_RULE_LINES; i++)
    {
        if (ruleLines[i][0] != '\0')
        {
            totalRuleBytes += strlen(ruleLines[i]) + 4;
        }
    }

    int effectiveBudget = (totalRuleBytes <= singlePageBudget) ? singlePageBudget : pagedBudget;
    if (effectiveBudget < 64)
    {
        effectiveBudget = 64;
    }

    int totalPages = 0;
    int currentBytes = 0;
    bool hasLineOnPage = false;

    for (int i = 0; i < MAX_RULE_LINES; i++)
    {
        if (ruleLines[i][0] == '\0')
        {
            continue;
        }

        int lineLen = strlen(ruleLines[i]) + 4;
        if (lineLen > effectiveBudget)
        {
            int safeCut = effectiveBudget - 4;
            ruleLines[i][safeCut] = '\0';
            RG_Utf8_TrimIncomplete(ruleLines[i], 0, safeCut);
            lineLen = strlen(ruleLines[i]) + 4;
        }

        if (!hasLineOnPage)
        {
            if (totalPages >= MAX_PANEL_PAGES)
            {
                break;
            }
            pageStartLine[totalPages] = i;
            pageEndLine[totalPages]   = i;
            currentBytes              = lineLen;
            hasLineOnPage             = true;
        }
        else if ((currentBytes + lineLen) <= effectiveBudget)
        {
            pageEndLine[totalPages] = i;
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
            pageStartLine[totalPages] = i;
            pageEndLine[totalPages]   = i;
            currentBytes              = lineLen;
            hasLineOnPage             = true;
        }
    }

    if (hasLineOnPage)
    {
        totalPages++;
    }

    if (totalPages <= 0)
    {
        totalPages       = 1;
        pageStartLine[0] = 0;
        pageEndLine[0]   = -1;
    }

    return totalPages;
}

/**
 * Formats and sends the translated rules radio panel to a client.
 *
 * @param client     Target client index.
 * @param voluntary  True if opened voluntarily via !rules / /rules (Close button only).
 */
void ShowRulesPanel(int client, bool voluntary = false)
{
    if (voluntary && g_Player[client].phase != Phase_Idle)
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

    bool showOptions = g_Player[client].adminForced || (g_Plugin.showMenuOptions && !voluntary);

    FormatEx(title, sizeof(title), "%T", "Rules menu title", client);
    FormatEx(optionNext, sizeof(optionNext), "%T", "Next", client);
    FormatEx(optionBack, sizeof(optionBack), "%T", "Back", client);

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

    for (int i = 0; i < MAX_RULE_LINES; i++)
    {
        FormatEx(phrase, sizeof(phrase), "Rule Line %d", i + 1);
        if (TranslationPhraseExists(phrase))
        {
            FormatEx(ruleLines[i], MAX_RULE_LINE_LENGTH, "%T", phrase, client);
        }
        else
        {
            ruleLines[i][0] = '\0';
        }
    }

    int singlePageBudget = MAX_PANEL_PAYLOAD - baseReservedBytes;
    int pagedBudget      = singlePageBudget - (strlen(optionNext) + strlen(optionBack) + 24);
    int pageStartLine[MAX_PANEL_PAGES];
    int pageEndLine[MAX_PANEL_PAGES];
    int totalPages = BuildPaginatedRules(ruleLines, singlePageBudget, pagedBudget, pageStartLine, pageEndLine);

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
        if (ruleLines[lineIdx][0] != '\0')
        {
            panel.DrawText(ruleLines[lineIdx]);
        }
    }

    if (showOptions)
    {
        panel.DrawText(question);
    }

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

    if (showOptions)
    {
        panel.CurrentKey = 9;
        panel.DrawItem(optionSecondary);
    }

    float nowEngine = GetEngineTime();
    g_Player[client].replacingPanel  = true;
    g_Player[client].panelHadOptions = showOptions;
    if (!voluntary)
    {
        g_Player[client].phase = showOptions ? Phase_PanelOpen : Phase_Idle;
        if (showOptions && g_Player[client].firstPromptTime <= 0.0)
        {
            g_Player[client].firstPromptTime = nowEngine;
        }
    }
    g_Player[client].menuShownTime    = nowEngine;
    g_Player[client].panelDisplayTime = g_Plugin.menuTime;

    bool sent = panel.Send(client, MenuHandler_RulesPanel, g_Plugin.menuTime);
    g_Player[client].replacingPanel = false;
    delete panel;

    if (voluntary)
    {
        return;
    }

    if (sent)
    {
        if (g_Player[client].phase == Phase_KickPending && g_Player[client].kickReason != Kick_Disagree)
        {
            g_Player[client].CancelKick();
        }
    }
    else if (!g_Plugin.intermissionCalled && IsServerProcessing())
    {
        bool alreadyHandled = (showOptions && g_Player[client].phase != Phase_PanelOpen);
        g_Player[client].panelHadOptions = false;
        if (!alreadyHandled)
        {
            HandlePanelDisplayFailure(client, showOptions);
        }
    }
    else
    {
        g_Player[client].QueuePrompt(3.0, true);
    }
}

/**
 * Dispatches an asynchronous QueryClientConVar check for cl_showtextmsg.
 *
 * @param client  Client index to query.
 */
void QueryClientHudTextMsg(int client)
{
    g_Player[client].hudChecked       = false;
    g_Player[client].awaitingHudQuery = true;
    QueryCookie cookie = QueryClientConVar(client, "cl_showtextmsg", OnQueryShowTextMsg);
    g_Player[client].hudQueryCookie   = cookie;
    if (cookie == QUERYCOOKIE_FAILED)
    {
        g_Player[client].awaitingHudQuery = false;
        g_Player[client].hudChecked       = true;
        g_Player[client].hudSuppressed    = false;
    }
}

/**
 * Unified state-machine handler for panel.Send() failures and MenuCancel_NoDisplay.
 *
 * @param client               Client index whose rules panel failed to display.
 * @param hadOptions           True if the failed panel required Agree/Disagree options.
 * @param checkValidAgreement  True to abort retries if a valid agreement already exists.
 */
void HandlePanelDisplayFailure(int client, bool hadOptions, bool checkValidAgreement = false)
{
    if (!g_Player[client].storageLoaded)
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    if (g_Plugin.storageDegraded || IsClientRulesExempt(client) || (!g_Plugin.showOnJoin && !g_Player[client].adminForced))
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (checkValidAgreement &&
        !g_Player[client].adminForced &&
        g_Player[client].HasValidAgreement(GetTime(), g_Plugin.expiration))
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (g_Plugin.intermissionCalled)
    {
        if (g_Player[client].adminForced)
        {
            g_Player[client].QueuePrompt(3.0, true);
        }
        else
        {
            g_Player[client].ResetPrompt();
        }
        return;
    }

    if (!IsServerProcessing() || !ShouldCountDisplayFailure(client) || GetClientMenu(client) != MenuSource_None)
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    g_Player[client].phase = Phase_HudVerify;
    g_Player[client].displayCount++;

    int requiredAttempts = (g_Player[client].hudWarningSent && g_Plugin.displayAttempts < 3)
                           ? 3
                           : g_Plugin.displayAttempts;
    if (g_Player[client].displayCount < requiredAttempts)
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    if (!g_Player[client].hudWarningSent)
    {
        g_Player[client].displayCount   = 0;
        g_Player[client].hudWarningSent = true;
        g_Player[client].hudSuppressed  = false;
        QueryClientHudTextMsg(client);

        if (IsClientInGame(client))
        {
            PrintToChat(client, "[SM] %t", "Rules display failed warning");
        }

        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    if (g_Player[client].awaitingHudQuery)
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    if (!g_Player[client].hudChecked || !g_Player[client].hudSuppressed)
    {
        g_Player[client].displayCount = 0;
        QueryClientHudTextMsg(client);
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    bool wasAdminForced = g_Player[client].adminForced;
    g_Player[client].ResetPrompt();

    if (g_Plugin.displayFailureKick &&
        hadOptions &&
        g_Plugin.showMenuOptions &&
        !wasAdminForced &&
        !IsClientRulesExempt(client))
    {
        g_Player[client].ScheduleKick(Kick_DisplayFailure, 0.5);
    }
}

/**
 * Evaluates whether a slot 9 (Disagree) selection occurred under an accidental
 * gameplay condition.
 *
 * @param client          Client index.
 * @param nowEngine       Current engine timestamp.
 * @param wasAdminForced  True if triggered manually via sm_showrules.
 * @return                True if slot 9 should be treated as potentially accidental.
 */
bool IsAccidentalDisagreePress(int client, float nowEngine, bool wasAdminForced)
{
    if ((nowEngine - g_Player[client].menuShownTime) < 2.0)
    {
        return true;
    }

    if (wasAdminForced)
    {
        return false;
    }

    int actionMask = (IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT |
                      IN_JUMP | IN_DUCK | IN_USE | IN_RELOAD |
                      IN_SPEED | IN_WALK | IN_ATTACK | IN_ATTACK2 |
                      IN_ATTACK3 | IN_ALT1 | IN_ALT2 | IN_ZOOM |
                      IN_WEAPON1 | IN_WEAPON2 | IN_GRENADE1 |
                      IN_GRENADE2 | IN_SCORE);

    return (g_Player[client].combatUntilTime > nowEngine ||
            (g_Player[client].lastWeaponSelectTime > 0.0 && (nowEngine - g_Player[client].lastWeaponSelectTime) <= 1.5) ||
            (GetClientButtons(client) & actionMask) != 0 ||
            (g_Player[client].lastChatTime > 0.0 && (nowEngine - g_Player[client].lastChatTime) <= 2.0) ||
            GetClientTeam(client) <= 1 ||
            !IsPlayerAlive(client) ||
            !IsClientReadyForMenu(client));
}

/**
 * Menu callback handling selections and cancellations on the rules radio panel.
 *
 * @param menu    Menu/Panel handle.
 * @param action  MenuAction type.
 * @param param1  Client index.
 * @param param2  Selected slot or MenuCancel reason.
 * @return        0.
 */
public int MenuHandler_RulesPanel(Menu menu, MenuAction action, int param1, int param2)
{
    if (param1 <= 0 || param1 > MaxClients || !g_Plugin.enabled)
    {
        return 0;
    }

    if (g_Player[param1].replacingPanel && action == MenuAction_Cancel && param2 == MenuCancel_Interrupted)
    {
        return 0;
    }

    if (!IsClientInGame(param1))
    {
        g_Player[param1].ResetPrompt();
        return 0;
    }

    if (!g_Player[param1].adminForced && IsClientRulesExempt(param1))
    {
        g_Player[param1].ResetPrompt();
        return 0;
    }

    bool isMandatoryOpen = (g_Player[param1].phase == Phase_PanelOpen || g_Player[param1].adminForced);

    if (!isMandatoryOpen && action == MenuAction_Select && (param2 == 6 || param2 == 7))
    {
        g_Player[param1].currentPage += (param2 == 7) ? 1 : -1;
        ShowRulesPanel(param1, true);
        return 0;
    }

    if (!isMandatoryOpen)
    {
        int now = GetTime();
        bool panelOfferedAgree = g_Player[param1].panelHadOptions;
        g_Player[param1].panelHadOptions = false;
        g_Player[param1].currentPage     = 0;
        g_Player[param1].adminForced     = false;

        if (action == MenuAction_Select && param2 == 4 && panelOfferedAgree &&
            g_Player[param1].phase == Phase_KickPending)
        {
            float nowEngine = GetEngineTime();
            g_Player[param1].hasActed      = true;
            g_Player[param1].sessionActed  = true;
            g_Player[param1].lastInputTime = nowEngine;
            RecordClientAgreement(param1, now);
            g_Player[param1].ResetPrompt();
        }
        return 0;
    }

    if (action == MenuAction_Select)
    {
        float nowEngine = GetEngineTime();
        g_Player[param1].hasActed      = true;
        g_Player[param1].sessionActed  = true;
        g_Player[param1].lastInputTime = nowEngine;

        if (param2 == 6 || param2 == 7)
        {
            g_Player[param1].currentPage += (param2 == 7) ? 1 : -1;
            g_Player[param1].displayCount = 0;
            ShowRulesPanel(param1, false);
            return 0;
        }

        bool hadOptions     = g_Player[param1].panelHadOptions;
        bool wasAdminForced = g_Player[param1].adminForced;
        g_Player[param1].ResetPrompt(wasAdminForced);

        if (!hadOptions)
        {
            if (param2 == 4)
            {
                g_Player[param1].adminForced = false;
            }
            return 0;
        }

        if (param2 == 4)
        {
            g_Player[param1].adminForced = false;
            RecordClientAgreement(param1, GetTime(), wasAdminForced);
            return 0;
        }

        if (param2 == 9)
        {
            if (g_Plugin.intermissionCalled || IsClientControlsFrozen(param1))
            {
                return 0;
            }

            if (IsAccidentalDisagreePress(param1, nowEngine, wasAdminForced) &&
                (wasAdminForced || g_Player[param1].exitDismissCount < 1))
            {
                g_Player[param1].exitDismissCount++;
                RequeueMandatoryPrompt(param1);
                return 0;
            }

            g_Player[param1].adminForced = false;
            Audit_LogPlayerAction(param1, "deny", "explicit_no");
            bool isExempt = IsClientRulesExempt(param1);

            if (!isExempt && g_Plugin.showMenuOptions && (g_Plugin.showOnJoin || wasAdminForced))
            {
                AnnouncePublicDisagreement(param1);
            }

            if (!wasAdminForced && !isExempt && g_Plugin.showOnJoin && g_Plugin.showMenuOptions)
            {
                g_Player[param1].ScheduleKick(Kick_Disagree, 0.5);
            }
            return 0;
        }

        if (!g_Plugin.intermissionCalled)
        {
            HandleMandatoryDismissal(param1, wasAdminForced);
        }
        return 0;
    }

    if (action == MenuAction_Cancel)
    {
        bool hadOptions     = g_Player[param1].panelHadOptions;
        bool wasAdminForced = g_Player[param1].adminForced;
        g_Player[param1].panelHadOptions = false;

        switch (param2)
        {
            case MenuCancel_Disconnected:
            {
                g_Player[param1].ResetPrompt();
            }
            case MenuCancel_Timeout:
            {
                HandlePanelTimeoutCancel(param1, hadOptions, wasAdminForced);
            }
            case MenuCancel_Interrupted, MenuCancel_ExitBack:
            {
                if (param2 == MenuCancel_ExitBack)
                {
                    g_Player[param1].displayCount = 0;
                }
                if (hadOptions || (g_Plugin.intermissionCalled && wasAdminForced))
                {
                    g_Player[param1].QueuePrompt(3.0, false);
                }
                else
                {
                    g_Player[param1].ResetPrompt();
                }
            }
            case MenuCancel_Exit:
            {
                g_Player[param1].displayCount = 0;
                if (!g_Plugin.intermissionCalled &&
                    hadOptions &&
                    g_Plugin.showMenuOptions &&
                    (g_Plugin.showOnJoin || wasAdminForced) &&
                    (wasAdminForced || !g_Player[param1].HasValidAgreement(GetTime(), g_Plugin.expiration)))
                {
                    HandleMandatoryDismissal(param1, wasAdminForced);
                }
                else
                {
                    g_Player[param1].ResetPrompt();
                }
            }
            case MenuCancel_NoDisplay:
            {
                HandlePanelDisplayFailure(param1, hadOptions, true);
            }
        }
    }

    return 0;
}

/**
 * Enforces the 3-dismissal cap on mandatory rules prompts (re-queuing up to 3
 * times and treating the 4th dismissal as an explicit refusal).
 *
 * @param client          Client index.
 * @param wasAdminForced  True if triggered manually via sm_showrules.
 */
void HandleMandatoryDismissal(int client, bool wasAdminForced)
{
    if (wasAdminForced || g_Player[client].exitDismissCount < 3)
    {
        g_Player[client].exitDismissCount++;
        RequeueMandatoryPrompt(client);
        return;
    }

    g_Player[client].ResetPrompt();
    if (!IsClientRulesExempt(client) && g_Plugin.showMenuOptions && g_Plugin.showOnJoin)
    {
        Audit_LogPlayerAction(client, "deny", "dismissal_cap");
        AnnouncePublicDisagreement(client);
        g_Player[client].ScheduleKick(Kick_Disagree, 0.5);
    }
}

/**
 * Evaluates MenuCancel_Timeout on a mandatory rules panel, deferring when
 * unready/AFK/combat/chatting or scheduling a timeout kick when confirmed active.
 *
 * @param client          Client index.
 * @param hadOptions      True if the timed-out panel required Agree/Disagree options.
 * @param wasAdminForced  True if the panel was manually triggered via sm_showrules.
 */
void HandlePanelTimeoutCancel(int client, bool hadOptions, bool wasAdminForced)
{
    if (g_Plugin.intermissionCalled && hadOptions)
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    if (g_Plugin.intermissionCalled ||
        !IsServerProcessing() ||
        !hadOptions ||
        !g_Plugin.showMenuOptions ||
        !g_Plugin.showOnJoin ||
        wasAdminForced)
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (IsClientRulesExempt(client) ||
        g_Player[client].HasValidAgreement(GetTime(), g_Plugin.expiration))
    {
        g_Player[client].ResetPrompt();
        return;
    }

    if (!g_Player[client].storageLoaded)
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    float nowEngine = GetEngineTime();
    int effectiveMenuTime = (g_Plugin.menuTime > g_Player[client].panelDisplayTime)
                            ? g_Plugin.menuTime
                            : g_Player[client].panelDisplayTime;
    float minRequiredDisplay = (effectiveMenuTime > 10) ? float(effectiveMenuTime) : 10.0;
    float elapsedPromptTime  = (g_Player[client].firstPromptTime > 0.0)
                               ? (nowEngine - g_Player[client].firstPromptTime)
                               : (nowEngine - g_Player[client].menuShownTime);

    bool recentlyActive = (g_Player[client].lastInputTime > 0.0 &&
                           (nowEngine - g_Player[client].lastInputTime) <= 5.0);
    bool activeGameplayReady = (GetClientTeam(client) > 1 &&
                                IsPlayerAlive(client) &&
                                g_Player[client].hasActed &&
                                recentlyActive);

    if (elapsedPromptTime < minRequiredDisplay ||
        !IsClientReadyForMenu(client) ||
        IsClientControlsFrozen(client) ||
        g_Player[client].combatUntilTime > nowEngine ||
        g_Player[client].ShouldDeferForChat(nowEngine) ||
        (!g_Player[client].sessionActed && !activeGameplayReady))
    {
        g_Player[client].QueuePrompt(3.0, false);
        return;
    }

    if (!g_Player[client].hudChecked || g_Player[client].hudSuppressed)
    {
        if (g_Player[client].hudWarningSent &&
            g_Player[client].hudChecked &&
            g_Player[client].hudSuppressed &&
            !g_Player[client].awaitingHudQuery)
        {
            g_Player[client].ResetPrompt();
            if (g_Plugin.displayFailureKick)
            {
                g_Player[client].ScheduleKick(Kick_DisplayFailure, 0.5);
            }
            return;
        }

        g_Player[client].displayCount = 0;
        bool wasHudChecked = g_Player[client].hudChecked;
        QueryClientHudTextMsg(client);

        if (!wasHudChecked || g_Plugin.displayFailureKick)
        {
            g_Player[client].QueuePrompt(3.0, false);
        }
        else
        {
            g_Player[client].ResetPrompt();
        }
        return;
    }

    g_Player[client].ResetPrompt();
    g_Player[client].ScheduleKick(Kick_Timeout, 0.5);
}

/**
 * QueryClientConVar callback inspecting cl_showtextmsg on clients whose rules
 * panel failed to render or timed out without interaction.
 *
 * @param cookie     Query cookie handle.
 * @param client     Client index.
 * @param result     ConVar query result status.
 * @param cvarName   Queried ConVar name ("cl_showtextmsg").
 * @param cvarValue  Client's current ConVar value string.
 */
public void OnQueryShowTextMsg(QueryCookie cookie, int client, ConVarQueryResult result, const char[] cvarName, const char[] cvarValue)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
    {
        return;
    }

    if (cookie == QUERYCOOKIE_FAILED || cookie != g_Player[client].hudQueryCookie)
    {
        return;
    }

    g_Player[client].hudQueryCookie = QUERYCOOKIE_FAILED;
    if (!g_Player[client].awaitingHudQuery ||
        g_Player[client].HasValidAgreement(GetTime(), g_Plugin.expiration))
    {
        g_Player[client].awaitingHudQuery = false;
        return;
    }
    g_Player[client].awaitingHudQuery = false;

    if (result == ConVarQuery_Okay)
    {
        bool suppressed = (StringToInt(cvarValue) == 0);
        g_Player[client].hudSuppressed = suppressed;

        if (suppressed && g_Player[client].hudWarningSent && !g_Plugin.displayFailureKick)
        {
            g_Player[client].ResetPrompt();
            return;
        }

        g_Player[client].hudChecked = true;
        if (!suppressed)
        {
            g_Player[client].hudWarningSent = false;
        }
        else if (!g_Player[client].hudWarningSent)
        {
            g_Player[client].displayCount   = 0;
            g_Player[client].hudWarningSent = true;
            PrintToChat(client, "[SM] %t", "Rules display failed warning");
        }
    }
    else
    {
        g_Player[client].hudChecked    = true;
        g_Player[client].hudSuppressed = false;
    }
}
