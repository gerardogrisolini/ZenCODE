//
//  AgentRuntimeSettingsApplicationTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// The runtime applies the saved diagnostic log level and statistics flag to a
/// recorder and a log configuration of each test's own (never the process-wide
/// ones) and reads the settings from a UUID-named support directory.
@Suite("Runtime settings application")
struct AgentRuntimeSettingsApplicationTests {
    private struct Targets {
        let recorder = UsageStatisticsRecorder(
            directory: { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
        )
        let logConfiguration = ZenLogConfigurationStore()

        var level: ZenLogLevel? { logConfiguration.resolvedConfiguration()?.minimumLevel }

        func apply(_ manifest: AgentSettingsManifest?) {
            AgentRuntimeSettingsApplication.apply(manifest, recorder: recorder, logConfiguration: logConfiguration)
        }

        func applyPersistedSettings(of support: URL) {
            AppStorageDirectory.withSupportDirectoryURL(support) {
                AgentRuntimeSettingsApplication.applyPersistedSettings(
                    recorder: recorder, logConfiguration: logConfiguration
                )
            }
        }
    }

    @Test(arguments: [false, true], [nil, .debug, .info, .warning, .error] as [ZenLogLevel?])
    func aManifestAppliesTheStatisticsFlagAndTheDiagnosticLevelIndependently(statistics: Bool, level: ZenLogLevel?) {
        let targets = Targets()

        targets.apply(SetupSettingsFixture.manifest(usageStatisticsEnabled: statistics, diagnosticLogLevel: level))

        #expect(targets.recorder.isEnabled == statistics)
        #expect(targets.level == level)
    }

    @Test
    func aNilManifestOrOneWithBothSettingsOffTurnsEverythingOff() {
        let targets = Targets()

        for off in [nil, SetupSettingsFixture.manifest()] {
            targets.apply(SetupSettingsFixture.manifest(usageStatisticsEnabled: true, diagnosticLogLevel: .debug))
            #expect(targets.level == .debug && targets.recorder.isEnabled)

            targets.apply(off)

            #expect(targets.level == nil && !targets.recorder.isEnabled)
        }
    }

    @Test
    func thePersistedSettingsAreAppliedAndAnUnreadableOrMissingFileAppliesOff() throws {
        let support = try SetupSettingsFixture.makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let targets = Targets()
        let on = SetupSettingsFixture.manifest(usageStatisticsEnabled: true, diagnosticLogLevel: .warning)
        try SetupSettingsFixture.write(on, in: support)

        targets.applyPersistedSettings(of: support)

        #expect(targets.level == .warning && targets.recorder.isEnabled)

        try Data("{ not json".utf8).write(to: SetupSettingsFixture.settingsURL(in: support))
        targets.applyPersistedSettings(of: support)

        #expect(targets.level == nil && !targets.recorder.isEnabled)

        targets.apply(on)
        try FileManager.default.removeItem(at: SetupSettingsFixture.settingsURL(in: support))
        targets.applyPersistedSettings(of: support)

        #expect(targets.level == nil && !targets.recorder.isEnabled)
    }
}
