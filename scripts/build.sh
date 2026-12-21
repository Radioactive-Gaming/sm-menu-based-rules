#!/usr/bin/env bash
#
#                                      :---.
#                                   :---------
#                                :-----:  .------.
#                             :-----:---   --:------.
#                          :-----:------   -----:------.
#                       :-----:---------   --------:------.
#                    :-----:------------   -----------:------.
#                 :-----:-------.   ----   ----  .:------:------.
#              .-----:  :---:       ----   ----       :---  .------.
#           .-----:     :---:       ----   ----                .------.
#        .-----:        :---:       ----   ----                   .-----:
#     .-----:           :---:       ----   ----                      .-----:
#  .------              :---------------   ----   :------:              .-----:
# :-----.               :---------------   ----   --------               .:-----
#    :-----.            :---::---::::--:   ----   ... ----             :-----.
#       :-----.         :---: :---.        ----       ----          :-----.
#          :-----.      :---:  ----        ----       ----       :-----.
#            .------.   :---:   ----       ----       ----    :-----.
#               .------.:---:    ---:      ----    .:----- :-----:
#                  .------:-:    .---.     ----.:-------:-----:
#                     .------.    :---     ----------:-----:
#                        .------.  ---:    -------..----:
#                           .------.---    ----..----:
#                              .-----------..----:
#                                 .-----------:
#                                    .-----:
#
##
# GNU/Linux local build, validation, documentation, and Debian 13.8 packaging script
# for Menu Based Rules (SourceMod 1.12 / SourcePawn 1.12 64-bit).
#
# Copyright (C) Radioactive Gaming
# License: GPL-3.0-or-later
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://gnu.org>.

set -euo pipefail

# Resolve repository root relative to this script so it works from any working directory or CLion task.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

# Parse optional named CLI flags (--spcomp64 <path>, --spcomp64=<path>, -h, --help).
CLI_SPCOMP=""
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            echo "Usage: $0 [--spcomp64 /path/to/spcomp64]"
            echo "Builds, validates, documents, and packages Menu Based Rules using spcomp64."
            exit 0
            ;;
        --spcomp64)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "Error: --spcomp64 requires a non-empty file path." >&2
                echo "Usage: $0 [--spcomp64 /path/to/spcomp64]" >&2
                exit 2
            fi
            CLI_SPCOMP="$2"
            shift 2
            ;;
        --spcomp64=*)
            CLI_SPCOMP="${1#*=}"
            if [ -z "${CLI_SPCOMP}" ]; then
                echo "Error: --spcomp64= requires a non-empty file path." >&2
                echo "Usage: $0 [--spcomp64 /path/to/spcomp64]" >&2
                exit 2
            fi
            shift
            ;;
        *)
            echo "Error: Unknown option '$1'." >&2
            echo "Usage: $0 [--spcomp64 /path/to/spcomp64]" >&2
            exit 2
            ;;
    esac
done

# Resolve spcomp64 path from CLI argument, SPCOMP64 env var, PATH, or /opt/sourcemod default.
SPCOMP="${CLI_SPCOMP:-${SPCOMP64:-$(command -v spcomp64 || true)}}"
if [ -z "${SPCOMP}" ] && [ -x "/opt/sourcemod/scripting/spcomp64" ]; then
    SPCOMP="/opt/sourcemod/scripting/spcomp64"
fi

if [ -z "${SPCOMP}" ] || [ ! -x "${SPCOMP}" ]; then
    echo "Error: spcomp64 executable not found. Pass --spcomp64 /path/to/spcomp64, set SPCOMP64, or add it to PATH." >&2
    exit 1
fi

SM_INC="${SM_INCLUDE_DIR:-$(dirname "${SPCOMP}")/include}"
if [ ! -d "${SM_INC}" ]; then
    echo "Error: SourceMod include directory not found at ${SM_INC}. Set SM_INCLUDE_DIR." >&2
    exit 1
fi

LOCAL_INC="src/scripting/include"
BUILD_DIR="build"
PKG_DIR="${BUILD_DIR}/package"
REL_DIR="${BUILD_DIR}/release"

# Extract PLUGIN_VERSION from src/scripting/sm-menu-based-rules.sp for deterministic archive naming.
PLUGIN_VERSION="$(grep -E '^#define[[:space:]]+PLUGIN_VERSION[[:space:]]+"' src/scripting/sm-menu-based-rules.sp | sed -E 's/^#define[[:space:]]+PLUGIN_VERSION[[:space:]]+"([^"]+)".*/\1/')"
if [ -z "${PLUGIN_VERSION}" ]; then
    echo "Error: Unable to determine PLUGIN_VERSION from src/scripting/sm-menu-based-rules.sp." >&2
    exit 1
fi

echo "==> Cleaning previous build artifacts in ${BUILD_DIR}/..."
rm -rf "${BUILD_DIR}"
mkdir -p "${PKG_DIR}/addons/sourcemod/plugins" "${REL_DIR}"

# 1. Enforce strict Unix LF line endings across all repository text files.
echo "==> Verifying Unix LF line endings..."
if grep -rnI $'\r' src/ scripts/ .github/ Doxyfile; then
    echo "Error: Windows CRLF line endings detected. Convert all files to Unix LF." >&2
    exit 1
fi

# 2. Validate translation key and format-specifier parity using separate Python 3.13+ script.
echo "==> Validating SourceMod translation files..."
if [ -d "src/translations" ]; then
    python3 scripts/validate_translations.py src/translations
    mkdir -p "${PKG_DIR}/addons/sourcemod/translations"
    while IFS= read -r -d '' phrase_file; do
        rel_path="${phrase_file#src/translations/}"
        dest_dir="${PKG_DIR}/addons/sourcemod/translations/$(dirname "${rel_path}")"
        mkdir -p "${dest_dir}"
        cp "${phrase_file}" "${dest_dir}/"
    done < <(find src/translations -type f -name '*.phrases.txt' -print0)
fi

# 3. Audit SourcePawn 1.12 syntax, Doxygen docblocks, and enum struct encapsulation rules.
echo "==> Auditing SourcePawn 1.12 compliance and Doxygen comments..."
while IFS= read -r -d '' sp_unit; do
    if ! grep -Eq '(^[[:space:]]*/\*\*|^[[:space:]]*///)' "${sp_unit}"; then
        echo "Error: Missing Doxygen documentation comments in ${sp_unit}." >&2
        exit 1
    fi

    if grep -En '^[[:space:]]*(functag|funcenum|decl|using)[[:space:]]+' "${sp_unit}"; then
        echo "Error: Legacy or removed SourcePawn syntax detected in ${sp_unit}." >&2
        exit 1
    fi

    mapfile -t GLOBALS < <(grep -E '^(int|float|bool|char|Handle|ConVar|ArrayList|StringMap|Database|Menu|Panel|KeyValues|SMCParser)[[:space:]]+[a-zA-Z_][a-zA-Z0-9_]*' "${sp_unit}" \
        | sed -E 's/^[a-zA-Z0-9_]+[[:space:]]+([a-zA-Z_][a-zA-Z0-9_]*).*/\1/')
    if [ ${#GLOBALS[@]} -gt 0 ]; then
        global_regex="$(IFS='|'; echo "${GLOBALS[*]}")"
        if sed -n '/^[[:space:]]*enum[[:space:]]\+struct[[:space:]]/,/^}/p' "${sp_unit}" \
            | grep -Ev '^[[:space:]]*(/\*|\*|//)' \
            | grep -En "\b(${global_regex})\b"; then
            echo "Error: Global variable referenced inside enum struct in ${sp_unit}." >&2
            exit 1
        fi
    fi
done < <(find src/scripting -type f \( -name '*.sp' -o -name '*.inc' \) -print0)

# 4. Generate and verify Doxygen HTML documentation if doxygen is installed locally.
if command -v doxygen >/dev/null 2>&1; then
    echo "==> Generating Doxygen HTML documentation..."
    doxygen Doxyfile
    if [ ! -s "${BUILD_DIR}/docs/html/index.html" ]; then
        echo "Error: Doxygen failed to generate ${BUILD_DIR}/docs/html/index.html." >&2
        exit 1
    fi
else
    echo "==> Skipping Doxygen check (doxygen not installed in PATH)."
fi

# 5. Compile all .sp files in src/scripting with spcomp64 -E and verify SMX binary headers.
echo "==> Compiling SourcePawn 1.12 plugins with ${SPCOMP}..."
INC_ARGS=("-i${SM_INC}")
if [ -d "${LOCAL_INC}" ]; then
    INC_ARGS+=("-i${LOCAL_INC}")
fi

mapfile -d '' SP_FILES < <(find src/scripting -type f -name '*.sp' -print0)
if [ ${#SP_FILES[@]} -eq 0 ]; then
    echo "Error: No .sp files found in src/scripting." >&2
    exit 1
fi

for sp_file in "${SP_FILES[@]}"; do
    plugin_name="$(basename "${sp_file}" .sp)"
    out_smx="${PKG_DIR}/addons/sourcemod/plugins/${plugin_name}.smx"

    if [ -e "${out_smx}" ]; then
        echo "Error: Duplicate plugin output name ${out_smx} generated from ${sp_file}." >&2
        exit 1
    fi

    echo "Compiling ${sp_file} -> ${out_smx}"
    "${SPCOMP}" "${sp_file}" "${INC_ARGS[@]}" -E -o"${out_smx}"

    if [ ! -s "${out_smx}" ]; then
        echo "Error: Compiled binary ${out_smx} is missing or empty." >&2
        exit 1
    fi

    magic_hex="$(od -An -tx1 -N4 "${out_smx}" | tr -d ' \n')"
    if [ "${magic_hex}" != "53504646" ]; then
        echo "Error: Invalid SMX header (${magic_hex}) in ${out_smx}; expected 53504646 (SPFF)." >&2
        exit 1
    fi
done

# 6. Package Debian 13.8 deployment archive and generate SHA256SUMS checksum file.
ARCHIVE_NAME="sm-menu-based-rules-v${PLUGIN_VERSION}-sm1.12-linux-x64.tar.gz"
echo "==> Packaging ${REL_DIR}/${ARCHIVE_NAME} and generating SHA256SUMS..."
tar -czf "${REL_DIR}/${ARCHIVE_NAME}" -C "${PKG_DIR}" addons
(
    cd "${REL_DIR}"
    sha256sum "${ARCHIVE_NAME}" > SHA256SUMS
)

echo "==> Build complete:"
echo "    Archive:  ${REL_DIR}/${ARCHIVE_NAME}"
echo "    Checksum: ${REL_DIR}/SHA256SUMS"
