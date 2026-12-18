#!/usr/bin/env bash
#
# build-llama-embedding-server.sh - build llama-server, the server ZenCODE runs
# for local memory embeddings, from a pinned llama.cpp commit.
#
# `zen --setup` runs this script on the user's machine only when local memory
# embeddings are chosen; llama.cpp is never part of the build of zen itself.
# The result is one self-contained executable: the llama.cpp and ggml libraries
# are linked statically, Metal (macOS) uses the shader sources embedded in the
# binary (no Metal Toolchain needed), Linux builds the CPU backend, and neither
# the web UI nor HTTPS support is built.
#
# Usage:
#   build-llama-embedding-server.sh --source <dir> --prefix <dir>
#                                   --repository <url> --tag <tag>
#                                   --commit <sha> [--jobs N]
#   build-llama-embedding-server.sh --check-prerequisites
#
# Options:
#   --source <dir>         llama.cpp checkout.  Reused when its HEAD is <sha>
#                          and no tracked file is modified; otherwise recreated
#                          with git init and a shallow fetch of <sha>.  An
#                          existing directory is replaced only when it is
#                          empty or was created by this script.
#   --prefix <dir>         Install prefix: the server is installed atomically
#                          as <dir>/bin/llama-server.
#   --repository <url>     Git repository to fetch from (https:// or file://).
#   --tag <tag>            Release tag of <sha>, shown in the log.
#   --commit <sha>         Full 40-character commit to build.
#   --jobs N               Parallel compile jobs (default: number of CPUs).
#   --check-prerequisites  Only check git, CMake and the C/C++ compilers.
#   -h, --help             Show this help.
#
# Environment:
#   CC, CXX                Compiler overrides, honoured by CMake.
#
# Exit status: 0 on success, 1 on failure, 2 for invalid arguments, 3 when a
# prerequisite is missing.  Each missing prerequisite is reported on a line
# starting with "missing: ", followed by lines starting with "install: " that
# give the commands installing them.
#
# The CMake build tree is <source>/build-zencode; it is kept after a failure,
# so a new run resumes the build, and removed once the server is installed.
#
# Requires bash 3.2 or newer (macOS /bin/bash) and a POSIX userland.

set -euo pipefail
umask 077

usage() {
    sed -n '3,/^# Requires bash/p' "$0" | sed -e 's/^# \{0,1\}//' -e '/^Requires bash/d'
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage_error() {
    printf 'error: %s\n' "$*" >&2
    usage >&2
    exit 2
}

step() {
    printf '==> %s\n' "$*"
}

# Prints a command (shell-quoted) and runs it.
run() {
    printf '+'
    printf ' %q' "$@"
    printf '\n'
    "$@"
}

# ----------------------------------------------------------------------------
# Long-running commands and interruption
# ----------------------------------------------------------------------------

# bash runs a trap only once the foreground command has finished, so a fetch
# or a compilation would ignore TERM until its end.  Long commands therefore
# run in the background while the script waits for them: `wait` returns as
# soon as a trapped signal arrives, and the trap stops the whole command tree.
CHILD_PID=""

run_long() {
    printf '+'
    printf ' %q' "$@"
    printf '\n'
    "$@" &
    CHILD_PID=$!
    local status=0
    wait "$CHILD_PID" || status=$?
    CHILD_PID=""
    return "$status"
}

# Every descendant of process $1 (children, grandchildren, ...).
descendants() {
    ps -A -o pid= -o ppid= 2>/dev/null | awk -v root="$1" '
        { parent[$1] = $2; pids[NR] = $1 }
        END {
            found[root] = 1
            changed = 1
            while (changed) {
                changed = 0
                for (i in pids) {
                    pid = pids[i]
                    if (!(pid in found) && (parent[pid] in found)) {
                        found[pid] = 1
                        changed = 1
                    }
                }
            }
            for (pid in found) {
                if (pid != root) {
                    print pid
                }
            }
        }'
}

stop_child() {
    if [ -n "$CHILD_PID" ]; then
        # shellcheck disable=SC2046 # one word per process id
        kill -TERM $(descendants "$CHILD_PID") "$CHILD_PID" 2>/dev/null || true
        wait "$CHILD_PID" 2>/dev/null || true
        CHILD_PID=""
    fi
}

WORK=""
TMP_SOURCE=""
STAGED=""

cleanup() {
    stop_child
    if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
    if [ -n "$TMP_SOURCE" ]; then rm -rf "$TMP_SOURCE"; fi
    if [ -n "$STAGED" ]; then rm -f "$STAGED"; fi
}

on_signal() {
    trap - INT TERM HUP
    printf 'error: interrupted\n' >&2
    stop_child
    exit "$1"
}

trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

# ----------------------------------------------------------------------------
# Arguments
# ----------------------------------------------------------------------------

SOURCE=""
PREFIX=""
REPOSITORY=""
TAG=""
COMMIT=""
JOBS=""
CHECK_ONLY=0

need_value() {
    [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "$1 needs a value"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --check-prerequisites)
            CHECK_ONLY=1
            shift
            ;;
        --source|--prefix|--repository|--tag|--commit|--jobs)
            need_value "$@"
            case "$1" in
                --source) SOURCE="$2" ;;
                --prefix) PREFIX="$2" ;;
                --repository) REPOSITORY="$2" ;;
                --tag) TAG="$2" ;;
                --commit) COMMIT="$2" ;;
                --jobs) JOBS="$2" ;;
            esac
            shift 2
            ;;
        --source=*) SOURCE="${1#*=}"; shift ;;
        --prefix=*) PREFIX="${1#*=}"; shift ;;
        --repository=*) REPOSITORY="${1#*=}"; shift ;;
        --tag=*) TAG="${1#*=}"; shift ;;
        --commit=*) COMMIT="${1#*=}"; shift ;;
        --jobs=*) JOBS="${1#*=}"; shift ;;
        *)
            usage_error "unknown argument: $1"
            ;;
    esac
done

HOST_OS="$(uname -s)"
case "$HOST_OS" in
    Darwin|Linux) ;;
    *) die "unsupported host OS: $HOST_OS (macOS and Linux are supported)" ;;
esac

if [ "$CHECK_ONLY" -eq 0 ]; then
    [ -n "$SOURCE" ] || usage_error "--source is required"
    [ -n "$PREFIX" ] || usage_error "--prefix is required"
    [ -n "$REPOSITORY" ] || usage_error "--repository is required"
    [ -n "$TAG" ] || usage_error "--tag is required"
    [ -n "$COMMIT" ] || usage_error "--commit is required"

    case "$COMMIT" in
        *[!0-9a-f]*) usage_error "--commit must be a full lowercase hexadecimal commit: $COMMIT" ;;
    esac
    [ "${#COMMIT}" -eq 40 ] || usage_error "--commit must have 40 hexadecimal digits: $COMMIT"
    case "$TAG" in
        -*|*[!A-Za-z0-9._-]*) usage_error "invalid --tag '$TAG' (allowed: letters, digits, . _ -)" ;;
    esac
    case "$REPOSITORY" in
        https://?*|file:///?*) ;;
        *) usage_error "--repository must be an https:// or file:// URL: $REPOSITORY" ;;
    esac
    if [ -n "$JOBS" ]; then
        case "$JOBS" in
            *[!0-9]*) usage_error "--jobs must be a positive integer: $JOBS" ;;
        esac
        [ "$JOBS" -ge 1 ] && [ "$JOBS" -le 1024 ] || usage_error "--jobs must be between 1 and 1024: $JOBS"
    fi

    case "$SOURCE" in
        /*) ;;
        *) SOURCE="$PWD/$SOURCE" ;;
    esac
    case "$PREFIX" in
        /*) ;;
        *) PREFIX="$PWD/$PREFIX" ;;
    esac
    SOURCE="${SOURCE%/}"
    PREFIX="${PREFIX%/}"
    [ -n "$SOURCE" ] && [ -n "$PREFIX" ] || die "--source and --prefix cannot be the root directory"
    case "$PREFIX/" in
        "$SOURCE"/*) die "--prefix cannot be inside --source: $PREFIX" ;;
    esac
    case "$SOURCE/" in
        "$PREFIX"/*) die "--source cannot be inside --prefix: $SOURCE" ;;
    esac
fi

# ----------------------------------------------------------------------------
# Prerequisites
# ----------------------------------------------------------------------------

# CMake 3.18: scripts/ui-assets.cmake, which the llama-server target runs at
# build time, declares cmake_minimum_required(VERSION 3.18); the top-level
# CMakeLists.txt needs 3.14.
MIN_CMAKE_MAJOR=3
MIN_CMAKE_MINOR=18

CC_BIN="${CC:-cc}"
CXX_BIN="${CXX:-c++}"

MISSING_COUNT=0
NEED_TOOLCHAIN=0
NEED_CMAKE=0
CMAKE_TOO_OLD=0

missing() {
    printf 'missing: %s\n' "$*"
    MISSING_COUNT=$((MISSING_COUNT + 1))
}

cmake_version() {
    cmake --version 2>/dev/null | sed -n 's/^cmake version \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -n 1
}

check_prerequisites() {
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/zencode-llama-check.XXXXXX")"

    if [ "$HOST_OS" = "Darwin" ] && ! xcode-select -p >/dev/null 2>&1; then
        missing "the Xcode Command Line Tools (C/C++ compiler, git, make)"
        NEED_TOOLCHAIN=1
    else
        if ! git --version >/dev/null 2>&1; then
            missing "git"
            NEED_TOOLCHAIN=1
        fi
        if ! make --version >/dev/null 2>&1; then
            missing "make"
            NEED_TOOLCHAIN=1
        fi
        printf 'int main(void) { return 0; }\n' > "$WORK/check.c"
        if ! "$CC_BIN" "$WORK/check.c" -o "$WORK/check-c" >/dev/null 2>&1; then
            missing "a working C compiler ($CC_BIN)"
            NEED_TOOLCHAIN=1
        fi
        printf '#include <string>\nint main() { std::string s("x"); return static_cast<int>(s.size()) - 1; }\n' \
            > "$WORK/check.cpp"
        if ! "$CXX_BIN" -std=c++17 "$WORK/check.cpp" -o "$WORK/check-cxx" >/dev/null 2>&1; then
            missing "a working C++17 compiler ($CXX_BIN)"
            NEED_TOOLCHAIN=1
        fi
    fi

    if ! command -v cmake >/dev/null 2>&1; then
        missing "CMake $MIN_CMAKE_MAJOR.$MIN_CMAKE_MINOR or newer"
        NEED_CMAKE=1
    else
        local version major minor
        version="$(cmake_version || true)"
        major="${version%%.*}"
        minor="${version#*.}"
        if [ -z "$version" ]; then
            missing "CMake $MIN_CMAKE_MAJOR.$MIN_CMAKE_MINOR or newer (the version of $(command -v cmake) cannot be read)"
            NEED_CMAKE=1
        elif [ "$major" -lt "$MIN_CMAKE_MAJOR" ] \
            || { [ "$major" -eq "$MIN_CMAKE_MAJOR" ] && [ "$minor" -lt "$MIN_CMAKE_MINOR" ]; }; then
            missing "CMake $MIN_CMAKE_MAJOR.$MIN_CMAKE_MINOR or newer (found $version)"
            NEED_CMAKE=1
            CMAKE_TOO_OLD=1
        fi
    fi

    rm -rf "$WORK"
    WORK=""

    if [ "$MISSING_COUNT" -eq 0 ]; then
        step "Prerequisites found: $(git --version), cmake $(cmake_version), $CC_BIN, $CXX_BIN"
        return 0
    fi
    case "$HOST_OS" in
        Darwin)
            if [ "$NEED_TOOLCHAIN" -eq 1 ]; then
                printf 'install: xcode-select --install\n'
            fi
            if [ "$NEED_CMAKE" -eq 1 ]; then
                printf 'install: brew install cmake    # or the installer from https://cmake.org/download/\n'
            fi
            ;;
        Linux)
            printf 'install: sudo apt install build-essential cmake git    # Debian, Ubuntu, Raspberry Pi OS\n'
            if [ "$CMAKE_TOO_OLD" -eq 1 ]; then
                printf 'install: pip3 install --user --upgrade cmake    # when the distribution CMake is older than %s.%s\n' \
                    "$MIN_CMAKE_MAJOR" "$MIN_CMAKE_MINOR"
            fi
            ;;
    esac
    exit 3
}

step "Checking the build prerequisites"
check_prerequisites
if [ "$CHECK_ONLY" -eq 1 ]; then
    exit 0
fi

if [ -z "$JOBS" ]; then
    if [ "$HOST_OS" = "Darwin" ]; then
        JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    else
        JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
    fi
    case "$JOBS" in
        ''|*[!0-9]*|0) JOBS=4 ;;
    esac
fi

# A credential prompt would wait forever: stdin is not a terminal.
export GIT_TERMINAL_PROMPT=0

# ----------------------------------------------------------------------------
# Sources
# ----------------------------------------------------------------------------

# Marks a checkout this script created, which it may delete and recreate.
SOURCE_MARKER="zencode-llama-source"

source_head() {
    git -C "$1" rev-parse --verify -q HEAD 2>/dev/null || true
}

is_reusable_source() {
    [ -d "$SOURCE/.git" ] \
        && [ "$(source_head "$SOURCE")" = "$COMMIT" ] \
        && git -C "$SOURCE" diff --quiet HEAD -- >/dev/null 2>&1
}

if is_reusable_source; then
    step "Reusing the llama.cpp sources in $SOURCE ($TAG, $COMMIT)"
else
    if [ -L "$SOURCE" ]; then
        die "$SOURCE is a symbolic link; remove it or choose another --source"
    fi
    if [ -e "$SOURCE" ]; then
        [ -d "$SOURCE" ] || die "$SOURCE exists and is not a directory"
        if [ -n "$(ls -A "$SOURCE")" ] && [ ! -f "$SOURCE/.git/$SOURCE_MARKER" ]; then
            die "$SOURCE is not a llama.cpp checkout created by ZenCODE; remove it or choose another --source"
        fi
    fi

    step "Fetching llama.cpp $TAG ($COMMIT) from $REPOSITORY"
    SOURCE_PARENT="$(dirname "$SOURCE")"
    mkdir -p "$SOURCE_PARENT"
    TMP_SOURCE="$(mktemp -d "$SOURCE_PARENT/.$(basename "$SOURCE").fetch.XXXXXX")"
    run git -c init.defaultBranch=zencode init -q "$TMP_SOURCE"
    : > "$TMP_SOURCE/.git/$SOURCE_MARKER"
    run_long git -C "$TMP_SOURCE" fetch --depth 1 --no-tags "$REPOSITORY" "$COMMIT" \
        || die "could not fetch commit $COMMIT from $REPOSITORY"
    run git -C "$TMP_SOURCE" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
    FETCHED="$(source_head "$TMP_SOURCE")"
    [ "$FETCHED" = "$COMMIT" ] || die "fetched commit $FETCHED instead of $COMMIT"

    rm -rf "$SOURCE"
    mv "$TMP_SOURCE" "$SOURCE"
    TMP_SOURCE=""
fi

HEAD_COMMIT="$(source_head "$SOURCE")"
[ "$HEAD_COMMIT" = "$COMMIT" ] || die "the checkout in $SOURCE is at '$HEAD_COMMIT', expected $COMMIT"

# ----------------------------------------------------------------------------
# Configure and build
# ----------------------------------------------------------------------------

BUILD_DIR="$SOURCE/build-zencode"

# Only what llama-server needs (verified against the CMakeLists.txt files of
# the pinned commit):
# - the server target exists only with LLAMA_BUILD_COMMON, LLAMA_BUILD_TOOLS
#   and LLAMA_BUILD_SERVER (on by default for a top-level build, set anyway);
# - static libraries, so the binary needs no libllama/libggml/libmtmd;
# - no tests, examples or unified app;
# - no web UI: LLAMA_BUILD_UI would run npm, LLAMA_USE_PREBUILT_UI would
#   download the UI from Hugging Face at build time;
# - no HTTPS (LLAMA_OPENSSL): the server listens on loopback only, and the
#   model is downloaded by ZenCODE, not by llama-server;
# - no ccache, so nothing is written outside the source directory;
# - the Makefile generator whatever CMAKE_GENERATOR says, since make is what
#   the prerequisites check looks for.
CMAKE_ARGS=(
    -S "$SOURCE"
    -B "$BUILD_DIR"
    -G "Unix Makefiles"
    -DCMAKE_BUILD_TYPE=Release
    -DBUILD_SHARED_LIBS=OFF
    -DLLAMA_BUILD_COMMON=ON
    -DLLAMA_BUILD_TOOLS=ON
    -DLLAMA_BUILD_SERVER=ON
    -DLLAMA_BUILD_TESTS=OFF
    -DLLAMA_BUILD_EXAMPLES=OFF
    -DLLAMA_BUILD_APP=OFF
    -DLLAMA_BUILD_UI=OFF
    -DLLAMA_USE_PREBUILT_UI=OFF
    -DLLAMA_OPENSSL=OFF
    -DGGML_CCACHE=OFF
)
case "$HOST_OS" in
    Darwin)
        # Metal with the shader sources embedded in the binary and compiled at
        # run time (GGML_METAL_EMBED_LIBRARY, on by default with Metal): no
        # Metal Toolchain and no default.metallib next to the binary.  OpenMP
        # off: Apple clang has none, and a Homebrew libomp would become an
        # external dynamic dependency.  The host architecture is explicit, so
        # an x86_64 CMake running under Rosetta still builds a native binary.
        CMAKE_ARGS+=(
            -DGGML_METAL=ON
            -DGGML_METAL_EMBED_LIBRARY=ON
            -DGGML_OPENMP=OFF
            "-DCMAKE_OSX_ARCHITECTURES=$(uname -m)"
        )
        ;;
    Linux)
        # CPU backend (the ggml default off Apple), optimized for this machine
        # (GGML_NATIVE, on by default).
        CMAKE_ARGS+=(-DGGML_METAL=OFF)
        ;;
esac

step "Configuring llama.cpp in $BUILD_DIR"
run_long cmake "${CMAKE_ARGS[@]}" || die "CMake could not configure llama.cpp (see the log above)"

step "Building llama-server ($JOBS parallel jobs)"
run_long cmake --build "$BUILD_DIR" --target llama-server --config Release --parallel "$JOBS" \
    || die "the llama-server build failed (see the log above)"

BUILT="$BUILD_DIR/bin/llama-server"
[ -f "$BUILT" ] && [ -x "$BUILT" ] || die "the build did not produce $BUILT"

# ----------------------------------------------------------------------------
# Self-containment check
# ----------------------------------------------------------------------------

step "Checking that llama-server needs no llama.cpp library"
case "$HOST_OS" in
    Darwin)
        command -v otool >/dev/null 2>&1 || die "otool not found (it is part of the Xcode Command Line Tools)"
        LIBRARIES="$(otool -L "$BUILT")" || die "otool cannot read $BUILT: $LIBRARIES"
        LIBRARIES="$(printf '%s\n' "$LIBRARIES" | sed -e '1d' -e 's/^[[:space:]]*//' -e 's/ (compatibility version.*$//')"
        printf '%s\n' "$LIBRARIES"
        # Only the system (libSystem, libc++, frameworks such as Metal and
        # Accelerate) is allowed.
        while IFS= read -r library; do
            case "$library" in
                '') ;;
                /usr/lib/*|/System/Library/*) ;;
                *) die "llama-server links a library outside the system: $library" ;;
            esac
        done <<EOF
$LIBRARIES
EOF
        ;;
    Linux)
        command -v ldd >/dev/null 2>&1 || die "ldd not found (it is part of the C library tools)"
        LIBRARIES="$(ldd "$BUILT" 2>&1)" || die "ldd cannot read $BUILT: $LIBRARIES"
        printf '%s\n' "$LIBRARIES"
        # System libraries only (libc, libstdc++, libgomp, ...): nothing from
        # llama.cpp, nothing from the source tree, nothing missing.
        while IFS= read -r library; do
            case "$library" in
                *"not found"*) die "llama-server needs a library that is not installed: $library" ;;
                *libllama*|*libggml*|*libmtmd*|*"$SOURCE"*) die "llama-server links a llama.cpp library: $library" ;;
            esac
        done <<EOF
$LIBRARIES
EOF
        ;;
esac

# ----------------------------------------------------------------------------
# Install
# ----------------------------------------------------------------------------

BIN_DIR="$PREFIX/bin"
TARGET="$BIN_DIR/llama-server"
step "Installing $TARGET"
mkdir -p "$BIN_DIR"
STAGED="$(mktemp "$BIN_DIR/.llama-server.XXXXXX")"
cp "$BUILT" "$STAGED"
chmod 0755 "$STAGED"

printf '+ %q --version\n' "$STAGED"
if ! VERSION_OUTPUT="$("$STAGED" --version 2>&1)"; then
    printf '%s\n' "$VERSION_OUTPUT"
    die "the built llama-server does not start"
fi
printf '%s\n' "$VERSION_OUTPUT"

# Same directory, so this is an atomic rename: a running server keeps the
# previous file, and a new start always finds a complete binary.
mv -f "$STAGED" "$TARGET"
STAGED=""

step "Removing the build tree $BUILD_DIR"
rm -rf "$BUILD_DIR"

step "llama-server $TAG ready: $TARGET"
