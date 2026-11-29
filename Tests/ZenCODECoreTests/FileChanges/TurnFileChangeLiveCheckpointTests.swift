import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The live workspace checkpoint: a read-only core tool with no file change
/// launches no Git, any other tool does, and the repository root is looked
/// up once per tracker.
@Suite
struct TurnFileChangeLiveCheckpointTests {
    @Test
    func readOnlyCompletionLaunchesNoGitButExecDoes() async throws {
        await Task.yield()
        try await withChatHarness { harness in
            let file = harness.workspace.appendingPathComponent("file.txt")
            try Self.commit(file, in: harness.workspace)
            let coordinator = TurnFileChangeCoordinator(baseDirectoryURL: harness.workspace)
            await coordinator.prepareForTurn()
            let context = try #require(await harness.controller.beginFileArtifactTurn(coordinator: coordinator))
            try Data("outside\n".utf8).write(to: file)
            let result = DirectAgentToolResult(output: "done", summary: "done")
            let launched = await coordinator.gitInvocationCount()

            await harness.controller.publishLiveFileArtifacts(
                result, callID: "read", toolName: "local.read", context: context
            )
            #expect(await coordinator.gitInvocationCount() == launched)

            await harness.controller.publishLiveFileArtifacts(
                result, callID: "exec", toolName: "local.exec", context: context
            )
            #expect(await coordinator.gitInvocationCount() > launched)
            #expect(await harness.presenter.events.contains(.liveArtifacts(agentID: nil, paths: ["file.txt"])))
        }
    }

    /// Writes `file` and commits it in a new repository at `directory`.
    private static func commit(_ file: URL, in directory: URL) throws {
        try Data("committed\n".utf8).write(to: file)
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
}
