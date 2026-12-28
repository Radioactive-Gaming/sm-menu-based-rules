#!/usr/bin/env python3
"""
Validate SourceMod KeyValues translation files for structure and specifier parity.

Copyright (C) Radioactive Gaming
License: GPL-3.0-or-later
"""

import re
import sys
from pathlib import Path

FORMAT_SPEC_RE = re.compile(r"%(?:%|[+-]?(?:\d+|\*)?(?:\.(?:\d+|\*))?[bcdfiLNsStTuUxX])")


def _read_quoted_token(text: str, idx: int, file_path: Path) -> tuple[str, int]:
    """Read a double-quoted KeyValues string starting after the opening quote."""
    buf: list[str] = []
    length = len(text)
    while idx < length:
        curr = text[idx]
        if curr == "\\" and (idx + 1) < length:
            buf.append(text[idx + 1])
            idx += 2
        elif curr == '"':
            return "".join(buf), idx + 1
        else:
            buf.append(curr)
            idx += 1
    raise ValueError(f"{file_path}: Unterminated quoted string.")


def _read_bare_token(text: str, idx: int) -> tuple[str, int]:
    """Read an unquoted KeyValues token until whitespace, brace, or quote."""
    start = idx
    length = len(text)
    while idx < length and not text[idx].isspace() and text[idx] not in ("{", "}", '"'):
        idx += 1
    return text[start:idx], idx


def _skip_line_comment(text: str, idx: int) -> int:
    """Return index immediately following the newline ending a // comment."""
    nl = text.find("\n", idx)
    return len(text) if nl == -1 else nl + 1


def _next_token(text: str, idx: int, file_path: Path) -> tuple[str | None, int]:
    """Read the next KeyValues token or skip whitespace/comment starting at idx."""
    ch = text[idx]
    if ch.isspace():
        return None, idx + 1
    if text[idx : idx + 2] == "//":
        return None, _skip_line_comment(text, idx)
    if ch in ("{", "}"):
        return ch, idx + 1
    return _read_quoted_token(text, idx + 1, file_path) if ch == '"' else _read_bare_token(text, idx)


def tokenize_keyvalues(text: str, file_path: Path) -> list[str]:
    """Tokenize KeyValues text into braces and unquoted string tokens."""
    tokens: list[str] = []
    idx = 0
    length = len(text)
    while idx < length:
        tok, idx = _next_token(text, idx, file_path)
        if tok is not None:
            tokens.append(tok)
    return tokens


def _read_lang_pair(
    tokens: list[str],
    idx: int,
    phrase_key: str,
    lang_map: dict[str, str],
    file_path: Path,
) -> tuple[str, str]:
    """Validate and return one (lang_code, lang_value) pair inside a phrase block."""
    lang_code = tokens[idx]
    if idx + 1 >= len(tokens) or tokens[idx + 1] in ("{", "}"):
        raise ValueError(f"{file_path}: Missing translation value for '{phrase_key}' [{lang_code}].")
    if lang_code in lang_map:
        raise ValueError(f"{file_path}: Duplicate language '{lang_code}' in phrase '{phrase_key}'.")
    return lang_code, tokens[idx + 1]


def _parse_single_phrase(
    tokens: list[str],
    idx: int,
    phrase_key: str,
    file_path: Path,
) -> tuple[dict[str, str], int]:
    """Parse key/value language entries inside one phrase brace block."""
    lang_map: dict[str, str] = {}
    total = len(tokens)
    while idx < total and tokens[idx] != "}":
        code, val = _read_lang_pair(tokens, idx, phrase_key, lang_map, file_path)
        lang_map[code] = val
        idx += 2
    if idx >= total or tokens[idx] != "}":
        raise ValueError(f"{file_path}: Unclosed '{{' block for phrase '{phrase_key}'.")
    return lang_map, idx + 1


def _validate_phrase_header(
    tokens: list[str],
    idx: int,
    phrases: dict[str, dict[str, str]],
    file_path: Path,
) -> str:
    """Validate phrase key and opening brace at tokens[idx] and return phrase_key."""
    phrase_key = tokens[idx]
    if idx + 1 >= len(tokens) or tokens[idx + 1] != "{":
        raise ValueError(f"{file_path}: Expected '{{' after phrase key '{phrase_key}'.")
    if phrase_key in phrases:
        raise ValueError(f"{file_path}: Duplicate phrase key '{phrase_key}'.")
    return phrase_key


def _parse_root_phrases(tokens: list[str], file_path: Path) -> dict[str, dict[str, str]]:
    """Parse all phrase blocks inside the top-level Phrases KeyValues body."""
    phrases: dict[str, dict[str, str]] = {}
    idx = 2
    total = len(tokens)
    while idx < total:
        if tokens[idx] == "}":
            if idx != total - 1:
                raise ValueError(f"{file_path}: Unexpected trailing tokens after root '}}'.")
            return phrases
        key = _validate_phrase_header(tokens, idx, phrases, file_path)
        phrases[key], idx = _parse_single_phrase(tokens, idx + 2, key, file_path)
    raise ValueError(f"{file_path}: Missing closing '}}' for root 'Phrases' block.")


def _decode_utf8_no_bom(file_path: Path) -> str:
    """Read file_path as UTF-8 and reject UTF-8 byte-order marks."""
    raw_bytes = file_path.read_bytes()
    if raw_bytes.startswith(b"\xef\xbb\xbf"):
        raise ValueError(f"{file_path}: UTF-8 BOM is not permitted; use plain UTF-8.")
    try:
        return raw_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"{file_path}: Invalid UTF-8 encoding: {exc}") from exc


def parse_phrases_file(file_path: Path) -> dict[str, dict[str, str]]:
    """Parse a SourceMod .phrases.txt file into {phrase_key: {lang: value}}."""
    tokens = tokenize_keyvalues(_decode_utf8_no_bom(file_path), file_path)
    if len(tokens) < 3 or tokens[0] != "Phrases" or tokens[1] != "{":
        raise ValueError(f"{file_path}: Expected top-level 'Phrases' KeyValues block.")
    return _parse_root_phrases(tokens, file_path)


def extract_specifiers(text: str) -> list[str]:
    """Return ordered list of non-literal SourceMod format specifiers in text."""
    return [m for m in FORMAT_SPEC_RE.findall(text) if m != "%%"]


def _verify_specifier_parity(
    file_path: Path,
    phrase_key: str,
    en_specs: list[str],
    lang_map: dict[str, str],
) -> None:
    """Verify every non-empty translated string matches English format specifiers."""
    for lang_code, translated_text in lang_map.items():
        if lang_code not in ("en", "#format") and translated_text != "":
            lang_specs = extract_specifiers(translated_text)
            if lang_specs != en_specs:
                raise ValueError(
                    f"{file_path}: Format specifier mismatch in '{phrase_key}' [{lang_code}]: "
                    f"expected {en_specs}, got {lang_specs}."
                )


def validate_file(file_path: Path) -> None:
    """Verify a root translation file has 'en' entries and matching format specifiers."""
    phrases = parse_phrases_file(file_path)
    if not phrases:
        raise ValueError(f"{file_path}: No translation phrases found.")
    for phrase_key, lang_map in phrases.items():
        if "en" not in lang_map:
            raise ValueError(f"{file_path}: Phrase '{phrase_key}' is missing required 'en' entry.")
        _verify_specifier_parity(file_path, phrase_key, extract_specifiers(lang_map["en"]), lang_map)


def validate_split_language_file(
    file_path: Path,
    lang_dir: str,
    root_phrases: dict[str, dict[str, str]],
) -> None:
    """Verify a translations/<lang>/<name>.phrases.txt file against its root 'en' file."""
    phrases = parse_phrases_file(file_path)
    if not phrases:
        raise ValueError(f"{file_path}: No translation phrases found.")
    for phrase_key, lang_map in phrases.items():
        if phrase_key not in root_phrases:
            raise ValueError(f"{file_path}: Unknown phrase key '{phrase_key}' not present in root English file.")
        if lang_dir not in lang_map:
            raise ValueError(f"{file_path}: Phrase '{phrase_key}' is missing required '{lang_dir}' entry.")
        _verify_specifier_parity(file_path, phrase_key, extract_specifiers(root_phrases[phrase_key]["en"]), lang_map)


def _validate_subdir_phrase(
    root_dir: Path,
    phrase_file: Path,
    rel_parts: tuple[str, ...],
    root_by_name: dict[str, dict[str, dict[str, str]]],
) -> None:
    """Validate a nested language translation file against its root English file."""
    if len(rel_parts) > 2:
        raise ValueError(f"{phrase_file}: Unsupported nested translation directory depth.")
    lang_dir, file_name = rel_parts
    if file_name not in root_by_name:
        raise ValueError(f"{phrase_file}: Missing matching root English file '{root_dir / file_name}'.")
    validate_split_language_file(phrase_file, lang_dir, root_by_name[file_name])


def _validate_phrase_tree(root_dir: Path, phrase_files: list[Path]) -> None:
    """Validate root English phrase files first, then split language subdirectory files."""
    root_by_name: dict[str, dict[str, dict[str, str]]] = {}
    for phrase_file in phrase_files:
        if len(phrase_file.relative_to(root_dir).parts) == 1:
            validate_file(phrase_file)
            root_by_name[phrase_file.name] = parse_phrases_file(phrase_file)

    for phrase_file in phrase_files:
        rel_parts = phrase_file.relative_to(root_dir).parts
        if len(rel_parts) >= 2:
            _validate_subdir_phrase(root_dir, phrase_file, rel_parts, root_by_name)


def _discover_phrase_files(argv: list[str]) -> tuple[Path, list[Path]] | int:
    """Validate CLI args and return (root_dir, phrase_files) or an integer exit code."""
    if len(argv) != 2:
        print("Usage: validate_translations.py <translations_dir>", file=sys.stderr)
        return 2
    root_dir = Path(argv[1])
    if not root_dir.is_dir():
        print(f"Error: Directory not found: {root_dir}", file=sys.stderr)
        return 1
    phrase_files = sorted(root_dir.rglob("*.phrases.txt"))
    if not phrase_files:
        print(f"Error: No .phrases.txt files found under {root_dir}", file=sys.stderr)
        return 1
    return root_dir, phrase_files


def main() -> int:
    """Discover and validate all .phrases.txt files under the target directory."""
    discovered = _discover_phrase_files(sys.argv)
    if isinstance(discovered, int):
        return discovered
    root_dir, phrase_files = discovered
    try:
        _validate_phrase_tree(root_dir, phrase_files)
    except ValueError as err:
        print(f"Error: {err}", file=sys.stderr)
        return 1
    print(f"Validated {len(phrase_files)} translation file(s) successfully.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
