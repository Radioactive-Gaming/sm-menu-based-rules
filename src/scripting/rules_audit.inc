/**
 * @file        src/scripting/rules_audit.inc
 * @brief       NDJSON (.jsonl) sidecar audit logger recording interactive player
 *              rules acceptances and denials stamped with the server's own
 *              SteamID64 and UTC ISO-8601 timestamp.
 *
 * @version     3.0.0
 * @copyright   Radioactive Gaming
 * License:     GPL-3.0-or-later
 */

#if defined _rules_audit_included
    #endinput
#endif
#define _rules_audit_included /**< Include guard for rules_audit.inc. */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include "rules_state.inc"
#include "rules_storage.inc"

/**
 * Escapes control characters, quotes, and backslashes for safe JSON string output.
 *
 * @param src     Input string.
 * @param dest    Escaped output buffer.
 * @param maxlen  Output buffer capacity.
 */
void Audit_EscapeJsonString(const char[] src, char[] dest, int maxlen)
{
    int out = 0;
    for (int i = 0; src[i] != '\0' && out < maxlen - 1; i++)
    {
        char c = src[i];
        if (c == '"' || c == '\\')
        {
            if (out + 2 >= maxlen)
            {
                break;
            }
            dest[out++] = '\\';
            dest[out++] = c;
        }
        // SourcePawn VM LODB.I 1 zero-extends char bytes to 0..255 (vm/interpreter.cpp),
        // so UTF-8 bytes 0x80..0xFF remain >= 128 and pass through untouched.
        else if (c == '\n' || c == '\r' || c == '\t' || view_as<int>(c) < 0x20 || view_as<int>(c) == 0x7F)
        {
            if (out + 2 >= maxlen)
            {
                break;
            }
            dest[out++] = ' ';
        }
        else
        {
            dest[out++] = c;
        }
    }
    dest[out] = '\0';
}

/**
 * Resolves the server's unique identifier into outServerId. Uses explicit
 * sm_showrules_server_id if configured; otherwise queries and caches the game
 * server's SteamID64 via GetServerAuthId, falling back temporarily to
 * hostip:hostport until Steam server logon completes.
 *
 * @param outServerId  Output server identifier buffer.
 * @param maxlen       Output buffer capacity.
 */
void Audit_ResolveServerId(char[] outServerId, int maxlen)
{
    if (g_Plugin.serverId[0] != '\0')
    {
        strcopy(outServerId, maxlen, g_Plugin.serverId);
        return;
    }

    char serverAuth64[32];
    if (GetServerAuthId(AuthId_SteamID64, serverAuth64, sizeof(serverAuth64)) &&
        Storage_IsValidSteamId64(serverAuth64))
    {
        strcopy(g_Plugin.serverId, sizeof(g_Plugin.serverId), serverAuth64);
        strcopy(outServerId, maxlen, serverAuth64);
        return;
    }

    int ip   = (g_cvHostIp != null) ? g_cvHostIp.IntValue : 0;
    int port = (g_cvHostPort != null) ? g_cvHostPort.IntValue : 27015;
    FormatEx(
        outServerId,
        maxlen,
        "%d.%d.%d.%d:%d",
        (ip >>> 24) & 0xFF,
        (ip >>> 16) & 0xFF,
        (ip >>> 8) & 0xFF,
        ip & 0xFF,
        port
    );
}

/**
 * Appends a single NDJSON audit record for an interactive player rules decision
 * ("accept" or "deny") to the configured sidecar log file.
 *
 * @param client  Client index.
 * @param action  Decision type ("accept" or "deny").
 * @param source  Interaction context ("join_prompt", "admin_forced", "explicit_no", or "dismissal_cap").
 */
void Audit_LogPlayerAction(int client, const char[] action, const char[] source)
{
    if (g_Plugin.auditLogPath[0] == '\0' || client <= 0 || client > MaxClients || IsFakeClient(client))
    {
        return;
    }

    if (g_Player[client].steamId64[0] == '\0')
    {
        char auth64[32];
        if (GetClientAuthId(client, AuthId_SteamID64, auth64, sizeof(auth64), true) &&
            Storage_IsValidSteamId64(auth64))
        {
            strcopy(g_Player[client].steamId64, sizeof(g_Player[client].steamId64), auth64);
        }
    }

    char playerId[32];
    strcopy(playerId, sizeof(playerId), (g_Player[client].steamId64[0] != '\0') ? g_Player[client].steamId64 : "unknown");

    char rawServerId[64];
    char safeServerId[128];
    Audit_ResolveServerId(rawServerId, sizeof(rawServerId));
    Audit_EscapeJsonString(rawServerId, safeServerId, sizeof(safeServerId));

    int nowUnix = GetTime();
    char isoTime[32];
    FormatTime(isoTime, sizeof(isoTime), "%Y-%m-%dT%H:%M:%SZ", nowUnix);

    // sm_showrules_audit_log is a server-only ConVar (FCVAR_NONE); resolve directly beneath addons/sourcemod/.
    char resolvedPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, resolvedPath, sizeof(resolvedPath), "%s", g_Plugin.auditLogPath);

    File file = OpenFile(resolvedPath, "a");
    if (file == null)
    {
        LogError("[Menu Based Rules] Failed to open audit log '%s' for sidecar event (player=%s, action=%s).", resolvedPath, playerId, action);
        return;
    }

    file.WriteLine(
        "{\"timestamp\":\"%s\",\"unix_time\":%d,\"server_id\":\"%s\",\"steamid64\":\"%s\",\"action\":\"%s\",\"source\":\"%s\"}",
        isoTime,
        nowUnix,
        safeServerId,
        playerId,
        action,
        source
    );
    delete file;
}
