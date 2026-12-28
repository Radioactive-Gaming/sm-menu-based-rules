#!/usr/bin/env python3
"""
Static SourcePawn 1.12 compliance and anti-pattern linter.

Copyright (C) Radioactive Gaming
License: GPL-3.0-or-later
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
LEGACY_COLON_TAGS = ("Float:", "String:", "bool:", "Handle:", "Action:")
EXPENSIVE_TICK_CALLS = {"FindConVar", "RegClientCookie"}
TICK_HOOKS = {"OnPlayerRunCmd", "OnGameFrame"}
TOKEN_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:|[A-Za-z_][A-Za-z0-9_]*|[{}().;,]")
NON_GLOBAL_TOKENS = {
    "Action",
    "Handle",
    "Plugin",
    "any",
    "bool",
    "char",
    "const",
    "enum",
    "float",
    "forward",
    "function",
    "int",
    "methodmap",
    "myinfo",
    "native",
    "operator",
    "property",
    "public",
    "static",
    "stock",
    "struct",
    "typedef",
    "typeset",
    "void",
}
DECL_PREFIXES = ("enum ", "methodmap ", "typedef ", "typeset ", "struct ", "forward ", "native ")
GLOBAL_DECL_RE = re.compile(
    r"^(?:static\s+|const\s+|stock\s+|public\s+)*[A-Za-z_][A-Za-z0-9_]*\s+([A-Za-z_][A-Za-z0-9_]*)"
)


def _skip_block_comment(source: str, idx: int, out: list[str]) -> int:
    """Advance past a /* ... */ comment, preserving newline count."""
    out.extend([" ", " "])
    idx += 2
    length = len(source)
    while idx < length:
        if source[idx : idx + 2] == "*/":
            out.extend([" ", " "])
            return idx + 2
        out.append("\n" if source[idx] == "\n" else " ")
        idx += 1
    return idx


def _step_literal_char(source: str, idx: int, quote: str, out: list[str]) -> tuple[int, bool]:
    """Consume one character or escape inside a quoted literal; return (next_idx, closed)."""
    if source[idx] == "\\" and idx + 1 < len(source):
        out.extend([" ", " "])
        return idx + 2, False
    if source[idx] == quote:
        out.append(" ")
        return idx + 1, True
    out.append("\n" if source[idx] == "\n" else " ")
    return idx + 1, False


def _skip_quoted_literal(source: str, idx: int, quote: str, out: list[str]) -> int:
    """Advance past a single- or double-quoted literal, preserving newlines."""
    out.append(" ")
    idx += 1
    length = len(source)
    while idx < length:
        idx, closed = _step_literal_char(source, idx, quote, out)
        if closed:
            return idx
    return idx


def _consume_source_segment(source: str, idx: int, out: list[str]) -> int:
    """Consume one comment, string literal, or ordinary character starting at idx."""
    pair = source[idx : idx + 2]
    if pair == "//":
        end = source.find("\n", idx)
        step = (len(source) - idx) if end == -1 else (end - idx)
        out.extend([" "] * step)
        return idx + step
    if pair == "/*":
        return _skip_block_comment(source, idx, out)
    if source[idx] in ('"', "'"):
        return _skip_quoted_literal(source, idx, source[idx], out)
    out.append(source[idx])
    return idx + 1


def strip_comments_and_strings(source: str) -> str:
    """Replace comments and string/char literals with spaces while preserving newlines."""
    out: list[str] = []
    idx = 0
    length = len(source)
    while idx < length:
        idx = _consume_source_segment(source, idx, out)
    return "".join(out)


def _has_decl_syntax(stripped: str) -> bool:
    """Return True if stripped line has variable declaration punctuation without call parens."""
    return "(" not in stripped and (";" in stripped or "=" in stripped)


def _is_candidate_global(stripped: str) -> bool:
    """Return True if a top-level stripped line looks like a variable declaration."""
    if not stripped or stripped.startswith("#") or stripped.startswith(DECL_PREFIXES):
        return False
    return _has_decl_syntax(stripped)


def _extract_global_name(stripped: str) -> str | None:
    """Return global identifier name if stripped top-level line is a variable declaration."""
    if not _is_candidate_global(stripped):
        return None
    match = GLOBAL_DECL_RE.match(stripped)
    if match and match.group(1) not in NON_GLOBAL_TOKENS:
        return match.group(1)
    return None


def collect_globals(clean_source: str) -> set[str]:
    """Collect top-level global variable identifiers outside blocks and prototypes."""
    globals_found: set[str] = set()
    depth = 0
    for line in clean_source.splitlines():
        if depth == 0 and (name := _extract_global_name(line.strip())) is not None:
            globals_found.add(name)
        depth += line.count("{") - line.count("}")
    return globals_found


def _check_headers_and_pragmas(file_path: Path, raw_text: str) -> list[str]:
    """Verify Doxygen comments and required SourcePawn 1.12 pragma directives."""
    errors: list[str] = []
    if not re.search(r"(^\s*/\*\*|^\s*///)", raw_text, re.MULTILINE):
        errors.append(f"{file_path}: Missing Doxygen documentation comments.")
    if file_path.suffix == ".sp":
        if not re.search(r"^\s*#pragma\s+semicolon\s+1\b", raw_text, re.MULTILINE):
            errors.append(f"{file_path}: Missing required '#pragma semicolon 1' directive.")
        if not re.search(r"^\s*#pragma\s+newdecls\s+required\b", raw_text, re.MULTILINE):
            errors.append(f"{file_path}: Missing required '#pragma newdecls required' directive.")
    return errors


def _check_token_anti_patterns(file_path: Path, line_no: int, tokens: list[str]) -> list[str]:
    """Check tokenized line for removed keywords, banned natives, and legacy colon tags."""
    errors: list[str] = []
    for tok in tokens:
        if tok in REMOVED_KEYWORDS:
            errors.append(f"{file_path}:{line_no}: Removed SourcePawn keyword '{tok}'.")
        elif tok in BANNED_NATIVES:
            errors.append(f"{file_path}:{line_no}: Banned/deprecated native '{tok}'.")
        elif tok in LEGACY_COLON_TAGS:
            errors.append(
                f"{file_path}:{line_no}: Legacy Pawn colon tag '{tok}'; use transitional SourcePawn 1.12 types."
            )
    return errors


def _has_unsafe_repeating_timer(tokens: list[str]) -> bool:
    """Return True if line creates a repeating timer without TIMER_FLAG_NO_MAPCHANGE."""
    has_creator = "CreateTimer" in tokens or "CreateDataTimer" in tokens
    return has_creator and "TIMER_REPEAT" in tokens and "TIMER_FLAG_NO_MAPCHANGE" not in tokens


def _check_line_rules(file_path: Path, line_no: int, line: str) -> list[str]:
    """Check one comment-stripped line for legacy declarations and unsafe timers."""
    tokens = TOKEN_RE.findall(line)
    errors = _check_token_anti_patterns(file_path, line_no, tokens)
    if re.search(r"\bnew\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:\[|;|=|,)", line):
        errors.append(
            f"{file_path}:{line_no}: Legacy 'new' variable declaration; use transitional SourcePawn 1.12 types."
        )
    if _has_unsafe_repeating_timer(tokens):
        errors.append(f"{file_path}:{line_no}: TIMER_REPEAT used without TIMER_FLAG_NO_MAPCHANGE.")
    return errors


def _update_brace_state(line: str, state: list[object], reset_val: str | bool) -> None:
    """Advance brace depth in state=[active_flag, opened_flag, depth] and reset on close."""
    state[2] = int(str(state[2])) + line.count("{") - line.count("}")
    if int(str(state[2])) > 0:
        state[1] = True
    elif state[1]:
        state[:] = [reset_val, False, 0]


def _check_enum_line_tokens(
    file_path: Path,
    line_no: int,
    line: str,
    global_vars: set[str],
    errors: list[str],
) -> None:
    """Report direct global variable references inside an active enum struct line."""
    tokens = TOKEN_RE.findall(line)
    for idx, tok in enumerate(tokens):
        if tok in global_vars and (idx == 0 or tokens[idx - 1] != "."):
            errors.append(f"{file_path}:{line_no}: Global variable '{tok}' referenced inside enum struct.")


def _scan_enum_struct_line(
    file_path: Path,
    line_no: int,
    line: str,
    global_vars: set[str],
    state: list[object],
    errors: list[str],
) -> None:
    """Update enum struct brace tracking and report any direct global variable accesses."""
    if not state[0] and re.match(r"^\s*enum\s+struct\s+[A-Za-z_][A-Za-z0-9_]*", line):
        state[:] = [True, False, 0]
    if not state[0]:
        return
    _check_enum_line_tokens(file_path, line_no, line, global_vars, errors)
    _update_brace_state(line, state, False)


def _detect_tick_hook(line: str, state: list[object]) -> None:
    """Activate tick-hook tracking in state if line begins a per-tick callback."""
    hook = next((h for h in TICK_HOOKS if re.search(rf"\b{h}\s*\(", line)), "")
    if hook:
        state[:] = [hook, False, 0]


def _scan_tick_hook_line(
    file_path: Path,
    line_no: int,
    line: str,
    state: list[object],
    errors: list[str],
) -> None:
    """Update per-frame/per-tick hook tracking and report expensive native invocations."""
    if not state[0]:
        _detect_tick_hook(line, state)
    if not state[0]:
        return
    for tok in TOKEN_RE.findall(line):
        if tok in EXPENSIVE_TICK_CALLS:
            errors.append(f"{file_path}:{line_no}: Expensive native '{tok}' called inside {state[0]}.")
    _update_brace_state(line, state, "")


def _check_scoped_blocks(file_path: Path, clean_lines: list[str], global_vars: set[str]) -> list[str]:
    """Scan enum struct blocks for global variable access and tick hooks for expensive calls."""
    errors: list[str] = []
    enum_state: list[object] = [False, False, 0]
    tick_state: list[object] = ["", False, 0]
    for line_no, line in enumerate(clean_lines, start=1):
        _scan_enum_struct_line(file_path, line_no, line, global_vars, enum_state, errors)
        _scan_tick_hook_line(file_path, line_no, line, tick_state, errors)
    return errors


def _check_command_injection(file_path: Path, raw_text: str) -> list[str]:
    """Flag ServerCommand or ClientCommand calls using %s string interpolation."""
    return [
        f"{file_path}:{line_no}: Unsafe '%s' interpolation in ServerCommand/ClientCommand."
        for line_no, raw_line in enumerate(raw_text.splitlines(), start=1)
        if re.search(r"\b(ServerCommand|ClientCommand)\s*\([^)]*%s", raw_line)
    ]


def lint_file(file_path: Path) -> list[str]:
    """Run all deterministic SourcePawn 1.12 checks against a single .sp or .inc file."""
    raw_text = file_path.read_text(encoding="utf-8")
    errors = _check_headers_and_pragmas(file_path, raw_text)
    clean_text = strip_comments_and_strings(raw_text)
    clean_lines = clean_text.splitlines()
    for line_no, line in enumerate(clean_lines, start=1):
        errors.extend(_check_line_rules(file_path, line_no, line))
    errors.extend(_check_command_injection(file_path, raw_text))
    errors.extend(_check_scoped_blocks(file_path, clean_lines, collect_globals(clean_text)))
    return errors


def _find_sp_files(root_dir: Path) -> list[Path] | int:
    """Return sorted .sp/.inc files under root_dir or exit code 1 if none exist."""
    units = sorted(p for p in root_dir.rglob("*") if p.is_file() and p.suffix in {".sp", ".inc"})
    if not units:
        print(f"Error: No .sp or .inc files found under {root_dir}", file=sys.stderr)
        return 1
    return units


def _discover_sourcepawn_units(argv: list[str]) -> list[Path] | int:
    """Validate CLI args and return sorted .sp/.inc files or an integer exit code."""
    if len(argv) != 2:
        print("Usage: lint_sourcepawn.py <scripting_dir>", file=sys.stderr)
        return 2
    root_dir = Path(argv[1])
    if not root_dir.is_dir():
        print(f"Error: Directory not found: {root_dir}", file=sys.stderr)
        return 1
    return _find_sp_files(root_dir)


def _report_lint_errors(all_errors: list[str], unit_count: int) -> int:
    """Print any SourcePawn lint findings to stderr and return exit code 0 or 1."""
    for err in all_errors:
        print(f"Error: {err}", file=sys.stderr)
    if all_errors:
        return 1
    print(f"Linted {unit_count} SourcePawn file(s) successfully.")
    return 0


def main() -> int:
    """Discover and lint all .sp and .inc files under the given directory."""
    units = _discover_sourcepawn_units(sys.argv)
    if isinstance(units, int):
        return units
    all_errors = [err for unit in units for err in lint_file(unit)]
    return _report_lint_errors(all_errors, len(units))


if __name__ == "__main__":
    sys.exit(main())
