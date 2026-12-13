//
//  ZenCODESetupRunner+UsageStatistics.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/12/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// Prompts for whether usage statistics are recorded (opt-in, off by default).
    static func configureUsageStatistics(
        existingManifest manifest: AgentSettingsManifest?
    ) throws -> AgentSettingsManifest {
        let items = [
            TerminalCheckboxMenuItem(
                value: true,
                title: "Enabled",
                detail: "record response times and token usage per date, provider and model; view them with /stats"
            ),
            TerminalCheckboxMenuItem(value: false, title: "Disabled", detail: "record nothing (default)")
        ]
        let enabled = try promptMenuChoice(
            title: "Usage statistics",
            items: items,
            selected: manifest?.usageStatisticsEnabled == true
        )
        return manifestByUpdatingUsageStatistics(manifest, enabled: enabled)
    }

    /// Sets the usage statistics flag and keeps every other setting.
    static func manifestByUpdatingUsageStatistics(
        _ manifest: AgentSettingsManifest?,
        enabled: Bool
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
            usageStatisticsEnabled: enabled,
            diagnosticLogLevel: manifest?.diagnosticLogLevel
        )
    }

    static func usageStatisticsSetupDetail(_ manifest: AgentSettingsManifest?) -> String {
        manifest?.usageStatisticsEnabled == true ? "enabled" : "disabled"
    }
}
