//
//  AgentProfileBindingReconcilerTests.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

private enum InjectedManifestCommitFailure: Error {
    case stop
}

@Suite
struct AgentProfileBindingReconcilerTests {

    @Test
    func coordinatedManifestCommitRollsBackAfterAnInjectedSecondFileFailure() throws {
        try Self.withTemporarySupportDirectory { directory in
            let settingsURL = directory.appendingPathComponent(
                AgentSettingsManifestStore.settingsFilename
            )
            let agentsURL = directory.appendingPathComponent(
                AgentProfileStore.manifestFilename
            )
            let originalModel = Self.model(providerName: "Original", modelID: "original")
            try AgentSettingsManifestStore.save(
                AgentSettingsManifest(models: [originalModel]),
                to: settingsURL
            )
            try AgentProfileStore.save([
                AgentProfile(id: "original", name: "Original", role: .developer)
            ])
            let originalSettings = try Data(contentsOf: settingsURL)
            let originalAgents = try Data(contentsOf: agentsURL)

            let replacement = Self.model(providerName: "Replacement", modelID: "replacement")
            #expect(throws: InjectedManifestCommitFailure.self) {
                try ZenFileService.ensureRequiredFiles(
                    settingsManifest: AgentSettingsManifest(models: [replacement]),
                    overwriteSettings: true,
                    stagedAgentProfiles: [
                        AgentProfile(id: "replacement", name: "Replacement", role: .developer)
                    ],
                    commitCheckpoint: { completedWrites in
                        if completedWrites == 1 {
                            throw InjectedManifestCommitFailure.stop
                        }
                    }
                )
            }

            #expect(try Data(contentsOf: settingsURL) == originalSettings)
            #expect(try Data(contentsOf: agentsURL) == originalAgents)
            #expect(
                !FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent(
                        ".manifests.transaction.json"
                    ).path
                )
            )
        }
    }

    @Test
    func interruptedTwoManifestCommitRollsBackFromItsJournal() throws {
        try Self.withTemporarySupportDirectory { directory in
            let settingsURL = AgentSettingsManifestStore.settingsURL()
            let agentsURL = AgentProfileStore.agentsManifestURL()
            let originalManifest = AgentSettingsManifest(
                models: [Self.model(providerName: "Original", modelID: "original")]
            )
            try AgentSettingsManifestStore.save(originalManifest)
            try AgentProfileStore.save([
                AgentProfile(id: "original", name: "Original", role: .developer)
            ])
            let originalSettings = try Data(contentsOf: settingsURL)
            let originalAgents = try Data(contentsOf: agentsURL)

            let intendedManifest = AgentSettingsManifest(
                models: [Self.model(providerName: "Intended", modelID: "intended")]
            )
            let intendedProfiles = [
                AgentProfile(id: "intended", name: "Intended", role: .developer)
            ]
            let intendedSettings = try AgentSettingsManifestStore.encodedData(
                for: intendedManifest
            )
            let intendedAgents = try AgentProfileStore.encodedData(
                for: intendedProfiles
            )

            try SensitiveManifestCoordination.withExclusiveLock {
                try SensitiveManifestCoordination.beginTransaction(
                    [
                        .init(
                            url: settingsURL,
                            originalData: intendedSettings,
                            intendedData: originalSettings
                        ),
                        .init(
                            url: agentsURL,
                            originalData: intendedAgents,
                            intendedData: originalAgents
                        ),
                    ],
                    supportDirectoryURL: directory
                )
                // Simulate process termination after only the first rename by
                // deliberately returning without rollback or journal cleanup.
                try SensitiveFilePermissions.writeDurably(
                    intendedSettings,
                    to: settingsURL
                )
            }

            let recovered = AgentDelegationCatalog.liveConfiguration()
            #expect(recovered.catalog.models.map(\.modelID) == ["original"])
            #expect(recovered.profiles.map(\.id) == ["original"])
            #expect(try Data(contentsOf: settingsURL) == originalSettings)
            #expect(try Data(contentsOf: agentsURL) == originalAgents)
            #expect(
                !FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent(
                        ".manifests.transaction.json"
                    ).path
                )
            )
        }
    }

    private static func model(
        providerName: String,
        modelID: String,
        providerID: String = "custom"
    ) -> AgentSettingsModelManifest {
        let provider = AgentRemoteProvider(
            id: providerID,
            name: providerName,
            baseURL: "https://\(providerName.lowercased()).example.invalid/v1",
            modelID: modelID
        )
        let id = AgentRemoteProvider.modelManifestID(providerID: providerID, modelID: modelID)
        return AgentSettingsModelManifest(
            id: id,
            kind: .remoteAPI,
            llmID: id,
            modelID: modelID,
            providerID: providerID,
            provider: provider
        )
    }

    private static func withTemporarySupportDirectory(
        _ body: (URL) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-agent-reconciliation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        try AppStorageDirectory.withSupportDirectoryURL(directory) {
            try body(directory)
        }
    }
}
