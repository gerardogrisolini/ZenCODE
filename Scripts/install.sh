#!/usr/bin/env bash

set -euo pipefail

# ZenCODE macOS installer
#
# Builds ZenCODE and installs its binary. Optional Swift features are not
# installed here: select them later with 'zen --setup', which builds them from
# source on demand. When launched outside a repository checkout, for example
# with curl | bash, the installer keeps a source copy for those later feature
# builds before removing its temporary checkout.
#
# zen is signed with a certificate that the installer creates in the login
# keychain, so that the Keychain and the macOS privacy permissions recognize
# every update. It is used again only when it signed the installed zen and your
# user cannot change that zen; otherwise a new one is created. macOS asks to
# confirm each signature: choose "Allow", not "Always Allow". Where macOS cannot
# ask (SSH, CI), nobody answers, or your user owns or can write INSTALL_DIR or a
# directory above it, zen is signed ad hoc and the installation goes on.
#
# Environment overrides:
#   INSTALL_DIR    Directory for the ZenCODE binary (default: /usr/local/bin)
#   FEATURES_DIR   Legacy directory of bundled feature executables to clean
#                  (default: $INSTALL_DIR/zen-features)
#   BUILD_CONFIG   SwiftPM configuration: release or debug (default: release)
#   ZENCODE_SUPPORT_DIRECTORY
#                  Directory for configuration and the persistent source copy
#                  (default: $HOME/.zencode)
#   ZENCODE_INSTALLER_REF
#                  Git ref used by the URL installer (default: main)
#   ZENCODE_SIGNING_KEYCHAIN
#                  Existing keychain for the signing identity of zen (default:
#                  the login keychain). 'zen --ui' reads it too.
#
# Flags:
#   --debug          Build with the debug configuration
#   --prefix DIR     Install the binary into DIR (sets INSTALL_DIR)
#   --ref REF        Git ref (tag/branch/commit) the URL installer checks out
#                    (overrides ZENCODE_INSTALLER_REF). For a reproducible
#                    install pass an immutable ref such as a tag vX.Y.Z or a
#                    full commit SHA. The default 'main' is a moving ref and
#                    produces a development build.
#   -h, --help       Show this help and exit

INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"
BUILD_CONFIG="${BUILD_CONFIG:-release}"
REPO_URL="${ZENCODE_INSTALLER_REPO:-https://github.com/gerardogrisolini/ZenCODE.git}"
REPO_REF="${ZENCODE_INSTALLER_REF:-main}"
INSTALLER_TMPDIR="${ZENCODE_INSTALLER_TMPDIR:-${TMPDIR:-/tmp}}"
BOOTSTRAP_TMP_ROOT=""
CONFIG_BACKUP_DIR=""
CONFIG_SUPPORT_DIR=""
CONFIG_RELATIVE_PATHS=(
    "agents.json"
    "settings.json"
    "permissions.json"
    "AGENTS.md"
    "features/state.json"
)
ORIGINAL_ARGS=("$@")

usage() {
    cat <<'EOF'
ZenCODE macOS installer

Builds ZenCODE and installs its binary. Optional Swift features are not
installed here: select them later with 'zen --setup', which builds them from
source on demand. When launched outside a repository checkout, for example with
curl | bash, the installer keeps a source copy for those later feature builds
before removing its temporary checkout.

zen is signed with a certificate that the installer creates in the login
keychain, so that the Keychain and the macOS privacy permissions recognize every
update. It is used again only when it signed the installed zen and your user
cannot change that zen; otherwise a new one is created. macOS asks to confirm
each signature: choose "Allow", not "Always Allow". Where macOS cannot ask (SSH,
CI), nobody answers, or your user owns or can write INSTALL_DIR or a directory
above it, zen is signed ad hoc and the installation goes on.

Environment overrides:
  INSTALL_DIR    Directory for the ZenCODE binary (default: /usr/local/bin)
  FEATURES_DIR   Legacy directory of bundled feature executables to clean
                 (default: $INSTALL_DIR/zen-features)
  BUILD_CONFIG   SwiftPM configuration: release or debug (default: release)
  ZENCODE_SUPPORT_DIRECTORY
                 Directory for configuration and the persistent source copy
                 (default: $HOME/.zencode)
  ZENCODE_INSTALLER_REF
                 Git ref used by the URL installer (default: main)
  ZENCODE_SIGNING_KEYCHAIN
                 Existing keychain for the signing identity of zen (default:
                 the login keychain). 'zen --ui' reads it too.
Flags:
  --debug          Build with the debug configuration
  --prefix DIR     Install the binary into DIR (sets INSTALL_DIR)
  --ref REF        Git ref (tag/branch/commit) the URL installer checks out
                   (overrides ZENCODE_INSTALLER_REF). For a reproducible
                   install pass an immutable ref such as a tag vX.Y.Z or a
                   full commit SHA. The default 'main' is a moving ref and
                   produces a development build.
  -h, --help       Show this help and exit
EOF
}

# Warn when the URL installer is pinned to a moving ref. An immutable ref
# (tag vX.Y.Z or a full commit SHA) is required for a reproducible install;
# 'main' (or any branch) advances over time and yields a development build.
warn_if_mobile_ref() {
    local ref="$1"
    if printf '%s' "$ref" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
        echo "Installing immutable release ref: ${ref}"
    elif printf '%s' "$ref" | grep -Eq '^[0-9a-f]{40}$'; then
        echo "Installing immutable commit ref: ${ref}"
    else
        echo "Warning: ref '${ref}' is a moving ref; this produces a development build." >&2
        echo "         For a reproducible install pass --ref vX.Y.Z or a full commit SHA." >&2
    fi
}

backup_existing_config_files() {
    CONFIG_SUPPORT_DIR="${ZENCODE_SUPPORT_DIRECTORY:-${HOME}/.zencode}"
    CONFIG_BACKUP_DIR="$(mktemp -d "${INSTALLER_TMPDIR%/}/zencode-config-backup.XXXXXX")"

    local relative_path
    local source_path
    local backup_path
    for relative_path in "${CONFIG_RELATIVE_PATHS[@]}"; do
        source_path="${CONFIG_SUPPORT_DIR}/${relative_path}"
        backup_path="${CONFIG_BACKUP_DIR}/${relative_path}"
        if [ -e "$source_path" ]; then
            mkdir -p "$(dirname "$backup_path")"
            cp -p "$source_path" "$backup_path"
        fi
    done
}

restore_config_files() {
    if [ -z "$CONFIG_BACKUP_DIR" ] || [ -z "$CONFIG_SUPPORT_DIR" ]; then
        return 0
    fi

    local relative_path
    local target_path
    local backup_path
    for relative_path in "${CONFIG_RELATIVE_PATHS[@]}"; do
        target_path="${CONFIG_SUPPORT_DIR}/${relative_path}"
        backup_path="${CONFIG_BACKUP_DIR}/${relative_path}"
        if [ -e "$backup_path" ]; then
            if [ ! -e "$target_path" ] || ! cmp -s "$backup_path" "$target_path"; then
                mkdir -p "$(dirname "$target_path")"
                cp -p "$backup_path" "$target_path"
                echo "Preserved existing configuration: ${target_path}"
            fi
        elif [ -e "$target_path" ]; then
            rm -f "$target_path"
            echo "Removed installer-created configuration: ${target_path}"
        fi
    done

    rm -rf "$CONFIG_BACKUP_DIR"
    CONFIG_BACKUP_DIR=""
}

resolve_package_dir() {
    local script_source="${BASH_SOURCE[0]:-$0}"
    local script_dir=""
    local package_dir=""

    if [ -z "$script_source" ] || [ ! -f "$script_source" ]; then
        return 1
    fi

    script_dir="$(cd "$(dirname "$script_source")" && pwd -P)"
    package_dir="$(cd "${script_dir}/.." && pwd -P)"

    if [ ! -f "${package_dir}/Package.swift" ]; then
        return 1
    fi

    printf '%s\n' "$package_dir"
}

# Copy a checkout fetched by the curl installer into the support directory so
# optional feature packages can still resolve their local ZenCODE dependency
# after this temporary checkout has been removed. Keep source only: SwiftPM
# build products and Git metadata are intentionally not persisted.
persist_source_checkout() {
    local source_root="$1"
    local support_root="${ZENCODE_SUPPORT_DIRECTORY:-${HOME}/.zencode}"
    local destination="${support_root%/}/source"
    local staging=""

    mkdir -p "$support_root"
    staging="$(mktemp -d "${support_root%/}/.source.install.XXXXXX")"

    if command -v rsync &>/dev/null; then
        if ! rsync -a --exclude='.git' --exclude='.build' "${source_root%/}/" "${staging}/"; then
            rm -rf "$staging"
            echo "Error: could not preserve the ZenCODE source checkout." >&2
            return 1
        fi
    elif ! (
        cd "$source_root"
        tar -cf - --exclude='.git' --exclude='.build' .
    ) | (
        cd "$staging"
        tar -xf -
    ); then
        rm -rf "$staging"
        echo "Error: could not preserve the ZenCODE source checkout." >&2
        return 1
    fi

    # Both rsync and tar patterns differ slightly across macOS and Linux. A
    # final traversal makes the exclusion contract unambiguous on either one.
    find "$staging" -type d \( -name '.git' -o -name '.build' \) -prune -exec rm -rf {} \;
    rm -rf "$destination"
    mv "$staging" "$destination"
    printf '%s\n' "$destination"
}

# Clone REPO_URL at REF into DEST. A full 40-hex commit SHA cannot be used with
# `git clone --branch`, so fetch it explicitly; tags and branches use a shallow
# branch clone. This keeps an explicit immutable ref (tag/commit) robust.
checkout_ref() {
    local repo_url="$1"
    local ref="$2"
    local dest="$3"

    if printf '%s' "$ref" | grep -Eq '^[0-9a-f]{40}$'; then
        git init --quiet "$dest"
        git -C "$dest" remote add origin "$repo_url"
        if ! git -C "$dest" fetch --depth 1 origin "$ref"; then
            echo "Error: could not fetch commit ${ref} from ${repo_url}." >&2
            echo "       Ensure the commit exists and is reachable." >&2
            exit 1
        fi
        git -C "$dest" checkout --quiet FETCH_HEAD
    else
        git clone --depth 1 --branch "$ref" "$repo_url" "$dest"
    fi
}

bootstrap_checkout() {
    local checkout=""
    local status=0

    if ! command -v git &>/dev/null; then
        echo "Error: Git is required to install ZenCODE from the URL installer." >&2
        exit 1
    fi

    BOOTSTRAP_TMP_ROOT="$(mktemp -d "${INSTALLER_TMPDIR%/}/zencode-installer.XXXXXX")"
    checkout="${BOOTSTRAP_TMP_ROOT}/ZenCODE"
    trap 'rm -rf "$BOOTSTRAP_TMP_ROOT"' EXIT

    warn_if_mobile_ref "$REPO_REF"
    echo "Downloading ZenCODE installer checkout (ref: ${REPO_REF})..."
    checkout_ref "$REPO_URL" "$REPO_REF" "$checkout"
    echo ""

    set +e
    ZENCODE_INSTALLER_TEMP_CHECKOUT=1 "${checkout}/Scripts/install.sh" "${ORIGINAL_ARGS[@]}"
    status=$?
    set -e
    exit "$status"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --debug)
            BUILD_CONFIG="debug"
            shift
            ;;
        --prefix)
            if [ "$#" -lt 2 ]; then
                echo "Error: --prefix requires a directory argument." >&2
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        --ref)
            if [ "$#" -lt 2 ]; then
                echo "Error: --ref requires a git ref argument." >&2
                exit 1
            fi
            REPO_REF="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: unknown argument '$1'." >&2
            usage >&2
            exit 1
            ;;
    esac
done

FEATURES_DIR="${FEATURES_DIR:-${INSTALL_DIR}/zen-features}"

echo "ZenCODE macOS installer"
echo ""

if [ "$(uname -s)" != "Darwin" ]; then
    echo "Error: this script targets macOS." >&2
    echo "On Linux use Scripts/install-linux.sh." >&2
    exit 1
fi

if ! command -v swift &>/dev/null; then
    echo "Error: the Swift toolchain is required but 'swift' was not found." >&2
    echo "Install Xcode or the Apple command line tools first." >&2
    exit 1
fi

PACKAGE_DIR="$(resolve_package_dir || true)"
if [ -z "$PACKAGE_DIR" ]; then
    bootstrap_checkout
fi
SOURCE_CHECKOUT_DIR="$PACKAGE_DIR"
if [ "${ZENCODE_INSTALLER_TEMP_CHECKOUT:-0}" = "1" ]; then
    SOURCE_CHECKOUT_DIR="$(persist_source_checkout "$PACKAGE_DIR")"
fi
SCRIPT_DIR="${PACKAGE_DIR}/Scripts"
source "${SCRIPT_DIR}/install-support.sh"
source "${SCRIPT_DIR}/signing-support.sh"

backup_existing_config_files
trap 'zencode_signing_cleanup; restore_config_files' EXIT
ZENCODE_SIGNING_WORK_DIR="$(mktemp -d "${INSTALLER_TMPDIR%/}/zencode-signing.XXXXXX")"

cd "$PACKAGE_DIR"

echo ""
echo "Build configuration:"
echo "  config: ${BUILD_CONFIG}"
echo ""

echo "Swift toolchain:"
if ! zencode_require_supported_swift; then
    echo "Install or select a Swift 6.4+ toolchain, then retry." >&2
    exit 1
fi
echo ""

echo "Building ZenCODE (${BUILD_CONFIG})..."
# macOS reads the Info.plist of a bare executable from a section of the program:
# without it, it refuses the privacy permissions of a zen that launchd starts.
# The linker does not track the file, so its name changes with its content.
swiftc Sources/ZenPackageMetadata/ZenPackageMetadata.swift \
    Sources/ZenCODERuntime/Support/App/ZenCodeSigning.swift \
    Scripts/GenerateZenSigningFiles.swift \
    -o "${ZENCODE_SIGNING_WORK_DIR}/generate-signing-files"
"${ZENCODE_SIGNING_WORK_DIR}/generate-signing-files" "$ZENCODE_SIGNING_WORK_DIR"
INFO_PLIST_HASH="$(shasum -a 256 "${ZENCODE_SIGNING_WORK_DIR}/Info.plist" | cut -c 1-16)"
INFO_PLIST="${PACKAGE_DIR}/.build/zen-info/${INFO_PLIST_HASH}.plist"
mkdir -p "${PACKAGE_DIR}/.build/zen-info"
cp "${ZENCODE_SIGNING_WORK_DIR}/Info.plist" "$INFO_PLIST"
ZEN_LINKER_FLAGS=(
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$INFO_PLIST"
)
swift build -c "$BUILD_CONFIG" --product zen "${ZEN_LINKER_FLAGS[@]}"

BIN_PATH="$(swift build -c "$BUILD_CONFIG" --show-bin-path "${ZEN_LINKER_FLAGS[@]}")"
if [ ! -x "${BIN_PATH}/zen" ]; then
    echo "Error: build did not produce ${BIN_PATH}/zen." >&2
    exit 1
fi

if [ "$BUILD_CONFIG" = "release" ]; then
    if ! command -v strip &>/dev/null; then
        echo "Error: 'strip' is required to prepare the release binary." >&2
        exit 1
    fi
    echo "Stripping local symbols from the release binary..."
    strip -u -r "${BIN_PATH}/zen"
fi

echo "Signing zen..."
SIGNED_ZEN="${ZENCODE_SIGNING_WORK_DIR}/zen"
zencode_make_signed_zen "${BIN_PATH}/zen" "$SIGNED_ZEN" \
    "${ZENCODE_SIGNING_WORK_DIR}/zen.entitlements" "${INSTALL_DIR}/zen"

SUDO=""
if ! mkdir -p "$INSTALL_DIR" 2>/dev/null; then
    if command -v sudo &>/dev/null; then
        SUDO="sudo"
    else
        echo "Error: cannot create ${INSTALL_DIR}, and sudo was not found." >&2
        exit 1
    fi
fi
if [ -z "$SUDO" ] && [ ! -w "$INSTALL_DIR" ]; then
    if command -v sudo &>/dev/null; then
        SUDO="sudo"
    else
        echo "Error: ${INSTALL_DIR} is not writable, and sudo was not found." >&2
        exit 1
    fi
fi

echo ""
echo "Installing to ${INSTALL_DIR}..."
$SUDO mkdir -p "$INSTALL_DIR"

zencode_remove_legacy_feature_directory "$FEATURES_DIR" "$INSTALL_DIR"

zencode_install_executable_atomically "$SIGNED_ZEN" "${INSTALL_DIR}/zen"

echo ""
echo "✓ ZenCODE installed successfully!"
echo ""
echo "  zen        → ${INSTALL_DIR}/zen"
echo "  source     → ${SOURCE_CHECKOUT_DIR}"
echo ""
echo "Make sure ${INSTALL_DIR} is in your PATH."
echo ""
echo "Run zen --setup to get started."
echo ""
