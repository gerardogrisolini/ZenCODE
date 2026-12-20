//
//  TurnFileChangeUndoTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The selective undo engine on synthetic workspaces: plans from tracked data,
/// exact checks of every file before writing, path confinement, history
/// limits, and task attribution from operation evidence.
@Suite
struct TurnFileChangeUndoTests {
    // MARK: - Turns and files

    @Test("A turn undo restores modified, created and deleted files exactly and touches nothing else")
    func aTurnUndoRestoresEveryKindOfChange() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("new\n", "m.txt")
        try sandbox.write("created\n", "c.txt")
        try sandbox.write("keep\n", "u.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: sandbox.absolute("m.txt"))
        var history = TurnFileChangeUndoHistory()
        history.recordTurn(1, in: sandbox, [
            .init("m.txt", "old\n", "new\n"),
            .init("c.txt", nil, "created\n"),
            .init("sub/d.txt", "deleted\n", nil),
        ])

        let result = sandbox.undo(.turn(1), &history)

        #expect(result.isReverted)
        #expect(sandbox.read("m.txt") == "old\n")
        #expect(sandbox.mode("m.txt") == 0o750)
        #expect(sandbox.read("c.txt") == nil)
        #expect(sandbox.read("sub/d.txt") == "deleted\n")
        // A deleted file comes back owner-only: its mode was not tracked.
        #expect(sandbox.mode("sub/d.txt") == 0o600)
        #expect(sandbox.read("u.txt") == "keep\n")
        #expect(history.latestResidualSummary == nil)
        #expect(sandbox.undo(.turn(1), &history).refusal?.reason == .turnAlreadyUndone(1))
    }

    @Test("A file changed, removed or recreated after the turn refuses the whole undo and nothing is written")
    func laterChangesRefuseTheWholeUndo() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("a1", "a.txt")
        try sandbox.write("b1", "b.txt")
        var history = TurnFileChangeUndoHistory()
        history.recordTurn(1, in: sandbox, [
            .init("a.txt", "a0", "a1"), .init("b.txt", "b0", "b1"), .init("d.txt", "d0", nil),
        ])
        try sandbox.write("b1 edited by hand", "b.txt")
        try sandbox.write("d is back", "d.txt")

        let refusal = try #require(sandbox.undo(.latestTurn, &history).refusal)

        #expect(refusal.reason == .conflict)
        #expect(refusal.details.contains { $0.hasPrefix("b.txt:") })
        #expect(refusal.details.contains { $0.hasPrefix("d.txt:") })
        #expect(sandbox.read("a.txt") == "a1")
        #expect(sandbox.read("b.txt") == "b1 edited by hand")
        #expect(sandbox.read("d.txt") == "d is back")
        #expect(history.latestResidualSummary?.fileCount == 3)

        // Back exactly as the turn left them, the same undo applies.
        try sandbox.write("b1", "b.txt")
        try FileManager.default.removeItem(at: sandbox.url("d.txt"))
        #expect(sandbox.undo(.latestTurn, &history).isReverted)
        #expect(sandbox.read("a.txt") == "a0")
        #expect(sandbox.read("b.txt") == "b0")
        #expect(sandbox.read("d.txt") == "d0")
    }

    @Test("A file undo takes the latest change; an older turn waits until the later change of the same file is undone")
    func fileUndoTakesTheLatestChange() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("v2", "f.txt")
        try sandbox.write("g1", "g.txt")
        var history = TurnFileChangeUndoHistory()
        history.recordTurn(1, in: sandbox, [.init("f.txt", "v0", "v1"), .init("g.txt", "g0", "g1")])
        history.recordTurn(2, in: sandbox, [.init("f.txt", "v1", "v2")])

        let later = try #require(sandbox.undo(.turn(1), &history).refusal)
        #expect(later.reason == .changedLater)
        #expect(later.details == ["f.txt: changed again in turn 2"])
        #expect(sandbox.read("g.txt") == "g1")

        #expect(sandbox.undo(.file("f.txt"), &history).isReverted)
        #expect(sandbox.read("f.txt") == "v1")
        #expect(history.latestResidualSummary == nil)

        // The absolute path names the same file.
        #expect(sandbox.undo(.file(sandbox.absolute("f.txt")), &history).isReverted)
        #expect(sandbox.read("f.txt") == "v0")
        #expect(sandbox.read("g.txt") == "g1")
        #expect(sandbox.undo(.turn(1), &history).isReverted)
        #expect(sandbox.read("g.txt") == "g0")
        #expect(sandbox.undo(.file("f.txt"), &history).refusal?.reason == .untrackedFile("f.txt"))
        #expect(sandbox.undo(.turn(9), &history).refusal?.reason == .unknownTurn(9))
    }

    @Test("A recheck right before each write stops on a file changed after the verification")
    func theRecheckBeforeWritingStopsOnAConcurrentChange() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("a1", "a.txt")
        try sandbox.write("b1", "b.txt")
        var history = TurnFileChangeUndoHistory()
        history.recordTurn(1, in: sandbox, [.init("a.txt", "a0", "a1"), .init("b.txt", "b0", "b1")])
        let plan = try history.plan(.turn(1), workingDirectory: sandbox.workspace).get()
        #expect(plan.verify(workspaceRoot: sandbox.root) == nil)

        // Another writer changes b after the verification of the whole plan.
        try sandbox.write("b1 concurrent", "b.txt")
        let fileB = try #require(plan.files.first { $0.path == "b.txt" })
        #expect(throws: TurnFileChangeUndoFileSystem.Failure.self) {
            try TurnFileChangeUndoFileSystem.revert(fileB, workspaceRoot: sandbox.root)
        }
        #expect(sandbox.read("b.txt") == "b1 concurrent")

        // Swapped for a symbolic link: refused, the link and its target kept.
        try sandbox.write("b1", "b.txt")
        try sandbox.writeOutside("outside", "target.txt")
        try FileManager.default.removeItem(at: sandbox.url("b.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.absolute("b.txt"), withDestinationPath: sandbox.outside.appendingPathComponent("target.txt").path
        )
        #expect(throws: TurnFileChangeUndoFileSystem.Failure.self) {
            try TurnFileChangeUndoFileSystem.revert(fileB, workspaceRoot: sandbox.root)
        }
        #expect(sandbox.readOutside("target.txt") == "outside")
        #expect(sandbox.directoryNames().allSatisfy { !$0.hasPrefix(".zencode-undo-") })
    }

    // MARK: - Paths

    @Test("Paths outside the working directory, in .git, through a symbolic link or not regular are refused")
    func unsafePathsAreRefused() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        // Outside the working directory, and in .git.
        try sandbox.writeOutside("x1", "x.txt")
        try sandbox.write("c1", ".git/config")
        var outside = TurnFileChangeUndoHistory()
        outside.record(
            TurnFileChangeSummary(entries: [UndoSandbox.entry("../outside/x.txt", "x0")]),
            turnNumber: 1,
            finalImages: ["../outside/x.txt": .init(
                absolutePath: sandbox.outside.appendingPathComponent("x.txt").path, image: .content(Data("x1".utf8))
            )],
            operations: []
        )
        #expect(sandbox.undo(.turn(1), &outside).refusal?.reason == .unsafePath)
        #expect(sandbox.readOutside("x.txt") == "x1")
        var git = TurnFileChangeUndoHistory()
        git.recordTurn(1, in: sandbox, [.init(".git/config", "c0", "c1")])
        #expect(sandbox.undo(.turn(1), &git).refusal?.details == [".git/config: inside Git metadata (.git)"])
        #expect(sandbox.read(".git/config") == "c1")

        // A symbolic link, and a file behind a linked directory.
        try sandbox.writeOutside("same", "linked.txt")
        try FileManager.default.createSymbolicLink(
            atPath: sandbox.absolute("l.txt"), withDestinationPath: sandbox.outside.appendingPathComponent("linked.txt").path
        )
        try FileManager.default.createSymbolicLink(atPath: sandbox.absolute("dir"), withDestinationPath: sandbox.outside.path)
        var links = TurnFileChangeUndoHistory()
        links.recordTurn(1, in: sandbox, [.init("l.txt", "before", "same"), .init("dir/linked.txt", "before", "same")])
        let refusal = try #require(sandbox.undo(.turn(1), &links).refusal)
        #expect(refusal.reason == .unsafePath)
        #expect(refusal.details.sorted() == [
            "dir/linked.txt: a parent directory is a symbolic link", "l.txt: it is a symbolic link",
        ])
        #expect(sandbox.readOutside("linked.txt") == "same")

        // A directory where the turn left a file.
        try FileManager.default.createDirectory(at: sandbox.url("folder"), withIntermediateDirectories: true)
        var directory = TurnFileChangeUndoHistory()
        directory.recordTurn(1, in: sandbox, [.init("folder", "before", "after")])
        #expect(sandbox.undo(.turn(1), &directory).refusal?.details == ["folder: it is not a regular file"])
    }

    @Test("An entry without an exact snapshot before or after its change is not undone")
    func missingSnapshotsMakeTheUndoUnavailable() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("p1", "p.txt")
        var history = TurnFileChangeUndoHistory()
        let patchOnly = TurnFileChangeSummary.Entry(
            path: "p.txt", additions: 1, deletions: 1, status: .modified, isBinary: false,
            existedBefore: nil, beforeDataBase64: nil, patch: "@@ -1 +1 @@\n-p0\n+p1\n"
        )
        history.record(
            TurnFileChangeSummary(entries: [patchOnly]),
            turnNumber: 1,
            finalImages: ["p.txt": .init(absolutePath: sandbox.absolute("p.txt"), image: .content(Data("p1".utf8)))],
            operations: []
        )
        #expect(sandbox.undo(.latestTurn, &history).refusal?.reason == .unavailable)
        #expect(sandbox.read("p.txt") == "p1")
    }

    // MARK: - Limits

    @Test("The history keeps the configured number of turns and bytes, never dropping the last turn")
    func theHistoryIsBounded() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        var byCount = TurnFileChangeUndoHistory(maximumTurns: 2)
        for number in UInt64(1)...3 {
            byCount.recordTurn(number, in: sandbox, [.init("f\(number).txt", "0", "1")])
        }
        #expect(byCount.records.map(\.turnNumber) == [2, 3])
        #expect(byCount.plan(.turn(1), workingDirectory: sandbox.workspace).refusal?.reason == .unknownTurn(1))

        var byBytes = TurnFileChangeUndoHistory(maximumBytes: 4 * 1024)
        byBytes.recordTurn(1, in: sandbox, [.init("small.txt", "0", "1")])
        byBytes.recordTurn(2, in: sandbox, [.init("big.txt", String(repeating: "x", count: 8 * 1024), "1")])
        #expect(byBytes.records.map(\.turnNumber) == [2])
        #expect(byBytes.latestResidualSummary?.entries.map(\.path) == ["big.txt"])
        byBytes.recordTurn(3, in: sandbox, [.init("small.txt", "1", "2")])
        #expect(byBytes.records.map(\.turnNumber) == [3])
        #expect(byBytes.byteCount <= 4 * 1024)
    }

    // MARK: - Tasks

    @Test("A task undo takes only the changes its operations account for exactly, across turns")
    func taskUndoTakesOnlyProvenChanges() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("c", "f.txt")
        try sandbox.write("y", "g.txt")
        try sandbox.write("h1", "h.txt")
        var history = TurnFileChangeUndoHistory()
        // h.txt changed without operation evidence, as a shell command does.
        history.recordTurn(1, in: sandbox, [
            .init("f.txt", "a", "b"), .init("g.txt", "x", "y"), .init("h.txt", "h0", "h1"),
        ], operations: [
            sandbox.operation(task: "T", agent: "dev-1", "f.txt", "a", "b"),
            sandbox.operation(task: "U", agent: "dev-2", "g.txt", "x", "y"),
        ])
        history.recordTurn(2, in: sandbox, [.init("f.txt", "b", "c")], operations: [
            sandbox.operation(task: "T", agent: "dev-3", "f.txt", "b", "c"),
        ])

        let plan = try history.plan(.task("T"), workingDirectory: sandbox.workspace).get()
        #expect(plan.files.map(\.path) == ["f.txt"])
        #expect(plan.files.first?.turnNumbers == [2, 1])
        #expect(plan.unattributedPaths == ["h.txt"])
        #expect(sandbox.undo(.task("T"), &history).isReverted)
        #expect(sandbox.read("f.txt") == "a")
        #expect(sandbox.read("g.txt") == "y")
        #expect(sandbox.read("h.txt") == "h1")
        #expect(sandbox.undo(.task("T"), &history).refusal?.reason == .noTaskChanges("T"))
        #expect(sandbox.undo(.task("missing"), &history).refusal?.reason == .noTaskChanges("missing"))
    }

    @Test("A task undo is refused when another agent, an untracked change or incomplete evidence shares the file")
    func mixedOrUncertainTaskChangesAreRefused() throws {
        let sandbox = try UndoSandbox()
        defer { sandbox.remove() }
        try sandbox.write("c", "mixed.txt")
        try sandbox.write("c", "shell.txt")
        try sandbox.write("b", "partial.txt")
        try sandbox.write("b", "own.txt")
        let cases: [(String, [TurnFileChangeUndoOperation], String)] = [
            ("mixed.txt", [
                sandbox.operation(task: "T", agent: "dev", "mixed.txt", "a", "b"),
                sandbox.operation(task: nil, agent: nil, "mixed.txt", "b", "c"),
            ], "mixed.txt: also changed by the session's agent in turn 1"),
            ("shell.txt", [
                // b -> c happened without evidence, as a shell command would do it.
                sandbox.operation(task: "T", agent: "dev", "shell.txt", "a", "b"),
            ], "shell.txt: the task's recorded operations do not account exactly for the change tracked in turn 1"),
            ("partial.txt", [
                TurnFileChangeUndoOperation(
                    agentID: "dev", taskID: "T", callID: "call",
                    fileChanges: [OperationFileChange(
                        path: "partial.txt", oldText: nil, newText: nil,
                        explanation: "Diff unavailable: an opaque operation overlapped this file mutation."
                    )],
                    workingDirectory: sandbox.workspace
                ),
            ], "partial.txt: the task's recorded operations do not account exactly for the change tracked in turn 1"),
        ]
        for (path, operations, detail) in cases {
            let after = path == "partial.txt" ? "b" : "c"
            var history = TurnFileChangeUndoHistory()
            history.recordTurn(1, in: sandbox, [.init(path, "a", after), .init("own.txt", "a", "b")], operations: operations + [
                sandbox.operation(task: "T", agent: "dev", "own.txt", "a", "b"),
            ])
            let refusal = try #require(sandbox.undo(.task("T"), &history).refusal)
            #expect(refusal.reason == .uncertainTaskAttribution("T"))
            #expect(refusal.details == [detail])
            #expect(sandbox.read(path) == after)
            #expect(sandbox.read("own.txt") == "b")
        }

        // The same task ID in two graphs is two tasks: refused.
        var graphs = TurnFileChangeUndoHistory()
        graphs.recordTurn(1, in: sandbox, [.init("own.txt", "a", "b")], operations: [
            sandbox.operation(task: "T", graph: "g1", agent: "dev", "own.txt", "a", "ab"),
            sandbox.operation(task: "T", graph: "g2", agent: "dev", "own.txt", "ab", "b"),
        ])
        let ambiguous = try #require(sandbox.undo(.task("T"), &graphs).refusal)
        #expect(ambiguous.reason == .ambiguousTask("T"))
        #expect(ambiguous.details == ["task graph g1", "task graph g2"])
        #expect(sandbox.read("own.txt") == "b")
    }
}

// MARK: - Controller

/// Selective undo through the chat controller: the recording of a real turn
/// with a delegated task, the bare `/undo`, and the confirmation of a preview.
@Suite
struct ChatFileUndoControllerTests {
    @Test("A delegated task's real write is attributed to its task and undone alone, and /changes keeps the rest")
    func aDelegatedTaskWriteIsUndoneThroughTheRecordedTurn() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            try "one\n".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            try "base\n".write(to: workspace.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

            let summary = try await Self.recordTurn(on: controller, in: workspace) { turn in
                // The delegated agent of task-1 writes a.txt with the real tool.
                try await turn.delegatedWrite("a.txt", "two\n", agentID: "agent-1", taskID: "task-1", graphID: "graph-1")
                // The session's own agent writes b.txt.
                try await turn.ownWrite("b.txt", "mine\n")
            }
            #expect(summary?.entries.map(\.path) == ["a.txt", "b.txt"])

            let preview = try await controller.previewFileUndo(.task("task-1")).get()
            #expect(preview.plan.files.map(\.path) == ["a.txt"])
            #expect(preview.plan.unattributedPaths.isEmpty)
            #expect(preview.plan.files.first?.turnNumbers == [1])
            #expect(preview.plan.files.first?.action == .restore)
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "two\n")

            let result = await controller.confirmFileUndo(token: preview.token)
            #expect(result.isReverted)
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "one\n")
            #expect(try String(contentsOf: workspace.appendingPathComponent("b.txt"), encoding: .utf8) == "mine\n")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])
            let changes = await controller.runChangesCommand(line: "/changes")
            guard case let .fileChangeSummary(remaining, _)? = changes.notices.first else {
                Issue.record("Expected the remaining summary, got \(changes.notices)")
                return
            }
            #expect(remaining.entries.map(\.path) == ["b.txt"])
            #expect(await controller.previewFileUndo(.task("task-1")).refusal?.reason == .noTaskChanges("task-1"))
            // The coordinator's own change is no task's.
            #expect(await controller.previewFileUndo(.turn(1)).refusal == nil)
        }
    }

    @Test("A file the delegated task shares with the session's agent refuses the task undo")
    func aSharedFileRefusesTheTaskUndo() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            try "one\n".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.delegatedWrite("a.txt", "two\n", agentID: "agent-1", taskID: "task-1", graphID: "graph-1")
                try await turn.ownWrite("a.txt", "three\n")
            }

            let refusal = try #require(await controller.previewFileUndo(.task("task-1")).refusal)
            #expect(refusal.reason == .uncertainTaskAttribution("task-1"))
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "three\n")
        }
    }

    @Test("A bare /undo checks every file before writing and keeps the summary until it applies")
    func theBareUndoChecksEveryFileFirst() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            let a = workspace.appendingPathComponent("a.txt")
            let b = workspace.appendingPathComponent("b.txt")
            try "a0".write(to: a, atomically: true, encoding: .utf8)

            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
                try await turn.ownWrite("b.txt", "b1")
            }
            try "b1 edited".write(to: b, atomically: true, encoding: .utf8)

            let refused = await controller.runUndoCommand(line: "/undo")
            guard case let .fileChangesNotUndone(description)? = refused.notices.first else {
                Issue.record("Expected a refusal, got \(refused.notices)")
                return
            }
            #expect(description.contains("b.txt: its content changed after the tracked change"))
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1")
            #expect(await controller.lastFileChangeSummary?.fileCount == 2)

            try "b1".write(to: b, atomically: true, encoding: .utf8)
            #expect(await controller.runUndoCommand(line: "/undo").notices == [.fileChangesReverted])
            #expect(try String(contentsOf: a, encoding: .utf8) == "a0")
            #expect(!FileManager.default.fileExists(atPath: b.path))
            #expect(await controller.lastFileChangeSummary == nil)
            #expect(await controller.runUndoCommand(line: "/undo").notices == [
                .fileChangesNotUndone(description: "No tracked file changes to undo."),
            ])
        }
    }

    @Test("A confirmation is bound to its preview, the session and the tracked data")
    func aConfirmationIsBoundToItsPreview() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            let a = workspace.appendingPathComponent("a.txt")
            try "a0".write(to: a, atomically: true, encoding: .utf8)
            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
            }

            // A wrong token leaves the preview pending.
            let first = try await controller.previewFileUndo(.file("a.txt")).get()
            #expect(await controller.confirmFileUndo(token: "wrong").refusal?.reason == .staleConfirmation)
            // Another turn changes the tracked data: the preview is stale.
            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("c.txt", "c1")
            }
            #expect(await controller.confirmFileUndo(token: first.token).refusal?.reason == .staleConfirmation)
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1")

            // Even a read-only turn invalidates the preview without changing the history.
            let beforeRead = try await controller.previewFileUndo(.file("a.txt")).get()
            let noChanges = try await Self.recordTurn(on: controller, in: workspace) { _ in }
            #expect(noChanges == nil)
            #expect(await controller.confirmFileUndo(token: beforeRead.token).refusal?.reason == .staleConfirmation)
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1")

            // A change of the file after the preview: refused at the confirmation.
            let second = try await controller.previewFileUndo(.turn(1)).get()
            try "a1 by hand".write(to: a, atomically: true, encoding: .utf8)
            #expect(await controller.confirmFileUndo(token: second.token).refusal?.reason == .conflict)
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1 by hand")

            // A session change drops the history and the preview.
            try "a1".write(to: a, atomically: true, encoding: .utf8)
            let third = try await controller.previewFileUndo(.turn(1)).get()
            await controller.resetFileArtifactState()
            #expect(await controller.confirmFileUndo(token: third.token).refusal?.reason == .staleConfirmation)
            #expect(await controller.previewFileUndo(.turn(1)).refusal?.reason == .unknownTurn(1))
            #expect(try String(contentsOf: a, encoding: .utf8) == "a1")
        }
    }

    @Test("Undo neither plans nor writes while a turn records file changes")
    func undoWaitsForTheRunningTurn() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            try "a0".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
            _ = try await Self.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
            }
            let coordinator = TurnFileChangeCoordinator(baseDirectoryURL: workspace)
            let running = await controller.beginFileArtifactTurn(coordinator: coordinator)
            #expect(await controller.previewFileUndo(.turn(1)).refusal?.reason == .turnInProgress)
            #expect(await controller.runUndoCommand(line: "/undo").notices == [
                .fileChangesNotUndone(description: "A turn is running: undo once it ends."),
            ])
            #expect(try String(contentsOf: workspace.appendingPathComponent("a.txt"), encoding: .utf8) == "a1")
            _ = await controller.collectFileChangeSummaryIfNeeded(from: coordinator, turnID: running?.id)
            #expect(await controller.previewFileUndo(.turn(1)).refusal == nil)
        }
    }

    // MARK: - Recording

    /// One recording turn of `controller`, as `runTurn` records it: the
    /// worktree baseline, the artifact turn, the calls of `body`, then the
    /// sealed summary.
    static func recordTurn(
        on controller: ChatSessionController,
        in workspace: URL,
        _ body: (RecordingTurn) async throws -> Void
    ) async throws -> TurnFileChangeSummary? {
        let coordinator = TurnFileChangeCoordinator(baseDirectoryURL: workspace)
        await coordinator.prepareForTurn()
        let artifactTurn = await controller.beginFileArtifactTurn(coordinator: coordinator)
        try await body(RecordingTurn(
            controller: controller, coordinator: coordinator, artifactTurn: artifactTurn, workspace: workspace
        ))
        return await controller.collectFileChangeSummaryIfNeeded(from: coordinator, turnID: artifactTurn?.id)
    }

    /// The calls of a recording turn, executed by the real tool executor.
    struct RecordingTurn {
        let controller: ChatSessionController
        let coordinator: TurnFileChangeCoordinator
        let artifactTurn: ChatFileArtifactTurn?
        let workspace: URL
        let executor = DirectToolExecutor(
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )

        private func writeCall(_ path: String, _ content: String) -> DirectAgentToolCall {
            DirectAgentToolCall(
                id: "call-\(UUID().uuidString)", name: "local.write",
                argumentsObject: ["path": path, "content": content], argumentsJSON: ""
            )
        }

        /// A call of a delegated agent bound to `taskID`, as its tool events reach the controller.
        func delegatedWrite(_ path: String, _ content: String, agentID: String, taskID: String, graphID: String) async throws {
            let call = writeCall(path, content)
            await controller.presentSubAgentToolEvent(DirectSubAgentToolEvent(
                agentID: agentID, agentName: agentID, toolCall: call, lifecycle: .started,
                taskID: taskID, taskGraphID: graphID
            ))
            let result = await executor.execute(sessionID: nil, toolCall: call, workingDirectory: workspace)
            try #require(result.status == .completed && !result.fileChanges.isEmpty)
            await controller.presentSubAgentToolEvent(DirectSubAgentToolEvent(
                agentID: agentID, agentName: agentID, toolCall: call, lifecycle: .completed(result),
                taskID: taskID, taskGraphID: graphID
            ))
        }

        /// A call of the session's own agent, as `runTurn` handles it.
        func ownWrite(_ path: String, _ content: String) async throws {
            let call = writeCall(path, content)
            await coordinator.captureBaselineIfNeeded(forAgentToolCall: call)
            let result = await executor.execute(sessionID: nil, toolCall: call, workingDirectory: workspace)
            try #require(result.status == .completed && !result.fileChanges.isEmpty)
            await controller.publishLiveFileArtifacts(
                result, callID: call.id, toolName: call.name, context: artifactTurn
            )
        }
    }
}

// MARK: - Fixtures

/// A UUID-named workspace with a sibling folder outside it, removed afterwards.
struct UndoSandbox {
    struct Change {
        let path: String
        let before: String?
        let after: String?

        init(_ path: String, _ before: String?, _ after: String?) {
            self.path = path
            self.before = before
            self.after = after
        }
    }

    let base: URL
    let workspace: URL
    let outside: URL
    var root: String { workspace.standardizedFileURL.path }

    init() throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("undo-\(UUID().uuidString)")
        workspace = base.appendingPathComponent("workspace")
        outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: base)
    }

    func url(_ path: String) -> URL { workspace.appendingPathComponent(path) }
    func absolute(_ path: String) -> String { url(path).standardizedFileURL.path }

    func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url(path), atomically: true, encoding: .utf8)
    }

    func read(_ path: String) -> String? {
        try? String(contentsOf: url(path), encoding: .utf8)
    }

    func writeOutside(_ text: String, _ name: String) throws {
        try text.write(to: outside.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func readOutside(_ name: String) -> String? {
        try? String(contentsOf: outside.appendingPathComponent(name), encoding: .utf8)
    }

    func mode(_ path: String) -> Int? {
        let value = (try? FileManager.default.attributesOfItem(atPath: absolute(path)))?[.posixPermissions]
        return (value as? NSNumber)?.intValue ?? (value as? Int)
    }

    func directoryNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
    }

    static func entry(_ path: String, _ before: String?, _ after: String? = "1") -> TurnFileChangeSummary.Entry {
        TurnFileChangeSummary.Entry(
            path: path, additions: 1, deletions: 1,
            status: before == nil ? .added : after == nil ? .deleted : .modified,
            isBinary: false, existedBefore: before != nil,
            beforeDataBase64: before.map { Data($0.utf8).base64EncodedString() }, patch: nil
        )
    }

    func operation(
        task: String?, graph: String? = nil, agent: String?,
        _ path: String, _ before: String?, _ after: String?
    ) -> TurnFileChangeUndoOperation {
        TurnFileChangeUndoOperation(
            agentID: agent, taskID: task, taskGraphID: graph, callID: "call-\(UUID().uuidString)",
            fileChanges: [OperationFileChange(path: absolute(path), oldText: before, newText: after)],
            workingDirectory: workspace
        )
    }

    /// Plans `selection`, applies it, and marks what it restored undone, as
    /// the controller does.
    func undo(_ selection: TurnFileChangeUndoSelection, _ history: inout TurnFileChangeUndoHistory) -> TurnFileChangeUndoResult {
        switch history.plan(selection, workingDirectory: workspace) {
        case let .failure(refusal):
            return .refused(refusal)
        case let .success(plan):
            let (result, keys) = plan.apply(workspaceRoot: root)
            if !keys.isEmpty { history.markUndone(keys) }
            return result
        }
    }
}

extension TurnFileChangeUndoHistory {
    /// Records a turn whose files the worktree holds as `changes` left them.
    mutating func recordTurn(
        _ number: UInt64?,
        in sandbox: UndoSandbox,
        _ changes: [UndoSandbox.Change],
        operations: [TurnFileChangeUndoOperation] = []
    ) {
        let images = Dictionary(uniqueKeysWithValues: changes.map { change in
            (change.path, TurnFileChangeFinalImage(
                absolutePath: sandbox.absolute(change.path),
                image: change.after.map { .content(Data($0.utf8)) } ?? .absent
            ))
        })
        record(
            TurnFileChangeSummary(entries: changes.map { UndoSandbox.entry($0.path, $0.before, $0.after) }),
            turnNumber: number,
            finalImages: images,
            operations: operations
        )
    }
}

extension TurnFileChangeUndoResult {
    var refusal: TurnFileChangeUndoRefusal? {
        if case let .refused(refusal) = self { return refusal }
        return nil
    }

    var isReverted: Bool {
        if case .reverted = self { return true }
        return false
    }
}

extension Result where Failure == TurnFileChangeUndoRefusal {
    var refusal: TurnFileChangeUndoRefusal? {
        if case let .failure(refusal) = self { return refusal }
        return nil
    }
}
