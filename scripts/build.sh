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

# Report exact script path, line number, and failing command on any unexpected error.
trap 'echo "Error: ${BASH_SOURCE[0]}:${LINENO}: command \`${BASH_COMMAND}\` failed with exit code $?" >&2' ERR

# Resolve repository root relative to this script so it works from any working directory or CLion task.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

# Download a remote file atomically using curl or wget so minimal Debian 13.8 hosts work without extra tools.
fetch_url() {
    local url="$1"
    local dest="$2"
    local tmp_dest="${dest}.tmp.$$"

    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "${url}" -o "${tmp_dest}"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "${tmp_dest}" "${url}"
    else
        echo "Error: Neither curl nor wget is available to download ${url}." >&2
        return 1
    fi

    if [ ! -s "${tmp_dest}" ]; then
        rm -f "${tmp_dest}"
        echo "Error: Downloaded file from ${url} is empty." >&2
        return 1
    fi

    mv -f "${tmp_dest}" "${dest}"
}

# Parse optional named CLI flags (--spcomp64, --rg-inc-dir, -h, --help).
CLI_SPCOMP=""
CLI_RG_INC=""
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            echo "Usage: $0 [--spcomp64 /path/to/spcomp64] [--rg-inc-dir /path/to/rg/include]"
            echo "Builds, validates, documents, and packages Menu Based Rules using spcomp64."
            exit 0
            ;;
        --spcomp64)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "Error: --spcomp64 requires a non-empty file path." >&2
                echo "Usage: $0 [--spcomp64 /path/to/spcomp64] [--rg-inc-dir /path/to/rg/include]" >&2
                exit 2
            fi
            CLI_SPCOMP="$2"
            shift 2
            ;;
        --spcomp64=*)
            CLI_SPCOMP="${1#*=}"
            if [ -z "${CLI_SPCOMP}" ]; then
                echo "Error: --spcomp64= requires a non-empty file path." >&2
                echo "Usage: $0 [--spcomp64 /path/to/spcomp64] [--rg-inc-dir /path/to/rg/include]" >&2
                exit 2
            fi
            shift
            ;;
        --rg-inc-dir)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "Error: --rg-inc-dir requires a non-empty directory path." >&2
                echo "Usage: $0 [--spcomp64 /path/to/spcomp64] [--rg-inc-dir /path/to/rg/include]" >&2
                exit 2
            fi
            CLI_RG_INC="$2"
            shift 2
            ;;
        --rg-inc-dir=*)
            CLI_RG_INC="${1#*=}"
            if [ -z "${CLI_RG_INC}" ]; then
                echo "Error: --rg-inc-dir= requires a non-empty directory path." >&2
                echo "Usage: $0 [--spcomp64 /path/to/spcomp64] [--rg-inc-dir /path/to/rg/include]" >&2
                exit 2
            fi
            shift
            ;;
        *)
            echo "Error: Unknown option '$1'." >&2
            echo "Usage: $0 [--spcomp64 /path/to/spcomp64] [--rg-inc-dir /path/to/rg/include]" >&2
            exit 2
            ;;
    esac
done

# Resolve spcomp64 path from CLI argument, SPCOMP64 env var, PATH, or /opt/sourcemod default.
# Explicit overrides (--spcomp64 or SPCOMP64) always take precedence over auto-downloading.
SPCOMP="${CLI_SPCOMP:-${SPCOMP64:-$(command -v spcomp64 || true)}}"
if [ -z "${SPCOMP}" ] && [ -x "/opt/sourcemod/scripting/spcomp64" ]; then
    SPCOMP="/opt/sourcemod/scripting/spcomp64"
fi

# Automatically fetch the latest SourceMod 1.12 Linux release from AlliedModders if spcomp64 is not already provided.
if [ -z "${SPCOMP}" ]; then
    SM_CACHE_DIR="${REPO_ROOT}/.sm-cache/sourcemod-1.12"
    mkdir -p "${SM_CACHE_DIR}"

    echo "==> spcomp64 not found locally; resolving latest SourceMod 1.12 Linux release..."
    # Query GitHub's latest release redirect URL for alliedmodders/sourcemod to extract the 1.12.0.XXXX tag.
    SM_GH_HOST="github.com"
    SM_GH_PATH="alliedmodders/sourcemod/releases"
    SM_GH_BASE="https://${SM_GH_HOST}/${SM_GH_PATH}"
    SM_DROP_HOST="sm.alliedmods.net"
    SM_DROP_PATH="smdrop/1.12"
    SM_DROP_BASE="https://${SM_DROP_HOST}/${SM_DROP_PATH}"
    LATEST_TAG=""
    if command -v curl >/dev/null 2>&1; then
        LATEST_EFFECTIVE_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "${SM_GH_BASE}/latest" || true)"
        LATEST_TAG="$(printf '%s\n' "${LATEST_EFFECTIVE_URL}" | sed -nE 's#.*/tag/(1\.12\.[0-9]+\.[0-9]+)$#\1#p')"
    fi

    # Construct the official GitHub release asset URL when a 1.12 tag is resolved, or fall back to AlliedModders' official 1.12 drop pointer.
    if [ -n "${LATEST_TAG}" ]; then
        SM_BUILD_NUM="${LATEST_TAG##*.}"
        SM_ARCHIVE="sourcemod-1.12.0-git${SM_BUILD_NUM}-linux.tar.gz"
        SM_URL="${SM_GH_BASE}/download/${LATEST_TAG}/${SM_ARCHIVE}"
    else
        SM_POINTER_FILE="${SM_CACHE_DIR}/sourcemod-latest-linux"
        fetch_url "${SM_DROP_BASE}/sourcemod-latest-linux" "${SM_POINTER_FILE}"
        SM_ARCHIVE="$(tr -d '[:space:]' < "${SM_POINTER_FILE}")"
        # Reject HTML or malformed responses before constructing download URLs.
        if ! printf '%s\n' "${SM_ARCHIVE}" | grep -Eq '^sourcemod-1\.12\.[0-9]+-git[0-9]+-linux\.tar\.gz$'; then
            echo "Error: Failed to resolve valid SourceMod 1.12 Linux archive name." >&2
            exit 1
        fi
        SM_BUILD_NUM="$(printf '%s\n' "${SM_ARCHIVE}" | sed -nE 's/^sourcemod-1\.12\.[0-9]+-git([0-9]+)-linux\.tar\.gz$/\1/p')"
        if [ -n "${SM_BUILD_NUM}" ]; then
            SM_URL="${SM_GH_BASE}/download/1.12.0.${SM_BUILD_NUM}/${SM_ARCHIVE}"
        else
            SM_URL="${SM_DROP_BASE}/${SM_ARCHIVE}"
        fi
    fi

    # Download and extract the SourceMod 1.12 archive into .sm-cache/sourcemod-1.12 if not already cached.
    SM_EXTRACT_DIR="${SM_CACHE_DIR}/${SM_ARCHIVE%.tar.gz}"
    if [ ! -x "${SM_EXTRACT_DIR}/addons/sourcemod/scripting/spcomp64" ]; then
        echo "==> Downloading ${SM_ARCHIVE} from ${SM_URL}..."
        SM_TARBALL="${SM_CACHE_DIR}/${SM_ARCHIVE}"
        fetch_url "${SM_URL}" "${SM_TARBALL}"
        rm -rf "${SM_EXTRACT_DIR}"
        mkdir -p "${SM_EXTRACT_DIR}"
        tar -xzf "${SM_TARBALL}" -C "${SM_EXTRACT_DIR}"
        rm -f "${SM_TARBALL}"
    fi

    SPCOMP="${SM_EXTRACT_DIR}/addons/sourcemod/scripting/spcomp64"
fi

if [ -z "${SPCOMP}" ] || [ ! -x "${SPCOMP}" ]; then
    echo "Error: spcomp64 executable not found. Pass --spcomp64 /path/to/spcomp64, set SPCOMP64, or add it to PATH." >&2
    exit 1
fi

# Verify the compiler reports SourcePawn 1.12.x to guarantee 64-bit SM 1.12 bytecode compliance.
SPCOMP_BANNER="$("${SPCOMP}" 2>&1 | head -n 1 || true)"
if ! printf '%s\n' "${SPCOMP_BANNER}" | grep -q '1\.12\.'; then
    echo "Error: Expected SourcePawn 1.12.x compiler, got: ${SPCOMP_BANNER}" >&2
    exit 1
fi

SM_INC="${SM_INCLUDE_DIR:-$(dirname "${SPCOMP}")/include}"
if [ ! -d "${SM_INC}" ]; then
    echo "Error: SourceMod include directory not found at ${SM_INC}. Set SM_INCLUDE_DIR." >&2
    exit 1
fi

# Resolve shared RG include libraries from --rg-inc-dir, RG_INCLUDE_DIR, sibling checkout, or GitHub cache.
RG_LIBS=("rg_utf8.inc" "rg_command_utils.inc")
RG_INC="${CLI_RG_INC:-${RG_INCLUDE_DIR:-}}"
SIBLING_RG_INC="${REPO_ROOT}/../rg-sourcemod-libraries/src/scripting/include"
if [ -z "${RG_INC}" ] && [ -d "${SIBLING_RG_INC}" ]; then
    SIBLING_COMPLETE=1
    for rg_lib in "${RG_LIBS[@]}"; do
        if [ ! -s "${SIBLING_RG_INC}/${rg_lib}" ]; then
            SIBLING_COMPLETE=0
            break
        fi
    done
    if [ "${SIBLING_COMPLETE}" -eq 1 ]; then
        RG_INC="${SIBLING_RG_INC}"
    fi
fi
if [ -z "${RG_INC}" ]; then
    RG_INC="${REPO_ROOT}/.sm-cache/rg-sourcemod-libraries/include"
    mkdir -p "${RG_INC}"
    RG_HOST="raw.githubusercontent.com"
    RG_PATH="Radioactive-Gaming/rg-sourcemod-libraries/main/src/scripting/include"
    for rg_lib in "${RG_LIBS[@]}"; do
        echo "==> Fetching ${rg_lib} from Radioactive-Gaming/rg-sourcemod-libraries..."
        fetch_url "https://${RG_HOST}/${RG_PATH}/${rg_lib}" "${RG_INC}/${rg_lib}"
    done
fi

if [ ! -d "${RG_INC}" ]; then
    echo "Error: RG include directory not found at ${RG_INC}." >&2
    exit 1
fi

# Verify every required shared header exists and is non-empty before invoking spcomp64.
for rg_lib in "${RG_LIBS[@]}"; do
    if [ ! -s "${RG_INC}/${rg_lib}" ]; then
        echo "Error: Required RG include file missing or empty: ${RG_INC}/${rg_lib}" >&2
        exit 1
    fi
done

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
if [ -d "sql" ]; then
    mkdir -p "${PKG_DIR}/addons/sourcemod/configs/sm-menu-based-rules"
    cp sql/*.sql "${PKG_DIR}/addons/sourcemod/configs/sm-menu-based-rules/"
fi

# 1. Enforce strict Unix LF line endings across all repository text files.
echo "==> Verifying Unix LF line endings..."
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    mapfile -d '' REPO_FILES < <(git ls-files -z)
    if [ ${#REPO_FILES[@]} -gt 0 ] && printf '%s\0' "${REPO_FILES[@]}" | xargs -0 grep -nI $'\r'; then
        echo "Error: Windows CRLF line endings detected. Convert all files to Unix LF." >&2
        exit 1
    fi
else
    if grep -rnI $'\r' src/ scripts/ .github/ Doxyfile; then
        echo "Error: Windows CRLF line endings detected. Convert all files to Unix LF." >&2
        exit 1
    fi
fi

# Run shellcheck on scripts/build.sh if installed locally to enforce GNU/Linux shell standards.
if command -v shellcheck >/dev/null 2>&1; then
    echo "==> Auditing shell script compliance with shellcheck..."
    shellcheck scripts/build.sh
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

# 3. Audit SourcePawn 1.12 syntax, Doxygen docblocks, and anti-patterns via Python 3.13+ linter.
echo "==> Auditing SourcePawn 1.12 compliance and Doxygen comments..."
python3 scripts/lint_sourcepawn.py src/scripting

# 3b. Execute plugin-specific regression tests before compiling.
if [ -d "tests" ]; then
    echo "==> Running plugin regression tests..."
    python3 -m unittest discover -s tests -p "test_*.py" -v
fi

# 4. Generate and verify Doxygen HTML documentation if doxygen is installed locally.
if command -v doxygen >/dev/null 2>&1; then
    echo "==> Generating Doxygen HTML documentation..."
    mkdir -p build/docs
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
# Prioritize repository-local includes ahead of global SourceMod includes.
INC_ARGS=()
if [ -d "${LOCAL_INC}" ]; then
    INC_ARGS+=("-i${LOCAL_INC}")
fi
INC_ARGS+=("-i${RG_INC}")
INC_ARGS+=("-i${SM_INC}")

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
    # Enforce strict semicolons (--require-semicolons), full optimization (-O2), and warnings-as-errors (-E).
    "${SPCOMP}" "${sp_file}" "${INC_ARGS[@]}" --require-semicolons -O2 -E -o"${out_smx}"

    if [ ! -s "${out_smx}" ]; then
        echo "Error: Compiled binary ${out_smx} is missing or empty." >&2
        exit 1
    fi

    magic_hex="$(od -An -tx1 -N4 "${out_smx}" | tr -d ' \n')"
    if [ "${magic_hex}" != "46465053" ]; then
        echo "Error: Invalid SMX header (${magic_hex}) in ${out_smx}; expected 46465053 (little-endian SPFF)." >&2
        exit 1
    fi

    # Reject legacy SMX v1.1 (0101) binaries; SourcePawn 1.12 emits modern SMX v1.2+ (0201).
    smx_ver_hex="$(od -An -tx1 -j4 -N2 "${out_smx}" | tr -d ' \n')"
    if [ "${smx_ver_hex}" = "0101" ] || [ -z "${smx_ver_hex}" ]; then
        echo "Error: Legacy or invalid SMX container version (${smx_ver_hex}) in ${out_smx}." >&2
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
