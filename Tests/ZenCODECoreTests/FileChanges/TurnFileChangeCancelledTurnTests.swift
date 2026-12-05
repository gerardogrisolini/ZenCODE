//
//  TurnFileChangeCancelledTurnTests.swift
//  ZenCODE
//
//  A stopped turn (Esc, an ACP cancel) records its file-change summary from
//  its cancelled task. The summary is final, so the cancellation must not
//  cost it the patches or the files only reconciliation attributes.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct TurnFileChangeCancelledTurnTests {
    @Test
    func cancelledCallerStillPublishesPatchesAndReconciledFiles() async throws {
        let repository = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: repository) }
        func url(_ name: String) -> URL { repository.appendingPathComponent(name) }
        try Data("committed\n".utf8).write(to: url("tracked.txt"))
        try Self.initializeGitRepository(at: repository)
        let coordinator = TurnFileChangeCoordinator(baseDirectoryURL: repository)
        await coordinator.prepareForTurn()
        await coordinator.captureBaselineIfNeeded(forAgentToolCall: DirectAgentToolCall(
            id: "direct", name: "local.write", argumentsObject: ["path": "added.txt"], argumentsJSON: "{}"
        ))
        try Data("one\ntwo\n".utf8).write(to: url("added.txt"))
        // A shell-like edit: only the reconciliation of the summary attributes it.
        try Data("changed\n".utf8).write(to: url("tracked.txt"))

        let task = Task { () -> (wasCancelled: Bool, summary: TurnFileChangeSummary?) in
            // Returns as soon as the task is cancelled.
            try? await Task.sleep(for: .seconds(60))
            return (Task.isCancelled, await coordinator.publishSummaryIfNeeded())
        }
        task.cancel()
        let result = await task.value

        #expect(result.wasCancelled)
        let entries = try #require(result.summary).entries
        #expect(entries.map(\.path) == ["added.txt", "tracked.txt"])
        #expect(entries.map(\.status) == [.added, .modified])
        #expect(entries.first?.patch?.contains("+one\n+two\n") == true)
        #expect(entries.last?.patch?.contains("-committed\n+changed\n") == true)

        // The artifacts of the turn show the diffs, not "Diff unavailable".
        let artifacts = FileChangeArtifactMapper.artifacts(
            from: try #require(result.summary), workingDirectory: repository
        )
        #expect(artifacts.count == 2)
        #expect(artifacts.allSatisfy { $0.patch != nil && $0.explanation == nil })
    }

    // MARK: - Support

    private static func initializeGitRepository(at directory: URL) throws {
        let commit = ["-c", "user.name=ZenCODE Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        for arguments in [["init"], ["add", "."], commit + ["commit", "-m", "initial"]] {
            let process = Process()
            process.executableURL = GitExecutableResolver.executableURL()
            process.arguments = ["-C", directory.path] + arguments
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
    }

    private static func temporaryDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("turn-file-change-cancelled-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
