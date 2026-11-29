//
//  ZenCODESetupProviderPresetTests.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
import Testing

@Suite
struct ZenCODESetupProviderPresetTests {

    @Test
    func hostedPresetContractsUseExpectedProfilesEndpointsAndAuthentication() {
        let expected: [SetupProviderPreset: (
            title: String,
            baseURL: String,
            provider: AgentProviderProfileID,
            protocolProfile: AgentProtocolProfileID
        )] = [
            .openRouter: (
                "OpenRouter",
                "https://openrouter.ai/api/v1",
                .openRouter,
                .openAIChatCompletions
            ),
            .openAIAPI: (
                "OpenAI API",
                "https://api.openai.com/v1",
                .openAI,
                .openAIResponses
            ),
            .xaiAPI: (
                "Grok API (xAI)",
                "https://api.x.ai/v1",
                .xAI,
                .openAIChatCompletions
            ),
            .kimiCode: (
                "Kimi Code",
                "https://api.kimi.ai/coding/v1",
                .moonshot,
                .kimiCode
            ),
            .qwenAPI: (
                "Qwen API (QwenCloud)",
                "https://ap-southeast-1.maas.qwencloudapi.com/compatible-mode/v1",
                .qwen,
                .openAIChatCompletions
            ),
            .qwenTokenPlan: (
                "Qwen Token Plan",
                "https://token-plan.maas.qwencloudapi.com/compatible-mode/v1",
                .qwen,
                .qwenTokenPlan
            ),
            .zaiAPI: (
                "Z.ai API",
                "https://api.z.ai/api/paas/v4",
                .zAI,
                .openAIChatCompletions
            ),
            .zaiCodingPlan: (
                "Z.ai Coding Plan",
                "https://api.z.ai/api/coding/paas/v4",
                .zAI,
                .zaiCodingPlan
            ),
            .gemini: (
                "Gemini",
                "https://generativelanguage.googleapis.com/v1beta/openai",
                .googleGemini,
                .openAIChatCompletions
            ),
            .deepSeek: (
                "DeepSeek",
                "https://api.deepseek.com/v1",
                .deepSeek,
                .openAIChatCompletions
            ),
            .kimi: (
                "Kimi API (Moonshot AI)",
                "https://api.moonshot.ai/v1",
                .moonshot,
                .openAIChatCompletions
            ),
            .nvidiaAPI: (
                "NVIDIA API",
                "https://integrate.api.nvidia.com/v1",
                .nvidia,
                .openAIChatCompletions
            ),
            .modal: (
                "Modal",
                "https://api.us-west-2.modal.direct/v1",
                .modal,
                .openAIChatCompletions
            )
        ]

        for (preset, contract) in expected {
            #expect(preset.title == contract.title)
            #expect(preset.baseURL == contract.baseURL)
            #expect(preset.providerProfileID == contract.provider)
            #expect(preset.protocolProfileID == contract.protocolProfile)
            #expect(preset.authPolicy == .apiKeyRequired)
            #expect(preset.protocolProfileID.chatEndpoint != nil)
        }
    }

    // MARK: - Stable provider keys

    @Test
    func everyPresetHasItsStableProviderKey() {
        let expected: [SetupProviderPreset: String] = [
            .openRouter: "openrouter",
            .openAIAPI: "openai",
            .anthropicAPI: "anthropic",
            .xaiAPI: "xai",
            .kimi: "moonshot",
            .kimiCode: "kimi-code",
            .zaiAPI: "zai",
            .zaiCodingPlan: "zai-coding-plan",
            .qwenAPI: "qwen",
            .qwenTokenPlan: "qwen-token-plan",
            .gemini: "google.gemini",
            .deepSeek: "deepseek",
            .nvidiaAPI: "nvidia",
            .modal: "modal",
            .custom: "custom"
        ]
        #expect(Set(expected.keys) == Set(SetupProviderPreset.allCases))
        for preset in SetupProviderPreset.allCases {
            #expect(preset.providerID == expected[preset])
            #expect(SetupProviderKind.remoteAPI(preset).providerID == expected[preset])
            #expect(AgentRemoteProvider.knownProviderIDs.contains(preset.providerID))
        }
        #expect(SetupProviderKind.chatGPTSubscription.providerID == "chatgpt")
        #expect(SetupProviderKind.anthropicSubscription.providerID == "claude")
        #expect(ZenCODESetupRunner.ds4SetupProviderID == "ds4")
        // Every key is unique and lowercase.
        let keys = SetupProviderPreset.allCases.map(\.providerID) + ["chatgpt", "claude", "ds4"]
        #expect(Set(keys).count == keys.count)
        #expect(keys.allSatisfy { $0 == $0.lowercased() })
        #expect(Set(keys) == AgentRemoteProvider.knownProviderIDs)
    }

    @Test
    func anthropicReconfigurationRoundTripPreservesMessagesProfile() throws {
        let provider = AgentSettingsProviderManifest(
            id: "anthropic", name: "Anthropic API", baseURL: "https://api.anthropic.com/v1",
            chatEndpoint: .chatCompletions, providerProfileID: .anthropic,
            protocolProfileID: .anthropicMessages, authPolicy: .apiKeyRequired
        )
        let preservedProfile = ZenCODESetupRunner.reconciledProtocolProfileID(
            selectedEndpoint: provider.chatEndpoint,
            preferred: provider.protocolProfileID,
            previousEndpoint: provider.chatEndpoint
        )
        let reconfigured = AgentSettingsProviderManifest(
            id: provider.id, name: provider.name, baseURL: provider.baseURL,
            chatEndpoint: provider.chatEndpoint, providerProfileID: provider.providerProfileID,
            protocolProfileID: preservedProfile, authPolicy: provider.authPolicy
        )
        let restored = try JSONDecoder().decode(
            AgentSettingsProviderManifest.self,
            from: JSONEncoder().encode(reconfigured)
        )
        #expect(restored.protocolProfileID == .anthropicMessages)
        #expect(restored.remoteProvider(modelID: "claude-sonnet-4-5").protocolProfileID == .anthropicMessages)
    }
}
