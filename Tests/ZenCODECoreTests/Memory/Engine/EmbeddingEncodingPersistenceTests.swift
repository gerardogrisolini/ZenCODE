//
//  EmbeddingEncodingPersistenceTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite struct EmbeddingEncodingPersistenceTests {
    @Test func wireCodingRejectsMalformedPayloads() {
        #expect(EmbeddingWireCoding.values(fromBase64: "not base64!") == nil)
        let fiveBytes = Data([1, 2, 3, 4, 5]).base64EncodedString()
        #expect(EmbeddingWireCoding.values(fromBase64: fiveBytes) == nil)
        #expect(EmbeddingWireCoding.values(from: Data(count: 6)) == nil)
    }

    @Test func loadRejectsCorruptBase64Embedding() async throws {
        let directory = try makeMemoryTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(memoryGraphFixtureJSON(version: 3, embeddingLiteral: "\"@@@not-base64@@@\"").utf8).write(to: file)
        let before = try Data(contentsOf: file)

        let persistence = JSONMemoryPersistence(url: file)
        await #expect(throws: DecodingError.self) {
            _ = try await persistence.load()
        }
        #expect(try Data(contentsOf: file) == before)
    }
}
