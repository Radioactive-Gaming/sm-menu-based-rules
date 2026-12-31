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
 * @file        src/scripting/rules_storage.inc
 * @brief       SteamID64-keyed storage backend supporting local SQLite3 (with
 *              WAL mode for sidecar sync) and remote MariaDB/PostgreSQL with
 *              strict least-privilege runtime permissions and fail-open alerting.
 *
 * @version     3.0.0
 * @copyright   Radioactive Gaming
 * License:     GPL-3.0-or-later
 */

#if defined _rules_storage_included
    #endinput
#endif
#define _rules_storage_included /**< Include guard for rules_storage.inc. */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dbi>
#include "rules_state.inc"

/**
 * Validates that a string is a 17-to-20 digit numeric SteamID64 identifier.
 *
 * @param steamId64  Candidate SteamID64 string.
 * @return           True if valid numeric SteamID64.
 */
bool Storage_IsValidSteamId64(const char[] steamId64)
{
    int len = strlen(steamId64);
    if (len < 17 || len > 20)
    {
        return false;
    }

    for (int i = 0; i < len; i++)
    {
        if (steamId64[i] < '0' || steamId64[i] > '9')
        {
            return false;
        }
    }

    return true;
}

/**
 * Logs a storage outage or query error and sends a rate-limited alert (max once
 * per 60 seconds) to connected administrators while failing open.
 *
 * @param reason  Human-readable diagnostic context.
 * @param detail  Database driver error string.
 */
void Storage_ReportFailure(const char[] reason, const char[] detail)
{
    g_Plugin.storageDegraded = true;
    LogError("[Menu Based Rules] Storage failure (%s): %s — failing open until storage recovers.", reason, detail);

    float nowEngine = GetEngineTime();
    if (g_Plugin.lastStorageAlertTime > 0.0 && (nowEngine - g_Plugin.lastStorageAlertTime) < 60.0)
    {
        return;
    }
    g_Plugin.lastStorageAlertTime = nowEngine;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) &&
            CheckCommandAccess(i, "sm_showrules", ADMFLAG_GENERIC, false))
        {
            PrintToChat(i, "[SM] Menu Based Rules storage error (%s). Join enforcement is paused; check SourceMod error logs.", reason);
        }
    }
}

/**
 * Clears the degraded storage flag and logs recovery when a query succeeds after
 * a prior outage.
 */
void Storage_MarkHealthy()
{
    if (g_Plugin.storageDegraded)
    {
        g_Plugin.storageDegraded = false;
        LogMessage("[INFO] Menu Based Rules storage connection recovered; join enforcement resumed.");
    }
}

/**
 * Initializes the configured storage backend ("sqlite" or "sql").
 * Local SQLite3 initializes WAL mode and its table automatically; remote SQL
 * invokes the stored procedure/function probe without direct table access.
 */
/**
 * Initializes the configured storage backend ("sqlite" or "sql") once per map
 * from OnConfigsExecuted() after all server/plugin .cfg files finish executing
 * (matching SourceMod's SM_ExecuteAllConfigs -> OnConfigsExecuted lifecycle).
 */
void Storage_Initialize()
{
    Storage_Close();
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].storageLoaded = false;
    }

    if (StrEqual(g_Plugin.storageMode, "sql", false))
    {
        if (!SQL_CheckConfig(g_Plugin.dbConfigName))
        {
            Storage_ReportFailure("missing databases.cfg entry", g_Plugin.dbConfigName);
            Storage_MarkAllConnectedClientsLoaded();
            return;
        }

        Database.Connect(Storage_OnSqlConnected, g_Plugin.dbConfigName);
        return;
    }

    char error[256];
    Database db = SQLite_UseDatabase(g_Plugin.sqliteDbName, error, sizeof(error));
    if (db == null)
    {
        Storage_ReportFailure("sqlite open failed", error);
        Storage_MarkAllConnectedClientsLoaded();
        return;
    }

    g_Plugin.db = db;
    g_Plugin.dbDriver = Driver_SQLite;

    Transaction txn = new Transaction();
    txn.AddQuery("PRAGMA journal_mode = WAL;");
    txn.AddQuery("PRAGMA synchronous = NORMAL;");
    txn.AddQuery("PRAGMA busy_timeout = 5000;");
    txn.AddQuery(
        "CREATE TABLE IF NOT EXISTS sm_rules_agreements ("
        ... "steamid64 VARCHAR(32) PRIMARY KEY NOT NULL, "
        ... "agreed_at INTEGER NOT NULL);"
    );
    db.Execute(txn, Storage_OnSqliteSchemaReady, Storage_OnSqliteSchemaError);
}

/**
 * Closes any active database handle and resets storage readiness state.
 */
void Storage_Close()
{
    delete g_Plugin.db;
    g_Plugin.dbReady  = false;
    g_Plugin.dbDriver = Driver_None;
}

/**
 * Transaction success callback confirming SQLite3 WAL and table initialization.
 *
 * @param db          Database handle.
 * @param data        Callback user data.
 * @param numQueries  Executed query count.
 * @param results     Result set array.
 * @param queryData   Per-query data array.
 */
public void Storage_OnSqliteSchemaReady(Database db, any data, int numQueries, DBResultSet[] results, any[] queryData)
{
    if (g_Plugin.db == null)
    {
        return;
    }

    g_Plugin.dbReady = true;
    Storage_MarkHealthy();
    Storage_LoadAllConnectedClients();
}

/**
 * Transaction failure callback when SQLite3 WAL or schema setup fails.
 *
 * @param db          Database handle.
 * @param data        Callback user data.
 * @param numQueries  Total queries in transaction.
 * @param error       SQLite error message.
 * @param failIndex   Index of failing query.
 * @param queryData   Per-query data array.
 */
public void Storage_OnSqliteSchemaError(Database db, any data, int numQueries, const char[] error, int failIndex, any[] queryData)
{
    Storage_Close();
    Storage_ReportFailure("sqlite schema init failed", error);
    Storage_MarkAllConnectedClientsLoaded();
}

/**
 * Asynchronous connection callback for remote MariaDB/MySQL or PostgreSQL.
 * Detects driver type and executes a read-only SELECT probe (zero DDL privileges).
 *
 * @param db     Connected Database handle, or null on failure.
 * @param error  Driver error message if connection failed.
 * @param data   Callback user data.
 */
public void Storage_OnSqlConnected(Database db, const char[] error, any data)
{
    if (!StrEqual(g_Plugin.storageMode, "sql", false))
    {
        delete db;
        return;
    }

    if (db == null)
    {
        Storage_ReportFailure("remote sql connect failed", error);
        Storage_MarkAllConnectedClientsLoaded();
        return;
    }

    char driverIdent[16];
    db.Driver.GetIdentifier(driverIdent, sizeof(driverIdent));

    if (StrEqual(driverIdent, "mysql", false))
    {
        g_Plugin.dbDriver = Driver_MySQL;
        db.SetCharset("utf8mb4");
    }
    else if (StrEqual(driverIdent, "pgsql", false))
    {
        g_Plugin.dbDriver = Driver_PgSQL;
        db.SetCharset("utf8");
    }
    else
    {
        delete db;
        Storage_ReportFailure("unsupported remote sql driver", driverIdent);
        Storage_MarkAllConnectedClientsLoaded();
        return;
    }

    g_Plugin.db = db;
    char probeQuery[128];
    if (g_Plugin.dbDriver == Driver_MySQL)
    {
        strcopy(probeQuery, sizeof(probeQuery), "CALL sp_rules_get_agreement('00000000000000000');");
    }
    else
    {
        strcopy(probeQuery, sizeof(probeQuery), "SELECT agreed_at FROM fn_rules_get_agreement('00000000000000000');");
    }
    db.Query(Storage_OnRemoteProbeComplete, probeQuery, 0);
}

/**
 * Stored-procedure probe callback verifying that sp_rules_* / fn_rules_*
 * exist and the remote SQL user holds EXECUTE permission before enforcement.
 *
 * @param db       Cloned database handle.
 * @param results  Probe result set, or null if routine/permissions are missing.
 * @param error    Database error message if probe failed.
 * @param data     Callback user data.
 */
public void Storage_OnRemoteProbeComplete(Database db, DBResultSet results, const char[] error, any data)
{
    if (g_Plugin.db == null)
    {
        return;
    }

    if (results == null)
    {
        Storage_Close();
        Storage_ReportFailure("remote table/SELECT check failed (provision sql/schema_*.sql first)", error);
        Storage_MarkAllConnectedClientsLoaded();
        return;
    }

    // Drain trailing MySQL status packets emitted by CALL before subsequent queries.
    if (g_Plugin.dbDriver == Driver_MySQL)
    {
        while (results.FetchMoreResults()) {}
    }

    g_Plugin.dbReady = true;
    Storage_MarkHealthy();
    Storage_LoadAllConnectedClients();
}

/**
 * Marks all connected human clients as storage-loaded in fail-open mode so
 * join evaluation completes cleanly without blocking or kicking players.
 */
void Storage_MarkAllConnectedClientsLoaded()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsValidHumanClient(i) && !g_Player[i].storageLoaded)
        {
            g_Player[i].storageLoaded = true;
            if (g_Player[i].adminChecked && !g_Player[i].hasCompletedJoinCheck)
            {
                EvaluateClientJoinRules(i);
            }
        }
    }
}

/**
 * Queues asynchronous agreement lookups for all connected human clients once
 * the database connection becomes ready.
 */
void Storage_LoadAllConnectedClients()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsValidHumanClient(i) && !g_Player[i].storageLoaded)
        {
            Storage_LoadClient(i);
        }
    }
}

/**
 * Captures the client's SteamID64 and queries their saved agreement timestamp.
 * Fails open if storage is degraded or not yet connected.
 *
 * @param client  Client index.
 */
void Storage_LoadClient(int client)
{
    if (!IsValidHumanClient(client))
    {
        return;
    }

    if (g_Player[client].steamId64[0] == '\0')
    {
        char auth64[32];
        if (!GetClientAuthId(client, AuthId_SteamID64, auth64, sizeof(auth64), true) ||
            !Storage_IsValidSteamId64(auth64))
        {
            g_Player[client].storageLoaded = true;
            if (g_Player[client].adminChecked && !g_Player[client].hasCompletedJoinCheck)
            {
                EvaluateClientJoinRules(client);
            }
            return;
        }
        strcopy(g_Player[client].steamId64, sizeof(g_Player[client].steamId64), auth64);
    }

    if (!g_Plugin.dbReady || g_Plugin.db == null)
    {
        if (g_Plugin.storageDegraded)
        {
            g_Player[client].storageLoaded = true;
            if (g_Player[client].adminChecked && !g_Player[client].hasCompletedJoinCheck)
            {
                EvaluateClientJoinRules(client);
            }
        }
        return;
    }

    char query[192];
    if (g_Plugin.dbDriver == Driver_MySQL)
    {
        g_Plugin.db.Format(
            query,
            sizeof(query),
            "CALL sp_rules_get_agreement('%s');",
            g_Player[client].steamId64
        );
    }
    else if (g_Plugin.dbDriver == Driver_PgSQL)
    {
        g_Plugin.db.Format(
            query,
            sizeof(query),
            "SELECT agreed_at FROM fn_rules_get_agreement('%s');",
            g_Player[client].steamId64
        );
    }
    else
    {
        g_Plugin.db.Format(
            query,
            sizeof(query),
            "SELECT agreed_at FROM sm_rules_agreements WHERE steamid64 = '%s' LIMIT 1;",
            g_Player[client].steamId64
        );
    }
    // SourceMod's TQueryOp retains a refcounted Database handle across async worker execution.
    g_Plugin.db.Query(Storage_OnClientLoaded, query, g_Player[client].EnsureUserId());
}

/**
 * Query callback hydrating a client's saved agreement timestamp from storage.
 * Fails open on query error so transient DB outages never cause false kicks.
 *
 * @param db       Cloned database handle.
 * @param results  Result set containing agreed_at, or null on query error.
 * @param error    Database error message if query failed.
 * @param userId   Target client UserID.
 */
public void Storage_OnClientLoaded(Database db, DBResultSet results, const char[] error, any userId)
{
    int client = GetClientOfUserId(view_as<int>(userId));
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || !IsValidHumanClient(client))
    {
        return;
    }

    if (results == null)
    {
        Storage_ReportFailure("select query failed", error);
        g_Player[client].storageLoaded = true;
        if (g_Player[client].adminChecked && !g_Player[client].hasCompletedJoinCheck)
        {
            EvaluateClientJoinRules(client);
        }
        return;
    }

    Storage_MarkHealthy();
    g_Player[client].storageLoaded = true;

    int now = GetTime();
    if (results.FetchRow())
    {
        int dbTimestamp = results.FetchInt(0);
        if (dbTimestamp > g_Player[client].agreedTimestamp && (dbTimestamp - now) <= 300)
        {
            g_Player[client].agreedTimestamp = dbTimestamp;
        }
    }

    // Drain trailing MySQL status packets emitted by CALL before subsequent queries.
    if (g_Plugin.dbDriver == Driver_MySQL)
    {
        while (results.FetchMoreResults()) {}
    }

    if (g_Player[client].adminChecked && !g_Player[client].hasCompletedJoinCheck)
    {
        EvaluateClientJoinRules(client);
    }
}

/**
 * Persists a client's rules agreement timestamp keyed on SteamID64 via
 * stored procedures/functions in SQL mode or parameterized SQLite upsert.
 *
 * @param client     Client index.
 * @param timestamp  Unix timestamp of acceptance.
 */
void Storage_SaveAgreement(int client, int timestamp)
{
    if (!IsValidHumanClient(client))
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

    if (!Storage_IsValidSteamId64(g_Player[client].steamId64))
    {
        return;
    }

    if (!g_Plugin.dbReady || g_Plugin.db == null)
    {
        Storage_ReportFailure("write skipped while disconnected", g_Plugin.storageMode);
        return;
    }

    char query[256];
    if (g_Plugin.dbDriver == Driver_MySQL)
    {
        g_Plugin.db.Format(
            query,
            sizeof(query),
            "CALL sp_rules_upsert_agreement('%s', %d);",
            g_Player[client].steamId64,
            timestamp
        );
    }
    else if (g_Plugin.dbDriver == Driver_PgSQL)
    {
        g_Plugin.db.Format(
            query,
            sizeof(query),
            "SELECT fn_rules_upsert_agreement('%s', %d);",
            g_Player[client].steamId64,
            timestamp
        );
    }
    else
    {
        g_Plugin.db.Format(
            query,
            sizeof(query),
            "INSERT INTO sm_rules_agreements (steamid64, agreed_at) VALUES ('%s', %d) ON CONFLICT (steamid64) DO UPDATE SET agreed_at = EXCLUDED.agreed_at;",
            g_Player[client].steamId64,
            timestamp
        );
    }

    g_Plugin.db.Query(Storage_OnAgreementSaved, query, g_Player[client].EnsureUserId());
}

/**
 * Query callback verifying agreement persistence and reporting write errors.
 *
 * @param db       Cloned database handle.
 * @param results  Result set handle, or null on write failure.
 * @param error    Database error message if write failed.
 * @param userId   Target client UserID.
 */
public void Storage_OnAgreementSaved(Database db, DBResultSet results, const char[] error, any userId)
{
    if (results == null)
    {
        Storage_ReportFailure("upsert query failed", error);
        return;
    }

    // Drain trailing MySQL status packets emitted by CALL before subsequent queries.
    if (g_Plugin.dbDriver == Driver_MySQL)
    {
        while (results.FetchMoreResults()) {}
    }

    Storage_MarkHealthy();
}
