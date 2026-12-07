#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <clientprefs>

////////////////////////////////////////////////////////////////////////////////
//
// VARIABLES
//
////////////////////////////////////////////////////////////////////////////////

#define LANGUAGE_LENGTH      3
#define LANGUAGE_CODE_LENGTH 3
#define PLUGIN_NAME          "Menu Based Rules"
#define PLUGIN_AUTHOR        "XARiUS, X8ETr1x, TheOGCaptainUndies"
#define PLUGIN_VERSION       "2.1.0"
#define PLUGIN_URL           "https://github.com/Radioactive-Gaming/sm-menu-based-rules/"
#define PLUGIN_DESC          "Display menu of rules to clients when they join a server, or by console command."

// CVar handles, defined in OnPluginStart().
ConVar  g_CvarEnabled;
ConVar  g_CvarMenuTime;
ConVar  g_CvarShowOnJoin;
ConVar  g_CvarShowToAdmins;
ConVar  g_CvarDisplayAttempts;
ConVar  g_CvarDisplayFailureKick;
ConVar  g_CvarShowMenuOptions;
ConVar  g_CvarExpiration;

// Variables used to change CVar handle values after AutoExecConfig()
bool    g_displayFailureKick;                   // Maps to g_CvarDisplayFailureKick.
bool    g_pluginEnabled;                        // Maps to g_CvarEnabled.
bool    g_showMenuOptions;                      // Maps to g_CvarShowMenuOptions.
bool    g_showOnJoin;                           // Maps to g_CvarShowOnJoin.
bool    g_showToAdmins;                         // Maps to g_CvarShowToAdmins.
int     g_displayAttempts;                      // Maps to g_CvarDisplayAttempts.
int     g_expiration;                           // Maps to g_CvarExpiration
int     g_menuTime;                             // Maps to g_CvarMenuTime.

// Player data
bool    g_CookieExists[MAXPLAYERS +1];             // Tracks if the timer cookie exists for the player.
bool    g_CookiesCached[MAXPLAYERS + 1];            // Tracks if the players cookies have been cached.
bool    g_IntermissionCalled;                   // Tracks if a player is intermission i.e. after a player has died and is waiting to spawn.
int     g_displayCount[MAXPLAYERS + 1];         // Tracks menu display retry attempts per client.
bool    g_VoluntaryView[MAXPLAYERS + 1];        // Tracks if the player opened the rules voluntarily.
Handle  g_RetryTimer[MAXPLAYERS + 1];           // Tracks active mandatory
Handle  g_cookie;                               // The read-only client cookie that sets an expiration time stamp.

// Menu and language settings
char    language[LANGUAGE_LENGTH];              // The language code of the server.
char    languageCode[LANGUAGE_CODE_LENGTH];     // Follows ISO 639 https://en.wikipedia.org/wiki/List_of_ISO_639_language_codes

////////////////////////////////////////////////////////////////////////////////
//
// ENUMS
//
////////////////////////////////////////////////////////////////////////////////

public Plugin myinfo = {

    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = PLUGIN_DESC,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL

};

////////////////////////////////////////////////////////////////////////////////
//
// MAIN
//
////////////////////////////////////////////////////////////////////////////////

public void OnPluginStart()
{
    // Load translation files
    LoadTranslations("common.phrases");
    LoadTranslations("showrules.phrases");
    LoadTranslations("showrulesdata.phrases");

    // Set the language for the translations
    int serverLanguage = GetServerLanguage();
    GetLanguageInfo(serverLanguage, languageCode, LANGUAGE_CODE_LENGTH, language, LANGUAGE_LENGTH);

    // Register a cookie for the time of rule acceptance.
    g_cookie = RegClientCookie("showrules", "Rules Agreement Timestamp", CookieAccess_Protected);

    // Late load support to ensure cookies are loaded for all players.
    for (int i = MaxClients; i > 0; --i)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || !AreClientCookiesCached(i))
        {
            continue;
        }

        OnClientCookiesCached(i);
    }

    // Set CVars
    CreateConVar("sm_showrules_version", PLUGIN_VERSION, "Menu Rules Version", FCVAR_SPONLY|FCVAR_REPLICATED|FCVAR_NOTIFY|FCVAR_DONTRECORD);
    g_CvarEnabled = CreateConVar("sm_showrules_enabled", "1", "Enable this plugin.  0 = Disabled.");
    g_CvarMenuTime = CreateConVar("sm_showrules_menutime", "120", "Time to display rules menu to client before dissolving (and kicking them).");
    g_CvarShowOnJoin = CreateConVar("sm_showrules_showonjoin", "1", "Display Rules menu to clients automatically upon joining the server.");
    g_CvarShowToAdmins = CreateConVar("sm_showrules_showtoadmins", "0", "On join, display menu to admins.");
    g_CvarDisplayAttempts = CreateConVar("sm_showrules_displayattempts", "20", "Number of times to attempt to display the rules menu. (3 second intervals)");
    g_CvarDisplayFailureKick = CreateConVar("sm_showrules_displayfailurekick", "1", "Kick the client if the rules cannot be displayed after defined display attempts.");
    g_CvarShowMenuOptions = CreateConVar("sm_showrules_showmenuoptions", "1", "Shows agree/disagree options instead of a single option to close the rules menu.");
    g_CvarExpiration = CreateConVar("sm_showrules_expiration", "24", "Number of hours before the previous terms agreement expires.");

    // Register server commands
    RegAdminCmd("sm_showrules", Command_AdminShowRules, ADMFLAG_KICK, "sm_showrules <#userid|name>");

    // Create hooks for custom CVar values
    HookConVarChange(g_CvarEnabled, OnSettingChanged);
    HookConVarChange(g_CvarMenuTime, OnSettingChanged);
    HookConVarChange(g_CvarShowOnJoin, OnSettingChanged);
    HookConVarChange(g_CvarShowToAdmins, OnSettingChanged);
    HookConVarChange(g_CvarDisplayAttempts, OnSettingChanged);
    HookConVarChange(g_CvarDisplayFailureKick, OnSettingChanged);
    HookConVarChange(g_CvarShowMenuOptions, OnSettingChanged);
    HookConVarChange(g_CvarExpiration, OnSettingChanged);

    // Hook TF2 round/game state events
    HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("teamplay_game_over", Event_GameOver, EventHookMode_PostNoCopy);
    HookEvent("tf_game_over", Event_GameOver, EventHookMode_PostNoCopy);

    // Listen for the rules command.
    AddCommandListener(Command_PlayerShowRules, "say");
    AddCommandListener(Command_PlayerShowRules, "say_team");

    // Execute the configuration
    AutoExecConfig(true);
    LogMessage("[INFO] Plugin loaded.");
}

public void OnConfigsExecuted()
{
    // Convert CVars to required data types.
    g_pluginEnabled = GetConVarBool(g_CvarEnabled);
    g_menuTime = GetConVarInt(g_CvarMenuTime);
    g_showOnJoin = GetConVarBool(g_CvarShowOnJoin);
    g_showToAdmins = GetConVarBool(g_CvarShowToAdmins);
    g_displayAttempts = GetConVarInt(g_CvarDisplayAttempts);
    g_displayFailureKick = GetConVarBool(g_CvarDisplayFailureKick);
    g_showMenuOptions = GetConVarBool(g_CvarShowMenuOptions);
    g_expiration = GetConVarInt(g_CvarExpiration) * 3600; // Convert from hours to seconds.
}

public void OnClientPostAdminCheck(int client)
{
    // Skip everything if the plugin is set to disabled.
    if (g_pluginEnabled == false)
    {
        return;
    }

    // Skip automatic rule display if disabled.
    if (g_showOnJoin ==  false)
    {
        return;
    }

    // Skip if it's a bot.
    if (IsFakeClient(client) == true)
    {
        return;
    }


    /*
    Check for a race condition with OnClientCookiesCached().

    This is unlikely as the client cookies on modern servers are typically
    cached far faster than the admin check completes. However, it is good to
    catch it regardless.
    */
    if (!g_CookiesCached[client] && AreClientCookiesCached(client))
    {
        OnClientCookiesCached(client);
    }

    // Skip if the player is an admin.
    if (g_showToAdmins == false)
    {
        AdminId adminID = GetUserAdmin(client);

        if (adminID != INVALID_ADMIN_ID)
        {
            bool isAdmin = GetAdminFlag(adminID, Admin_Generic, Access_Effective);

            if (isAdmin == true)
            {
                return;
            }
        }
    }

    // Check if the cookie hasn't expired.
    if (g_CookieExists[client] == true)
    {
        char cookie[255];
        GetClientCookie(client, g_cookie, cookie, sizeof(cookie));
        int cookieTimeStamp = StringToInt(cookie);
        int cookieAge = GetTime() - cookieTimeStamp;

        if (cookieAge < g_expiration)
        {
            return;
        }
    }

    delete g_RetryTimer[client];
    g_displayCount[client] = 0;
    g_RetryTimer[client] = CreateTimer(3.0, CheckForMenu, GetClientUserId(client), TIMER_REPEAT);

}

public void OnClientCookiesCached(int client)
{
    // Track that cookies have been cached.
    g_CookiesCached[client] = true;

    // Check for the timer expiration cookie.
    char cookie[255];
    GetClientCookie(client, g_cookie, cookie, sizeof(cookie));

    if (IsNullString(cookie) == true)
    {
        g_CookieExists[client] = false;
    }
    else if (IsNullString(cookie) == false)
    {
        g_CookieExists[client] = true;
    }
}

public void OnClientDisconnect(int client)
{
    g_CookieExists[client] = false;
    g_CookiesCached[client] = false;
    g_displayCount[client] = 0;
    g_VoluntaryView[client] = false;

    delete g_RetryTimer[client];
}

public void OnMapEnd()
{
    g_IntermissionCalled = false;
}

////////////////////////////////////////////////////////////////////////////////
//
// ACTIONS
//
////////////////////////////////////////////////////////////////////////////////

Action CheckForMenu(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);

    // Stop the repeating timer if the player disconnected.
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Stop;
    }

    if (g_IntermissionCalled)
    {
        g_RetryTimer[client] = INVALID_HANDLE;

        return Plugin_Stop;
    }

    // Wait until the player joins a team.
    if (GetClientTeam(client) <= 1)
    {
        return Plugin_Continue;
    }

    // If no menu is currently open, show the rules and stop retrying.
    if (GetClientMenu(client) == MenuSource_None)
    {
        g_displayCount[client] = 0;
        Show_Rules(client, false);
        g_RetryTimer[client] = INVALID_HANDLE;
        return Plugin_Stop;
    }

    // Increment attempts for this 3-second tick.
    g_displayCount[client]++;

    if (g_displayCount[client] >= g_displayAttempts)
    {
        g_displayCount[client] = 0;

        if (g_displayFailureKick)
        {
            CreateTimer(0.5, KickPlayer, userid);
        }

        g_RetryTimer[client] = INVALID_HANDLE;

        return Plugin_Stop;
    }

    return Plugin_Continue;
}

Action Command_AdminShowRules(int client, int args)
{
    // Check for the required number of arguments.
    if (args < 1)
    {
        ReplyToCommand(client, "[SM] Usage: sm_showrules <#userid|name>");

        return Plugin_Handled;
    }

    // Grab the first argument.
    char arg[65];
    GetCmdArg(1, arg, sizeof(arg));

    // Search for the player(s) based on the provided string.
    char target_name[MAX_TARGET_LENGTH];
    int target_list[MAXPLAYERS];
    bool tn_is_ml;

    int target_count = ProcessTargetString(
        arg,
        client,
        target_list,
        sizeof(target_list),
        COMMAND_FILTER_CONNECTED | COMMAND_FILTER_NO_BOTS,
        target_name,
        sizeof(target_name),
        tn_is_ml
    );

    // Return if there's no pattern match.
    if (target_count <= 0)
    {
        ReplyToTargetError(client, target_count);

        return Plugin_Handled;
    }

    int successCount = 0;


    // Loop through the results.
    for (int i = 0; i < target_count; i++)
    {

        int target = target_list[i];

        if (!IsClientInGame(target))
        {
            continue;
        }

        // Check the current menu status.
        if (GetClientMenu(target) == MenuSource_None)
        {
            delete g_RetryTimer[target];
            Show_Rules(target, false);
        }
        else
        {
            delete g_RetryTimer[target];
            g_displayCount[target] = 0;
            g_RetryTimer[target] = CreateTimer(3.0, CheckForMenu, GetClientUserId(target), TIMER_REPEAT);
        }

        successCount++;
    }

    if (successCount > 0)
    {
        ReplyToCommand(client, "[SM] %t %s", "Client Command Success", target_name);
    }

    return Plugin_Handled;

}

Action Command_PlayerShowRules(int client, const char[] command, int argc)
{
    if (!g_pluginEnabled || client <= 0 || !IsClientInGame(client) || argc < 1)
    {
        return Plugin_Continue;
    }

    char text[32];
    GetCmdArg(1, text, sizeof(text));
    TrimString(text);

    if (StrEqual(text, "!rules", false) || StrEqual(text, "/rules", false))
    {
        // Block voluntary view if a menu is already open or mandatory rules are pending
        if (GetClientMenu(client) != MenuSource_None || g_RetryTimer[client] != INVALID_HANDLE)
        {
            return (text[0] == '/') ? Plugin_Handled : Plugin_Continue;
        }

        Show_Rules(client, true);
        return (text[0] == '/') ? Plugin_Handled : Plugin_Continue;
    }

    return Plugin_Continue;
}

Action KickPlayer(Handle timer, any param1)
{
    char clientName[MAX_NAME_LENGTH];
    int client = GetClientOfUserId(param1);

    if (client > 0 && IsClientInGame(client) == true)
    {
        GetClientName(client, clientName, sizeof(clientName));
        KickClient(client, "%t", "Player disagrees to rules");
        LogMessage("%t %s", "Log kick message", clientName);
    }

    return Plugin_Handled;
}

Action Show_Rules(int client, bool voluntary = false)
{
    char title[128];
    char question[128];
    char yes[128];
    char no[128];
    char close[128];
    char ruleData[10][512];
    Handle panel = CreatePanel();
    g_VoluntaryView[client] = voluntary;

    // Format the content table for the menu.
    Format(title,       127, "%T", "Rules menu title", client);
    Format(question,    127, "%T", "Agree Question",   client);
    Format(yes,         127, "%T", "Yes Option",       client);
    Format(no,          127, "%T", "No Option",        client);
    Format(close,       127, "%T", "Close Option",     client);
    Format(ruleData[0], 512, "%T", "Rule Line 1",      client);
    Format(ruleData[1], 512, "%T", "Rule Line 2",      client);
    Format(ruleData[2], 512, "%T", "Rule Line 3",      client);
    Format(ruleData[3], 512, "%T", "Rule Line 4",      client);
    Format(ruleData[4], 512, "%T", "Rule Line 5",      client);
    Format(ruleData[5], 512, "%T", "Rule Line 6",      client);
    Format(ruleData[6], 512, "%T", "Rule Line 7",      client);
    Format(ruleData[7], 512, "%T", "Rule Line 8",      client);
    Format(ruleData[8], 512, "%T", "Rule Line 9",      client);
    Format(ruleData[9], 512, "%T", "Rule Line 10",     client);

    SetPanelTitle(panel, title);
    DrawPanelItem(panel, " ", ITEMDRAW_SPACER|ITEMDRAW_RAWLINE);

    // Check for valid rules in the configuration file.
    for (int i = 0; i <= 9; i++)
    {
        if (strlen(ruleData[i]) > 1)
        {
            DrawPanelText(panel, ruleData[i]);
        }
    }

    DrawPanelItem(panel, " ", ITEMDRAW_SPACER|ITEMDRAW_RAWLINE);

    if (g_showMenuOptions == true && !voluntary)
    {
        DrawPanelText(panel, question);
        DrawPanelItem(panel, " ", ITEMDRAW_SPACER|ITEMDRAW_RAWLINE);
        DrawPanelItem(panel, yes);
        DrawPanelItem(panel, no);
    }
    else
    {
        DrawPanelItem(panel, close);
    }

    SendPanelToClient(panel, client, PanelHandler, g_menuTime);
    CloseHandle(panel);

    return Plugin_Handled;
}

////////////////////////////////////////////////////////////////////////////////
//
// EVENTS
//
////////////////////////////////////////////////////////////////////////////////

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_IntermissionCalled = false;
}

void Event_GameOver(Event event, const char[] name, bool dontBroadcast)
{
    g_IntermissionCalled = true;
}


////////////////////////////////////////////////////////////////////////////////
//
// LOCAL FUNCTIONS
//
////////////////////////////////////////////////////////////////////////////////

void PanelHandler(Handle menu, MenuAction action, int param1, int param2)
{
    if (g_VoluntaryView[param1])
    {
        if (action == MenuAction_Select || action == MenuAction_Cancel)
        {
            g_VoluntaryView[param1] = false;
        }

        return;
    }

    if (action == MenuAction_Select)
    {
        if (param2 == 1)
        {
            // Save the timestamp cookie whether they clicked "Yes" or "Close"
            char timestamp[64];
            IntToString(GetTime(), timestamp, sizeof(timestamp));
            SetClientCookie(param1, g_cookie, timestamp);

            if (g_showMenuOptions)
            {
                PrintToChat(param1, "[SM] %t", "Player agrees to rules");
            }
        }
        else if (g_showMenuOptions)
        {
            // Only treat other selections as "Disagree" when options are enabled
            char clientName[MAX_NAME_LENGTH];
            GetClientName(param1, clientName, sizeof(clientName));
            PrintToChatAll("[SM] %s %t", clientName, "Player disagreed public");
            CreateTimer(0.5, KickPlayer, GetClientUserId(param1));
        }
    }

    if (action == MenuAction_Cancel)
    {
        // -1 = Client disconnected
        if (param2 == -1 || g_IntermissionCalled)
        {
            return;
        }
        // -5 = Menu Timeout (only kick if Agree/Disagree options are enabled)
        else if (param2 == -5 && g_showMenuOptions)
        {
            g_displayCount[param1] = 0;
            CreateTimer(0.5, KickPlayer, GetClientUserId(param1));
        }
        // -4 = Unable to display panel | -2 = Interrupted by another menu
        else if (param2 == -4 || param2 == -2)
        {
            delete g_RetryTimer[param1];
            g_displayCount[param1] = 0;
            g_RetryTimer[param1] = CreateTimer(3.0, CheckForMenu, GetClientUserId(param1), TIMER_REPEAT);
        }
    }
}


void OnSettingChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (convar == g_CvarMenuTime)
    {
        g_menuTime = convar.IntValue;

        return;
    }

    if (convar == g_CvarDisplayAttempts)
    {
        g_displayAttempts = convar.IntValue;

        return;
    }

    if (convar == g_CvarExpiration)
    {
        g_expiration = convar.IntValue * 3600;

        return;
    }

    if (convar == g_CvarEnabled)
    {

        g_pluginEnabled = convar.BoolValue;
        LogMessage("[INFO] Plugin %s.", g_pluginEnabled ? "enabled" : "disabled");

        return;
    }

    if (convar == g_CvarShowOnJoin)
    {
        g_showOnJoin = convar.BoolValue;
        LogMessage("[INFO] Rules on join %s.", g_showOnJoin ? "enabled" : "disabled");

        return;
    }

    if (convar == g_CvarShowToAdmins)
    {
        g_showToAdmins = convar.BoolValue;
        LogMessage("[INFO] Rules to admins %s.", g_showToAdmins ? "enabled" : "disabled");

        return;
    }

    if (convar == g_CvarDisplayFailureKick)
    {
        g_displayFailureKick = convar.BoolValue;
        LogMessage("[INFO] Display failure kick %s.", g_displayFailureKick ? "enabled" : "disabled");

        return;
    }

    if (convar == g_CvarShowMenuOptions)
    {
        g_showMenuOptions = convar.BoolValue;
        LogMessage("[INFO] Menu options %s.", g_showMenuOptions ? "enabled" : "disabled");

        return;
    }
}
