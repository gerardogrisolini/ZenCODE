//
//  LocalExecPermissionPolicy.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

/// The permission policy shared by every consent channel: what an "Always"
/// covers and its persistence in the permissions manifest, for `local.exec` and
/// every other tool, and the sanitizing of the untrusted request fields shown to
/// the operator.
///
/// It is channel-neutral: ``ChatToolConsentAuthorizer`` relies on it for every
/// host, and the Telegram channel for the access to the workspace folder.
package enum LocalExecPermissionPolicy {
    /// The executable identities of `command` that a local-exec permission
    /// covers, in persisted form: every authorizable executable, in order.
    /// The shared parser's structured candidates filter harmless built-ins and
    /// keywords, comments, and decorative echo/printf, so that e.g.
    /// `pwd && rm -rf tmp` yields `rm` rather than the inert `pwd`.
    package static func persistedCommandPermissionIdentities(for command: String) -> [String] {
        LocalExecCommandParser.authorizationCandidates(in: command).map(\.identity)
    }

    // MARK: - "Always"

    /// What an "Always" given to a request covers, whatever the session, the
    /// folder, the agent, or the channel.
    package enum AlwaysGrant: Equatable {
        /// Every executable of a `local.exec` command, with any arguments, but
        /// only in the environment and with the options its identity names.
        case executables([String])
        /// This operation of the tool only. It is also what a `local.exec`
        /// command covers when its executables cannot all be told or a
        /// redirection of it writes a file: the whole command, never a part of it.
        case operation(AgentPermissionsManifest.AllowedOperation)
    }

    package static func alwaysGrant(for request: AgentToolAuthorizationRequest) -> AlwaysGrant {
        if request.toolName == "local.exec" {
            let identities = persistedCommandPermissionIdentities(for: request.command)
            if !identities.isEmpty, !identities.contains(where: LocalExecCommandParser.isNonPersistableIdentity) {
                return .executables(identities)
            }
        }
        return .operation(.init(tool: request.toolName, command: request.command))
    }

    /// Whether an "Always" saved in the permissions manifest, or in `unsaved`,
    /// covers `request`.
    package static func isAlwaysAllowed(
        _ request: AgentToolAuthorizationRequest,
        unsaved: AgentPermissionsManifest = AgentPermissionsManifest()
    ) -> Bool {
        isCovered(request, by: [persistedPermissions(), unsaved].compactMap(\.self))
    }

    /// Whether the approvals of `manifests` together cover `request`.
    static func isCovered(
        _ request: AgentToolAuthorizationRequest,
        by manifests: [AgentPermissionsManifest]
    ) -> Bool {
        switch alwaysGrant(for: request) {
        case let .executables(identities):
            return identities.allSatisfy { identity in
                manifests.contains { $0.containsLocalExecAllowedCommand(identity) }
            }
        case let .operation(operation):
            return manifests.contains { $0.allowedOperations.contains(operation) }
        }
    }

    /// Saves the "Always" given to `request` in the permissions manifest.
    package static func saveAlwaysAllowed(_ request: AgentToolAuthorizationRequest) throws {
        try AgentPermissionsManifestStore.update { adding(request, to: $0) }
    }

    /// `manifest` with what an "Always" given to `request` covers.
    static func adding(
        _ request: AgentToolAuthorizationRequest,
        to manifest: AgentPermissionsManifest
    ) -> AgentPermissionsManifest {
        switch alwaysGrant(for: request) {
        case let .executables(identities):
            manifest.appendingLocalExecAllowedCommandIdentities(identities)
        case let .operation(operation):
            manifest.appendingAllowedOperation(operation)
        }
    }

    private static func persistedPermissions() -> AgentPermissionsManifest? {
        let permissions = AgentPermissionsManifestStore.load()
        let legacyCommands = AgentSettingsManifestStore.load()?.localExecAllowedCommands ?? []
        guard permissions != nil || !legacyCommands.isEmpty else {
            return nil
        }

        let legacyIdentities = legacyCommands.flatMap {
            persistedCommandPermissionIdentities(for: $0)
        }
        let migrated = (permissions ?? AgentPermissionsManifest())
            .appendingLocalExecAllowedCommandIdentities(
                legacyIdentities
            )
        if migrated != permissions {
            do {
                return try AgentPermissionsManifestStore
                    .appendingLocalExecAllowedCommandIdentities(legacyIdentities)
            } catch {
                ZenLogger.warning(
                    .diagnostics,
                    "Failed to persist migrated local-exec permissions: \(error.localizedDescription)"
                )
            }
        }
        return migrated
    }

    // MARK: - Consent text

    /// The diagnostic of a request nobody can answer, with what the operator can
    /// do about it: an "Always" given in an interactive session is saved, so a
    /// later run without an operator finds the request approved.
    package static func nonInteractiveConsentMessage(for request: AgentToolAuthorizationRequest) -> String {
        let covered = switch alwaysGrant(for: request) {
        case .executables: "every executable identity in this request"
        case .operation: "this exact request"
        }
        return """
        \nPermission required but no interactive terminal is available (this \
        happens in CI, pipes, or background sessions).
        The command was blocked by design (fail-closed) and was not run.

        Command:
        \(request.command)

        To pre-approve it, run in an interactive session and choose [A]lways. \
        Always: remember \(covered) across sessions.
        """
    }

    /// Strips terminal control characters (ESC, CSI/OSC introducers, carriage
    /// return, bell, …) from untrusted request fields so a crafted command or
    /// title cannot clear, overwrite, or spoof the consent prompt. Newlines and
    /// tabs are preserved; other control bytes collapse to a space.
    package static func sanitizedForTerminal(_ text: String) -> String {
        String(text.map(Self.sanitizedTerminalCharacter))
    }

    /// The per-character rule of ``sanitizedForTerminal(_:)``: newlines and
    /// tabs are kept, a character whose first scalar is a C0 control or in
    /// 0x7F–0x9F becomes a space, any other character is kept.
    static func sanitizedTerminalCharacter(_ character: Character) -> Character {
        guard let scalar = character.unicodeScalars.first else {
            return " "
        }
        if character == "\n" || character == "\t" {
            return character
        }
        let value = scalar.value
        if value < 0x20 || (value > 0x7E && value < 0xA0) {
            return " "
        }
        return character
    }
}
