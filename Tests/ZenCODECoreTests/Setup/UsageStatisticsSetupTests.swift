//
//  UsageStatisticsSetupTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The "Usage statistics" and "Diagnostic logging" setup sections: the manifest
/// transitions, the menu, the settings rewrites and the final summary. The
/// manifest encoding is in `PersistedContractCompatibilityTests`.
@Suite("Usage statistics and diagnostic logging setup")
struct UsageStatisticsSetupTests {
    private typealias Runner = ZenCODESetupRunner
    private typealias Fixture = SetupSettingsFixture

    private static let zenCRON = Runner.ZenCRONSetupStatus(path: "/tmp/zencode-test/ZenCRON", state: .notInstalled)

    @Test(arguments: ZenLogLevel.allCases)
    func theSettersKeepEveryOtherSettingAndTheOtherFlag(level: ZenLogLevel) {
        let withLevel = Runner.manifestByUpdatingDiagnosticLogLevel(Fixture.manifest(), level: level)
        let withBoth = Runner.manifestByUpdatingUsageStatistics(withLevel, enabled: true)
        let statisticsOnly = Fixture.manifest(usageStatisticsEnabled: true)

        #expect(withLevel == Fixture.manifest(diagnosticLogLevel: level))
        #expect(withBoth == Fixture.manifest(usageStatisticsEnabled: true, diagnosticLogLevel: level))
        #expect(Runner.manifestByUpdatingUsageStatistics(withBoth, enabled: false) == withLevel)
        #expect(Runner.manifestByUpdatingDiagnosticLogLevel(withBoth, level: nil) == statisticsOnly)
        #expect(Runner.diagnosticLoggingSetupDetail(withLevel) == level.settingsName)
    }

    @Test
    func withoutAManifestTheSettersStartFromAnEmptyOneAndTheDetailsAreTheDefaults() {
        let statistics = Runner.manifestByUpdatingUsageStatistics(nil, enabled: true)
        let logging = Runner.manifestByUpdatingDiagnosticLogLevel(nil, level: .debug)

        #expect(statistics == AgentSettingsManifest(models: [], usageStatisticsEnabled: true))
        #expect(logging == AgentSettingsManifest(models: [], diagnosticLogLevel: .debug))
        #expect(Runner.usageStatisticsSetupDetail(nil) == "disabled")
        #expect(Runner.diagnosticLoggingSetupDetail(nil) == "off")
    }

    @Test(arguments: [
        (SetupSection.usageStatistics, "Usage statistics"),
        (SetupSection.diagnosticLogging, "Diagnostic logging")
    ])
    func theSectionsAreOptionalAndNeedNoModels(section: SetupSection, title: String) {
        #expect(section.title == title && section.category == .optional)
        #expect(!section.requiresConfiguredModels && section.stagesSettings)
    }

    @Test(arguments: [
        (false, nil, "[-] disabled", "[-] off"),
        (true, ZenLogLevel.debug, "[✓] enabled", "[✓] debug")
    ] as [(Bool, ZenLogLevel?, String, String)])
    func theSectionsSitBetweenScheduledPromptsAndDataManagementWithTheirMarkerAndDetail(
        enabled: Bool,
        level: ZenLogLevel?,
        statistics: String,
        logging: String
    ) throws {
        let support = try Fixture.makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let manifest = Fixture.manifest(usageStatisticsEnabled: enabled, diagnosticLogLevel: level)

        let options = AppStorageDirectory.withSupportDirectoryURL(support) {
            Runner.setupSectionOptions(currentManifest: manifest, zenCRON: Self.zenCRON)
        }

        let sections = options.map(\.section)
        let scheduled = try #require(sections.firstIndex(of: .scheduledPrompts))
        #expect(
            sections[scheduled...].prefix(4)
                == [.scheduledPrompts, .usageStatistics, .diagnosticLogging, .dataManagement]
        )
        #expect(
            options[scheduled + 3].detail
                == "export, import, clean memory and usage statistics, and reset ZenCODE data"
        )
        for (offset, expected) in [(1, statistics), (2, logging)] {
            let option = options[scheduled + offset]
            #expect(Runner.menuItemDetail(for: option, currentManifest: manifest, zenCRON: Self.zenCRON) == expected)
        }
    }

    @Test
    func theOtherSetupTransitionsKeepBothFlags() throws {
        let manifest = Fixture.manifest(usageStatisticsEnabled: true, diagnosticLogLevel: .debug)
        let model = AgentSettingsModelManifest(id: "remote:o", kind: .remoteAPI, modelID: "o", providerID: "other")
        let provider = SetupProviderInput(
            id: "other",
            name: "Other",
            baseURL: "https://other.invalid/v1",
            chatEndpoint: .chatCompletions,
            apiKey: nil,
            models: [model]
        )
        let newVoice = AgentVoiceSettingsManifest(enabled: true, utteranceSilenceSeconds: 9)

        let transitions = [
            ("language", Runner.manifestByUpdatingResponseLanguage(manifest, responseLanguage: "en")),
            ("embedding", try Runner.manifestByUpdatingMemoryEmbedding(manifest, endpoint: "https://e.invalid/v1")),
            ("voice", try #require(Runner.manifestByUpdatingVoice(manifest) { _ in newVoice })),
            ("DS4", Runner.manifestByApplyingDS4(manifest, input: provider, replacingProviderID: "other"))
        ]

        for (name, other) in transitions {
            #expect(other.usageStatisticsEnabled && other.diagnosticLogLevel == .debug, "\(name)")
        }
    }

    @Test
    func theStoreRewritesAndTheKeyMigrationKeepBothFlags() throws {
        let support = try Fixture.makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let original = Fixture.manifest(usageStatisticsEnabled: true, diagnosticLogLevel: .warning)
        let routes = [AgentTelegramRouteManifest(roomID: "room-1")]
        let credentials = AnthropicSubscriptionCredentials(
            accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 2)
        )

        let reloaded = try AppStorageDirectory.withSupportDirectoryURL(support) {
            try AgentSettingsManifestStore.save(original)
            try AgentSettingsManifestStore.saveSelectedModel(modelID: "remote:test-model", thinkingSelection: .low)
            try AgentSettingsManifestStore.saveSelectedThinkingSelection(.high)
            try AgentSettingsManifestStore.saveTelegramRoutes(routes, ownerUserID: 42)
            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(nil)
            try AgentSettingsManifestStore.saveAnthropicSubscriptionCredentials(credentials)
            return try AgentSettingsManifestStore.loadRequired()
        }
        let legacy: [String: Any] = [
            "version": 14, "models": [], "usageStatisticsEnabled": true, "diagnosticLogLevel": "debug"
        ]
        let migration = try AgentProviderKeyMigration.migratedData(
            settingsData: JSONSerialization.data(withJSONObject: legacy),
            agentsData: nil
        )
        let migrated = try JSONDecoder().decode(AgentSettingsManifest.self, from: try #require(migration).settingsData)

        #expect(reloaded.telegram?.ownerUserID == 42 && reloaded.anthropicSubscriptionCredentials == credentials)
        #expect(reloaded.usageStatisticsEnabled && reloaded.diagnosticLogLevel == .warning)
        #expect(migrated.usageStatisticsEnabled && migrated.diagnosticLogLevel == .debug)
    }

    @Test(arguments: [
        (false, nil, "disabled", "off"),
        (true, ZenLogLevel.warning, "enabled", "warning")
    ] as [(Bool, ZenLogLevel?, String, String)])
    func theSetupSummaryListsStatisticsLoggingAndTheNoteAfterTheIntegrations(
        enabled: Bool,
        level: ZenLogLevel?,
        statistics: String,
        logging: String
    ) {
        let manifest = Fixture.manifest(usageStatisticsEnabled: enabled, diagnosticLogLevel: level)

        let text = Runner.setupSummaryText(manifest: manifest, settingsWillBeWritten: true, agentsDetail: "2 agents")

        #expect(text.hasPrefix("\nSetup summary:\n  Providers: 1\n  Models: 1\n  Agents: 2 agents\n"))
        #expect(
            text.contains(
                """
                  Voice-message transcription: enabled
                  Usage statistics: \(statistics)
                  Diagnostic logging: \(logging)

                Note: usage statistics and diagnostic logging apply to zen processes started from now on.

                Files:
                  settings.json: will be updated

                """
            )
        )
    }
}
