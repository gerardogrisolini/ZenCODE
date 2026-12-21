//
//  GeminiLiveActivityDetectionTests.swift
//  ZenCODE
//

import Testing
@testable import ZenCODERuntime

@Suite
struct GeminiLiveActivityDetectionTests {
    @Test
    func setupWaitsForTheEndOfASentenceBeforeTheModelAnswers() throws {
        let configuration = RealtimeSessionConfiguration(
            modelID: "gemini-4-live",
            instructions: ""
        )
        let message = GeminiLiveDialect().configurationMessage(configuration)
        let setup = try #require(message["setup"] as? [String: Any])
        let realtimeInputConfig = try #require(setup["realtimeInputConfig"] as? [String: Any])
        let detection = try #require(realtimeInputConfig["automaticActivityDetection"] as? [String: Any])

        let sensitivity = detection["endOfSpeechSensitivity"] as? String
        let prefixPaddingMs = detection["prefixPaddingMs"] as? Int
        let silenceDurationMs = detection["silenceDurationMs"] as? Int
        #expect(sensitivity == "END_SENSITIVITY_LOW")
        #expect(prefixPaddingMs == 120)
        #expect(silenceDurationMs == 1000)
    }
}
