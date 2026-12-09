//
//  SetupSettingsFixture.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A manifest with every persisted field populated: a setup transition that
/// drops one fails an equality check against the same fixture with only the
/// two optional settings changed.
enum SetupSettingsFixture {
    static func manifest(
        usageStatisticsEnabled: Bool = false,
        diagnosticLogLevel: ZenLogLevel? = nil
    ) -> AgentSettingsManifest {
        let provider = AgentRemoteProvider(
            id: "custom", name: "Test provider", baseURL: "https://example.invalid/v1", modelID: "test-model"
        )
        let model = AgentSettingsModelManifest(
            id: "remote:test-model", kind: .remoteAPI, modelID: "test-model", providerID: provider.id,
            provider: provider, thinkingOptions: [.off, .low, .high], defaultThinkingSelection: .low
        )
        return AgentSettingsManifest(
            models: [model],
            selectedModelID: model.id,
            selectedThinkingSelection: .high,
            telegram: AgentTelegramSettingsManifest(enabled: true, botToken: "123456:ABCDEF"),
            voice: AgentVoiceSettingsManifest(enabled: true, utteranceSilenceSeconds: 7),
            remoteAPIKeysByProviderID: [provider.id: "sk-test"],
            localExecAllowedCommands: ["git status"],
            chatGPTSubscriptionCredentials: CodexAgentCredentials(
                accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 1), accountID: "id"
            ),
            anthropicSubscriptionCredentials: AnthropicSubscriptionCredentials(
                accessToken: "a", refreshToken: "r", expiresAt: Date(timeIntervalSince1970: 2), scope: "user:inference"
            ),
            responseLanguage: "it",
            memoryEmbedding: AgentMemoryEmbeddingSettingsManifest(endpoint: "https://example.invalid/v1/embeddings"),
            usageStatisticsEnabled: usageStatisticsEnabled,
            diagnosticLogLevel: diagnosticLogLevel
        )
    }

    /// A UUID-named directory the caller removes; never the real `~/.zencode`.
    static func makeSupportDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-setup-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    static func settingsURL(in support: URL) -> URL {
        support.appendingPathComponent(AgentSettingsManifestStore.settingsFilename)
    }

    static func write(_ manifest: AgentSettingsManifest, in support: URL) throws {
        try AgentSettingsManifestStore.save(manifest, to: settingsURL(in: support))
    }
}
