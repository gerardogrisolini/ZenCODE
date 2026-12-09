//
//  AgentDS4RuntimeRetiredKeysTests.swift
//  ZenCODECoreTests
//
//  The retired keys of a persisted DS4 runtime (`batchedSessions`, `power`,
//  the directional-steering keys, and `engineSessions`): a stored runtime that
//  still carries them loads, whatever their values, they are never written
//  again, and the engine is opened without a power or steering option.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("DS4 runtime retired keys")
struct AgentDS4RuntimeRetiredKeysTests {
    private static let retiredKeys = [
        "batchedSessions", "power", "steeringRelativePath", "steeringFFN", "steeringAttn",
        "engineSessions",
    ]

    @Test("A stored runtime with the retired keys loads, and writing it drops them")
    func retiredKeysAreIgnoredAndNeverWritten() throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        // Values the removed validation used to refuse: they are ignored now.
        let stored: [String: Any] = [
            "rootDirectory": root.path,
            "modelRelativePath": "flash.gguf",
            "contextWindow": 32_768,
            "batchedSessions": 4,
            "power": 0,
            "steeringRelativePath": "../outside/steering.bin",
            "steeringFFN": 500,
            "steeringAttn": -500,
            "engineSessions": 99,
        ]

        let manifest = try JSONDecoder().decode(
            AgentDS4RuntimeManifest.self,
            from: JSONSerialization.data(withJSONObject: stored)
        )

        #expect(manifest.modelRelativePath == "flash.gguf")
        #expect(manifest.contextWindow == 32_768)
        let written = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any]
        )
        for key in Self.retiredKeys {
            #expect(written[key] == nil, "\(key) must not be written")
        }
        #expect(written["modelRelativePath"] as? String == "flash.gguf")
    }

    @Test("The engine opens without a power or directional-steering option")
    func engineOptionsHaveNoPowerOrSteering() throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 0x47, count: 64).write(to: root.appendingPathComponent("flash.gguf"))
        let manifest = try AgentDS4RuntimeManifest(rootDirectory: root.path, modelRelativePath: "flash.gguf")

        let keys = try DS4EngineConfigurationMapping.options(for: manifest).map(\.key)

        #expect(keys.contains("model_path"))
        #expect(!keys.contains("power_percent"))
        #expect(!keys.contains { $0.hasPrefix("directional_steering") })
    }

    private static func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-ds4-retired-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
