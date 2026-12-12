//
//  ZenDoctor+Diagnostics.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The diagnostics section of the doctor report: logging configuration.
//

import Foundation
import ToolCore

extension ZenDoctor {
    // MARK: - Diagnostics logging

    /// Variables that used to configure the log and are no longer read; the doctor only reports them.
    static let ignoredLoggingEnvironmentVariables = ["ZENCODE_LOG", "ZENCODE_LOG_FILE"]
    private static let loggingSetupPath = "zen --setup › Diagnostic logging"

    static func diagnosticsSection(
        settingsRead: ManifestReadOutcome<AgentSettingsManifest>,
        environment: [String: String]
    ) -> ZenDoctorSection {
        var checks: [ZenDoctorCheck] = []

        // Read-only: the level comes from the report's single read of settings.json
        // and a pure configuration, never from the process-wide logger. A missing
        // or undecodable file leaves logging off, as at runtime.
        var savedLevel: ZenLogLevel?
        if case let .value(manifest) = settingsRead {
            savedLevel = manifest.diagnosticLogLevel
        }

        if let configuration = ZenLoggerConfiguration(settingsLevel: savedLevel) {
            let level = configuration.minimumLevel.label
            checks.append(
                ZenDoctorCheck(
                    id: "diagnostics.logging",
                    title: "Diagnostic logging",
                    status: .info,
                    detail: "Enabled at level \(level); output is redacted and written to the \(configuration.destinationDescription) (subsystem \(SystemLogEmitter.subsystem)).",
                    remedy: "Change the level or turn it off with \(loggingSetupPath)."
                )
            )
        } else {
            checks.append(
                ZenDoctorCheck(
                    id: "diagnostics.logging",
                    title: "Diagnostic logging",
                    status: .info,
                    detail: "Disabled (default). No diagnostic output is produced and stdout stays clean.",
                    remedy: "Enable it with \(loggingSetupPath)."
                )
            )
        }

        // Legacy destination variables no longer do anything; surface them so a
        // stale configuration is not mistaken for working diagnostics.
        let ignoredVariables = ignoredLoggingEnvironmentVariables.filter { environment[$0]?.nilIfBlank != nil }
        if !ignoredVariables.isEmpty {
            let names = ignoredVariables.joined(separator: " and ")
            checks.append(
                ZenDoctorCheck(
                    id: "diagnostics.loggingEnvironmentIgnored",
                    title: "Ignored logging environment",
                    status: .warning,
                    detail: "\(names) \(ignoredVariables.count == 1 ? "is" : "are") set in the environment, but ZenCODE no longer reads \(ignoredVariables.count == 1 ? "it" : "them"); the value is ignored and does not change the diagnostic log.",
                    remedy: "Unset \(names). Enable diagnostic logging with \(loggingSetupPath)."
                )
            )
        }

        return ZenDoctorSection(title: "Diagnostics", checks: checks)
    }
}
