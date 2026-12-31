//
//  RealtimeVoiceTimingTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 27/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

struct RealtimeVoiceTimingTests {
    @Test("The live voice timing settings survive JSON, are kept in range and are optional")
    func theTimingSettingsKeepTheirPersistedFormat() throws {
        let overrides = AgentGenerationParameterOverrides(
            realtimeResponseDelaySeconds: 1.5,
            realtimeIdlePauseMinutes: 0
        )
        let data = try JSONEncoder().encode(overrides)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["realtimeResponseDelaySeconds"] as? Double == 1.5)
        #expect(object["realtimeIdlePauseMinutes"] as? Int == 0)
        #expect(try JSONDecoder().decode(AgentGenerationParameterOverrides.self, from: data) == overrides)

        let outOfRange = try JSONDecoder().decode(
            AgentGenerationParameterOverrides.self,
            from: Data(#"{"realtimeResponseDelaySeconds":60,"realtimeIdlePauseMinutes":-5}"#.utf8)
        ).normalized()
        #expect(outOfRange.realtimeResponseDelaySeconds == 10)
        #expect(outOfRange.realtimeIdlePauseMinutes == 0)

        let older = try JSONDecoder().decode(
            AgentGenerationParameterOverrides.self,
            from: Data(#"{"realtimeVoice":"Kore"}"#.utf8)
        ).normalized()
        #expect(older.realtimeResponseDelaySeconds == nil)
        #expect(older.realtimeIdlePauseMinutes == nil)
    }

    @Test("Gemini and OpenAI are sent the chosen silence, and their own without one")
    func theChosenSilenceReachesGeminiAndOpenAI() throws {
        for (delay, gemini, openAI) in [(nil, 1000, 700), (2.5, 2500, 2500)] as [(Double?, Int, Int)] {
            let overrides = AgentGenerationParameterOverrides(realtimeResponseDelaySeconds: delay)

            let geminiSetup = GeminiLiveDialect().configurationMessage(try configuration(
                .googleGemini,
                baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                modelID: "gemini-3.1-flash-live-preview",
                overrides: overrides
            ))["setup"] as? [String: Any]
            let input = geminiSetup?["realtimeInputConfig"] as? [String: Any]
            let detection = input?["automaticActivityDetection"] as? [String: Any]
            #expect(detection?["silenceDurationMs"] as? Int == gemini)

            let session = OpenAIRealtimeDialect(style: .openAI).configurationMessage(try configuration(
                .openAI,
                baseURL: "https://api.openai.com/v1",
                modelID: "gpt-realtime",
                overrides: overrides
            ))["session"] as? [String: Any]
            let audio = session?["audio"] as? [String: Any]
            let turnDetection = (audio?["input"] as? [String: Any])?["turn_detection"] as? [String: Any]
            #expect(turnDetection?["silence_duration_ms"] as? Int == openAI)
        }
    }

    @Test("xAI is never sent a silence duration")
    func xAIIsNeverSentASilenceDuration() throws {
        let chosen = try configuration(
            .xAI,
            baseURL: "https://api.x.ai/v1",
            modelID: "grok-voice-latest",
            overrides: AgentGenerationParameterOverrides(realtimeResponseDelaySeconds: 3)
        )
        #expect(chosen.silenceDurationMilliseconds == nil)

        // Not even when the configuration carries one.
        let session = OpenAIRealtimeDialect(style: .xAI).configurationMessage(RealtimeSessionConfiguration(
            modelID: "grok-voice-latest",
            instructions: "",
            silenceDurationMilliseconds: 3000
        ))["session"] as? [String: Any]
        #expect(session?["turn_detection"] as? [String: String] == ["type": "server_vad"])
    }

    /// The configuration of a session on the model, as the live client builds
    /// it from the match with the model's settings.
    private func configuration(
        _ profile: AgentProviderProfileID,
        baseURL: String,
        modelID: String,
        overrides: AgentGenerationParameterOverrides
    ) throws -> RealtimeSessionConfiguration {
        let match = try #require(RealtimeModelRegistry.match(
            provider: AgentRemoteProvider(
                name: "Test", baseURL: baseURL, modelID: modelID, providerProfileID: profile
            ),
            modelID: nil,
            apiKey: nil
        )).applying(overrides)
        return RealtimeSessionConfiguration(
            modelID: match.modelID,
            instructions: "",
            silenceDurationMilliseconds: match.entry.silenceDurationMilliseconds
        )
    }
}
