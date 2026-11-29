//
//  ZenAppLaunchArgumentsTests.swift
//  ZenAppSessionTests
//
//  The options the app reads from its command line, and how a launch
//  configuration that cannot be built is reported: a wrong argument is not a
//  missing setup. Every configuration is read from a temporary support
//  directory.
//

import Foundation
import Testing
import ZenCODECore
@testable import ZenAppSession

@Suite("App launch arguments")
struct ZenAppLaunchArgumentsTests {
    @Test("only the forwarded options and their values are kept, after the executable name")
    func onlyTheForwardedOptionsAreKept() throws {
        let arguments = try ZenAppLaunchArguments.configurationArguments(from: [
            "/Users/me/.zencode/app/current/ZenCODE",
            "-NSDocumentRevisionsDebugMode", "YES",
            "--agent", "Developer",
            "-ApplePersistenceIgnoreState", "YES",
            "--model", "openrouter:openrouter/auto",
            "--skills", "all",
            "--working-directory", "/tmp/project",
            "--worktree", "feature",
            "--max-tool-rounds", "3"
        ])
        #expect(arguments == [
            "ZenCODE",
            "--agent", "Developer",
            "--model", "openrouter:openrouter/auto",
            "--skills", "all",
            "--working-directory", "/tmp/project",
            "--worktree", "feature"
        ])
    }






}

@Suite("App launch configuration")
struct ZenAppLaunchConfigurationTests {





    /// Runs `body` with a temporary support directory, with settings and agent
    /// profiles when `configured`, and passes it a temporary workspace.
    private func withSupportDirectory(
        configured: Bool,
        _ body: @escaping @Sendable (URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-launch-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            if configured {
                let model = AgentSettingsModelManifest(
                    id: "zen-app-model",
                    kind: .remoteAPI,
                    modelID: "local/zen-app-model"
                )
                try AgentSettingsManifestStore.save(
                    AgentSettingsManifest(models: [model], selectedModelID: model.id),
                    to: AgentSettingsManifestStore.settingsURL()
                )
                try AgentProfileStore.save(AgentProfileStore.defaultProfiles())
            }
            try await body(workspace)
        }
    }
}
