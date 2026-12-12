//
//  AgentRuntimeSettingsApplication.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

/// The single point that applies the saved settings governing process-wide
/// state: the ``ZenLogger`` level (`diagnosticLogLevel`, `nil` is off) and
/// whether `UsageStatisticsRecorder.shared` collects (`usageStatisticsEnabled`).
///
/// A process applies them once at start and does not observe `settings.json`
/// afterwards. `zen` does it in `ZenCODECommandLineRunner.main` (not for an ACP
/// launch that still needs the setup), the macOS app at its first launch; the
/// launchers and session factories do not, so a host embedding the runtime
/// calls ``applyPersistedSettings()`` itself.
///
/// The persisted manifest is the source: the manifests a host hands to the runtime
/// (`ChatModelCatalog.resolutionManifest`, `AgentConfiguration.hostedManifest`)
/// always have both settings off and must not be applied.
public enum AgentRuntimeSettingsApplication {
    /// Applies the persisted `settings.json`; a missing or unreadable file means off.
    public static func applyPersistedSettings() {
        applyPersistedSettings(recorder: .shared, logConfiguration: .shared)
    }

    /// ``applyPersistedSettings()`` over explicit targets.
    static func applyPersistedSettings(
        recorder: UsageStatisticsRecorder,
        logConfiguration: ZenLogConfigurationStore
    ) {
        apply(AgentSettingsManifestStore.load(), recorder: recorder, logConfiguration: logConfiguration)
    }

    /// Applies `manifest` (`nil` turns both off) to the given targets.
    static func apply(
        _ manifest: AgentSettingsManifest?,
        recorder: UsageStatisticsRecorder,
        logConfiguration: ZenLogConfigurationStore
    ) {
        logConfiguration.configure(level: manifest?.diagnosticLogLevel)
        recorder.setEnabled(manifest?.usageStatisticsEnabled == true)
    }
}
