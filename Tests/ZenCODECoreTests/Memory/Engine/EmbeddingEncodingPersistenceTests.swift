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
    private static func graphJSON(
        version: Int,
        embeddingLiteral: String?,
        id: String = "mem_1",
        content: String = "Swift runs on Linux"
    ) -> String {
        let embeddingLine = embeddingLiteral.map { "\"embedding\": \($0),\n" } ?? ""
        return """
        {
          "graph_version": \(version),
          "memories": {
            "\(id)": {
              "id": "\(id)",
              "category": "fact",
              "content": "\(content)",
              "tags": ["swift", "linux"],
              "search_text": "swift runs on linux swift linux",
              "created_at": "2026-08-07T12:00:00Z",
              "updated_at": "2026-08-07T12:00:00Z",
              "access_count": 0,
              "trust": "high",
              "strength": 1,
              "active": true,
              \(embeddingLine)"embedding_model": "example-embedding-v1",
              "confidence": 1.0
            }
          },
          "tags": {
            "tag:swift": {
              "id": "tag:swift",
              "name": "swift",
              "count": 1,
              "created_at": "2026-08-07T12:00:00Z"
            }
          },
          "clusters": {},
          "edges": {
            "\(id)": [{"target":"tag:swift","kind":"has_tag"}]
          },
          "reverse_edges": {"tag:swift":["\(id)"]},
          "metadata": {"retrieval_count":0,"link_discovery_count":0}
        }
        """
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func wireCodingRejectsMalformedPayloads() {
        #expect(EmbeddingWireCoding.values(fromBase64: "not base64!") == nil)
        let fiveBytes = Data([1, 2, 3, 4, 5]).base64EncodedString()
        #expect(EmbeddingWireCoding.values(fromBase64: fiveBytes) == nil)
        #expect(EmbeddingWireCoding.values(from: Data(count: 6)) == nil)
    }

    @Test func loadRejectsCorruptBase64Embedding() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("graph.json")
        try Data(Self.graphJSON(version: 3, embeddingLiteral: "\"@@@not-base64@@@\"").utf8).write(to: file)
        let before = try Data(contentsOf: file)

        let persistence = JSONMemoryPersistence(url: file)
        await #expect(throws: DecodingError.self) {
            _ = try await persistence.load()
        }
        #expect(try Data(contentsOf: file) == before)
    }
}
