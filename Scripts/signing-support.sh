#!/usr/bin/env bash

# Local code signing of zen for the macOS installer. It needs
# install-support.sh, and Bash 3.2 as shipped by macOS.
#
# macOS recognizes a program by its signature. zen built on this Mac would be
# signed ad hoc, which identifies that single build: after every update the
# Keychain and the privacy permissions (TCC) would take it for a new program.
# The installer therefore creates a self-signed certificate and signs every
# update with it. The certificate needs no trust setting and is worth nothing
# on another Mac.
#
# Where the commands of the user can change the directory of zen, or one above
# it, no certificate could ever be used again, and zen is signed ad hoc.
# Elsewhere, since any command of the user can add a certificate with the same
# name, whose key it knows, the name says nothing: an existing certificate is
# used only when it signed the installed zen and no command of the user can have
# changed that zen. Otherwise the installer creates a new one and chooses it by
# its SHA-1.
#
# Whoever can use the private key can sign a fake zen and read what the Keychain
# gives to zen, so the key must never be usable without the user: it cannot be
# exported, no program is trusted to use it, and macOS asks to confirm every
# signature. Never import it with `-T <program>`, and never call
# `security set-key-partition-list` on it. Even without `-T`, `security import`
# trusts /usr/bin/security itself, which can sign too (`security cms -S`): that
# is what the empty `-T ""` prevents.

ZENCODE_SIGNING_IDENTITY_NAME="ZenCODE Local Code Signing"
# The CFBundleIdentifier of zen: `ZenCodeSigning.zenIdentifier`.
ZENCODE_SIGNING_IDENTIFIER="zen"
ZENCODE_SIGNING_VALIDITY_DAYS=7300
# How long macOS may wait for the user before zen is signed ad hoc.
ZENCODE_SIGNING_TIMEOUT_SECONDS=180
# Why the last step failed, and what to do, for the message to the user.
ZENCODE_SIGNING_FAILURE=""
ZENCODE_SIGNING_HINT="To sign it, run the installer again in a terminal of your Mac session."
ZENCODE_SIGNING_FINGERPRINT=""
ZENCODE_SIGNING_WORK_DIR=""
ZENCODE_SIGNING_CHILD_PID=""

# Removes the working files and ends a command still waiting for the user. Call
# it from the EXIT trap of the installer.
zencode_signing_cleanup() {
    if [ -n "$ZENCODE_SIGNING_CHILD_PID" ]; then
        kill "$ZENCODE_SIGNING_CHILD_PID" 2>/dev/null || true
        ZENCODE_SIGNING_CHILD_PID=""
    fi
    if [ -n "$ZENCODE_SIGNING_WORK_DIR" ]; then
        rm -rf "$ZENCODE_SIGNING_WORK_DIR"
        ZENCODE_SIGNING_WORK_DIR=""
    fi
}

# Runs a command with the given standard input, and ends it after SECONDS:
# macOS keeps a keychain request open until someone answers. Returns 124 when
# the time is over.
zencode_run_with_timeout() {
    local seconds="$1"
    shift
    local deadline=$((SECONDS + seconds))
    local status=0

    # Without `<&0` Bash gives /dev/null to a background command.
    "$@" <&0 &
    ZENCODE_SIGNING_CHILD_PID=$!
    while kill -0 "$ZENCODE_SIGNING_CHILD_PID" 2>/dev/null; do
        if [ "$SECONDS" -ge "$deadline" ]; then
            kill "$ZENCODE_SIGNING_CHILD_PID" 2>/dev/null || true
            wait "$ZENCODE_SIGNING_CHILD_PID" 2>/dev/null || true
            ZENCODE_SIGNING_CHILD_PID=""
            return 124
        fi
        sleep 0.2
    done
    wait "$ZENCODE_SIGNING_CHILD_PID" || status=$?
    ZENCODE_SIGNING_CHILD_PID=""
    return "$status"
}

# Prints the keychain of the identity: $ZENCODE_SIGNING_KEYCHAIN, else the login
# keychain. Fails when that file does not exist.
zencode_signing_keychain() {
    local keychain="${ZENCODE_SIGNING_KEYCHAIN:-}"
    if [ -z "$keychain" ]; then
        keychain="$(
            /usr/bin/security login-keychain 2>/dev/null \
                | sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p'
        )" || true
    fi
    [ -n "$keychain" ] && [ -f "$keychain" ] || return 1
    printf '%s\n' "$keychain"
}

# Succeeds, setting ZENCODE_SIGNING_FAILURE, when nobody can answer macOS here.
zencode_signing_is_unattended() {
    if [ -n "${CI:-}" ]; then
        ZENCODE_SIGNING_FAILURE="this is a CI run"
    elif [ "$(id -u)" -eq 0 ]; then
        ZENCODE_SIGNING_FAILURE="the installer runs as root; run it as your user, it calls sudo when needed"
    elif [ -n "${SSH_CONNECTION:-}" ] || [ -n "${SSH_TTY:-}" ]; then
        ZENCODE_SIGNING_FAILURE="this is an SSH session, where macOS cannot ask you to confirm"
    elif [ "$(/bin/launchctl managername 2>/dev/null)" != "Aqua" ]; then
        ZENCODE_SIGNING_FAILURE="this is not a graphical session, so macOS cannot ask you to confirm"
    else
        return 1
    fi
}

# Prints the SHA-1 of the certificate of each identity of the installer in
# KEYCHAIN. It is not trusted, so it is listed among the matching identities
# only, never among the valid ones.
zencode_signing_identities() {
    /usr/bin/security find-identity -p codesigning "$1" 2>/dev/null \
        | sed -n "s/^ *[0-9][0-9]*) \([0-9A-F]\{40\}\) \"${ZENCODE_SIGNING_IDENTITY_NAME}\".*/\1/p" \
        | sort -u
}

# Prints the SHA-1 of the certificate that signed the program at PATH, if any.
zencode_signing_certificate_of() {
    /usr/bin/codesign -d -r- "$1" 2>/dev/null \
        | sed -n 's/^designated => .*certificate leaf = H"\([0-9a-fA-F]\{40\}\)".*/\1/p' \
        | tr 'a-f' 'A-F'
}

# Succeeds when the program at PATH is a file that the user neither owns nor can
# write. It says who can have changed it only where
# zencode_installation_is_the_users fails.
zencode_installed_zen_is_protected() {
    local path="$1"
    [ -f "$path" ] && [ ! -L "$path" ] && [ ! -O "$path" ] && [ ! -w "$path" ]
}

# Prints the first directory that the user owns or can write among DIRECTORY and
# those above it, and fails when there is none.
zencode_directory_of_the_user() {
    local directory="$1"
    local parent=""

    while true; do
        if [ -O "$directory" ] || [ -w "$directory" ]; then
            printf '%s\n' "$directory"
            return 0
        fi
        parent="$(dirname "$directory")"
        [ "$parent" != "$directory" ] || return 1
        directory="$parent"
    done
}

# Succeeds, printing that directory, when the commands of the user can replace
# the zen at PATH: the user owns or can write its directory, or one above it,
# either as PATH names them or where the links among them lead, as /var and /tmp
# do. A directory that does not exist yet counts as the closest one that does.
zencode_installation_is_the_users() {
    local directory=""
    local resolved=""

    directory="$(dirname "$1")"
    while [ ! -e "$directory" ]; do
        directory="$(dirname "$directory")"
    done
    zencode_directory_of_the_user "$directory" && return 0
    # A directory that cannot be entered proves nothing.
    if ! resolved="$(CDPATH='' cd -- "$directory" 2>/dev/null && pwd -P)"; then
        printf '%s\n' "$directory"
        return 0
    fi
    zencode_directory_of_the_user "$resolved"
}

# Tells which certificates of KEYCHAIN have the name of the installer's but are
# not USED to sign zen. They are never deleted: the installer cannot know who
# made them.
zencode_report_unused_identities() {
    local keychain="$1"
    local used="$2"
    local unused=""

    unused="$(
        zencode_signing_identities "$keychain" | grep -vx "${used:-none}" | sed 's/^/           /'
    )" || return 0
    cat >&2 <<EOF
Notice: ${keychain} also holds these "${ZENCODE_SIGNING_IDENTITY_NAME}"
        certificates, which do not sign zen (SHA-1):
${unused}
        The installer does not delete them. If you do not need them, delete them
        in Keychain Access.
EOF
}

# Creates the identity in KEYCHAIN and sets ZENCODE_SIGNING_FINGERPRINT to it.
# The private key goes through pipes only: it is never in a file nor in the
# arguments of a command. The pipes are process substitutions so that
# zencode_run_with_timeout runs in this shell, where zencode_signing_cleanup
# finds the command it waits for.
zencode_create_signing_identity() {
    local keychain="$1"
    local key=""
    local certificate=""
    local fingerprint=""
    local log="${ZENCODE_SIGNING_WORK_DIR}/import.log"
    # The keychain request names the key after the file it was imported from.
    local key_source="${ZENCODE_SIGNING_WORK_DIR}/${ZENCODE_SIGNING_IDENTITY_NAME}"
    local configuration="${ZENCODE_SIGNING_WORK_DIR}/certificate.cnf"

    ln -sf /dev/stdin "$key_source"
    cat > "$configuration" <<EOF
[req]
distinguished_name = name
x509_extensions = extensions
prompt = no
[name]
CN = ${ZENCODE_SIGNING_IDENTITY_NAME}
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

    if ! key="$(/usr/bin/openssl genrsa 2048 2>/dev/null)" \
        || ! certificate="$(
            printf '%s\n' "$key" | /usr/bin/openssl req -x509 -new -sha256 -key /dev/stdin \
                -days "$ZENCODE_SIGNING_VALIDITY_DAYS" -config "$configuration" 2>/dev/null
        )" \
        || ! fingerprint="$(
            printf '%s\n' "$certificate" | /usr/bin/openssl x509 -noout -sha1 -fingerprint \
                | sed 's/^.*=//; s/://g'
        )"; then
        ZENCODE_SIGNING_FAILURE="the certificate could not be created"
        return 1
    fi

    if ! zencode_run_with_timeout "$ZENCODE_SIGNING_TIMEOUT_SECONDS" \
        /usr/bin/security import /dev/stdin -k "$keychain" -t cert -f openssl \
        < <(printf '%s\n' "$certificate") >"$log" 2>&1; then
        ZENCODE_SIGNING_FAILURE="the certificate could not be saved in ${keychain}: $(tail -n 1 "$log")"
        return 1
    fi
    if ! zencode_run_with_timeout "$ZENCODE_SIGNING_TIMEOUT_SECONDS" \
        /usr/bin/security import "$key_source" -k "$keychain" -t priv -f openssl -x -T "" \
        < <(printf '%s\n' "$key") >"$log" 2>&1; then
        ZENCODE_SIGNING_FAILURE="the private key could not be saved in ${keychain}: $(tail -n 1 "$log")"
        /usr/bin/security delete-certificate -Z "$fingerprint" "$keychain" >/dev/null 2>&1 || true
        return 1
    fi
    ZENCODE_SIGNING_FINGERPRINT="$fingerprint"
}

# Sets ZENCODE_SIGNING_FINGERPRINT to the identity to sign with. INSTALLED is
# the zen being replaced. When the installation is the user's there is none.
# Otherwise the identity of INSTALLED is used again only when KEYCHAIN holds it
# and no command of the user can have changed that zen; else a new one is
# created.
zencode_select_signing_identity() {
    local keychain="$1"
    local installed="$2"
    local identities=""
    local installed_fingerprint=""
    local users_directory=""

    ZENCODE_SIGNING_FINGERPRINT=""
    # First of all: where the user can replace zen, or a directory on its way,
    # nothing about the installed zen can be trusted.
    if users_directory="$(zencode_installation_is_the_users "$installed")"; then
        ZENCODE_SIGNING_FAILURE="your commands can change ${users_directory}, so no certificate could be trusted to sign the next update"
        ZENCODE_SIGNING_HINT="To sign it, install into a directory that your user cannot change, nor any above it (--prefix)."
        zencode_report_unused_identities "$keychain" ""
        return 1
    fi
    if [ -f "$installed" ]; then
        installed_fingerprint="$(zencode_signing_certificate_of "$installed")" || true
    fi
    identities="$(zencode_signing_identities "$keychain")" || true
    if [ -n "$installed_fingerprint" ]; then
        if ! printf '%s\n' "$identities" | grep -qx "$installed_fingerprint"; then
            cat >&2 <<EOF
Warning: the certificate that signed ${installed} is not in ${keychain}.
         zen gets another signature, and macOS asks for its permissions and
         tokens again. If you did not delete or replace the certificate
         "${ZENCODE_SIGNING_IDENTITY_NAME}" yourself, another program did: refuse.
EOF
        elif zencode_installed_zen_is_protected "$installed" \
            && /usr/bin/codesign --verify --strict \
                -R="certificate leaf = H\"${installed_fingerprint}\"" "$installed" 2>/dev/null; then
            ZENCODE_SIGNING_FINGERPRINT="$installed_fingerprint"
        fi
    fi

    if [ -z "$ZENCODE_SIGNING_FINGERPRINT" ]; then
        echo "Creating a signing identity for zen in ${keychain}..."
        zencode_create_signing_identity "$keychain" || return 1
        identities="$(zencode_signing_identities "$keychain")" || true
        if ! printf '%s\n' "$identities" | grep -qx "$ZENCODE_SIGNING_FINGERPRINT"; then
            ZENCODE_SIGNING_FAILURE="the new identity is not in ${keychain}"
            return 1
        fi
        echo "Created \"${ZENCODE_SIGNING_IDENTITY_NAME}\". Updates sign zen with it; do not delete it."
    fi
    zencode_report_unused_identities "$keychain" "$ZENCODE_SIGNING_FINGERPRINT"
}

# Signs the program at PATH with the hardened runtime and ENTITLEMENTS. The
# remaining arguments choose the identity, as in `codesign --sign`.
zencode_codesign_zen() {
    local path="$1"
    local entitlements="$2"
    shift 2
    zencode_run_with_timeout "$ZENCODE_SIGNING_TIMEOUT_SECONDS" \
        /usr/bin/codesign --force --sign "$@" \
        --identifier "$ZENCODE_SIGNING_IDENTIFIER" \
        --options runtime \
        --entitlements "$entitlements" \
        --timestamp=none \
        "$path" </dev/null
}

# Succeeds when the signature of the program at PATH is valid and macOS runs it.
zencode_signed_zen_works() {
    /usr/bin/codesign --verify --strict "$1" 2>/dev/null \
        && zencode_run_with_timeout 60 "$1" --version </dev/null >/dev/null 2>&1
}

# Signs the zen at PATH with the local identity; sets ZENCODE_SIGNING_FAILURE
# and fails when that is not possible.
zencode_sign_zen_with_local_identity() {
    local path="$1"
    local entitlements="$2"
    local installed="$3"
    local keychain=""
    local log="${ZENCODE_SIGNING_WORK_DIR}/codesign.log"
    local status=0

    if zencode_signing_is_unattended; then
        return 1
    fi
    if ! keychain="$(zencode_signing_keychain)"; then
        ZENCODE_SIGNING_FAILURE="the keychain for the signing identity does not exist"
        return 1
    fi
    zencode_select_signing_identity "$keychain" "$installed" || return 1

    cat <<EOF

macOS now asks to use the key "${ZENCODE_SIGNING_IDENTITY_NAME}" to sign zen.
  - Enter the password of your login keychain, normally the one of your Mac.
  - Choose "Allow", not "Always Allow": with "Always Allow" any program, a
    command of the model included, could sign a fake zen and read the tokens
    that the Keychain gives to zen.
Without an answer within ${ZENCODE_SIGNING_TIMEOUT_SECONDS} seconds zen is signed ad hoc.

EOF
    zencode_codesign_zen "$path" "$entitlements" \
        "$ZENCODE_SIGNING_FINGERPRINT" --keychain "$keychain" 2>"$log" || status=$?
    if [ "$status" -eq 124 ]; then
        ZENCODE_SIGNING_FAILURE="nobody answered macOS within ${ZENCODE_SIGNING_TIMEOUT_SECONDS} seconds"
        return 1
    elif [ "$status" -ne 0 ]; then
        ZENCODE_SIGNING_FAILURE="macOS did not allow it: $(tail -n 1 "$log" | sed 's/^.*: //')"
        return 1
    elif ! zencode_signed_zen_works "$path"; then
        ZENCODE_SIGNING_FAILURE="macOS does not run the signed program"
        return 1
    fi
}

# Copies the zen at SOURCE to TARGET and signs the copy: with the local identity
# or, when it cannot be used, ad hoc. Fails only when neither gives a program
# that runs. INSTALLED is the zen being replaced.
zencode_make_signed_zen() {
    local source_path="$1"
    local target_path="$2"
    local entitlements="$3"
    local installed="$4"

    cp "$source_path" "$target_path"
    if zencode_sign_zen_with_local_identity "$target_path" "$entitlements" "$installed"; then
        echo "Signed zen with \"${ZENCODE_SIGNING_IDENTITY_NAME}\"."
        return 0
    fi

    # A new copy: codesign may have been stopped while it wrote.
    cp "$source_path" "$target_path"
    if ! zencode_codesign_zen "$target_path" "$entitlements" - 2>/dev/null \
        || ! zencode_signed_zen_works "$target_path"; then
        echo "Error: zen could not be signed, or macOS does not run it once signed." >&2
        return 1
    fi
    cat >&2 <<EOF
Warning: zen is signed ad hoc, without the local identity: ${ZENCODE_SIGNING_FAILURE}.
         It works, but macOS takes this build for a new program: it may ask again
         for access to the tokens in the Keychain and for the privacy permissions
         of scheduled prompts, and scheduled prompts may fail until you answer.
         ${ZENCODE_SIGNING_HINT}
EOF
}
