//
//  SubscriptionAccountRuntimeTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
@testable import ZenCODERuntime
import Testing

/// Environment credentials replace every account by design.
private var environmentProvidesNoCredentials: Bool {
    !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt")
        && !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "claude")
}

/// The runtime uses the subscription account of each project. Every test works
/// in its own UUID-named support directory, scoped with a task-local override.
@Suite
struct SubscriptionAccountRuntimeTests {
    private static let chatGPTWorkID = UUID()
    private static let claudeWorkID = UUID()
    private static let primaryID = AgentSubscriptionAccountsManifest.primaryAccountID

    private static func chatGPT(_ name: String) -> CodexAgentCredentials {
        CodexAgentCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
            accountID: "account-\(name)"
        )
    }

    private static func claude(_ name: String) -> AnthropicSubscriptionCredentials {
        AnthropicSubscriptionCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    private static let manifest = AgentSettingsManifest(
        models: [],
        chatGPTSubscriptionCredentials: chatGPT("personal"),
        anthropicSubscriptionCredentials: claude("personal"),
        subscriptionAccounts: AgentSubscriptionAccountsManifest(
            chatGPT: AgentSubscriptionAccounts(
                additional: [AgentSubscriptionAccount(id: chatGPTWorkID, name: "Work", credentials: chatGPT("work"))]
            ),
            anthropic: AgentSubscriptionAccounts(
                additional: [AgentSubscriptionAccount(id: claudeWorkID, name: "Work", credentials: claude("work"))]
            )
        )
    )

    private static func selection(_ providerID: String) -> AgentModelSelection {
        let model = providerID == "chatgpt" ? "gpt-5" : "claude-sonnet-4-5"
        return AgentModelSelection(
            providerKind: .remoteAPI,
            modelID: "\(providerID):\(model)",
            remoteProvider: AgentRemoteProvider(id: providerID, modelID: model),
            apiKey: nil,
            configuredContextWindowLimit: nil,
            generationParameterOverrides: nil,
            thinkingSelection: nil
        )
    }

    private static func client<Client>(_ providerID: String, in project: URL) throws -> Client {
        let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
            configuration: AgentRuntimeConfiguration(
                modelID: nil,
                workingDirectory: project,
                maxToolRounds: 1,
                toolAuthorizationHandler: nil
            ),
            mcpRuntime: DirectMCPToolRuntime(),
            resolvedModelSelection: selection(providerID)
        )
        return try #require(backend as? Client)
    }

    private func withSupportDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODE-subscription-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await AppStorageDirectory.withSupportDirectoryURL(directory) {
            try AgentSettingsManifestStore.save(Self.manifest)
            try await body(directory)
        }
    }

    @Test(.enabled(if: environmentProvidesNoCredentials))
    func simultaneousProjectsUseTheirOwnAccounts() async throws {
        try await withSupportDirectory { directory in
            let alpha = directory.appendingPathComponent("alpha", isDirectory: true)
            let beta = directory.appendingPathComponent("beta", isDirectory: true)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.chatGPTWorkID, providerID: "chatgpt", workspaceRootURL: alpha)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.claudeWorkID, providerID: "claude", workspaceRootURL: alpha)
            let claudeAlpha: AnthropicSubscriptionGenerationClient = try Self.client("claude", in: alpha)
            let claudeBeta: AnthropicSubscriptionGenerationClient = try Self.client("claude", in: beta)
            let chatGPTAlpha: ChatGPTSubscriptionGenerationClient = try Self.client("chatgpt", in: alpha)
            let chatGPTBeta: ChatGPTSubscriptionGenerationClient = try Self.client("chatgpt", in: beta)

            let (loadAlpha, loadBeta) = (await claudeAlpha.credentialsLoader, await claudeBeta.credentialsLoader)
            async let claudeAlphaCredentials = loadAlpha()
            async let claudeBetaCredentials = loadBeta()
            async let chatGPTAlphaCredentials = ChatGPTSubscriptionAuthService.loadValidCredentials(
                accountID: chatGPTAlpha.subscriptionAccountID
            )
            async let chatGPTBetaCredentials = ChatGPTSubscriptionAuthService.loadValidCredentials(
                accountID: chatGPTBeta.subscriptionAccountID
            )
            #expect(try await claudeAlphaCredentials == Self.claude("work"))
            #expect(try await claudeBetaCredentials == Self.claude("personal"))
            #expect(try await chatGPTAlphaCredentials == Self.chatGPT("work"))
            #expect(try await chatGPTBetaCredentials == Self.chatGPT("personal"))
            #expect(await chatGPTBeta.subscriptionAccountID == Self.primaryID)

            for backend: any AgentRuntimeBackend in [claudeAlpha, claudeBeta, chatGPTAlpha, chatGPTBeta] {
                await backend.shutdown()
            }
        }
    }

    @Test
    func concurrentRefreshesPersistOnlyOnTheirOwnAccount() async throws {
        try await withSupportDirectory { _ in
            async let chatGPTPrimary = ChatGPTSubscriptionAuthService.refresh(
                credentials: Self.chatGPT("personal"), persist: true
            ) { _ in Self.chatGPT("personal-2") }
            async let chatGPTWork = ChatGPTSubscriptionAuthService.refresh(
                credentials: Self.chatGPT("work"), accountID: Self.chatGPTWorkID, persist: true
            ) { _ in Self.chatGPT("work-2") }
            async let claudePrimary = AnthropicSubscriptionAuthService.refresh(
                credentials: Self.claude("personal"), persist: true
            ) { _ in Self.claude("personal-2") }
            async let claudeWork = AnthropicSubscriptionAuthService.refresh(
                credentials: Self.claude("work"), accountID: Self.claudeWorkID, persist: true
            ) { _ in Self.claude("work-2") }
            _ = try await (chatGPTPrimary, chatGPTWork, claudePrimary, claudeWork)

            let saved = try AgentSettingsManifestStore.loadRequired()
            #expect(saved.chatGPTSubscriptionAccounts.map(\.credentials) == [Self.chatGPT("personal-2"), Self.chatGPT("work-2")])
            #expect(saved.anthropicSubscriptionAccounts.map(\.credentials) == [Self.claude("personal-2"), Self.claude("work-2")])
        }
    }

    @Test(.enabled(if: environmentProvidesNoCredentials))
    func chatGPTRefreshAdoptsCredentialsAnotherProcessRenewed() async throws {
        try await withSupportDirectory { _ in
            let recorder = RefreshTokenRecorder()
            let renewed = Self.chatGPT("renewed")
            try ChatGPTSubscriptionAuthService.saveCredentials(renewed)

            // Another process already renewed the tokens: no request, no save.
            let adopted = try await ChatGPTSubscriptionAuthService.refresh(
                credentials: Self.chatGPT("old"), persist: true
            ) { token in
                await recorder.record(token)
                return Self.chatGPT("unexpected")
            }
            #expect(adopted == renewed)
            #expect(await recorder.tokens.isEmpty)
            #expect(try ChatGPTSubscriptionAuthService.loadCredentials() == renewed)

            // The stored tokens are expired as well: refresh with the stored refresh token.
            try ChatGPTSubscriptionAuthService.saveCredentials(CodexAgentCredentials(
                accessToken: "access-stale",
                refreshToken: "refresh-stale",
                expiresAt: Date(timeIntervalSince1970: 1_000_000_000),
                accountID: "account-personal"
            ))
            let refreshed = try await ChatGPTSubscriptionAuthService.refresh(
                credentials: Self.chatGPT("old"), persist: true
            ) { token in
                await recorder.record(token)
                return Self.chatGPT("refreshed")
            }
            #expect(refreshed == Self.chatGPT("refreshed"))
            #expect(await recorder.tokens == ["refresh-stale"])
            #expect(try ChatGPTSubscriptionAuthService.loadCredentials() == Self.chatGPT("refreshed"))
        }
    }

    @Test(.enabled(if: environmentProvidesNoCredentials))
    func claudeRefreshAdoptsCredentialsAnotherProcessRenewed() async throws {
        try await withSupportDirectory { _ in
            let recorder = RefreshTokenRecorder()
            let renewed = Self.claude("renewed")
            try AnthropicSubscriptionAuthService.saveCredentials(renewed)

            // Another process already renewed the tokens: no request, no save.
            let adopted = try await AnthropicSubscriptionAuthService.refresh(
                credentials: Self.claude("old"), persist: true
            ) { token in
                await recorder.record(token)
                return Self.claude("unexpected")
            }
            #expect(adopted == renewed)
            #expect(await recorder.tokens.isEmpty)
            #expect(try AnthropicSubscriptionAuthService.loadCredentials() == renewed)

            // The stored tokens are expired as well: refresh with the stored refresh token.
            try AnthropicSubscriptionAuthService.saveCredentials(AnthropicSubscriptionCredentials(
                accessToken: "access-stale",
                refreshToken: "refresh-stale",
                expiresAt: Date(timeIntervalSince1970: 1_000_000_000)
            ))
            let refreshed = try await AnthropicSubscriptionAuthService.refresh(
                credentials: Self.claude("old"), persist: true
            ) { token in
                await recorder.record(token)
                return Self.claude("refreshed")
            }
            #expect(refreshed == Self.claude("refreshed"))
            #expect(await recorder.tokens == ["refresh-stale"])
            #expect(try AnthropicSubscriptionAuthService.loadCredentials() == Self.claude("refreshed"))
        }
    }

    @Test(.enabled(if: environmentProvidesNoCredentials))
    func subAgentsInheritTheParentAccountOfTheirProvider() async throws {
        try await withSupportDirectory { directory in
            let project = directory.appendingPathComponent("project", isDirectory: true)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.chatGPTWorkID, providerID: "chatgpt", workspaceRootURL: project)
            let parent: ChatGPTSubscriptionGenerationClient = try Self.client("chatgpt", in: project)
            // The choice changes while the parent runs: its delegates keep the
            // parent's account; the other provider resolves the project's choice.
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.primaryID, providerID: "chatgpt", workspaceRootURL: project)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.claudeWorkID, providerID: "claude", workspaceRootURL: project)

            let factory = await parent.toolExecutor.subAgentRuntime.backendFactory
            let sameProvider = try #require(
                try factory(.init(requestedName: "same", profile: nil)) as? ChatGPTSubscriptionGenerationClient
            )
            let otherProvider = try #require(
                try factory(.init(
                    requestedName: "other",
                    profile: nil,
                    modelBinding: nil,
                    modelSelection: Self.selection("claude"),
                    modelID: nil
                )) as? AnthropicSubscriptionGenerationClient
            )
            #expect(await sameProvider.subscriptionAccountID == Self.chatGPTWorkID)
            #expect(await otherProvider.subscriptionAccountID == Self.claudeWorkID)

            for backend: any AgentRuntimeBackend in [parent, sameProvider, otherProvider] {
                await backend.shutdown()
            }
        }
    }

    @Test(.enabled(if: environmentProvidesNoCredentials))
    func delegationRoutesWhenAnyAccountIsAuthenticated() {
        let model = AgentSettingsModelManifest(
            kind: .remoteAPI,
            modelID: "gpt-5",
            provider: AgentRemoteProvider(id: "chatgpt", modelID: "gpt-5")
        )
        let binding = ResolvedAgentModelBinding(binding: AgentModelBinding(modelID: model.id), model: model)
        let workOnly = AgentSettingsManifest(
            models: [model],
            subscriptionAccounts: AgentSubscriptionAccountsManifest(chatGPT: Self.manifest.subscriptionAccounts?.chatGPT)
        )
        #expect(AgentDelegationCatalogSnapshot.available(workOnly).modelSelection(for: binding) != nil)
        #expect(AgentDelegationCatalogSnapshot.available(AgentSettingsManifest(models: [model])).modelSelection(for: binding) == nil)
    }
}

/// Records the refresh tokens a test `tokenRefresher` was called with.
private actor RefreshTokenRecorder {
    private(set) var tokens: [String] = []

    func record(_ token: String) {
        tokens.append(token)
    }
}
