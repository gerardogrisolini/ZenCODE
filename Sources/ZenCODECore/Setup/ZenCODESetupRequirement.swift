//
//  ZenCODESetupRequirement.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

/// Shared startup gate for the executable composition root. A decodable
/// manifest is not sufficient by itself: the runtime also needs at least one
/// model and the remaining required support files must be ready.
///
/// No mode opens the setup by itself: `zen --setup` (`ZenCODESetupCommand`)
/// is the only way in. Every mode except ACP stops at the gate with
/// ``notConfiguredMessage``, followed on standard error by the reason when a
/// required file exists but cannot be used (``notConfiguredText(status:)``);
/// ACP still answers `initialize`, so the client can offer its terminal setup
/// method, which launches `zen --setup`.
public enum ZenCODESetupRequirement {
    /// The first line a launch stopped by the gate prints on standard error,
    /// without the `ZenCODE: ` prefix, and what its JSON Lines error record
    /// carries (``NotConfiguredError``). The backticks are part of the text.
    package static let notConfiguredMessage =
        "ZenCODE is not configured. Run `zen --setup` to configure it, then start zen again."

    /// Why the configuration cannot be used: the message of a status where a
    /// required file exists but is not usable. `nil` when nothing is broken (the
    /// configuration is ready or a file is just missing) and for an empty
    /// message.
    package static func blockingReason(status: SetupStatus) -> String? {
        switch status {
        case let .invalidSettings(settingsFileURL: _, message: message),
             let .invalidAgents(agentsFileURL: _, message: message),
             let .unavailable(message: message):
            return message.isEmpty ? nil : message
        case .ready, .missingSettings, .missingAgents:
            return nil
        }
    }

    /// What a launch stopped by the gate prints on standard error, without the
    /// final newline: ``notConfiguredMessage``, followed on the next line by
    /// ``blockingReason(status:)`` when there is one. The reason names files and
    /// error descriptions, so the JSON Lines record never carries it.
    package static func notConfiguredText(status: SetupStatus) -> String {
        guard let reason = blockingReason(status: status) else {
            return notConfiguredMessage
        }
        return "\(notConfiguredMessage)\n\(reason)"
    }

    /// ``notConfiguredText(status:)`` for the persisted configuration of this
    /// process.
    package static func notConfiguredText() -> String {
        notConfiguredText(status: ZenInspector.status())
    }

    /// The error of a launch stopped by the gate. Its description is
    /// ``notConfiguredMessage``, and the JSON Lines protocol frames it with
    /// that same message in the `configuration` category.
    package struct NotConfiguredError: LocalizedError, Sendable, Equatable {
        package init() {}

        package var errorDescription: String? {
            ZenCODESetupRequirement.notConfiguredMessage
        }
    }

    public static func isRequired(
        manifest: AgentSettingsManifest?,
        status: SetupStatus
    ) -> Bool {
        manifest?.models.isEmpty != false || status.requiresSetup
    }

    /// Evaluates the gate against the persisted configuration of this process:
    /// the same rule the executable applies before it launches any mode.
    package static func isRequired() -> Bool {
        let manifest = try? AgentSettingsManifestStore.loadRequired(
            from: AgentSettingsManifestStore.settingsURL()
        )
        return isRequired(manifest: manifest, status: ZenInspector.status())
    }

    /// Whether the gate applies to a launch with `arguments` (the executable
    /// at index 0, already validated by `AgentConfiguration.validateArguments`):
    /// for every mode except ACP, which must answer `initialize` even without a
    /// configuration.
    ///
    /// The meta-commands (`--help`, `--version`, `--doctor`,
    /// `--install-features`), `--setup` and the macOS `--ui` are not modes:
    /// the executable handles them before it asks.
    package static func gateApplies(arguments: [String]) -> Bool {
        !runsACP(arguments: arguments)
    }

    /// The options that take the next argument as their value, which is
    /// therefore never read as an option.
    private static let valueOptions: Set<String> = [
        "--model", "--agent", "--working-directory", "--skills",
        "--max-tool-rounds", "--max-output-tokens",
        "-p", "--prompt", "-f"
    ]

    /// Whether the launch runs ACP: `--acp` appears as an option, not as the
    /// value of another option.
    static func runsACP(arguments: [String]) -> Bool {
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--acp" {
                return true
            }
            if valueOptions.contains(argument) {
                index += 1
            }
            index += 1
        }
        return false
    }
}
