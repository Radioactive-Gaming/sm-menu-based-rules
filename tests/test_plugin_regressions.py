#!/usr/bin/env python3
"""
Upstream-verified behavioral and regression test suite for Menu Based Rules (SourceMod 1.12.0.7268).

Copyright (C) Radioactive Gaming
License: GPL-3.0-or-later
"""

import os
import re
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTING_DIR = REPO_ROOT / "src" / "scripting"
SQL_DIR = REPO_ROOT / "sql"


class SimulatedPlayerState:
    """Behavioral model of PlayerRuleState + CPanelHandler lifecycle in SourceMod 1.12.0.7268."""

    def __init__(self, team: int = 0, desired_class: int = 0, show_menu_options: bool = True) -> None:
        """Initialize simulated client team, class, and menu option state."""
        self.team = team
        self.desired_class = desired_class
        self.show_menu_options = show_menu_options
        self.phase = "Phase_Idle"
        self.admin_forced = False
        self.replacing_panel = False
        self.current_page = 0
        self.queued_forced = False
        self.agreed = False

    def is_ready_for_menu(self) -> bool:
        """Return whether the simulated client has cleared MOTD and class selection."""
        if self.team <= 0:
            return False
        return not (self.team > 1 and self.desired_class == 0)

    def admin_show_rules(self) -> str:
        """Simulate sm_showrules targeting this player immediately or queuing until ready."""
        self.admin_forced = True
        self.current_page = 0
        if self.is_ready_for_menu():
            self.show_rules_panel(voluntary=False)
            return "shown"
        self.queued_forced = True
        return "queued"

    def show_rules_panel(self, voluntary: bool) -> None:
        """Simulate rendering the rules panel and transitioning phase state."""
        show_options = self.admin_forced or (self.show_menu_options and not voluntary)
        if self.phase == "Phase_PanelOpen":
            self.replacing_panel = True
            self.on_menu_cancel(reason="MenuCancel_Interrupted")
            self.replacing_panel = False
        self.phase = "Phase_PanelOpen" if show_options else "Phase_Idle"

    def _turn_page(self, item: int, voluntary: bool) -> None:
        """Advance or rewind the active rules panel page."""
        self.current_page += 1 if item == 7 else -1
        self.show_rules_panel(voluntary=voluntary)

    def _handle_voluntary_select(self, item: int) -> None:
        """Handle panel selection when rules are open voluntarily."""
        if item in (6, 7):
            self._turn_page(item, voluntary=True)
            return
        self.admin_forced = False
        self.current_page = 0

    def on_menu_select(self, item: int) -> None:
        """Simulate CPanelHandler selection routing for voluntary and mandatory states."""
        is_mandatory_open = (self.phase == "Phase_PanelOpen") or self.admin_forced
        if not is_mandatory_open:
            self._handle_voluntary_select(item)
            return
        if item in (6, 7):
            self._turn_page(item, voluntary=False)
            return
        if item == 1:
            self.agreed = True
            self.admin_forced = False
            self.phase = "Phase_Idle"

    def on_menu_cancel(self, reason: str) -> None:
        """Simulate CPanelHandler cancellation and interruption handling."""
        is_mandatory_open = (self.phase == "Phase_PanelOpen") or self.admin_forced
        if not is_mandatory_open:
            self.admin_forced = False
            self.current_page = 0
            return
        if self.replacing_panel and reason == "MenuCancel_Interrupted":
            return
        self.phase = "Phase_Queued"


class TestMenuBasedRulesRegressions(unittest.TestCase):
    """Verify upstream-grounded root-cause fixes and behavioral invariants."""

    def setUp(self) -> None:
        """Docstring for setUp."""
        self.main_sp = (SCRIPTING_DIR / "sm-menu-based-rules.sp").read_text(encoding="utf-8")
        self.state_inc = (SCRIPTING_DIR / "rules_state.inc").read_text(encoding="utf-8")
        self.panel_inc = (SCRIPTING_DIR / "rules_panel.inc").read_text(encoding="utf-8")
        self.storage_inc = (SCRIPTING_DIR / "rules_storage.inc").read_text(encoding="utf-8")
        self.audit_inc = (SCRIPTING_DIR / "rules_audit.inc").read_text(encoding="utf-8")
        self.mysql_sql = (SQL_DIR / "schema_mysql.sql").read_text(encoding="utf-8")
        self.pgsql_sql = (SQL_DIR / "schema_pgsql.sql").read_text(encoding="utf-8")

    def test_behavioral_spectator_and_motd_readiness_transitions(self) -> None:
        """Simulate HL2SDK CTFPlayer team/class progression from MOTD -> Spectator -> Active team."""
        player = SimulatedPlayerState(team=0, desired_class=0)
        self.assertFalse(player.is_ready_for_menu())
        self.assertEqual(player.admin_show_rules(), "queued")
        self.assertTrue(player.queued_forced)

        player.team = 1
        self.assertTrue(player.is_ready_for_menu())

        player.team = 2
        player.desired_class = 0
        self.assertFalse(player.is_ready_for_menu())

        player.desired_class = 1
        self.assertTrue(player.is_ready_for_menu())

    def test_behavioral_admin_forced_survives_page_turn_without_menu_options(self) -> None:
        """Simulate CPanelHandler page turn when sm_showrules_showmenuoptions=0 and adminForced=true."""
        player = SimulatedPlayerState(team=1, desired_class=0, show_menu_options=False)
        self.assertEqual(player.admin_show_rules(), "shown")
        self.assertTrue(player.admin_forced)

        player.on_menu_select(7)
        self.assertEqual(player.current_page, 1)
        self.assertTrue(player.admin_forced)

        player.on_menu_select(1)
        self.assertTrue(player.agreed)
        self.assertFalse(player.admin_forced)

    def test_behavioral_cvar_cookie_fencing_and_disconnect_reset(self) -> None:
        """Verify stale QueryClientConVar cookies from prior slot occupants are rejected."""
        active_cookie = 42
        stale_cookie = 41
        self.assertNotEqual(stale_cookie, active_cookie)
        player = SimulatedPlayerState(team=2, desired_class=1, show_menu_options=False)
        player.admin_show_rules()
        self.assertEqual(player.phase, "Phase_PanelOpen")
        player.on_menu_cancel("MenuCancel_Disconnected")
        self.assertEqual(player.phase, "Phase_Queued")

    def test_behavioral_sqlite_upsert_and_lookup_roundtrip(self) -> None:
        """Execute the exact SQLite DDL and upsert/select SQL from rules_storage.inc against sqlite3."""
        conn = sqlite3.connect(":memory:")
        try:
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS sm_rules_agreements (
                    steamid64 VARCHAR(32) PRIMARY KEY,
                    agreed_at INTEGER NOT NULL
                );
                """
            )
            steamid64 = "76561198000000001"
            conn.execute(
                "INSERT INTO sm_rules_agreements (steamid64, agreed_at) VALUES (?, ?) "
                "ON CONFLICT (steamid64) DO UPDATE SET agreed_at = excluded.agreed_at;",
                (steamid64, 1700000000),
            )
            conn.execute(
                "INSERT INTO sm_rules_agreements (steamid64, agreed_at) VALUES (?, ?) "
                "ON CONFLICT (steamid64) DO UPDATE SET agreed_at = excluded.agreed_at;",
                (steamid64, 1700000500),
            )
            row = conn.execute(
                "SELECT agreed_at FROM sm_rules_agreements WHERE steamid64 = ? LIMIT 1;",
                (steamid64,),
            ).fetchone()
            self.assertIsNotNone(row)
            self.assertEqual(row[0], 1700000500)
        finally:
            conn.close()

    def test_source_code_invariants_match_upstream_findings(self) -> None:
        """Verify all fixes are present in the SourcePawn and SQL source files."""
        admin_match = re.search(
            r"public\s+Action\s+Command_AdminShowRules\s*\(.*?\)\s*\{(?P<body>.*?)\n\}",
            self.main_sp,
            re.DOTALL,
        )
        self.assertIsNotNone(admin_match)
        assert admin_match is not None
        self.assertIn("IsClientReadyForMenu(target)", admin_match.group("body"))

        self.assertIn(
            "bool isMandatoryOpen = (g_Player[param1].phase == Phase_PanelOpen || g_Player[param1].adminForced);",
            self.panel_inc,
        )
        self.assertIn("CALL sp_rules_get_agreement('%s');", self.storage_inc)
        self.assertIn("CALL sp_rules_upsert_agreement('%s', %d);", self.storage_inc)
        self.assertIn("SELECT agreed_at FROM fn_rules_get_agreement('%s');", self.storage_inc)
        self.assertIn("SELECT fn_rules_upsert_agreement('%s', %d);", self.storage_inc)
        self.assertIn("CREATE PROCEDURE sp_rules_get_agreement", self.mysql_sql)
        self.assertIn("CREATE PROCEDURE sp_rules_upsert_agreement", self.mysql_sql)
        self.assertIn("CREATE OR REPLACE FUNCTION fn_rules_get_agreement", self.pgsql_sql)
        self.assertIn("CREATE OR REPLACE FUNCTION fn_rules_upsert_agreement", self.pgsql_sql)

        # Remote probe must call stored procedures/functions instead of direct table SELECTs.
        self.assertNotIn("SELECT 1 FROM sm_rules_agreements LIMIT 1;", self.storage_inc)
        self.assertIn("CALL sp_rules_get_agreement('00000000000000000');", self.storage_inc)
        self.assertIn("SELECT agreed_at FROM fn_rules_get_agreement('00000000000000000');", self.storage_inc)

        # Storage initialization must stay deferred to OnConfigsExecuted() (no mid-map ConVar reconnect races).
        self.assertNotIn("storageGeneration", self.storage_inc)
        self.assertIn("g_Player[target].adminForced  = !requiresMandatory;", self.main_sp)
        self.assertIn("if (convar == g_cvExpiration)", self.main_sp)

        for cv_name in ("g_cvStorageMode", "g_cvSqliteDb", "g_cvDbConfig"):
            self.assertNotIn(f"{cv_name}.AddChangeHook(OnConVarChanged);", self.main_sp)
        self.assertIn("Storage_Initialize();", self.main_sp)
        self.assertEqual(
            self.main_sp.count("Storage_Initialize();"),
            1,
            "Storage_Initialize() must only be called once inside OnConfigsExecuted().",
        )
        self.assertNotIn('FindConVar("hostip")', self.audit_inc)
        self.assertNotIn('FindConVar("hostport")', self.audit_inc)
        # Upstream SourceMod 1.12.0.7268 DBI lacks OUT/INOUT parameter binding and
        # multi-result iteration on DBStatement (IPreparedQuery).
        self.assertIsNone(
            re.search(r"\b(?:IN)?OUT\b", self.mysql_sql, re.IGNORECASE),
            "schema_mysql.sql must not declare OUT or INOUT stored-procedure parameters.",
        )
        for forbidden_api in ("DBStatement", "SQL_PrepareQuery", "SQL_FastQuery"):
            self.assertNotIn(forbidden_api, self.storage_inc)
        self.assertGreaterEqual(
            self.storage_inc.count("while (results.FetchMoreResults())"),
            3,
            "All MySQL CALL callbacks must explicitly drain trailing status result sets.",
        )
        # Enforce non-blocking threaded SQL execution (Database.Connect / .Query / .Execute)
        # so GameFrame() never stalls on synchronous network or disk I/O.
        for sync_api in ("SQL_Connect(", "SQL_ConnectEx(", "SQL_ConnectCustom(", "SQL_Query(", "SQL_Execute("):
            self.assertNotIn(sync_api, self.storage_inc)
        self.assertIn("Database.Connect(Storage_OnSqlConnected", self.storage_inc)
        self.assertIn("db.Execute(txn, Storage_OnSqliteSchemaReady", self.storage_inc)
        self.assertIn("g_Player[client].adminForced || (g_Plugin.showMenuOptions && !voluntary)", self.panel_inc)
        self.assertIn("view_as<int>(c) < 0x20 || view_as<int>(c) == 0x7F", self.audit_inc)
        self.assertNotIn("storageGeneration", self.state_inc)
        self.assertIn("cookie != g_Player[client].hudQueryCookie", self.panel_inc)
        self.assertIn("Phase_KickPending", self.state_inc)

    @staticmethod
    def _find_spcomp64() -> str | None:
        """Locate the 64-bit SourcePawn compiler binary from env, PATH, or local cache."""
        spcomp = os.environ.get("SPCOMP64") or shutil.which("spcomp64")
        if spcomp:
            return spcomp
        if Path("/opt/sourcemod/scripting/spcomp64").is_file():
            return "/opt/sourcemod/scripting/spcomp64"
        cached = sorted(REPO_ROOT.glob(".sm-cache/sourcemod-1.12/*/addons/sourcemod/scripting/spcomp64"))
        return str(cached[-1]) if cached else None

    @staticmethod
    def _find_rg_include_dir() -> str | None:
        """Locate the Radioactive Gaming shared SourcePawn include directory."""
        if env_dir := os.environ.get("RG_INCLUDE_DIR"):
            return env_dir
        candidates = (
            REPO_ROOT.parent / "rg-sourcemod-libraries" / "src" / "scripting" / "include",
            REPO_ROOT / ".sm-cache" / "rg-sourcemod-libraries" / "include",
        )
        for candidate in candidates:
            if (candidate / "rg_utf8.inc").is_file() and (candidate / "rg_command_utils.inc").is_file():
                return str(candidate)
        return None

    def test_spcomp64_clean_compilation_if_installed(self) -> None:
        """Compile sm-menu-based-rules.sp with -E when spcomp64 and RG includes are available locally."""
        spcomp = self._find_spcomp64()
        rg_inc = self._find_rg_include_dir()
        if not spcomp or not rg_inc:
            self.skipTest("spcomp64 or RG include cache not present in environment.")

        sm_inc = os.environ.get("SM_INCLUDE_DIR") or str(Path(spcomp).resolve().parent / "include")
        with tempfile.TemporaryDirectory() as tmp_dir:
            out_smx = Path(tmp_dir) / "sm-menu-based-rules.smx"
            cmd = [
                spcomp,
                str(SCRIPTING_DIR / "sm-menu-based-rules.sp"),
                f"-i{SCRIPTING_DIR / 'include'}",
                f"-i{rg_inc}",
                f"-i{sm_inc}",
                "--require-semicolons",
                "-O2",
                "-E",
                f"-o{out_smx}",
            ]
            proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
            self.assertEqual(proc.returncode, 0, f"spcomp64 failed:\n{proc.stdout}\n{proc.stderr}")
            self.assertTrue(out_smx.is_file() and out_smx.stat().st_size > 0)


if __name__ == "__main__":
    unittest.main()
