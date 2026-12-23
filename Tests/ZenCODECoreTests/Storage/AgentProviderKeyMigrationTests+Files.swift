//
//  AgentProviderKeyMigrationTests+Files.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension AgentProviderKeyMigrationTests {
    // MARK: - Files

    @Test
    func migrationPersistsBothFilesOnceAndIsIdempotent() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let settingsURL = root.appendingPathComponent(AgentSettingsManifestStore.settingsFilename)
        let agentsURL = root.appendingPathComponent(AgentProfileStore.manifestFilename)
        try Self.legacySettingsData(ds4Root: root).write(to: settingsURL)
        try Self.legacyAgentsData().write(to: agentsURL)

        var warnings: [String] = []
        let report = try AgentProviderKeyMigration.migrateIfNeeded(
            supportDirectoryURL: root,
            warningSink: { warnings.append($0) }
        )
        #expect(!report.migratedFilenames.isEmpty)
        #expect(report.migratedFilenames == ["settings.json", "agents.json"])
        #expect(warnings.isEmpty)

        let migratedSettings = try Data(contentsOf: settingsURL)
        let migratedAgents = try Data(contentsOf: agentsURL)
        let manifest = try AgentSettingsManifestStore.loadRequired(from: settingsURL)
        #expect(manifest.version == 15)
        #expect(manifest.providers.allSatisfy { AgentRemoteProvider.knownProviderIDs.contains($0.id) })
        #expect(!(String(data: migratedAgents, encoding: .utf8) ?? "").contains(Self.openRouterUUID))
        // The transaction journal is gone and no temporary file is left behind.
        let filenames = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!filenames.contains(SensitiveManifestCoordination.journalFilename))
        #expect(!filenames.contains { $0.hasSuffix(".tmp") })

        #if canImport(Darwin) || canImport(Glibc)
        for url in [settingsURL, agentsURL] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let mode = try #require(attributes[.posixPermissions] as? NSNumber).intValue & 0o777
            #expect(mode == 0o600)
        }
        #endif

        // A second run finds current files and touches nothing.
        let second = try AgentProviderKeyMigration.migrateIfNeeded(supportDirectoryURL: root)
        #expect(second.migratedFilenames.isEmpty)
        #expect(try Data(contentsOf: settingsURL) == migratedSettings)
        #expect(try Data(contentsOf: agentsURL) == migratedAgents)
    }

    @Test
    func legacyModelReferencesAreRewrittenOnTheFirstColonOnly() {
        let providerIDs = [Self.openRouterUUID: "openrouter"]
        #expect(
            AgentProviderKeyMigration.rewrittenModelReference(
                "REMOTEAPI:\(Self.openRouterUUID.uppercased()):deepseek/deepseek-r1:free",
                providerIDs: providerIDs
            ) == "openrouter:deepseek/deepseek-r1:free"
        )
        #expect(AgentProviderKeyMigration.rewrittenModelReference("remoteapi:\(Self.staleUUID):m", providerIDs: providerIDs) == nil)
        #expect(AgentProviderKeyMigration.rewrittenModelReference("remoteapi:\(Self.openRouterUUID):", providerIDs: providerIDs) == nil)
        #expect(AgentProviderKeyMigration.rewrittenModelReference("chatgpt:gpt-5", providerIDs: providerIDs) == nil)
        // An id built on a not-yet-migrated provider id follows the provider.
        #expect(
            AgentProviderKeyMigration.rewrittenModelReference(
                "\(Self.openRouterUUID):deepseek/deepseek-r1:free",
                providerIDs: providerIDs
            ) == "openrouter:deepseek/deepseek-r1:free"
        )
        #expect(
            AgentProviderKeyMigration.rewrittenModelReference(
                "openrouter:model",
                providerIDs: providerIDs.merging(["openrouter": "openrouter"]) { first, _ in first }
            ) == nil
        )
    }
}
