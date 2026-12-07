//
//  RealtimeBackendFactoryTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite("Realtime backend factory")
struct RealtimeBackendFactoryTests {
    private func configuration(modelID: String) -> AgentRuntimeConfiguration {
        AgentRuntimeConfiguration(
            modelID: modelID,
            workingDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true),
            maxToolRounds: 1,
            toolAuthorizationHandler: nil
        )
    }

    private func selection(
        provider: AgentRemoteProvider,
        modelID: String,
        generationParameterOverrides: AgentGenerationParameterOverrides? = nil
    ) -> AgentModelSelection {
        AgentModelSelection(
            providerKind: .remoteAPI,
            modelID: modelID,
            remoteProvider: provider,
            apiKey: "unit-test-key",
            configuredContextWindowLimit: nil,
            generationParameterOverrides: generationParameterOverrides,
            thinkingOptions: nil,
            thinkingSelection: nil
        )
    }

    @Test
    func liveProvidersUseRealtimeBackend() async throws {
        let providers = [
            AgentRemoteProvider(
                name: "OpenAI",
                baseURL: "https://api.openai.com/v1",
                modelID: "gpt-realtime",
                providerProfileID: .openAI
            ),
            AgentRemoteProvider(
                name: "xAI",
                baseURL: "https://api.x.ai/v1",
                modelID: "grok-voice-latest",
                providerProfileID: .xAI
            ),
            AgentRemoteProvider(
                name: "Gemini",
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                modelID: "gemini-live-2.5-flash-preview",
                providerProfileID: .googleGemini
            ),
            AgentRemoteProvider(
                name: "Custom",
                baseURL: "http://localhost:4000/v1",
                modelID: "gpt-realtime",
                providerProfileID: .custom
            )
        ]

        for provider in providers {
            // A manifest ID can differ from the model ID sent to the provider.
            let manifestID = "configured-provider:\(provider.modelID)"
            let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
                configuration: configuration(modelID: manifestID),
                mcpRuntime: DirectMCPToolRuntime(),
                resolvedModelSelection: selection(provider: provider, modelID: manifestID)
            )
            #expect(backend is RealtimeGenerationClient)
            await backend.shutdown()
        }
    }

    @Test
    func liveVoiceSettingsOfTheModelReachTheConnectionTarget() async throws {
        let gemini = AgentRemoteProvider(
            name: "Gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            modelID: "gemini-live-2.5-flash-preview",
            providerProfileID: .googleGemini
        )
        let custom = AgentRemoteProvider(
            name: "Custom",
            baseURL: "http://localhost:4000/v1",
            modelID: "gpt-realtime",
            providerProfileID: .custom
        )

        // Without settings the entry keeps its defaults.
        let plain = try AgentRemoteBackendFactory.makeRemoteBackend(
            configuration: configuration(modelID: gemini.modelID),
            mcpRuntime: DirectMCPToolRuntime(),
            resolvedModelSelection: selection(provider: gemini, modelID: gemini.modelID)
        )
        let plainClient = try #require(plain as? RealtimeGenerationClient)
        let plainMatch = await plainClient.match
        #expect(plainMatch.entry.voice == "Charon")
        await plain.shutdown()

        let geminiBackend = try AgentRemoteBackendFactory.makeRemoteBackend(
            configuration: configuration(modelID: gemini.modelID),
            mcpRuntime: DirectMCPToolRuntime(),
            resolvedModelSelection: selection(
                provider: gemini,
                modelID: gemini.modelID,
                generationParameterOverrides: AgentGenerationParameterOverrides(realtimeVoice: "Kore")
            )
        )
        let geminiClient = try #require(geminiBackend as? RealtimeGenerationClient)
        let geminiMatch = await geminiClient.match
        #expect(geminiMatch.entry.voice == "Kore")
        #expect(geminiMatch.entry.inputTranscriptionModel == nil)
        await geminiBackend.shutdown()

        let customBackend = try AgentRemoteBackendFactory.makeRemoteBackend(
            configuration: configuration(modelID: custom.modelID),
            mcpRuntime: DirectMCPToolRuntime(),
            resolvedModelSelection: selection(
                provider: custom,
                modelID: custom.modelID,
                generationParameterOverrides: AgentGenerationParameterOverrides(
                    realtimeVoice: "af_heart",
                    realtimeInputTranscriptionModel: "whisper-1"
                )
            )
        )
        let customClient = try #require(customBackend as? RealtimeGenerationClient)
        let customMatch = await customClient.match
        #expect(customMatch.entry.voice == "af_heart")
        #expect(customMatch.entry.inputTranscriptionModel == "whisper-1")
        await customBackend.shutdown()
    }

    @Test
    func textModelUsesRemoteBackend() async throws {
        let provider = AgentRemoteProvider(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            modelID: "gpt-5",
            providerProfileID: .openAI
        )
        let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
            configuration: configuration(modelID: provider.modelID),
            mcpRuntime: DirectMCPToolRuntime(),
            resolvedModelSelection: selection(provider: provider, modelID: provider.modelID)
        )
        #expect(backend is RemoteGenerationClient)
        await backend.shutdown()
    }

    @Test
    func liveModelCannotBeUsedBySubAgent() async throws {
        let provider = AgentRemoteProvider(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            modelID: "gpt-realtime",
            providerProfileID: .openAI
        )
        do {
            let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
                configuration: configuration(modelID: provider.modelID),
                mcpRuntime: DirectMCPToolRuntime(),
                resolvedModelSelection: selection(provider: provider, modelID: provider.modelID),
                sharedChatSenderID: "child"
            )
            await backend.shutdown()
            Issue.record("Expected live model delegation to be rejected")
        } catch let error as AgentCoreBackendError {
            guard case .realtimeDelegationUnsupported = error else {
                Issue.record("Unexpected backend error: \(error)")
                return
            }
            #expect(error.errorDescription == "Live models run only the main conversation. Bind a text model to the delegated profile with zen --setup.")
        }
    }
}
