//
//  RemoteModelCatalogClientTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/05/26.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite
struct RemoteModelCatalogClientTests {
    @Test
    func providerModelCatalogRequestTargetsConfiguredProvider() throws {
        let request = try RemoteModelCatalogClient().modelsRequest(
            baseURL: "https://integrate.api.nvidia.com/v1",
            apiKey: "nvidia-secret"
        )
        let expectedURL = try #require(URL(string: "https://integrate.api.nvidia.com/v1/models"))
        let providerGenerationURL = try #require(
            URL(string: "https://openrouter.ai/api/v1/models")
        )
        let headers = RemoteHTTPHeaders(request.headers)

        #expect(request.method == "GET")
        #expect(request.url == expectedURL)
        #expect(request.url != providerGenerationURL)
        #expect(headers.firstValue(for: "Authorization") == "Bearer nvidia-secret")
        #expect(
            RemoteModelCatalogClient.openRouterAPIKey(
                providerBaseURL: "https://integrate.api.nvidia.com/v1",
                apiKey: "nvidia-secret"
            ) == nil
        )
        #expect(
            RemoteModelCatalogClient.openRouterAPIKey(
                providerBaseURL: AgentRemoteProvider.defaultOpenRouterBaseURL,
                apiKey: "sk-openrouter-test"
            ) == "sk-openrouter-test"
        )
    }

    @Test
    func enrichingOpenRouterMetadataMergesCatalogContextWithoutReplacingProviderFields() async throws {
        let providerModel = OpenRouterModelInfo(
            id: "provider/model",
            name: "Provider Model",
            contextLength: nil,
            pricing: OpenRouterModelPricing(prompt: 0.001, completion: 0.002),
            thinkingSupport: nil,
            generationParameterOverrides: AgentGenerationParameterOverrides(maxTokens: 321),
            installed: true,
            loaded: false,
            serverLoaded: true
        )
        let catalogModel = OpenRouterModelInfo(
            id: "provider/model",
            name: "Catalog Model",
            contextLength: 131_072,
            pricing: OpenRouterModelPricing(prompt: 0.003, completion: 0.004),
            thinkingSupport: .generic,
            generationParameterOverrides: AgentGenerationParameterOverrides(maxTokens: 123),
            installed: false,
            loaded: true,
            serverLoaded: false
        )

        let enriched = try await ZenCODESetupRunner.enrichModelsWithOpenRouterMetadata(
            [providerModel],
            providerBaseURL: "https://provider.example/v1",
            apiKey: nil,
            catalogLoader: { [catalogModel] in
                [catalogModel]
            }
        )

        let merged = try #require(enriched.first)
        #expect(merged.contextLength == catalogModel.contextLength)
        #expect(merged.thinkingSupport == catalogModel.thinkingSupport)
        #expect(merged.pricing == providerModel.pricing)
        #expect(merged.generationParameterOverrides == providerModel.generationParameterOverrides)
        #expect(merged.installed == providerModel.installed)
        #expect(merged.loaded == providerModel.loaded)
        #expect(merged.serverLoaded == providerModel.serverLoaded)
    }

    @Test
    func detectsThinkingParametersFromRemoteServerModelMetadata() {
        let support = RemoteModelCatalogClient.thinkingSupport(
            fromModelMetadata: [
                "id": "remote-community/qwen3-test",
                "thinking": [
                    "supports_thinking": true,
                    "supports_reasoning_effort": true,
                    "supports_preserve_thinking": true,
                    "available_selections": ["off", "low", "medium", "high"],
                    "default_selection": "medium"
                ]
            ]
        )

        #expect(support?.supportsThinking == true)
        #expect(support?.supportsReasoningEffort == true)
        #expect(support?.supportsPreserveThinking == true)
        #expect(support?.availableSelections == [.off, .low, .medium, .high])
        #expect(support?.defaultSelection == .medium)

        let manifest = AgentSettingsModelManifestFactory.remoteAPIModel(
            title: "Qwen3 Test",
            modelID: "remote-community/qwen3-test",
            providerID: "modal",
            providerName: "Modal",
            baseURL: "https://api.us-west-2.modal.direct/v1",
            chatEndpoint: .chatCompletions,
            configuredContextWindowLimit: nil,
            generationParameterOverrides: nil,
            thinkingSupport: support
        )

        #expect(manifest.availableThinkingSelections == [.off, .low, .medium, .high])
        #expect(manifest.resolvedDefaultThinkingSelection == .medium)
    }
}

extension RemoteModelCatalogClientTests {
    @Test
    func authPolicyGatesCatalogAuthorizationWithoutDiscardingAPIKey() throws {
        let residualKey = "residual-secret"
        let noAuthRequest = try RemoteModelCatalogClient().modelsRequest(
            baseURL: "https://catalog.example.test/v1",
            apiKey: AgentProviderAuthPolicy.noAuthentication.effectiveAPIKey(residualKey)
        )
        #expect(
            RemoteHTTPHeaders(noAuthRequest.headers).firstValue(for: "Authorization") == nil
        )

        for policy in [AgentProviderAuthPolicy.apiKeyOptional, .apiKeyRequired] {
            let request = try RemoteModelCatalogClient().modelsRequest(
                baseURL: "https://catalog.example.test/v1",
                apiKey: policy.effectiveAPIKey(residualKey)
            )
            #expect(
                RemoteHTTPHeaders(request.headers).firstValue(for: "Authorization")
                    == "Bearer \(residualKey)"
            )
        }
        #expect(residualKey == "residual-secret")
    }

    @Test
    func anthropicCatalogDialectRequiresTheExactOfficialHost() throws {
        let client = RemoteModelCatalogClient()
        let anthropic = try client.modelsRequest(
            baseURL: "https://api.anthropic.com/v1",
            apiKey: "anthropic-key"
        )
        let anthropicHeaders = RemoteHTTPHeaders(anthropic.headers)
        #expect(anthropic.url.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
        #expect(anthropicHeaders.firstValue(for: "x-api-key") == "anthropic-key")
        #expect(anthropicHeaders.firstValue(for: "anthropic-version") == "2023-06-01")
        #expect(anthropicHeaders.firstValue(for: "Authorization") == nil)

        let custom = try client.modelsRequest(
            baseURL: "https://catalog.example.test/api.anthropic.com/v1",
            apiKey: "custom-key"
        )
        let customHeaders = RemoteHTTPHeaders(custom.headers)
        #expect(custom.url.absoluteString == "https://catalog.example.test/api.anthropic.com/v1/models")
        #expect(customHeaders.firstValue(for: "Authorization") == "Bearer custom-key")
        #expect(customHeaders.firstValue(for: "x-api-key") == nil)
        #expect(customHeaders.firstValue(for: "anthropic-version") == nil)
    }
}
