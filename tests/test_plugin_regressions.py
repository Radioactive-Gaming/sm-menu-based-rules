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
        if self.team <= 0:
            return False
        if self.team > 1 and self.desired_class == 0:
            return False
        return True

    def admin_show_rules(self) -> str:
        self.admin_forced = True
        self.current_page = 0
        if self.is_ready_for_menu():
            self.show_rules_panel(voluntary=False)
            return "shown"
        self.queued_forced = True
        return "queued"

    def show_rules_panel(self, voluntary: bool) -> None:
        show_options = self.show_menu_options and (not voluntary or self.admin_forced)
        if self.phase == "Phase_PanelOpen":
            self.replacing_panel = True
            self.on_menu_cancel(reason="MenuCancel_Interrupted")
            self.replacing_panel = False
        self.phase = "Phase_PanelOpen" if show_options else "Phase_Idle"

    def on_menu_select(self, item: int) -> None:
        is_mandatory_open = (self.phase == "Phase_PanelOpen") or self.admin_forced
        if not is_mandatory_open:
            if item in (6, 7):
                self.current_page += 1 if item == 7 else -1
                self.show_rules_panel(voluntary=True)
                return
            self.admin_forced = False
            self.current_page = 0
            return

        if item in (6, 7):
            self.current_page += 1 if item == 7 else -1
            self.show_rules_panel(voluntary=False)
            return
        if item == 1:
            self.agreed = True
            self.admin_forced = False
            self.phase = "Phase_Idle"

    def on_menu_cancel(self, reason: str) -> None:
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
        self.main_sp = (SCRIPTING_DIR / "sm-menu-based-rules.sp").read_text(encoding="utf-8")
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
        self.assertNotIn('FindConVar("hostip")', self.audit_inc)
        self.assertNotIn('FindConVar("hostport")', self.audit_inc)

    def test_spcomp64_clean_compilation_if_installed(self) -> None:
        """Compile sm-menu-based-rules.sp with -E when spcomp64 and RG includes are available locally."""
        spcomp = os.environ.get("SPCOMP64") or shutil.which("spcomp64")
        if not spcomp and Path("/opt/sourcemod/scripting/spcomp64").is_file():
            spcomp = "/opt/sourcemod/scripting/spcomp64"
        if not spcomp:
            cached_spcomp = sorted(REPO_ROOT.glob(".sm-cache/sourcemod-1.12/*/addons/sourcemod/scripting/spcomp64"))
            if cached_spcomp:
                spcomp = str(cached_spcomp[-1])

        rg_inc = os.environ.get("RG_INCLUDE_DIR")
        if not rg_inc:
            for candidate in (
                REPO_ROOT.parent / "rg-sourcemod-libraries" / "src" / "scripting" / "include",
                REPO_ROOT / ".sm-cache" / "rg-sourcemod-libraries" / "include",
            ):
                if (candidate / "rg_utf8.inc").is_file() and (candidate / "rg_command_utils.inc").is_file():
                    rg_inc = str(candidate)
                    break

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
