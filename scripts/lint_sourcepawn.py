#!/usr/bin/env python3
"""
                                      :---.
                                   :---------
                                :-----:  .------.
                             :-----:---   --:------.
                          :-----:------   -----:------.
                       :-----:---------   --------:------.
                    :-----:------------   -----------:------.
                 :-----:-------.   ----   ----  .:------:------.
              .-----:  :---:       ----   ----       :---  .------.
           .-----:     :---:       ----   ----                .------.
        .-----:        :---:       ----   ----                   .-----:
     .-----:           :---:       ----   ----                      .-----:
  .------              :---------------   ----   :------:              .-----:
 :-----.               :---------------   ----   --------               .:-----
    :-----.            :---::---::::--:   ----   ... ----             :-----.
       :-----.         :---: :---.        ----       ----          :-----.
          :-----.      :---:  ----        ----       ----       :-----.
            .------.   :---:   ----       ----       ----    :-----.
               .------.:---:    ---:      ----    .:----- :-----:
                  .------:-:    .---.     ----.:-------:-----:
                     .------.    :---     ----------:-----:
                        .------.  ---:    -------..----:
                           .------.---    ----..----:
                              .-----------..----:
                                 .-----------:
                                    .-----:

Static SourcePawn 1.12 compliance and anti-pattern linter.

Copyright (C) Radioactive Gaming
License: GPL-3.0-or-later

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://gnu.org>.
"""

import re
import sys
from pathlib import Path

REMOVED_KEYWORDS = {"functag", "funcenum", "decl", "using"}
BANNED_NATIVES = {
    "GetClientAuthString",
    "GetMaxClients",
    "SQL_FastQuery",
    "SQL_Connect",
    "SQL_TQuery",
}
EXPENSIVE_TICK_CALLS = {"FindConVar", "RegClientCookie"}
TICK_HOOKS = {"OnPlayerRunCmd", "OnGameFrame"}
TOKEN_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*|[{}().;,]")


def strip_comments_and_strings(source: str) -> str:
    """Replace comments and string/char literals with spaces while preserving newlines."""
    out: list[str] = []
    idx = 0
    length = len(source)
    while idx < length:
        ch = source[idx]
        nxt = source[idx + 1] if idx + 1 < length else ""
        if ch == "/" and nxt == "/":
            while idx < length and source[idx] != "\n":
                out.append(" ")
                idx += 1
        elif ch == "/" and nxt == "*":
            out.extend([" ", " "])
            idx += 2
            while idx < length:
                if source[idx] == "*" and idx + 1 < length and source[idx + 1] == "/":
                    out.extend([" ", " "])
                    idx += 2
                    break
                out.append("\n" if source[idx] == "\n" else " ")
                idx += 1
        elif ch in ('"', "'"):
            quote = ch
            out.append(" ")
            idx += 1
            while idx < length:
                if source[idx] == "\\" and idx + 1 < length:
                    out.extend([" ", " "])
                    idx += 2
                    continue
                if source[idx] == quote:
                    out.append(" ")
                    idx += 1
                    break
                out.append("\n" if source[idx] == "\n" else " ")
                idx += 1
        else:
            out.append(ch)
            idx += 1
    return "".join(out)


def collect_globals(clean_source: str) -> set[str]:
    """Collect top-level global variable identifiers outside blocks and prototypes."""
    globals_found: set[str] = set()
    depth = 0
    for line in clean_source.splitlines():
        stripped = line.strip()
        if depth == 0 and stripped and not stripped.startswith("#"):
            if "(" not in stripped and not stripped.startswith(
                ("enum ", "methodmap ", "typedef ", "typeset ", "struct ")):
                match = re.match(
                    r"^(?:static\s+|const\s+|stock\s+|public\s+)*[A-Za-z_][A-Za-z0-9_]*\s+([A-Za-z_][A-Za-z0-9_]*)",
                    stripped)
                # Exclude SourceMod's myinfo struct and method keywords from mutable global tracking.
                if match and match.group(1) not in {"function", "operator", "myinfo"}:
                    globals_found.add(match.group(1))
        depth += line.count("{") - line.count("}")
    return globals_found


def lint_file(file_path: Path) -> list[str]:
    """Run all deterministic SourcePawn 1.12 checks against a single .sp or .inc file."""
    errors: list[str] = []
    raw_text = file_path.read_text(encoding="utf-8")

    # Verify at least one Doxygen docblock or triple-slash comment exists.
    if not re.search(r"(^\s*/\*\*|^\s*///)", raw_text, re.MULTILINE):
        errors.append(f"{file_path}: Missing Doxygen documentation comments.")

    # Enforce strict SourcePawn 1.12 directives on plugin entrypoints.
    if file_path.suffix == ".sp":
        if not re.search(r"^\s*#pragma\s+semicolon\s+1\b", raw_text, re.MULTILINE):
            errors.append(f"{file_path}: Missing required '#pragma semicolon 1' directive.")
        if not re.search(r"^\s*#pragma\s+newdecls\s+required\b", raw_text, re.MULTILINE):
            errors.append(f"{file_path}: Missing required '#pragma newdecls required' directive.")

    clean_text = strip_comments_and_strings(raw_text)
    global_vars = collect_globals(clean_text)

    for line_no, line in enumerate(clean_text.splitlines(), start=1):
        # Reject legacy Pawn colon tags (e.g. Float:, String:, bool:, Handle:, Action:).
        legacy_tag = re.search(
            r"(?<![A-Za-z0-9_:])(?:Float|String|bool|Handle|Action|void|any)\s*:(?!:)",
            line,
        )
        if legacy_tag:
            errors.append(
                f"{file_path}:{line_no}: Legacy Pawn tag '{legacy_tag.group(0)}' detected; use transitional SourcePawn 1.12 types."
            )

        # Reject legacy 'new' variable declarations (allow 'new ArrayList(', 'new StringMap(', etc.).
        if re.search(r"^\s*(?:static\s+|const\s+)?new\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:\[|;|=|,)", line):
            errors.append(f"{file_path}:{line_no}: Legacy 'new' variable declaration detected.")

        tokens = TOKEN_RE.findall(line)
        for tok in tokens:
            if tok in REMOVED_KEYWORDS:
                errors.append(f"{file_path}:{line_no}: Removed SourcePawn keyword '{tok}'.")
            if tok in BANNED_NATIVES:
                errors.append(f"{file_path}:{line_no}: Banned/deprecated native '{tok}'.")

        # Block repeating timers that omit TIMER_FLAG_NO_MAPCHANGE (prevents map-change handle leaks).
        if ("CreateTimer" in tokens or "CreateDataTimer" in tokens) and "TIMER_REPEAT" in tokens:
            if "TIMER_FLAG_NO_MAPCHANGE" not in tokens:
                errors.append(
                    f"{file_path}:{line_no}: TIMER_REPEAT used without TIMER_FLAG_NO_MAPCHANGE."
                )

    # Block ServerCommand/ClientCommand with %s string interpolation (command injection risk).
    for line_no, raw_line in enumerate(raw_text.splitlines(), start=1):
        if re.search(r"\b(ServerCommand|ClientCommand)\s*\([^)]*%s", raw_line):
            errors.append(
                f"{file_path}:{line_no}: Unsafe '%s' interpolation in ServerCommand/ClientCommand."
            )

    # Scan brace-delimited blocks for enum struct global accesses and expensive tick calls.
    lines = clean_text.splitlines()
    in_enum_struct = False
    enum_opened = False
    enum_depth = 0
    in_tick_hook = ""
    tick_opened = False
    tick_depth = 0

    for line_no, line in enumerate(lines, start=1):
        if not in_enum_struct and re.match(r"^\s*enum\s+struct\s+[A-Za-z_][A-Za-z0-9_]*", line):
            in_enum_struct = True
            enum_opened = False
            enum_depth = 0

        if in_enum_struct:
            tokens = TOKEN_RE.findall(line)
            for idx, tok in enumerate(tokens):
                prev_tok = tokens[idx - 1] if idx > 0 else ""
                if tok in global_vars and prev_tok != ".":
                    errors.append(
                        f"{file_path}:{line_no}: Global variable '{tok}' referenced inside enum struct."
                    )
            if "{" in line:
                enum_opened = True
            enum_depth += line.count("{") - line.count("}")
            if enum_opened and enum_depth <= 0:
                in_enum_struct = False
                enum_opened = False

        if not in_tick_hook:
            for hook_name in TICK_HOOKS:
                if re.search(rf"\b{hook_name}\s*\(", line):
                    in_tick_hook = hook_name
                    tick_opened = False
                    tick_depth = 0
                    break

        if in_tick_hook:
            for tok in TOKEN_RE.findall(line):
                if tok in EXPENSIVE_TICK_CALLS:
                    errors.append(
                        f"{file_path}:{line_no}: Expensive native '{tok}' called inside {in_tick_hook}."
                    )
            if "{" in line:
                tick_opened = True
            tick_depth += line.count("{") - line.count("}")
            if tick_opened and tick_depth <= 0:
                in_tick_hook = ""
                tick_opened = False

    return errors


def main() -> int:
    """Discover and lint all .sp and .inc files under the given directory."""
    if len(sys.argv) != 2:
        print("Usage: lint_sourcepawn.py <scripting_dir>", file=sys.stderr)
        return 2

    root_dir = Path(sys.argv[1])
    if not root_dir.is_dir():
        print(f"Error: Directory not found: {root_dir}", file=sys.stderr)
        return 1

    units = sorted(
        p for p in root_dir.rglob("*") if p.is_file() and p.suffix in {".sp", ".inc"}
    )
    if not units:
        print(f"Error: No .sp or .inc files found under {root_dir}", file=sys.stderr)
        return 1

    all_errors: list[str] = []
    for unit in units:
        all_errors.extend(lint_file(unit))

    if all_errors:
        for err in all_errors:
            print(f"Error: {err}", file=sys.stderr)
        return 1

    print(f"Linted {len(units)} SourcePawn file(s) successfully.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
