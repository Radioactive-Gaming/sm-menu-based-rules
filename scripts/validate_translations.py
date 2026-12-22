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

Validate SourceMod KeyValues translation files for structure and specifier parity.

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

# Match SourceMod format specifiers (e.g., %s, %d, %0.2f, %t, %T, %N, %L, %%).
FORMAT_SPEC_RE = re.compile(
    r"%(?:%|[+-]?(?:\d+|\*)?(?:\.(?:\d+|\*))?[bcdfiLNsStTuUxX])"
)


def tokenize_keyvalues(text: str, file_path: Path) -> list[str]:
    """Tokenize KeyValues text into braces and unquoted string tokens."""
    tokens: list[str] = []
    idx = 0
    length = len(text)

    while idx < length:
        ch = text[idx]

        # Skip whitespace characters.
        if ch.isspace():
            idx += 1
            continue

        # Skip single-line // comments.
        if ch == "/" and (idx + 1) < length and text[idx + 1] == "/":
            newline_idx = text.find("\n", idx)
            if newline_idx == -1:
                break
            idx = newline_idx + 1
            continue

        # Record structural KeyValues braces.
        if ch in ("{", "}"):
            tokens.append(ch)
            idx += 1
            continue

        # Parse quoted KeyValues strings with escape handling.
        if ch == '"':
            idx += 1
            buf: list[str] = []
            closed = False
            while idx < length:
                curr = text[idx]
                if curr == "\\" and (idx + 1) < length:
                    buf.append(text[idx + 1])
                    idx += 2
                    continue
                if curr == '"':
                    closed = True
                    idx += 1
                    break
                buf.append(curr)
                idx += 1
            if not closed:
                raise ValueError(f"{file_path}: Unterminated quoted string.")
            tokens.append("".join(buf))
            continue

        # Parse unquoted KeyValues tokens.
        start = idx
        while idx < length and not text[idx].isspace() and text[idx] not in ('{', '}', '"'):
            idx += 1
        tokens.append(text[start:idx])

    return tokens


def parse_phrases_file(file_path: Path) -> dict[str, dict[str, str]]:
    """Parse a SourceMod .phrases.txt file into {phrase_key: {lang: value}}."""
    raw_bytes = file_path.read_bytes()
    if raw_bytes.startswith(b"\xef\xbb\xbf"):
        raise ValueError(f"{file_path}: UTF-8 BOM is not permitted; use plain UTF-8.")

    try:
        content = raw_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"{file_path}: Invalid UTF-8 encoding: {exc}") from exc

    tokens = tokenize_keyvalues(content, file_path)
    if len(tokens) < 3 or tokens[0] != "Phrases" or tokens[1] != "{":
        raise ValueError(f"{file_path}: Expected top-level 'Phrases' KeyValues block.")

    phrases: dict[str, dict[str, str]] = {}
    idx = 2
    total = len(tokens)

    while idx < total:
        if tokens[idx] == "}":
            if idx != total - 1:
                raise ValueError(f"{file_path}: Unexpected trailing tokens after root '}}'.")
            return phrases

        phrase_key = tokens[idx]
        idx += 1
        if idx >= total or tokens[idx] != "{":
            raise ValueError(f"{file_path}: Expected '{{' after phrase key '{phrase_key}'.")
        idx += 1

        if phrase_key in phrases:
            raise ValueError(f"{file_path}: Duplicate phrase key '{phrase_key}'.")

        lang_map: dict[str, str] = {}
        while idx < total and tokens[idx] != "}":
            lang_code = tokens[idx]
            idx += 1
            if idx >= total or tokens[idx] in ("{", "}"):
                raise ValueError(
                    f"{file_path}: Missing translation value for '{phrase_key}' [{lang_code}]."
                )
            lang_value = tokens[idx]
            idx += 1

            if lang_code in lang_map:
                raise ValueError(
                    f"{file_path}: Duplicate language '{lang_code}' in phrase '{phrase_key}'."
                )
            lang_map[lang_code] = lang_value

        if idx >= total or tokens[idx] != "}":
            raise ValueError(f"{file_path}: Unclosed '{{' block for phrase '{phrase_key}'.")
        idx += 1
        phrases[phrase_key] = lang_map

    raise ValueError(f"{file_path}: Missing closing '}}' for root 'Phrases' block.")


def extract_specifiers(text: str) -> list[str]:
    """Return ordered list of non-literal SourceMod format specifiers in text."""
    return [m for m in FORMAT_SPEC_RE.findall(text) if m != "%%"]


def validate_file(file_path: Path) -> None:
    """Verify a root translation file has 'en' entries and matching format specifiers."""
    phrases = parse_phrases_file(file_path)
    if not phrases:
        raise ValueError(f"{file_path}: No translation phrases found.")

    for phrase_key, lang_map in phrases.items():
        if "en" not in lang_map:
            raise ValueError(
                f"{file_path}: Phrase '{phrase_key}' is missing required 'en' entry."
            )

        en_specs = extract_specifiers(lang_map["en"])
        for lang_code, translated_text in lang_map.items():
            if lang_code in ("en", "#format") or translated_text == "":
                continue

            lang_specs = extract_specifiers(translated_text)
            if lang_specs != en_specs:
                raise ValueError(
                    f"{file_path}: Format specifier mismatch in '{phrase_key}' [{lang_code}]: "
                    f"expected {en_specs}, got {lang_specs}."
                )


def validate_split_language_file(
    file_path: Path, lang_dir: str, root_phrases: dict[str, dict[str, str]]
) -> None:
    """Verify a translations/<lang>/<name>.phrases.txt file against its root 'en' file."""
    phrases = parse_phrases_file(file_path)
    if not phrases:
        raise ValueError(f"{file_path}: No translation phrases found.")

    for phrase_key, lang_map in phrases.items():
        if phrase_key not in root_phrases:
            raise ValueError(
                f"{file_path}: Unknown phrase key '{phrase_key}' not present in root English file."
            )

        if lang_dir not in lang_map:
            raise ValueError(
                f"{file_path}: Phrase '{phrase_key}' is missing required '{lang_dir}' entry."
            )

        en_specs = extract_specifiers(root_phrases[phrase_key]["en"])
        for lang_code, translated_text in lang_map.items():
            if lang_code in ("en", "#format") or translated_text == "":
                continue

            lang_specs = extract_specifiers(translated_text)
            if lang_specs != en_specs:
                raise ValueError(
                    f"{file_path}: Format specifier mismatch in '{phrase_key}' [{lang_code}]: "
                    f"expected {en_specs}, got {lang_specs}."
                )


def main() -> int:
    """Discover and validate all .phrases.txt files under the target directory."""
    if len(sys.argv) != 2:
        print("Usage: validate_translations.py <translations_dir>", file=sys.stderr)
        return 2

    root_dir = Path(sys.argv[1])
    if not root_dir.is_dir():
        print(f"Error: Directory not found: {root_dir}", file=sys.stderr)
        return 1

    phrase_files = sorted(root_dir.rglob("*.phrases.txt"))
    if not phrase_files:
        print(f"Error: No .phrases.txt files found under {root_dir}", file=sys.stderr)
        return 1

    try:
        # Validate root English translation files first so split language subdirectories
        # (e.g., src/translations/ar/ban_player_sprays.phrases.txt) can verify against them.
        root_by_name: dict[str, dict[str, dict[str, str]]] = {}
        for phrase_file in phrase_files:
            rel_parts = phrase_file.relative_to(root_dir).parts
            if len(rel_parts) == 1:
                validate_file(phrase_file)
                root_by_name[phrase_file.name] = parse_phrases_file(phrase_file)

        for phrase_file in phrase_files:
            rel_parts = phrase_file.relative_to(root_dir).parts
            if len(rel_parts) == 2:
                lang_dir, file_name = rel_parts
                if file_name not in root_by_name:
                    raise ValueError(
                        f"{phrase_file}: Missing matching root English file '{root_dir / file_name}'."
                    )
                validate_split_language_file(phrase_file, lang_dir, root_by_name[file_name])
            elif len(rel_parts) > 2:
                raise ValueError(
                    f"{phrase_file}: Unsupported nested translation directory depth."
                )
    except ValueError as err:
        print(f"Error: {err}", file=sys.stderr)
        return 1

    print(f"Validated {len(phrase_files)} translation file(s) successfully.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
