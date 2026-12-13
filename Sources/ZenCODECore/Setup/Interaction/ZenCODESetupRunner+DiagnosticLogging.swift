//
//  ZenCODESetupRunner+DiagnosticLogging.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/12/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// A menu row: off, or a minimum level. The menu value cannot be an optional
    /// level, because Esc is already `nil`.
    private enum DiagnosticLoggingChoice: Hashable {
        case off
        case level(ZenLogLevel)

        init(_ level: ZenLogLevel?) {
            self = level.map(Self.level) ?? .off
        }

        var selectedLevel: ZenLogLevel? {
            switch self {
            case .off: nil
            case let .level(level): level
            }
        }
    }

    /// Prompts for the minimum level of the diagnostic log, or off (the default).
    static func configureDiagnosticLogging(
        existingManifest manifest: AgentSettingsManifest?
    ) throws -> AgentSettingsManifest {
        var items = [
            TerminalCheckboxMenuItem(value: DiagnosticLoggingChoice.off, title: "Off", detail: "no diagnostic output (default)")
        ]
        items += ZenLogLevel.allCases.reversed().map { level in
            TerminalCheckboxMenuItem(
                value: DiagnosticLoggingChoice.level(level),
                title: level.settingsName.capitalized,
                detail: "redacted diagnostics at \(level.settingsName) and above, written to the system log"
            )
        }
        let choice = try promptMenuChoice(
            title: "Diagnostic logging",
            items: items,
            selected: DiagnosticLoggingChoice(manifest?.diagnosticLogLevel)
        )
        return manifestByUpdatingDiagnosticLogLevel(manifest, level: choice.selectedLevel)
    }

    /// Sets the diagnostic log level (`nil` is off) and keeps every other setting.
    static func manifestByUpdatingDiagnosticLogLevel(
        _ manifest: AgentSettingsManifest?,
        level: ZenLogLevel?
    ) -> AgentSettingsManifest {
        AgentSettingsManifest(
            version: manifest?.version ?? AgentSettingsManifest.currentVersion,
            providers: manifest?.providers ?? [],
            models: manifest?.models ?? [],
            selectedModelID: manifest?.selectedModelID,
            selectedThinkingSelection: manifest?.selectedThinkingSelection,
            telegram: manifest?.telegram,
            voice: manifest?.voice,
            remoteAPIKeysByProviderID: manifest?.remoteAPIKeysByProviderID ?? [:],
            localExecAllowedCommands: manifest?.localExecAllowedCommands ?? [],
            chatGPTSubscriptionCredentials: manifest?.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: manifest?.anthropicSubscriptionCredentials,
            subscriptionAccounts: manifest?.subscriptionAccounts,
            responseLanguage: manifest?.responseLanguage,
            memoryEmbedding: manifest?.memoryEmbedding,
            usageStatisticsEnabled: manifest?.usageStatisticsEnabled ?? false,
            diagnosticLogLevel: level
        )
    }

    static func diagnosticLoggingSetupDetail(_ manifest: AgentSettingsManifest?) -> String {
        manifest?.diagnosticLogLevel?.settingsName ?? "off"
    }
}
