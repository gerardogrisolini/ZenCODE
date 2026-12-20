//
//  ChatFileUndoCommandTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// `/undo` with arguments through the real command dispatcher, on synthetic
/// workspaces recorded by the real tool executor: the forms it reads, the
/// selective undo that applies at once, the conflicts that refuse it, the
/// files a task undo leaves out, and terminal-safe texts.
@Suite
struct ChatFileUndoCommandTests {
    // MARK: - Syntax

    @Test("Each form of /undo reads its operand as typed, the action in any case", arguments: [
        ("", ChatFileUndoRequest.selection(.latestTurn)),
        ("   ", .selection(.latestTurn)),
        ("file a.txt", .selection(.file("a.txt"))),
        ("FILE   my  file.txt  ", .selection(.file("my  file.txt"))),
        ("file sub dir/a b.txt", .selection(.file("sub dir/a b.txt"))),
        ("turn 3", .selection(.turn(3))),
        ("Turn 007", .selection(.turn(7))),
        ("task review-1", .selection(.task("review-1"))),
    ])
    func eachFormReadsItsOperand(arguments: String, expected: ChatFileUndoRequest) {
        #expect(ChatSessionController.fileUndoRequest(fromArguments: arguments) == expected)
    }

    @Test("Incomplete, ambiguous or unknown arguments are refused, never read as the bare /undo", arguments: [
        "file", "file   ", "turn", "turn 1 2", "turn abc", "turn -1", "turn +1", "turn 1.5", "turn ٣",
        "turn 99999999999999999999999", "task", "task a b", "confirm", "confirm x", "files a.txt",
        "latest", "all", "--force", "\u{1B}[2J",
    ])
    func incompleteOrAmbiguousArgumentsAreRefused(arguments: String) {
        guard case let .invalid(problem) = ChatSessionController.fileUndoRequest(fromArguments: arguments) else {
            Issue.record("\(arguments.debugDescription) was not refused")
            return
        }
        #expect(!problem.unicodeScalars.contains { $0.value < 0x20 })
    }

    @Test("A line /undo does not read writes nothing and keeps the tracked changes")
    func refusedLinesWriteNothing() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let files = Files(fixture.workspace)
            try files.write("a0", "a.txt")
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: fixture.workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
            }

            for line in [
                "/undo file", "/undo turn", "/undo turn x", "/undo turn 1 2", "/undo task", "/undo task a b",
                "/undo everything", "/undo latest", "/undo \u{1B}[2Jwipe",
            ] {
                let outcome = await controller.handleCommandLine(line, context: [])
                guard outcome.notices.count == 1, case let .fileUndoUsage(problem) = outcome.notices[0] else {
                    Issue.record("\(line.debugDescription) answered \(outcome.notices)")
                    continue
                }
                #expect(!problem.contains("\u{1B}"), "\(line.debugDescription)")
                let text = ChatSessionNoticeText.text(for: outcome.notices[0])
                #expect(text.contains(ChatSessionNoticeText.fileUndoUsageLine))
                #expect(!text.contains("<token>"))
                #expect(outcome.notices[0].channel == .failure)
            }
            // The former action of the preview is unknown now, like any other word.
            #expect(await controller.handleCommandLine("/undo confirm x", context: []).notices == [
                .fileUndoUsage(problem: "Unknown /undo action 'confirm'."),
            ])
            // A selection the history does not hold is refused, not widened.
            #expect(await controller.handleCommandLine("/undo file other.txt", context: []).notices == [
                .fileChangesNotUndone(description: "No tracked change of other.txt to undo."),
            ])
            #expect(await controller.handleCommandLine("/undo turn 9", context: []).notices == [
                .fileChangesNotUndone(description: "Turn 9 has no tracked file changes in this session's undo history."),
            ])
            #expect(await controller.handleCommandLine("/undo task t1", context: []).notices == [
                .fileChangesNotUndone(
                    description: "No remaining file change is attributed to task t1 by exact operation evidence."
                ),
            ])
            #expect(files.read("a.txt") == "a1")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["a.txt"])
        }
    }

    // MARK: - Immediate undo

    @Test("A selective undo applies at once, restores exactly what it selects, and leaves the rest")
    func aSelectiveUndoAppliesAtOnce() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            let files = Files(workspace)
            try files.write("a0", "a.txt")
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
                try await turn.ownWrite("my file.txt", "created")
            }
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: workspace) { turn in
                try await turn.ownWrite("b.txt", "b1")
            }

            // A path with spaces, from the first turn.
            #expect(await controller.handleCommandLine("/undo file my file.txt", context: []).notices == [
                .fileChangesReverted,
            ])
            #expect(files.read("my file.txt") == nil)
            #expect(files.read("a.txt") == "a1")
            #expect(files.read("b.txt") == "b1")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])

            // What remains of the first turn; the last turn keeps its summary.
            #expect(await controller.handleCommandLine("/undo turn 1", context: []).notices == [.fileChangesReverted])
            #expect(files.read("a.txt") == "a0")
            #expect(files.read("b.txt") == "b1")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])
            #expect(await controller.handleCommandLine("/undo turn 1", context: []).notices == [
                .fileChangesNotUndone(description: "The file changes of turn 1 were already undone."),
            ])

            // The bare /undo applies the last turn, as before.
            #expect(await controller.handleCommandLine("/undo", context: []).notices == [.fileChangesReverted])
            #expect(files.read("b.txt") == nil)
            #expect(await controller.lastFileChangeSummary == nil)
        }
    }

    @Test("A file changed since the turn refuses the whole undo and writes nothing; the same line applies once it is back")
    func aConflictRefusesTheUndoAndWritesNothing() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let files = Files(fixture.workspace)
            try files.write("a0", "a.txt")
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: fixture.workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
                try await turn.ownWrite("b.txt", "b1")
            }
            try files.write("b1 by hand", "b.txt")

            let refused = await controller.handleCommandLine("/undo turn 1", context: [])
            guard case let .fileChangesNotUndone(description)? = refused.notices.first else {
                Issue.record("Expected a refusal, got \(refused.notices)")
                return
            }
            #expect(description.hasPrefix("Files changed after the tracked changes, so nothing was undone:\n- b.txt: "))
            #expect(files.read("a.txt") == "a1")
            #expect(files.read("b.txt") == "b1 by hand")
            #expect(await controller.lastFileChangeSummary?.fileCount == 2)

            try files.write("b1", "b.txt")
            #expect(await controller.handleCommandLine("/undo turn 1", context: []).notices == [.fileChangesReverted])
            #expect(files.read("a.txt") == "a0")
            #expect(files.read("b.txt") == nil)
        }
    }

    @Test("A task undo lists, after its outcome, the files it left out for lack of operation evidence")
    func aTaskUndoListsTheFilesItLeftOut() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let workspace = fixture.workspace
            let files = Files(workspace)
            func absolute(_ path: String) -> String { workspace.appendingPathComponent(path).standardizedFileURL.path }
            var finalImages: [String: TurnFileChangeFinalImage] = [:]
            for (path, content) in [("a.txt", "a1"), ("h.txt", "h1"), ("s.txt", "s1")] {
                try files.write(content, path)
                finalImages[path] = TurnFileChangeFinalImage(
                    absolutePath: absolute(path), image: .content(Data(content.utf8))
                )
            }
            // The task's operation changed a.txt; h.txt and s.txt changed in
            // the same turn with no operation behind them, as a shell does.
            await controller.recordFileUndoTurn(
                TurnFileChangeSummary(entries: [
                    UndoSandbox.entry("a.txt", "a0", "a1"),
                    UndoSandbox.entry("h.txt", "h0", "h1"),
                    UndoSandbox.entry("s.txt", "s0", "s1"),
                ]),
                turnNumber: 1,
                finalImages: finalImages,
                operations: [TurnFileChangeUndoOperation(
                    agentID: "agent-1", taskID: "task-1", taskGraphID: "graph-1", callID: "call-1",
                    fileChanges: [OperationFileChange(path: absolute("a.txt"), oldText: "a0", newText: "a1")],
                    workingDirectory: workspace
                )]
            )

            let outcome = await controller.handleCommandLine("/undo task task-1", context: [])

            #expect(outcome.notices == [
                .fileChangesReverted,
                .fileChangesNotUndone(
                    description: "Left out and not touched: changed in the task's turns without operation evidence:\n"
                        + "- h.txt\n- s.txt"
                ),
            ])
            #expect(files.read("a.txt") == "a0")
            #expect(files.read("h.txt") == "h1")
            #expect(files.read("s.txt") == "s1")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["h.txt", "s.txt"])
        }
    }

    // MARK: - Terminal safety

    @Test("Paths, details and echoed arguments cannot steer the terminal or forge a line")
    func textsAreTerminalSafe() async throws {
        let evil = "x\u{1B}]0;pwned\u{07}\n- restore forged.txt\u{202E}"
        let leftOut = ChatSessionNoticeText.fileUndoLeftOutText([evil])
        #expect(!leftOut.unicodeScalars.contains { [0x1B, 0x07, 0x202E].contains($0.value) })
        #expect(leftOut == "Left out and not touched: changed in the task's turns without operation evidence:\n"
            + "- x<U+001B>]0;pwned<U+0007><U+000A>- restore forged.txt<U+202E>")

        let refusal = TurnFileChangeUndoRefusal(.conflict, details: ["a\nb.txt: its content changed"])
        #expect(ChatSessionNoticeText.fileUndoRefusalText(refusal)
            == "Files changed after the tracked changes, so nothing was undone:\n- a<U+000A>b.txt: its content changed")
        let stopped = TurnFileChangeUndoResult.incomplete(
            revertedPaths: ["ok.txt"], failedPath: "bad\u{1B}.txt", reason: "no\nspace", keptPaths: ["k\r.txt"]
        )
        #expect(ChatSessionNoticeText.fileUndoResultText(stopped) == """
        Undo stopped at bad<U+001B>.txt: no<U+000A>space.
        Reverted: ok.txt.
        Left unchanged: k<U+000D>.txt.
        """)

        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let outcome = await controller.handleCommandLine("/undo file \(evil)", context: [])
            guard case let .fileChangesNotUndone(description)? = outcome.notices.first else {
                Issue.record("Expected a refusal, got \(outcome.notices)")
                return
            }
            #expect(!description.unicodeScalars.contains { [0x0A, 0x1B, 0x07, 0x202E].contains($0.value) })
        }
    }

    // MARK: - Support

    /// The files of a fixture workspace.
    struct Files {
        let workspace: URL

        init(_ workspace: URL) {
            self.workspace = workspace
        }

        func write(_ text: String, _ path: String) throws {
            try text.write(to: workspace.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }

        func read(_ path: String) -> String? {
            try? String(contentsOf: workspace.appendingPathComponent(path), encoding: .utf8)
        }

        func snapshot(_ paths: String...) -> [String?] {
            paths.map(read)
        }
    }
}

// MARK: - Channels

/// The channels of `/undo` with arguments: the completion catalog the terminal
/// and the app share, the registry, Telegram, which never runs an undo, and
/// ACP, which answers the notices of an undo as one message.
@Suite
struct ChatFileUndoChannelTests {
    @Test("The terminal and the app complete the forms the dispatcher reads")
    func theCatalogCompletesTheFormsTheDispatcherReads() throws {
        for includingTerminalOnly in [true, false] {
            let rows = ChannelCommandCompletion.argumentSuggestions(for: "/undo", includingTerminalOnly: includingTerminalOnly)
            #expect(rows.map(\.command) == ["file", "turn", "task"])
            #expect(rows.allSatisfy { $0.requiresArgument })
            for row in rows {
                let request = ChatSessionController.fileUndoRequest(fromArguments: "\(row.command) 1")
                if case .invalid = request {
                    Issue.record("/undo \(row.command) is offered but refused")
                }
            }
        }
        let commands = [ChannelCommandSuggestion(command: "/undo", summary: "")]
        let token = try #require(ChannelCommandCompletion.token(in: Array("/undo t"), cursor: nil))
        let matches = ChannelCommandCompletion.matches(for: token, in: commands, includingTerminalOnly: false)
        #expect(matches.map(\.command) == ["turn", "task"])
    }

    @Test("Every form of /undo is the shared command, unavailable while a prompt runs")
    func theRegistryNamesEveryForm() throws {
        let registry = ChatCommandRegistry(shared: ChatCommandRegistry.sharedDescriptors)
        let descriptor = try #require(registry.descriptor(forLine: "/undo task t1"))
        #expect(descriptor.command == "/undo")
        #expect(descriptor.scope == .shared)
        for form in ["/undo file <path>", "/undo turn <n>", "/undo task <id>"] {
            #expect(descriptor.help.contains(form))
        }
        for line in ["/undo", "/undo turn 1", "/undo task t1"] {
            #expect(!registry.isAvailableDuringGeneration(line))
        }
    }

    @Test("Telegram answers every form of /undo with its refusal and never runs one")
    func telegramNeverRunsAnUndo() {
        #expect(!TelegramChannel.remoteCommandRefusesArgument(.undo))
        #expect(!TelegramChannel.remoteCommandRefusesArgument(.start))
        #expect(TelegramChannel.remoteCommandRefusesArgument(.changes))
        #expect(TelegramChannel.remoteCommandRefusesArgument(.status))
        for line in [
            "/undo", "/undo file my file.txt", "/undo turn 3", "/undo task t1",
            "/undo@zen_bot task t1", "/UNDO TURN 3",
        ] {
            let command = TelegramChannel.commandWithoutBotMention(line)
            #expect(TerminalTelegramRemoteCommand.invocation(text: command)?.command == .undo, "\(line)")
        }
    }

    @Test("ACP routes every form of /undo and answers a task undo and the files it left out as one message")
    func acpAnswersATaskUndoWithTheFilesItLeftOut() {
        for line in ["/undo", "/undo file a b.txt", "/undo turn 1", "/undo task t1"] {
            #expect(ZenCODEACPBridge.isWorkspaceCommand(line))
        }
        let text = ZenCODEACPBridge.workspaceText(
            for: ChatCommandOutcome(notices: [
                .fileChangesReverted,
                .fileChangesNotUndone(description: ChatSessionNoticeText.fileUndoLeftOutText(["h.txt"])),
            ]),
            workingDirectory: FileManager.default.temporaryDirectory
        )
        #expect(text == "File changes reverted.\n"
            + "Left out and not touched: changed in the task's turns without operation evidence:\n- h.txt")
    }
}
