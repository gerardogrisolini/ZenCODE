import FeatureKit
import FeatureMCPBridgeKit
import Foundation
import ToolCore
@testable import XcodeToolsFeature
import Testing

@Suite
struct XcodeFileChangeCaptureTests {
    private func makeProject() throws -> (root: URL, sources: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcode-capture-\(UUID().uuidString)", isDirectory: true)
        let sources = root.appendingPathComponent("App/Core", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        return (root, sources)
    }



    @Test
    func writeOfANewFileIsReportedAsAnAddition() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(at: project.root) }
        let file = project.sources.appendingPathComponent("New.swift")

        let request = ToolRequest(
            name: "XcodeWrite",
            arguments: ["filePath": .string("Project/App/Core/New.swift")]
        )
        let capture = try #require(XcodeFileChangeCapture(request: request, roots: [project.root]))
        try "struct New {}\n".write(to: file, atomically: true, encoding: .utf8)

        let change = try #require(capture.finish(succeeded: true).first)
        #expect(change.path == file.standardizedFileURL.path)
        #expect(change.oldText == nil)
        #expect(change.newText == "struct New {}\n")
        #expect(change.explanation == nil)
    }

    @Test
    func removeAndMoveReportDeletionAndAddition() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(at: project.root) }
        let removed = project.sources.appendingPathComponent("Old.swift")
        let source = project.sources.appendingPathComponent("A.swift")
        let destination = project.sources.appendingPathComponent("B.swift")
        try "old\n".write(to: removed, atomically: true, encoding: .utf8)
        try "moved\n".write(to: source, atomically: true, encoding: .utf8)

        let remove = try #require(XcodeFileChangeCapture(
            request: ToolRequest(name: "XcodeRM", arguments: ["path": .string("App/Core/Old.swift")]),
            roots: [project.root]
        ))
        let move = try #require(XcodeFileChangeCapture(
            request: ToolRequest(name: "XcodeMV", arguments: [
                "sourcePath": .string("App/Core/A.swift"),
                "destinationPath": .string("App/Core/B.swift")
            ]),
            roots: [project.root]
        ))
        try FileManager.default.removeItem(at: removed)
        try FileManager.default.moveItem(at: source, to: destination)

        #expect(remove.finish(succeeded: true) == [
            FeatureInvocationFileChange(path: removed.standardizedFileURL.path, oldText: "old\n", newText: nil)
        ])
        #expect(move.finish(succeeded: true) == [
            FeatureInvocationFileChange(path: source.standardizedFileURL.path, oldText: "moved\n", newText: nil),
            FeatureInvocationFileChange(path: destination.standardizedFileURL.path, oldText: nil, newText: "moved\n")
        ])
    }









}
