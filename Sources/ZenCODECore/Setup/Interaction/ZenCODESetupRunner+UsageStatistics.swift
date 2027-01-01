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
                detail: "record response times and token usage per date, provider and model (/stats); "
                    + "the coordinator also judges its sub-agents, and those verdicts are recorded (/stats bindings)"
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
        (manifest ?? AgentSettingsManifest(models: [])).updating { $0.usageStatisticsEnabled = enabled }
    }

    static func usageStatisticsSetupDetail(_ manifest: AgentSettingsManifest?) -> String {
        manifest?.usageStatisticsEnabled == true ? "enabled" : "disabled"
    }
}
