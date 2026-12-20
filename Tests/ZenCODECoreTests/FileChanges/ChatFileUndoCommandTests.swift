//
//  ChatFileUndoCommandTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// `/undo` with arguments through the real command dispatcher, on synthetic
/// workspaces recorded by the real tool executor: the forms it reads, the
/// previews that write nothing, the single-use confirmation, the conflicts,
/// the selections too large to confirm, and terminal-safe texts.
@Suite
struct ChatFileUndoCommandTests {
    // MARK: - Syntax

    @Test("Each form of /undo reads its operand as typed, the action in any case", arguments: [
        ("", ChatFileUndoRequest.latestTurn),
        ("   ", .latestTurn),
        ("file a.txt", .preview(.file("a.txt"), label: "file a.txt")),
        ("FILE   my  file.txt  ", .preview(.file("my  file.txt"), label: "file my  file.txt")),
        ("file sub dir/a b.txt", .preview(.file("sub dir/a b.txt"), label: "file sub dir/a b.txt")),
        ("turn 3", .preview(.turn(3), label: "turn 3")),
        ("Turn 007", .preview(.turn(7), label: "turn 7")),
        ("task review-1", .preview(.task("review-1"), label: "task review-1")),
        ("confirm 1a2b3c4d", .confirm(token: "1a2b3c4d")),
    ])
    func eachFormReadsItsOperand(arguments: String, expected: ChatFileUndoRequest) {
        #expect(ChatSessionController.fileUndoRequest(fromArguments: arguments) == expected)
    }

    @Test("Incomplete, ambiguous or unknown arguments are refused, never read as the bare /undo", arguments: [
        "file", "file   ", "turn", "turn 1 2", "turn abc", "turn -1", "turn +1", "turn 1.5", "turn ٣",
        "turn 99999999999999999999999", "task", "task a b", "confirm", "confirm a b", "files a.txt",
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
                "/undo confirm", "/undo everything", "/undo latest", "/undo \u{1B}[2Jwipe",
            ] {
                let outcome = await controller.handleCommandLine(line, context: [])
                guard outcome.notices.count == 1, case let .fileUndoUsage(problem) = outcome.notices[0] else {
                    Issue.record("\(line.debugDescription) answered \(outcome.notices)")
                    continue
                }
                #expect(!problem.contains("\u{1B}"), "\(line.debugDescription)")
                #expect(ChatSessionNoticeText.text(for: outcome.notices[0]).contains("/undo confirm <token>"))
                #expect(outcome.notices[0].channel == .failure)
            }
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

    // MARK: - Preview and confirmation

    @Test("A preview writes nothing, and only its token applies it, once")
    func aPreviewWritesNothingAndItsTokenAppliesItOnce() async throws {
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
            let recorded = files.snapshot("a.txt", "my file.txt", "b.txt")

            // A path with spaces, from the first turn.
            let outcome = await controller.handleCommandLine("/undo file my file.txt", context: [])
            let preview = try #require(Self.preview(in: outcome))
            #expect(preview.selection == "file my file.txt")
            #expect(preview.files == [.init(path: "my file.txt", action: .remove, turnNumbers: [1])])
            #expect(preview.excludedPaths.isEmpty)
            #expect(preview.trackedChanges.entries.map(\.path) == ["my file.txt"])
            let token = try #require(preview.confirmationToken)
            let text = ChatSessionNoticeText.text(for: outcome.notices[0])
            #expect(text.hasPrefix("Undo preview for file my file.txt: nothing has changed yet.\n"))
            #expect(text.contains("\n- delete my file.txt (turn 1, created by the changes)\n"))
            #expect(text.hasSuffix(
                "Apply it with /undo confirm \(token). A new turn, another undo or preview, or a session change cancels this preview.\n"
            ))
            #expect(outcome.notices[0].channel == .system)
            #expect(files.snapshot("a.txt", "my file.txt", "b.txt") == recorded)
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])

            // A wrong token applies nothing and leaves the preview pending.
            #expect(await controller.handleCommandLine("/undo confirm 00000000", context: []).notices == [
                .fileChangesNotUndone(description: "This undo preview is no longer valid: preview the undo again."),
            ])
            #expect(files.snapshot("a.txt", "my file.txt", "b.txt") == recorded)

            #expect(await controller.handleCommandLine("/undo confirm \(token)", context: []).notices == [
                .fileChangesReverted,
            ])
            #expect(files.read("my file.txt") == nil)
            #expect(files.read("a.txt") == "a1")
            #expect(files.read("b.txt") == "b1")
            // The token is used up.
            #expect(await controller.handleCommandLine("/undo confirm \(token)", context: []).notices == [
                .fileChangesNotUndone(description: "This undo preview is no longer valid: preview the undo again."),
            ])

            // What remains of the first turn, then of the last one. A new
            // preview replaces the pending one: its token no longer applies.
            let replaced = try #require(Self.preview(in: await controller.handleCommandLine("/undo turn 1", context: [])))
            let replacedToken = try #require(replaced.confirmationToken)
            let turn = try #require(Self.preview(in: await controller.handleCommandLine("/undo turn 1", context: [])))
            #expect(turn.files == [.init(path: "a.txt", action: .restore, turnNumbers: [1])])
            #expect(files.read("a.txt") == "a1")
            let turnToken = try #require(turn.confirmationToken)
            if replacedToken != turnToken {
                #expect(await controller.handleCommandLine("/undo confirm \(replacedToken)", context: []).notices == [
                    .fileChangesNotUndone(description: "This undo preview is no longer valid: preview the undo again."),
                ])
                #expect(files.read("a.txt") == "a1")
            }
            #expect(await controller.handleCommandLine("/undo confirm \(turnToken)", context: []).notices == [
                .fileChangesReverted,
            ])
            #expect(files.read("a.txt") == "a0")
            #expect(files.read("b.txt") == "b1")
            #expect(await controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])
            // The bare /undo still applies at once.
            #expect(await controller.handleCommandLine("/undo", context: []).notices == [.fileChangesReverted])
            #expect(files.read("b.txt") == nil)
            #expect(await controller.lastFileChangeSummary == nil)
        }
    }

    @Test("A file changed after the preview refuses the confirmation, writes nothing, and uses up the token")
    func aConflictRefusesTheConfirmation() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let files = Files(fixture.workspace)
            try files.write("a0", "a.txt")
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: fixture.workspace) { turn in
                try await turn.ownWrite("a.txt", "a1")
                try await turn.ownWrite("b.txt", "b1")
            }
            let preview = try #require(Self.preview(in: await controller.handleCommandLine("/undo turn 1", context: [])))
            let token = try #require(preview.confirmationToken)
            #expect(preview.files.map(\.action) == [.restore, .remove])
            try files.write("b1 by hand", "b.txt")

            let refused = await controller.handleCommandLine("/undo confirm \(token)", context: [])
            guard case let .fileChangesNotUndone(description)? = refused.notices.first else {
                Issue.record("Expected a refusal, got \(refused.notices)")
                return
            }
            #expect(description.hasPrefix("Files changed after the tracked changes, so nothing was undone:\n- b.txt: "))
            #expect(files.read("a.txt") == "a1")
            #expect(files.read("b.txt") == "b1 by hand")

            try files.write("b1", "b.txt")
            #expect(await controller.handleCommandLine("/undo confirm \(token)", context: []).notices == [
                .fileChangesNotUndone(description: "This undo preview is no longer valid: preview the undo again."),
            ])
            #expect(files.read("a.txt") == "a1")
            #expect(await controller.lastFileChangeSummary?.fileCount == 2)
        }
    }

    @Test("A selection too large to list reliably gets no token and cannot be confirmed")
    func aSelectionTooLargeCannotBeConfirmed() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let files = Files(fixture.workspace)
            let count = ChatFileUndoPreviewPresentation.maximumConfirmableFiles + 1
            let names = (0..<count).map { String(format: "f%02d.txt", $0) }
            _ = try await ChatFileUndoControllerTests.recordTurn(on: controller, in: fixture.workspace) { turn in
                for name in names {
                    try await turn.ownWrite(name, name)
                }
            }

            let outcome = await controller.handleCommandLine("/undo turn 1", context: [])
            let preview = try #require(Self.preview(in: outcome))
            #expect(preview.files.count == count)
            #expect(preview.confirmationToken == nil)
            #expect(await controller.pendingFileUndo == nil)
            let text = ChatSessionNoticeText.text(for: outcome.notices[0])
            #expect(text.contains("\(count) files would change: more than 50 cannot be listed reliably, so this undo cannot be confirmed."))
            #expect(text.hasSuffix("Narrow the selection with /undo file <path> or /undo turn <n>.\n"))
            #expect(!text.contains("/undo confirm "))
            #expect(!text.contains("f00.txt"))
            #expect(names.allSatisfy { files.read($0) == $0 })

            // The bare /undo keeps applying at once.
            #expect(await controller.handleCommandLine("/undo", context: []).notices == [.fileChangesReverted])
            #expect(names.allSatisfy { files.read($0) == nil })
        }
    }

    // MARK: - Terminal safety

    @Test("Paths, details and echoed arguments cannot steer the terminal or forge a line")
    func textsAreTerminalSafe() async throws {
        let evil = "x\u{1B}]0;pwned\u{07}\n- restore forged.txt\u{202E}"
        let preview = ChatFileUndoPreviewPresentation(
            selection: "file \(evil)",
            files: [.init(path: evil, action: .recreate, turnNumbers: [4, 2])],
            excludedPaths: [evil],
            confirmationToken: "1a2b3c4d",
            trackedChanges: TurnFileChangeSummary(entries: [])
        )
        let text = ChatSessionNoticeText.text(for: .fileUndoPreview(preview))
        #expect(!text.unicodeScalars.contains { [0x1B, 0x07, 0x202E].contains($0.value) })
        #expect(!text.split(separator: "\n").contains { $0.hasPrefix("- restore") })
        #expect(text.contains(
            "\n- recreate x<U+001B>]0;pwned<U+0007><U+000A>- restore forged.txt<U+202E> (turns 4, 2, deleted by the changes)\n"
        ))
        #expect(text.contains("Left out and not touched: changed in the task's turns without operation evidence:\n- x<U+001B>"))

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

    @Test("A long list of files left out is bounded, and every file to restore is listed")
    func excludedPathsAreBounded() {
        let excluded = (0..<52).map { "log\($0).txt" }
        let preview = ChatFileUndoPreviewPresentation(
            selection: "task t1",
            files: [
                .init(path: "a.txt", action: .restore, turnNumbers: [3]),
                .init(path: "gone.txt", action: .none, turnNumbers: []),
            ],
            excludedPaths: excluded,
            confirmationToken: "1a2b3c4d",
            trackedChanges: TurnFileChangeSummary(entries: [])
        )
        let text = ChatSessionNoticeText.text(for: .fileUndoPreview(preview))
        #expect(text.contains("2 files would go back to the content before the tracked changes:\n"
            + "- restore a.txt (turn 3)\n"
            + "- leave absent gone.txt (an unnumbered turn, created and deleted by the changes)\n"))
        #expect(text.contains("- log49.txt\n- … and 2 more\n"))
        #expect(!text.contains("log50.txt"))
        #expect(ChatSessionNoticeText.fileUndoPreviewBody(preview) + ChatSessionNoticeText.fileUndoPreviewClosing(preview)
            == text)
    }

    // MARK: - Support

    private static func preview(in outcome: ChatCommandOutcome) -> ChatFileUndoPreviewPresentation? {
        guard outcome.notices.count == 1, case let .fileUndoPreview(preview) = outcome.notices[0] else {
            Issue.record("Expected one preview, got \(outcome.notices)")
            return nil
        }
        return preview
    }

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
/// ACP, which publishes no patch for a preview.
@Suite
struct ChatFileUndoChannelTests {
    @Test("The terminal and the app complete the forms the dispatcher reads")
    func theCatalogCompletesTheFormsTheDispatcherReads() throws {
        for includingTerminalOnly in [true, false] {
            let rows = ChannelCommandCompletion.argumentSuggestions(for: "/undo", includingTerminalOnly: includingTerminalOnly)
            #expect(rows.map(\.command) == ["file", "turn", "task", "confirm"])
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
        let descriptor = try #require(registry.descriptor(forLine: "/undo confirm 1a2b3c4d"))
        #expect(descriptor.command == "/undo")
        #expect(descriptor.scope == .shared)
        for form in ["/undo file <path>", "/undo turn <n>", "/undo task <id>", "/undo confirm <token>"] {
            #expect(descriptor.help.contains(form))
        }
        for line in ["/undo", "/undo turn 1", "/undo confirm 1a2b3c4d"] {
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
            "/undo", "/undo file my file.txt", "/undo turn 3", "/undo task t1", "/undo confirm 1a2b3c4d",
            "/undo@zen_bot confirm 1a2b3c4d", "/UNDO TURN 3",
        ] {
            let command = TelegramChannel.commandWithoutBotMention(line)
            #expect(TerminalTelegramRemoteCommand.invocation(text: command)?.command == .undo, "\(line)")
        }
    }

    @Test("ACP answers a preview with the shared text, without patches")
    func acpPublishesNoPatchForAPreview() {
        let patch = "--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-secret old line\n+secret new line\n"
        let entry = TurnFileChangeSummary.Entry(
            path: "a.txt", additions: 1, deletions: 1, status: .modified, isBinary: false,
            existedBefore: true, beforeDataBase64: Data("secret old line\n".utf8).base64EncodedString(), patch: patch
        )
        let preview = ChatFileUndoPreviewPresentation(
            selection: "turn 1",
            files: [.init(path: "a.txt", action: .restore, turnNumbers: [1])],
            excludedPaths: [],
            confirmationToken: "1a2b3c4d",
            trackedChanges: TurnFileChangeSummary(entries: [entry])
        )
        let text = ZenCODEACPBridge.workspaceText(
            for: ChatCommandOutcome(notices: [.fileUndoPreview(preview)]),
            workingDirectory: FileManager.default.temporaryDirectory
        )
        #expect(text == ChatSessionNoticeText.text(for: .fileUndoPreview(preview))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(!text.contains("```"))
        #expect(!text.contains("secret"))
        #expect(text.contains("/undo confirm 1a2b3c4d"))
        for line in ["/undo", "/undo file a b.txt", "/undo turn 1", "/undo task t1", "/undo confirm 1a2b3c4d"] {
            #expect(ZenCODEACPBridge.isWorkspaceCommand(line))
        }
    }
}
