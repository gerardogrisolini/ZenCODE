import FeatureKit
import Foundation
import Testing
@testable import swift_tools_feature

@Suite struct SwiftNavigationTests {
    @Test func resolvesCompilerIdentityNotSpelling() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("Sample.swift")
        let text = """
        struct First { func ping() {} }
        struct Second { func ping() {} }
        func use() {
            /* 🐈 */ First().ping()
            Second().ping()
        }
        """
        try text.write(to: file, atomically: true, encoding: .utf8)
        // Typecheck one standalone file, not a package build or an executable fixture.
        let result = try await FeatureProcessRunner.run(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swiftc", "-typecheck", "-index-store-path", "index", file.path], workingDirectory: root, timeout: 60)
        try #require(result.exitCode == 0, "\(result.stderr)")
        let context = FeatureContext(workingDirectory: root)
        let column = UInt32("    /* 🐈 */ First().".utf8.count + 1)
        let call = SwiftSymbolPosition(path: "Sample.swift", line: 4, column: column + 2, indexStorePath: "index")
        let declaration = SwiftSymbolPosition(path: "Sample.swift", line: 1, column: 21, indexStorePath: "index")
        let definition = try await SwiftDefinitionTool().run(call, context: context)
        #expect(definition == "\(file.path):1:21")
        let uses = try await SwiftReferencesTool().run(declaration, context: context)
        #expect(uses == "\(file.path):4:\(column)")

        let comment = SwiftSymbolPosition(path: "Sample.swift", line: 4, column: 7, indexStorePath: "index")
        await #expect(throws: SwiftToolsFeatureError.self) { try await SwiftDefinitionTool().run(comment, context: context) }
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
        await #expect(throws: SwiftToolsFeatureError.self) { try await SwiftReferencesTool().run(call, context: context) }
    }

    @Test func missingStoreDoesNotBuild() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("Package.swift"))
        #expect(throws: SwiftToolsFeatureError.self) {
            try SwiftCompilerIndex.store(for: root.appendingPathComponent("Sources/Foo.swift"), override: nil)
        }
        #expect(!fm.fileExists(atPath: root.appendingPathComponent(".build").path))
    }
}
