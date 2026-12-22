//
//  ChatMemoryVerifyCommandTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 20/12/26.
//
//  `/memory verify` and `/memory verify <id>`: registration, help and completion, routing of the
//  arguments (an ID is passed on as typed), the summary and the detail of an entry on a synthetic
//  checkout, the author and graph the command reads as, the Assistant's global memory (not opened),
//  the bounds and terminal-safety of the text, the wording that never confirms an entry by its date,
//  and the separation of the report from the model's context (no turn, no backend call, no memory
//  block). Every case runs on a throwaway support directory and workspace (`ChatFixture`), never on
//  `~/.zencode`, and every fixture is synthetic.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatMemoryVerifyCommandTests {
    // MARK: - Registration, help, completion

    @Test("The shared and the terminal /memory list verify in their help, and /help shows it")
    func theHelpListsVerify() async throws {
        let shared = try #require(ChatCommandRegistry.sharedDescriptors.first { $0.command == "/memory" })
        #expect(shared.help.contains("/memory verify [id]"))
        #expect(shared.help.contains("(read-only)"))
        // The bare command and its context line keep their help and their order.
        let lines = shared.help.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("/memory                      Browse the project memory"))
        #expect(lines[1].hasPrefix("/memory context              "))
        #expect(lines[2].hasPrefix("/memory verify [id]          "))

        let terminal = TerminalChat.memoryCommandDescriptor
        #expect(terminal.help.contains("/memory verify [id]"))
        #expect(terminal.scope == .channel)
        #expect(terminal.availableDuringGeneration)
        #expect(terminal.generationActions == nil)

        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let outcome = await controller.handleCommandLine("/help", context: [])
            let text = ChatSessionNoticeText.text(for: try #require(outcome.notices.first))
            #expect(text.contains("/memory verify [id]"))
            #expect(text.contains("/memory context"))
        }
    }

    @Test("The completion offers verify without requiring an ID, and completes no ID")
    func theCompletionOffersVerify() {
        for includingTerminalOnly in [true, false] {
            let rows = ChannelCommandCompletion.argumentSuggestions(for: "/memory", includingTerminalOnly: includingTerminalOnly)
            #expect(rows.map(\.command) == ["context", "verify"])
            #expect(rows.allSatisfy { !$0.requiresArgument && !$0.isGuide })
            #expect(rows.last?.summary.contains("check") == true)
        }
        // The ID is free-form, as the later operands of every command without a static grammar.
        #expect(!ChannelCommandCompletion.completesLaterArguments(of: "/memory"))

        let commands = [TerminalCommandSuggestion(command: "/memory", summary: ""), TerminalCommandSuggestion(command: "/stats", summary: "")]
        func completions(_ draft: String) -> [String] {
            TerminalPromptCompletion.matches(buffer: Array(draft), cursorIndex: draft.count, commands: commands).map(\.command)
        }
        #expect(completions("/memory ") == ["context", "verify"])
        #expect(completions("/memory v") == ["verify"])
        #expect(completions("/memory ver") == ["verify"])
        #expect(completions("/memory c") == ["context"])
        #expect(completions("/memory x").isEmpty)
        #expect(completions("/memory verify ").isEmpty)
        #expect(completions("/memory verify 3F25").isEmpty)
        // The other commands keep their vocabulary.
        #expect(completions("/stats w") == ["week"])

        // Enter on the completed word sends the whole line: `verify` needs no operand.
        let context = TerminalPromptEditorContext(suggestions: commands)
        var editor = TerminalPromptEditor()
        editor.buffer = Array("/memory ve")
        editor.cursorIndex = editor.buffer.count
        #expect(editor.apply(.enter, context: context) == .submitted("/memory verify"))
    }

    @Test("In the terminal the bare token opens the panel, and every verify line runs the shared command, also during a turn")
    func theTerminalRunsVerifyThroughTheSharedCommand() {
        for line in ["/memory verify", "  /memory   VERIFY ", "/memory\tverify\n", "/memory verify 3F2504E0-4F89-11D3-9A0C-0305E82C3301"] {
            #expect(!TerminalChat.memoryCommandOpensPanel(line), "\(line.debugDescription)")
            #expect(TerminalChat.isAvailableDuringGeneration(for: line), "\(line.debugDescription)")
        }
        #expect(TerminalChat.memoryCommandOpensPanel("/memory"))
        #expect(TerminalChat.commandRegistry.descriptor(forLine: "/memory verify")?.command == "/memory")
        #expect(TerminalChat.commandRegistry.descriptor(forLine: "/memory verify")?.scope == .channel)
        #expect(!TerminalChat.isAvailableDuringGeneration(for: "/memoryverify"))
    }

    // MARK: - Routing

    @Test("The arguments are read in any case, except the ID, which is passed on as typed; anything else is the usage")
    func theArgumentsAreRouted() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let entry = try await Self.write("Summary: Routing check entry\nState: nothing cited", in: fixture)

            for line in ["/memory verify", "/memory VERIFY", "  /memory   Verify  ", "/memory\tverify\n"] {
                let outcome = await controller.handleCommandLine(line, context: [])
                #expect(outcome.action == .none, "\(line.debugDescription)")
                #expect(try Self.report(outcome).hasPrefix("Memory verification for agent Developer: 1 active entry."), "\(line.debugDescription)")
            }
            for line in [
                "/memory verify \(entry.id.uuidString)", "/memory VERIFY \(entry.id.uuidString.lowercased())",
                "/memory verify   \(entry.id.uuidString)  ", "/memory\tverify\t\(entry.id.uuidString)",
            ] {
                let outcome = await controller.handleCommandLine(line, context: [])
                #expect(try Self.report(outcome).hasPrefix("Memory entry check for agent Developer."), "\(line.debugDescription)")
            }
            // Two operands after verify, or a keyword after context, is the usage line; nothing is read.
            for line in [
                "/memory verify \(entry.id.uuidString) now", "/memory verify a b", "/memory context verify",
                "/memory verifyx", "/memory index verify", "/memory --verify",
            ] {
                let outcome = await controller.handleCommandLine(line, context: [])
                #expect(outcome.notices == [.memoryUsage], "\(line.debugDescription)")
                #expect(outcome.action == .none)
            }
            #expect(ChatSessionNoticeText.text(for: .memoryUsage).contains("/memory [context|verify [id]]"))
            // The fallback a channel calls directly takes the same lines, and only for /memory.
            #expect(try Self.report(await controller.runMemoryCommand(line: "/memory verify")).hasPrefix("Memory verification"))
            for line in ["/memoryverify", "/sessions verify", "verify", ""] {
                #expect(await controller.runMemoryCommand(line: line).notices == [.unknownCommand(line: line)], "\(line)")
            }
        }
    }

    // MARK: - The summary

    @Test("The summary counts the entries, lists the ones with signals, the possible conflicts and the consolidation proposal, and writes nothing")
    func theSummaryReportsCountsSignalsConflictsAndConsolidation() async throws {
        try await ChatFixture.run { fixture in
            let seeded = try await Self.seed(fixture)
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let before = try Self.fileStates(in: fixture.support, fixture.workspace)

            let outcome = await controller.handleCommandLine("/memory verify", context: [])
            let text = try Self.report(outcome)

            #expect(outcome.action == .none)
            #expect(outcome.notices.first?.channel == .system)
            #expect(text.hasPrefix("Memory verification for agent Developer: 7 active entries. Read-only: nothing was changed or deleted"))
            #expect(text.contains("Entries: 7 (1 decision, 1 observation, 5 other;"))
            #expect(text.contains("decision/decisione and observation/osservazione"))
            #expect(text.contains(
                "Sources: 1 with signals (1 cite a missing path, 1 cite a file modified after the entry), "
                    + "1 with no signal, 5 citing no checkable path, 0 not checked."
            ))
            // The entry with signals, with the way to its detail.
            #expect(text.contains("Entries with signals (1, newest first):"))
            #expect(text.contains("1. [decision] Cache layout decision"))
            #expect(text.contains("   ID: \(seeded.decision.id.uuidString)"))
            #expect(text.contains("   Missing: Sources/Gone.swift"))
            #expect(text.contains("   Modified after the entry: Sources/Changed.swift"))
            #expect(text.contains("/memory verify <id> shows the sources, dates and reasons of one entry."))
            // The possible conflict, as two entries to compare, with the lines that differ.
            #expect(text.contains("Possible conflicts (1): entries to compare, not proven contradictions."))
            #expect(text.contains(seeded.flagOn.id.uuidString) && text.contains(seeded.flagOff.id.uuidString))
            #expect(text.contains("opposite values:"))
            #expect(text.contains("State: cache.enabled=true in production"))
            #expect(text.contains("State: cache.enabled=false in production"))
            // The consolidation proposal: the same title, nothing merged.
            #expect(text.contains("Consolidation proposal (1): pairs that may say the same thing. Nothing is merged or deleted by this command"))
            #expect(text.contains(seeded.checklistFirst.id.uuidString) && text.contains(seeded.checklistSecond.id.uuidString))
            #expect(text.contains("Why: the same title"))
            // An entry in possible conflict is never proposed for consolidation.
            #expect(!text.contains("Why: the same title") || text.components(separatedBy: "Why: the same title").count == 2)
            // The entries without signals are not listed, and nobody's content is shown past a title.
            for unlisted in [seeded.observation, seeded.plain] {
                #expect(!text.contains(unlisted.id.uuidString))
            }
            for marker in ["BODY-ONLY", "Parser notes", "Plain note"] {
                #expect(!text.contains(marker), "\(marker)")
            }
            Self.expectNoVerdict(text)
            Self.expectTerminalSafe(text)
            #expect(text.hasSuffix("\n"))

            #expect(try Self.fileStates(in: fixture.support, fixture.workspace) == before)
        }
    }

    @Test("A project with no entry, or with none left active, has nothing to verify and no graph is created")
    func anEmptyProjectHasNothingToVerify() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let before = try Self.fileStates(in: fixture.support, fixture.workspace)

            let text = try Self.report(await controller.runMemoryCommand(line: "/memory verify"))
            #expect(text == "No active project memory entries for agent Developer to verify. Nothing was changed.\n")
            #expect(try Self.fileStates(in: fixture.support, fixture.workspace) == before)
            #expect(!FileManager.default.fileExists(atPath: MemoryGraphLocation.graphURL(for: fixture.workspace.standardizedFileURL).path))

            // Only an archived entry: it is not active, so it is not counted.
            let archived = try await Self.write("Summary: Archived only entry\nState: BODY-ONLY-ARCHIVED", in: fixture)
            try await MemoryService().setArchived(
                true, id: archived.id.uuidString, target: Self.target(fixture), author: AgentProfileStore.developerAgentName
            )
            #expect(try Self.report(await controller.runMemoryCommand(line: "/memory verify")) == text)
        }
    }

    // MARK: - The detail of an entry

    @Test("The detail of an entry gives its type, sources, dates, conflicts and reasons as signals to check, and writes nothing")
    func theDetailGivesSourcesDatesAndReasons() async throws {
        try await ChatFixture.run { fixture in
            let seeded = try await Self.seed(fixture)
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let before = try Self.fileStates(in: fixture.support, fixture.workspace)

            // A decision with a missing path and a file modified after it.
            let decision = try Self.report(await controller.runMemoryCommand(line: "/memory verify \(seeded.decision.id.uuidString)"))
            #expect(decision.hasPrefix("Memory entry check for agent Developer."))
            #expect(decision.contains("\nCache layout decision\nID: \(seeded.decision.id.uuidString)\nType: decision (from its tags only)\n"))
            #expect(decision.range(of: #"Last changed: \d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC"#, options: .regularExpression) != nil)
            #expect(decision.contains("Cited sources, looked up under the workspace root without opening any file:"))
            #expect(decision.contains("  Signals to check:"))
            #expect(decision.contains("  Missing (1):\n    - Sources/Gone.swift\n"))
            #expect(decision.range(of: #"  Modified after the entry's last change, \d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC \(1\):"#, options: .regularExpression) != nil)
            #expect(decision.range(of: #"    - Sources/Changed\.swift \(modified \d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC\)"#, options: .regularExpression) != nil)
            #expect(decision.contains("Possible conflicts: none found."))
            #expect(decision.contains("Signals are hints to check, not verdicts"))
            #expect(decision.contains("This command only reads; to act on an entry, review it in /memory and change it yourself."))

            // An observation whose file is older than the entry: no signal, which says nothing about it being right.
            let observation = try Self.report(await controller.runMemoryCommand(line: "/memory verify \(seeded.observation.id.uuidString)"))
            #expect(observation.contains("Type: observation (from its tags only)"))
            #expect(observation.contains("  No signal found: no cited path is missing and no cited file was modified after the entry. That does not make the entry correct or current."))
            #expect(observation.contains("  Not modified since the entry (1):\n    - Sources/Kept.swift\n"))
            #expect(!observation.contains("Signals to check:"))

            // An entry without a path: nothing to look up.
            let plain = try Self.report(await controller.runMemoryCommand(line: "/memory verify \(seeded.plain.id.uuidString)"))
            #expect(plain.contains("Type: other (from its tags only)"))
            #expect(plain.contains("  No checkable source: the entry cites no path that could be looked up."))

            // The possible conflict, from this entry's side, with both lines and both line numbers.
            let flag = try Self.report(await controller.runMemoryCommand(line: "/memory verify \(seeded.flagOn.id.uuidString)"))
            #expect(flag.contains("Possible conflicts (1): entries to compare, not proven contradictions."))
            #expect(flag.contains("  - Rollout flag decision two (\(seeded.flagOff.id.uuidString))"))
            #expect(flag.contains("    Why: opposite values: this entry line 2 \"State: cache.enabled=true in production\""))
            #expect(flag.contains("the other line 2 \"State: cache.enabled=false in production\""))
            // A pair in possible conflict is not a consolidation proposal.
            #expect(!flag.contains("(\(seeded.flagOff.id.uuidString))\n    Why: the same title"))

            // The consolidation proposal, with the same title as the reason.
            let checklist = try Self.report(await controller.runMemoryCommand(line: "/memory verify \(seeded.checklistFirst.id.uuidString)"))
            #expect(checklist.contains("Consolidation proposal (1): entries that may say the same thing. Nothing is merged or deleted by this command"))
            #expect(checklist.contains("  - Release checklist for the cache (\(seeded.checklistSecond.id.uuidString))\n    Why: the same title"))

            for text in [decision, observation, plain, flag, checklist] {
                #expect(!text.contains("BODY-ONLY"))
                Self.expectNoVerdict(text)
                Self.expectTerminalSafe(text)
            }
            #expect(try Self.fileStates(in: fixture.support, fixture.workspace) == before)
        }
    }

    // MARK: - Fixtures

    /// The entries of a synthetic project and what the checkout holds.
    struct Seeded {
        /// A decision citing a missing path and a file modified after it.
        let decision: MemoryEntry
        /// An observation citing a file older than it.
        let observation: MemoryEntry
        /// An entry that cites nothing.
        let plain: MemoryEntry
        /// Two entries that differ in an opposite value.
        let flagOn: MemoryEntry
        let flagOff: MemoryEntry
        /// Two entries with the same title.
        let checklistFirst: MemoryEntry
        let checklistSecond: MemoryEntry
        /// The Reviewer's entries: the same title as the checklist, the opposite of the flag, a missing path.
        let reviewerChecklist: MemoryEntry
        let reviewerFlag: MemoryEntry
    }

    static func target(_ fixture: ChatFixture) -> MemoryGraphTarget {
        .workspace(fixture.workspace.standardizedFileURL)
    }

    static func profile(_ name: String) -> AgentProfile? {
        AgentProfileStore.defaultProfiles().first { $0.name == name }
    }

    @discardableResult
    static func write(
        _ content: String,
        in fixture: ChatFixture,
        author: String = AgentProfileStore.developerAgentName,
        tags: [String] = []
    ) async throws -> MemoryEntry {
        try await MemoryService().writeEntry(content: content, target: target(fixture), author: author, tags: tags)
    }

    /// Two cited files, one an hour older than any entry written now and one an hour newer; seven
    /// entries of the Developer (and an archived one that is not counted) and two of the Reviewer.
    static func seed(_ fixture: ChatFixture) async throws -> Seeded {
        let sources = fixture.workspace.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        for (name, offset) in [("Kept.swift", -3_600.0), ("Changed.swift", 3_600.0)] {
            let file = sources.appendingPathComponent(name)
            try Data("// synthetic\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(offset)], ofItemAtPath: file.path)
        }
        let seeded = try Seeded(
            decision: await write(
                "Summary: Cache layout decision\nState: BODY-ONLY-A; see `Sources/Changed.swift` and `Sources/Gone.swift`.",
                in: fixture, tags: ["decision"]
            ),
            observation: await write(
                "Summary: Parser notes for the store\nState: BODY-ONLY-B; stable in `Sources/Kept.swift`.",
                in: fixture, tags: ["observation"]
            ),
            plain: await write("Summary: Plain note without paths\nState: BODY-ONLY-C; nothing cited.", in: fixture),
            flagOn: await write("Summary: Rollout flag decision one\nState: cache.enabled=true in production", in: fixture),
            flagOff: await write("Summary: Rollout flag decision two\nState: cache.enabled=false in production", in: fixture),
            checklistFirst: await write("Summary: Release checklist for the cache\nState: BODY-ONLY-F; first draft of the steps.", in: fixture),
            checklistSecond: await write("Summary: Release checklist for the cache\nState: BODY-ONLY-G; second pass of the steps.", in: fixture),
            reviewerChecklist: await write(
                "Summary: Release checklist for the cache\nState: BODY-ONLY-RV1; see `Sources/ReviewerGone.swift`.",
                in: fixture, author: AgentProfileStore.reviewerAgentName
            ),
            reviewerFlag: await write(
                "Summary: Reviewer finding on the flag\nState: cache.enabled=false in production",
                in: fixture, author: AgentProfileStore.reviewerAgentName
            )
        )
        // An archived entry of the Developer is not active, so no report counts or names it.
        let archived = try await write("Summary: Archived rollout note\nState: BODY-ONLY-ARCHIVED", in: fixture)
        try await MemoryService().setArchived(
            true, id: archived.id.uuidString, target: target(fixture), author: AgentProfileStore.developerAgentName
        )
        return seeded
    }

    // MARK: - Helpers

    private struct ReportExpectationFailure: Error, CustomStringConvertible {
        let notices: [ChatSessionNotice]
        var description: String { "The command did not answer with one report: \(notices)" }
    }

    /// The text of the one report notice `outcome` holds.
    static func report(_ outcome: ChatCommandOutcome) throws -> String {
        guard outcome.notices.count == 1, case .memoryVerification = outcome.notices[0] else {
            throw ReportExpectationFailure(notices: outcome.notices)
        }
        return ChatSessionNoticeText.text(for: outcome.notices[0])
    }

    /// What a report must never say: that an entry is confirmed, valid, current, or out of date.
    static func expectNoVerdict(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let lowered = text.lowercased()
        for word in ["confirm", "up to date", "up-to-date", "still valid", "is valid", "outdated", "stale", "obsolete", "expired"] {
            #expect(!lowered.contains(word), "\(word)", sourceLocation: sourceLocation)
        }
    }

    /// No control character but the line break, and none of the bidirectional or line-separator ones.
    static func expectTerminalSafe(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let forbidden: Set<UInt32> = [0x202E, 0x2028, 0x2029, 0x7F]
        #expect(
            !text.unicodeScalars.contains { ($0.value < 0x20 && $0.value != 0x0A) || forbidden.contains($0.value) },
            sourceLocation: sourceLocation
        )
        #expect(!text.contains("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"), sourceLocation: sourceLocation)
    }

    static func expectBounded(
        _ text: String, characters: Int, lines: Int, longestLine: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        expectTerminalSafe(text, sourceLocation: sourceLocation)
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(text.count <= characters, "\(text.count) characters", sourceLocation: sourceLocation)
        #expect(rows.count <= lines, "\(rows.count) lines", sourceLocation: sourceLocation)
        #expect((rows.map(\.count).max() ?? 0) <= longestLine, "longest line \(rows.map(\.count).max() ?? 0)", sourceLocation: sourceLocation)
    }

    static func runTurn(_ controller: ChatSessionController) async throws {
        let configuration = await controller.turnSessionConfiguration(for: .normal, responseLanguageSection: nil)
        _ = try await controller.runTurn(ChatTurnRequest(
            prompt: "Go",
            purpose: .normal,
            sessionConfiguration: configuration,
            includesActivePlanProgress: false
        ))
    }

    struct FileState: Equatable {
        let data: Data
        let modified: Date?
    }

    /// Every file and folder under `directories` with its bytes and modification date, by path: what a
    /// read-only command leaves as it found it.
    static func fileStates(in directories: URL...) throws -> [String: FileState] {
        var states: [String: FileState] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        for directory in directories {
            let root = directory.resolvingSymlinksInPath()
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
                continue
            }
            for case let url as URL in enumerator {
                let values = try url.resourceValues(forKeys: Set(keys))
                states[url.resolvingSymlinksInPath().path] = FileState(
                    data: values.isRegularFile == true ? try Data(contentsOf: url) : Data(),
                    modified: values.contentModificationDate
                )
            }
        }
        return states
    }
}

/// Answers every prompt, reports a fixed history as the session snapshot, and records each call, so a
/// test sees whether a command reached the model's side at all.
actor VerifyRecordingBackend: AgentRuntimeBackend {
    private let history: [AgentRuntimeMessage]
    private var workingDirectory = ""
    private(set) var calls: [String] = []

    init(history: [AgentRuntimeMessage]) {
        self.history = history
    }

    func createSession(
        id _: String, cwd: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {
        workingDirectory = cwd
        calls.append("createSession")
    }
    func createSessionIfNeeded(
        id _: String, cwd: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {
        workingDirectory = cwd
        calls.append("createSessionIfNeeded")
    }
    func updateSessionOptions(
        id _: String, systemPrompt _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {
        calls.append("updateSessionOptions")
    }
    func closeSession(id _: String) { calls.append("closeSession") }
    func shutdown() async { calls.append("shutdown") }
    func preloadModel(onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void) async throws -> String {
        calls.append("preloadModel")
        return "test-model"
    }
    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        calls.append("activeToolDescriptors")
        return []
    }

    func sendPrompt(
        sessionID _: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        calls.append("sendPrompt")
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }

    func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? {
        calls.append("snapshotSession")
        return AgentRuntimeSessionSnapshot(
            sessionID: id,
            modelID: "test-model",
            workingDirectoryPath: workingDirectory,
            systemPrompt: nil,
            cacheKey: nil,
            history: history,
            allowedToolNames: nil,
            thinkingSelection: nil,
            preserveThinking: false
        )
    }
}
