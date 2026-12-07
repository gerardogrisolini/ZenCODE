//
//  RealtimeVoiceSettingsPersistenceTests.swift
//  ZenCODE
//
//  The live voice settings of a model in settings.json: `realtimeVoice` and
//  `realtimeInputTranscriptionModel` inside `generation.overrides`, an
//  additive pair that older files simply lack.
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("Realtime voice settings persistence")
struct RealtimeVoiceSettingsPersistenceTests {
    private static func decode(_ json: String) throws -> AgentSettingsModelManifest {
        try JSONDecoder().decode(AgentSettingsModelManifest.self, from: Data(json.utf8))
    }

    @Test("the voice and the transcription model round-trip inside generation.overrides")
    func roundTripsInGenerationOverrides() throws {
        let model = AgentSettingsModelManifest(
            kind: .remoteAPI,
            modelID: "gpt-realtime",
            providerID: "local",
            generationParameterOverrides: AgentGenerationParameterOverrides(
                maxTokens: 2048,
                realtimeVoice: "Kore",
                realtimeInputTranscriptionModel: "whisper-1"
            )
        )

        let data = try JSONEncoder().encode(model)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let generation = try #require(object["generation"] as? [String: Any])
        let overrides = try #require(generation["overrides"] as? [String: Any])
        #expect(overrides["realtimeVoice"] as? String == "Kore")
        #expect(overrides["realtimeInputTranscriptionModel"] as? String == "whisper-1")
        #expect(overrides["maxTokens"] as? Int == 2048)

        let decoded = try JSONDecoder().decode(AgentSettingsModelManifest.self, from: data)
        #expect(decoded.generationParameterOverrides?.realtimeVoice == "Kore")
        #expect(decoded.generationParameterOverrides?.realtimeInputTranscriptionModel == "whisper-1")
        #expect(decoded.generationParameterOverrides?.maxTokens == 2048)
        #expect(decoded == model)
    }

    @Test("a file without the keys decodes them as absent")
    func filesWithoutTheKeysDecodeAsAbsent() throws {
        let withParameters = try Self.decode(
            #"{"id":"m","kind":"remoteAPI","modelID":"gpt-realtime","generation":{"overrides":{"maxTokens":1024}}}"#
        )
        #expect(withParameters.generationParameterOverrides?.maxTokens == 1024)
        #expect(withParameters.generationParameterOverrides?.realtimeVoice == nil)
        #expect(withParameters.generationParameterOverrides?.realtimeInputTranscriptionModel == nil)

        let withoutGeneration = try Self.decode(#"{"id":"m","kind":"remoteAPI","modelID":"gpt-realtime"}"#)
        #expect(withoutGeneration.generationParameterOverrides == nil)

        // Nothing is written for a model that sets neither.
        let encoded = try #require(String(data: JSONEncoder().encode(withoutGeneration), encoding: .utf8))
        #expect(!encoded.contains("realtimeVoice"))
        #expect(!encoded.contains("realtimeInputTranscriptionModel"))
        #expect(!encoded.contains("generation"))
    }

    @Test("a blank value is dropped on load and the model keeps no empty overrides")
    func blankValuesDecodeAsAbsent() throws {
        let blankOnly = try Self.decode(
            #"{"id":"m","kind":"remoteAPI","modelID":"gpt-realtime","generation":{"overrides":{"realtimeVoice":"  ","realtimeInputTranscriptionModel":""}}}"#
        )
        #expect(blankOnly.generationParameterOverrides == nil)

        let mixed = try Self.decode(
            #"{"id":"m","kind":"remoteAPI","modelID":"gpt-realtime","generation":{"overrides":{"maxTokens":512,"realtimeVoice":" Kore ","realtimeInputTranscriptionModel":" "}}}"#
        )
        #expect(mixed.generationParameterOverrides?.realtimeVoice == "Kore")
        #expect(mixed.generationParameterOverrides?.realtimeInputTranscriptionModel == nil)
        #expect(mixed.generationParameterOverrides?.maxTokens == 512)
    }

    @Test("normalizing trims the live settings and turns a blank into nil")
    func normalizedTrimsAndDropsBlankValues() {
        let normalized = AgentGenerationParameterOverrides(
            realtimeVoice: "  Kore\n",
            realtimeInputTranscriptionModel: "   "
        ).normalized()
        #expect(normalized.realtimeVoice == "Kore")
        #expect(normalized.realtimeInputTranscriptionModel == nil)
        #expect(!normalized.isEmpty)

        let blank = AgentGenerationParameterOverrides(
            realtimeVoice: "",
            realtimeInputTranscriptionModel: " \n"
        ).normalized()
        #expect(blank.realtimeVoice == nil)
        #expect(blank.realtimeInputTranscriptionModel == nil)
        #expect(blank.isEmpty)
        #expect(blank.nilIfEmpty == nil)

        // A live setting alone is a stored override.
        #expect(AgentGenerationParameterOverrides(realtimeVoice: "Kore").nilIfEmpty != nil)
        #expect(AgentGenerationParameterOverrides(realtimeInputTranscriptionModel: "whisper-1").isEmpty == false)
        #expect(AgentGenerationParameterOverrides().isEmpty)
    }
}
