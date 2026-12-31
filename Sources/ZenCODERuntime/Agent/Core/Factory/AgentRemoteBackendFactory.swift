//
//  AgentRemoteBackendFactory.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

public enum AgentRemoteBackendFactory {
    public static func makeRemoteBackend(
        configuration: AgentRuntimeConfiguration,
        mcpRuntime: DirectMCPToolRuntime,
        fallbackProvider: AgentRemoteProvider? = nil,
        fallbackAPIKey: String? = nil,
        chatGPTConnectionScopeID: String? = nil,
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil
    ) throws -> any AgentRuntimeBackend {
        try makeRemoteBackend(
            configuration: configuration,
            mcpRuntime: mcpRuntime,
            fallbackProvider: fallbackProvider,
            fallbackAPIKey: fallbackAPIKey,
            resolvedModelSelection: nil,
            chatGPTConnectionScopeID: chatGPTConnectionScopeID,
            swiftFeatureRuntime: swiftFeatureRuntime
        )
    }

    static func makeRemoteBackend(
        configuration: AgentRuntimeConfiguration,
        mcpRuntime: DirectMCPToolRuntime,
        fallbackProvider: AgentRemoteProvider? = nil,
        fallbackAPIKey: String? = nil,
        resolvedModelSelection: AgentModelSelection?,
        chatGPTConnectionScopeID: String? = nil,
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil,
        sharedChat: AgentSharedChat? = nil,
        sharedChatSenderID: String? = nil,
        sharedChatRootSessionID: String? = nil,
        inheritedSubscriptionAccountIDs: [String: UUID] = [:]
    ) throws -> any AgentRuntimeBackend {
        let selection = resolvedModelSelection ?? AgentSettingsStore.defaultSelection(
            explicitModelID: configuration.modelID
        )
        if resolvedModelSelection == nil,
           let modelID = configuration.modelID,
           AgentSettingsStore.isRemoteLLMIDSyntax(modelID),
           selection == nil {
            throw AgentCoreBackendError.missingRemoteProvider
        }

        let provider: AgentRemoteProvider
        let apiKey: String?
        let thinkingOptions: [AgentThinkingSelection]?
        let resolvedConfiguration: AgentRuntimeConfiguration
        if let selection {
            guard let selectedProvider = selection.remoteProvider else {
                throw AgentCoreBackendError.missingRemoteProvider
            }
            provider = selectedProvider
            apiKey = selection.apiKey
            thinkingOptions = selection.thinkingOptions
            resolvedConfiguration = configuration
                .withModelID(selection.modelID)
                .withModelSettings(
                    configuredContextWindowLimit: selection.configuredContextWindowLimit,
                    generationParameterOverrides: selection.generationParameterOverrides
                )
        } else if let fallbackProvider {
            let modelID = configuration.modelID?.nilIfBlank ?? fallbackProvider.modelID
            provider = fallbackProvider.withModelID(modelID)
            apiKey = fallbackAPIKey
            thinkingOptions = nil
            resolvedConfiguration = configuration.withModelID(modelID)
        } else {
            throw AgentCoreBackendError.missingRemoteProvider
        }

        // A subscription backend resolves its account once, here, so every
        // turn, round, and retry uses the same one. Delegated backends inherit
        // the account of each subscription provider used above them; the
        // other provider resolves the project's choice.
        var subscriptionAccountIDs = inheritedSubscriptionAccountIDs
        if provider.isChatGPTSubscriptionProvider || provider.isAnthropicSubscriptionProvider {
            let prefix = provider.isChatGPTSubscriptionProvider ? "chatgpt" : "claude"
            guard !RemoteSubscriptionModelID.modelID(fromLLMID: resolvedConfiguration.modelID, prefix: prefix).isEmpty else {
                throw AgentCoreBackendError.missingRemoteProvider
            }
            subscriptionAccountIDs[prefix] = subscriptionAccountIDs[prefix]
                ?? ProjectSubscriptionSelectionStore.activeSubscriptionID(
                    providerID: prefix,
                    manifest: AgentSettingsManifestStore.load(),
                    workspaceRootURL: resolvedConfiguration.workingDirectory
                )
        }

        if provider.requiresAPIKey, apiKey?.nilIfBlank == nil {
            throw AgentCoreBackendError.missingRemoteAPIKey(provider.displayTitle)
        }

        if let match = RealtimeModelRegistry.match(
            provider: provider,
            modelID: provider.modelID,
            apiKey: apiKey
        )?.applying(resolvedConfiguration.generationParameterOverrides) {
            guard sharedChatSenderID == nil else {
                throw AgentCoreBackendError.realtimeDelegationUnsupported
            }
            return RealtimeGenerationClient(
                configuration: resolvedConfiguration,
                match: match,
                mcpRuntime: mcpRuntime,
                swiftFeatureRuntime: swiftFeatureRuntime,
                sharedChat: sharedChat,
                sharedChatSenderID: sharedChatSenderID,
                sharedChatRootSessionID: sharedChatRootSessionID,
                subAgentContextualBackendFactory: remoteSubAgentContextualBackendFactory(
                    configuration: resolvedConfiguration,
                    mcpRuntime: mcpRuntime,
                    fallbackProvider: provider,
                    fallbackAPIKey: apiKey,
                    fallbackThinkingOptions: thinkingOptions,
                    subscriptionAccountIDs: subscriptionAccountIDs,
                    swiftFeatureRuntime: swiftFeatureRuntime
                )
            )
        }

        if provider.protocolProfileID == .openAIChatGPTSubscription {
            return ChatGPTSubscriptionGenerationClient(
                configuration: resolvedConfiguration,
                mcpRuntime: mcpRuntime,
                connectionScopeID: chatGPTConnectionScopeID,
                swiftFeatureRuntime: swiftFeatureRuntime,
                sharedChat: sharedChat,
                sharedChatSenderID: sharedChatSenderID,
                sharedChatRootSessionID: sharedChatRootSessionID,
                subAgentContextualBackendFactory: remoteSubAgentContextualBackendFactory(
                    configuration: resolvedConfiguration,
                    mcpRuntime: mcpRuntime,
                    fallbackProvider: AgentRemoteProvider(
                        id: AgentRemoteProvider.chatGPTSubscriptionProviderID,
                        name: AgentRemoteProvider.chatGPTSubscriptionDisplayTitle,
                        baseURL: AgentRemoteProvider.chatGPTSubscriptionBaseURL,
                        modelID: resolvedConfiguration.modelID ?? provider.modelID
                    ),
                    fallbackThinkingOptions: thinkingOptions,
                    subscriptionAccountIDs: subscriptionAccountIDs,
                    swiftFeatureRuntime: swiftFeatureRuntime
                ),
                subscriptionAccountID: subscriptionAccountIDs["chatgpt"]
            )
        }

        if provider.protocolProfileID == .anthropicClaudeSubscription {
            return AnthropicSubscriptionGenerationClient(
                configuration: resolvedConfiguration,
                provider: provider,
                thinkingOptions: thinkingOptions,
                mcpRuntime: mcpRuntime,
                swiftFeatureRuntime: swiftFeatureRuntime,
                sharedChat: sharedChat,
                sharedChatSenderID: sharedChatSenderID,
                sharedChatRootSessionID: sharedChatRootSessionID,
                subAgentContextualBackendFactory: remoteSubAgentContextualBackendFactory(
                    configuration: resolvedConfiguration,
                    mcpRuntime: mcpRuntime,
                    fallbackProvider: provider,
                    fallbackThinkingOptions: thinkingOptions,
                    subscriptionAccountIDs: subscriptionAccountIDs,
                    swiftFeatureRuntime: swiftFeatureRuntime
                ),
                subscriptionAccountID: subscriptionAccountIDs["claude"]
            )
        }

        switch provider.protocolProfileID {
        case .openAIChatCompletions, .openAIResponses, .zaiCodingPlan, .kimiCode, .qwenTokenPlan,
             .anthropicMessages:
            break
        case .openAIChatGPTSubscription, .anthropicClaudeSubscription:
            // Native Anthropic API support is intentionally not provided by the
            // subscription client. Unknown/unimplemented adapters fail closed.
            throw AgentCoreBackendError.missingRemoteProvider
        }

        return RemoteGenerationClient(
            configuration: resolvedConfiguration,
            provider: provider,
            apiKey: apiKey,
            thinkingOptions: thinkingOptions,
            mcpRuntime: mcpRuntime,
            swiftFeatureRuntime: swiftFeatureRuntime,
            sharedChat: sharedChat,
            sharedChatSenderID: sharedChatSenderID,
            sharedChatRootSessionID: sharedChatRootSessionID,
            subAgentContextualBackendFactory: remoteSubAgentContextualBackendFactory(
                configuration: resolvedConfiguration,
                mcpRuntime: mcpRuntime,
                fallbackProvider: provider,
                fallbackAPIKey: apiKey,
                fallbackThinkingOptions: thinkingOptions,
                subscriptionAccountIDs: subscriptionAccountIDs,
                swiftFeatureRuntime: swiftFeatureRuntime
            )
        )
    }

    private static func remoteSubAgentContextualBackendFactory(
        configuration: AgentRuntimeConfiguration,
        mcpRuntime: DirectMCPToolRuntime,
        fallbackProvider: AgentRemoteProvider,
        fallbackAPIKey: String? = nil,
        fallbackThinkingOptions: [AgentThinkingSelection]? = nil,
        subscriptionAccountIDs: [String: UUID],
        swiftFeatureRuntime: SwiftFeatureRuntime? = nil
    ) -> DirectSubAgentContextualBackendFactory {
        { context in
            let appliedConfiguration = configuration.applyingSubAgentBackendContext(context)
            let inheritedModelID = configuration.modelID?.nilIfBlank
                ?? fallbackProvider.modelID
            let inheritedProvider = fallbackProvider.withModelID(inheritedModelID)
            let inheritedSelection = AgentModelSelection(
                providerKind: .remoteAPI,
                modelID: inheritedModelID,
                remoteProvider: inheritedProvider,
                apiKey: fallbackAPIKey,
                configuredContextWindowLimit: configuration.configuredContextWindowLimit,
                generationParameterOverrides: configuration.generationParameterOverrides,
                thinkingOptions: fallbackThinkingOptions,
                thinkingSelection: context.thinkingSelection
            )
            let modelSelection = configuration.locksModelToSession
                ? inheritedSelection
                : (context.modelSelection ?? inheritedSelection)

            return try makeRemoteBackend(
                configuration: appliedConfiguration,
                mcpRuntime: mcpRuntime,
                fallbackProvider: fallbackProvider,
                fallbackAPIKey: fallbackAPIKey,
                resolvedModelSelection: modelSelection,
                chatGPTConnectionScopeID: UUID().uuidString,
                swiftFeatureRuntime: context.swiftFeatureRuntime ?? swiftFeatureRuntime,
                sharedChat: context.sharedChat,
                sharedChatSenderID: context.sharedChatSenderID,
                sharedChatRootSessionID: context.sharedChatRoomID,
                inheritedSubscriptionAccountIDs: subscriptionAccountIDs
            )
        }
    }
}
