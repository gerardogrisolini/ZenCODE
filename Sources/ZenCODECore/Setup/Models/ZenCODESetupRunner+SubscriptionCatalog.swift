//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    static func discoveredSubscriptionCandidates(
        provider: SubscriptionModelCatalogClient.Provider,
        accessToken: String,
        accountID: String? = nil,
        catalogScopeID: UUID? = nil,
        existingModels: [AgentSettingsModelManifest]
    ) async throws -> [SubscriptionModelCandidate] {
        let result = try await SubscriptionModelCatalogClient().load(provider: provider, accessToken: accessToken,
                                          accountID: accountID, catalogScopeID: catalogScopeID)
        try Task.checkCancellation()
        if result.isCached {
            AgentOutput.standardError.writeString("Catalog refresh failed; using account catalog from \(result.fetchedAt.formatted()). This does not confirm current model access.\n")
        }
        if result.cacheWriteFailed {
            AgentOutput.standardError.writeString("Catalog loaded, but its cache could not be saved.\n")
        }
        if provider == .anthropic {
            AgentOutput.standardError.writeString("Anthropic subscription catalog OAuth compatibility has not been live-validated. Thinking capabilities not representable by this client are not enabled.\n")
        }
        return mergeSubscriptionCandidates(result.models.map { model in
            let contextWindow = (provider == .chatGPT ? model.maxContextWindow : nil) ?? model.contextWindow
            return SubscriptionModelCandidate(
                manifestID: provider == .chatGPT
                    ? RemoteSubscriptionModelID.selectionID(forModelID: model.id, prefix: "chatgpt")
                    : RemoteSubscriptionModelID.selectionID(forModelID: model.id, prefix: "claude"),
                modelID: model.id, title: model.title,
                detail: model.id + (contextWindow.map { " [ctx \($0)]" } ?? " [context unknown]"),
                contextWindowTokenLimit: contextWindow,
                thinkingSupport: model.thinkingSupport,
                maxOutputTokens: model.maxOutputTokens,
                anthropicThinkingMode: model.anthropicThinkingMode,
                subscriptionReasoningLevels: provider == .chatGPT ? model.reasoningLevels : nil,
                isDiscovered: true
            )
        }, existingModels: existingModels)
    }

    /// Loads the ChatGPT catalog. A 401 with saved credentials means the server
    /// revoked them before their local expiry, so a new sign-in replaces them and
    /// the catalog is loaded once more. A second 401, other errors, and environment
    /// credentials, which a sign-in would not replace, propagate unchanged.
    static func chatGPTCandidatesSigningInWhenRejected(
        credentials: CodexAgentCredentials,
        environmentSuppliesCredentials: Bool = ChatGPTSubscriptionAuthService.environmentAccessToken() != nil,
        signIn: () async throws -> CodexAgentCredentials = { try await signInChatGPTSubscription() },
        load: (CodexAgentCredentials) async throws -> [SubscriptionModelCandidate]
    ) async throws -> (credentials: CodexAgentCredentials, candidates: [SubscriptionModelCandidate]) {
        do {
            return (credentials, try await load(credentials))
        } catch SubscriptionModelCatalogClient.CatalogError.http(401) where !environmentSuppliesCredentials {
            try Task.checkCancellation()
            AgentOutput.standardError.writeString(
                "ChatGPT rejected the saved sign-in. Opening ChatGPT login in the browser.\n"
            )
            let newCredentials = try await signIn()
            return (newCredentials, try await load(newCredentials))
        }
    }

    static func mergeSubscriptionCandidates(
        _ candidates: [SubscriptionModelCandidate],
        existingModels: [AgentSettingsModelManifest]
    ) -> [SubscriptionModelCandidate] {
        // Saved entries are selectable even when absent from the current catalog.
        // Their manifests are reused verbatim by the caller, including persisted IDs.
        candidates + existingModels.filter { saved in
            !candidates.contains { $0.modelID == saved.modelID }
        }.map { saved in
            SubscriptionModelCandidate(manifestID: saved.id, modelID: saved.modelID,
                title: saved.displayTitle, detail: "\(saved.modelID) [configured; not in current catalog]",
                contextWindowTokenLimit: saved.configuredContextWindowLimit, thinkingSupport: nil)
        }
    }
}
