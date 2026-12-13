//
//  ChatCompositionTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatCompositionTests {
    @Test("A turn ignores changed AGENTS.md files and default model until recompose()")
    func aTurnIgnoresChangesUntilRecompose() async throws {
        try await ChatFixture.run { fixture in
            try fixture.writeAgents("- Global alpha.\n", in: fixture.support)
            try fixture.writeAgents("- Project alpha.\n", in: fixture.workspace)
            let controller = try Self.makeController(fixture)

            let first = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            #expect(first.modelID == "model-a")
            #expect(first.dynamicContext?.contains("Global alpha.") == true)
            #expect(first.dynamicContext?.contains("Project alpha.") == true)

            try fixture.writeAgents("- Global beta.\n", in: fixture.support)
            try fixture.writeAgents("- Project beta.\n", in: fixture.workspace)
            try Self.saveDefaultModel("model-b")
            let second = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            #expect(second.modelID == "model-a")
            #expect(second.dynamicContext == first.dynamicContext)

            // A model or skill change keeps the files read at the first composition.
            await controller.refreshComposedModel()
            _ = await controller.selectSkills(names: [])
            let afterSelection = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            #expect(afterSelection.modelID == "model-b")
            #expect(afterSelection.dynamicContext == first.dynamicContext)

            await controller.recompose()
            let third = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            #expect(third.modelID == "model-b")
            #expect(third.dynamicContext?.contains("Global beta.") == true)
            #expect(third.dynamicContext?.contains("Project beta.") == true)
            #expect(third.dynamicContext?.contains("alpha") == false)
        }
    }

    @Test("The tools are computed again only when the catalog revision advances")
    func theToolsFollowTheCatalogRevision() async throws {
        try await ChatFixture.run { fixture in
            let runtime = SwiftFeatureRuntime(features: [], featureSearchRoots: [])
            let controller = try Self.makeController(fixture, featureRuntime: runtime)
            _ = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)

            // The marker survives a turn only if the tools were not computed again.
            await controller.markComposedToolsForTesting()
            _ = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            #expect(await controller.composedTools?.names == ["kept.tool"])

            await runtime.advanceCatalogRevision()
            _ = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
            #expect(await controller.composedTools?.names != ["kept.tool"])
        }
    }

    /// A controller launched from the user's settings, whose default model is `model-a`.
    private static func makeController(
        _ fixture: ChatFixture,
        featureRuntime: SwiftFeatureRuntime? = nil
    ) throws -> ChatSessionController {
        try AgentProfileStore.ensureDefaultManifestExists()
        try saveDefaultModel("model-a")
        return try fixture.makeController(
            configuration: AgentConfiguration(arguments: ["zen", "--working-directory", fixture.workspace.path]),
            featureRuntime: featureRuntime
        )
    }

    /// Writes settings.json with two models, `id` the default one.
    private static func saveDefaultModel(_ id: String) throws {
        let provider = AgentSettingsProviderManifest(name: "Test", baseURL: "https://example.invalid/v1", chatEndpoint: .chatCompletions)
        let models = ["model-a", "model-b"].map {
            AgentSettingsModelManifest(id: $0, kind: .remoteAPI, modelID: $0, providerID: provider.id)
        }
        try AgentSettingsManifestStore.save(AgentSettingsManifest(providers: [provider], models: models, selectedModelID: id))
    }
}

@Suite
struct AgentsContextServiceTests {
    @Test("A missing global AGENTS.md is created with the default rules, which reach the prompt; the user's rules replace them and are kept")
    func theGlobalFileIsCreatedWithTheDefaultRulesUntilTheUserWritesRules() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agents-context-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let service = AgentsContextService(globalAgentsDirectoryURL: root.appendingPathComponent("support"))

        let defaultSection = try #require(service.promptSection(workspaceRootURL: workspace))
        let expectedDefault = AgentsContextService.defaultGlobalAgentsContent
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        #expect(try String(contentsOf: service.globalAgentsFileURL(), encoding: .utf8) == expectedDefault)
        #expect(defaultSection.contains("Global context:\n## Global Operating Rules"))
        #expect(defaultSection.contains("- Preserve unrelated user changes and do not revert work you did not make."))
        #expect(!defaultSection.contains("## Commands"))
        #expect(!defaultSection.contains("xcodebuild"))
        #expect(!defaultSection.contains("# AGENTS.md"))

        let rules = "# AGENTS.md\n\n- Ask before destructive actions.\n"
        try rules.write(to: service.globalAgentsFileURL(), atomically: true, encoding: .utf8)
        let section = try #require(service.promptSection(workspaceRootURL: workspace))

        #expect(section.contains("Global context:\n- Ask before destructive actions."))
        #expect(!section.contains("## Global Operating Rules"))
        #expect(!section.contains("# AGENTS.md"))
        #expect(try String(contentsOf: service.globalAgentsFileURL(), encoding: .utf8) == rules)
    }
}

extension ChatSessionController {
    fileprivate func markComposedToolsForTesting() {
        composedTools = (["kept.tool"], composedTools?.catalogRevision ?? 0)
    }
}

/// A throwaway support directory and workspace, shared by the chat controller tests.
struct ChatFixture {
    let support: URL
    let workspace: URL

    /// Runs `body` with the support directory scoped to a new folder, removed afterwards.
    static func run<T>(_ body: (ChatFixture) async throws -> T) async throws -> T {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)")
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
        host: (any ChatInteractionHost)? = nil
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
            managementRuntime: ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler: nil, backendFactory: backendFactory),
            environment: ChatSessionEnvironment(configuration: configuration, featureRuntime: featureRuntime, userHomeDirectoryURL: nil),
            workingDirectory: workspace,
            presenter: HeadlessSilentPresenter(),
            host: host,
            authorizer: ChatToolConsentAuthorizer(host: host)
        )
    }
}
