//
//  ChatFixture.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A throwaway support directory and workspace, shared by the chat controller tests.
struct ChatFixture {
    let support: URL
    let workspace: URL

    /// Runs `body` with the support directory scoped to a new folder, removed afterwards.
    static func run<T>(_ body: (ChatFixture) async throws -> T) async throws -> T {
        // Short: sockets live below the support directory, and their path is limited to 103 bytes.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString.prefix(8))")
        let fixture = ChatFixture(support: root.appendingPathComponent("support"), workspace: root.appendingPathComponent("workspace"))
        try FileManager.default.createDirectory(at: fixture.support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try await AppStorageDirectory.withSupportDirectoryURL(fixture.support) { try await body(fixture) }
    }

    /// The global AGENTS.md lives in the support directory.
    func writeAgents(_ text: String, in directory: URL) throws {
        try text.write(to: directory.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
    }

    /// A controller whose runner makes its backends with `backendFactory`, never a real provider.
    func makeController(
        configuration: AgentConfiguration? = nil,
        featureRuntime: SwiftFeatureRuntime? = nil,
        backendFactory: AgentRuntimeBackendFactory? = nil,
        host: (any ChatInteractionHost)? = nil,
        sessionToolHost: SessionToolHost? = nil
    ) throws -> ChatSessionController {
        let configuration = try configuration ?? AgentConfiguration(
            hostedModelID: "test-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model")],
            workingDirectory: workspace,
            appMode: true
        )
        let host = host ?? HeadlessInteractionHost()
        return ChatSessionController(
            sessionID: "chat-\(UUID().uuidString.lowercased())",
            managementRuntime: ChatSessionRuntimeFactory.makeSessionRunner(
                toolAuthorizationHandler: nil,
                backendFactory: backendFactory,
                sessionToolHost: sessionToolHost
            ),
            environment: ChatSessionEnvironment(configuration: configuration, featureRuntime: featureRuntime, userHomeDirectoryURL: nil),
            workingDirectory: workspace,
            presenter: HeadlessSilentPresenter(),
            host: host,
            authorizer: ChatToolConsentAuthorizer(host: host)
        )
    }
}
