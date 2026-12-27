//
//  SearchGrepGlobTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 27/12/26.
//

import Foundation
import Testing
import FeatureKit
import LocalToolsSupport

@Suite
struct SearchGrepGlobTests {
    /// The glob compares the file name only, on BSD grep too, and one that grep
    /// cannot apply is refused instead of reading as no match.
    @Test
    func theGlobSelectsFilesByNameOrIsRefused() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-grep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Tests/Plain.swift", "Tests/note.md", "Sources/MyTestsCase.swift"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try "needle\n".write(to: file, atomically: true, encoding: .utf8)
        }

        let tool = try #require(LocalFeatureTools.searchTools().first { $0.descriptor.name == "search.grep" })
        func files(_ glob: String) async throws -> [String] {
            let output = try await tool.invoke(
                inputData: JSONSerialization.data(withJSONObject: ["pattern": "needle", "glob": glob]),
                context: FeatureContext(workingDirectory: root, environment: [:])
            )
            let text = (try? JSONDecoder().decode(String.self, from: output)) ?? String(decoding: output, as: UTF8.self)
            return ["Plain.swift", "note.md", "MyTestsCase.swift"].filter { text.contains("/\($0):1:needle") }
        }

        #expect(try await files("*.swift") == ["Plain.swift", "MyTestsCase.swift"])
        #expect(try await files("**/*.md") == ["note.md"])
        #expect(try await files("*Tests*.swift") == ["MyTestsCase.swift"])
        #expect(try await files("*.txt").isEmpty)
        for glob in ["Sources/*.swift", "*.{swift,md}", "!*.md"] {
            await #expect(throws: (any Error).self, "\(glob)") { try await files(glob) }
        }
    }
}
