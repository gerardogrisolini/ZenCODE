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

    // MARK: - IDs

    @Test("An ID is passed on as typed and shown as the memory records it; a wrong ID is a failure that echoes it terminal-safe")
    func theIDIsNotAltered() async throws {
        try await ChatFixture.run { fixture in
            let seeded = try await Self.seed(fixture)
            let controller = try fixture.makeController()
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let upper = seeded.decision.id.uuidString
            let lower = upper.lowercased()
            let mixed = String(upper.prefix(18)) + String(lower.dropFirst(18))

            let reference = await controller.runMemoryCommand(line: "/memory verify \(upper)")
            let text = try Self.report(reference)
            #expect(text.contains("ID: \(upper)"))
            for typed in [lower, mixed] {
                let outcome = await controller.runMemoryCommand(line: "/memory verify \(typed)")
                #expect(outcome == reference, "\(typed)")
                // The ID of the entry stays as recorded, whatever case was typed.
                if lower != upper {
                    #expect(!(try Self.report(outcome)).contains(lower))
                }
            }

            // An ID that is valid and not there: unknown, archived and another agent's are told alike, in the typed case.
            let unknown = "1b4e28ba-2fa1-11d2-883f-b9a761bde3fb"
            let archived = try await Self.write("Summary: Archived later\nState: BODY-ONLY-LATER", in: fixture)
            try await MemoryService().setArchived(
                true, id: archived.id.uuidString, target: Self.target(fixture), author: AgentProfileStore.developerAgentName
            )
            let foreign = try await Self.write(
                "Summary: Foreign reviewer entry\nState: BODY-ONLY-FOREIGN", in: fixture, author: AgentProfileStore.reviewerAgentName
            )
            for typed in [unknown, unknown.uppercased(), archived.id.uuidString, foreign.id.uuidString.lowercased()] {
                let outcome = await controller.runMemoryCommand(line: "/memory verify \(typed)")
                #expect(
                    outcome.notices == [.operationFailed(description: "No active memory entry with ID \(typed) for agent Developer.")],
                    "\(typed)"
                )
                #expect(outcome.notices.first?.channel == .failure)
                #expect(outcome.action == .none)
            }

            // Not an ID: the service's own error, on one line and terminal-safe.
            let malformed = await controller.runMemoryCommand(line: "/memory verify not-an-id")
            #expect(malformed.notices == [.operationFailed(description: "Invalid memory identifier: not-an-id.")])
            let hostile = await controller.runMemoryCommand(line: "/memory verify bad\u{1B}]0;owned\u{7}\u{202E}id")
            let hostileText = ChatSessionNoticeText.text(for: try #require(hostile.notices.first))
            #expect(hostileText.hasPrefix("ZenCODE: Invalid memory identifier: bad"))
            Self.expectTerminalSafe(hostileText)
            let long = await controller.runMemoryCommand(line: "/memory verify " + String(repeating: "z", count: 5_000))
            guard case let .operationFailed(description)? = long.notices.first else {
                Issue.record("A long malformed ID did not fail: \(long.notices)")
                return
            }
            #expect(description.count <= ChatMemoryVerificationText.Bound.failure)
        }
    }

    // MARK: - Authors and graphs

    @Test("The command reads as the selected agent only: another agent's entries are neither checked nor named, and its ID is as unknown as any")
    func anotherAgentsEntriesAreNeverShown() async throws {
        try await ChatFixture.run { fixture in
            let seeded = try await Self.seed(fixture)
            let controller = try fixture.makeController()

            // The Developer: seven entries of its own; the Reviewer's same title, flag and missing path stay out.
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            let developer = try Self.report(await controller.runMemoryCommand(line: "/memory verify"))
            #expect(developer.contains("for agent Developer: 7 active entries."))
            #expect(developer.contains("Possible conflicts (1):"))
            #expect(developer.contains("Consolidation proposal (1):"))
            for foreign in [seeded.reviewerChecklist.id.uuidString, seeded.reviewerFlag.id.uuidString, "ReviewerGone", "Reviewer finding"] {
                #expect(!developer.contains(foreign), "\(foreign)")
            }
            let detail = try Self.report(await controller.runMemoryCommand(line: "/memory verify \(seeded.checklistFirst.id.uuidString)"))
            #expect(!detail.contains(seeded.reviewerChecklist.id.uuidString))
            #expect(detail.contains("Consolidation proposal (1):"))
            // The same answer for an ID of the other agent as for one nobody has.
            let foreignOutcome = await controller.runMemoryCommand(line: "/memory verify \(seeded.reviewerChecklist.id.uuidString)")
            #expect(foreignOutcome.notices == [.operationFailed(
                description: "No active memory entry with ID \(seeded.reviewerChecklist.id.uuidString) for agent Developer."
            )])

            // The Reviewer: its two entries, none of the Developer's.
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.reviewerAgentName))
            let reviewer = try Self.report(await controller.runMemoryCommand(line: "/memory verify"))
            #expect(reviewer.contains("for agent Reviewer: 2 active entries."))
            #expect(reviewer.contains("Entries with signals (1, newest first):"))
            #expect(reviewer.contains("ReviewerGone"))
            #expect(reviewer.contains("Possible conflicts: none found."))
            #expect(reviewer.contains("Consolidation proposal: none."))
            for developerID in [seeded.decision.id, seeded.flagOn.id, seeded.flagOff.id, seeded.checklistFirst.id, seeded.checklistSecond.id] {
                #expect(!reviewer.contains(developerID.uuidString))
            }
            #expect(!reviewer.contains("Cache layout decision"))

            // Without a profile the session reads as the Developer.
            await controller.selectAgentForTesting(nil)
            #expect(try Self.report(await controller.runMemoryCommand(line: "/memory verify")) == developer)
        }
    }

    @Test("The Assistant's global memory is not opened and not created, whatever follows verify, and a malformed ID is still refused")
    func theGlobalMemoryIsNotVerified() async throws {
        try await ChatFixture.run { fixture in
            let seeded = try await Self.seed(fixture)
            let controller = try fixture.makeController()
            let assistant = try #require(AgentProfileStore.defaultProfiles().first { $0.isAssistant })
            await controller.selectAgentForTesting(assistant)
            let before = try Self.fileStates(in: fixture.support, fixture.workspace)

            let expected = ChatMemoryVerificationText.globalMemoryText + "\n"
            for line in ["/memory verify", "/memory verify \(seeded.decision.id.uuidString)", "/memory verify 1b4e28ba-2fa1-11d2-883f-b9a761bde3fb"] {
                let outcome = await controller.runMemoryCommand(line: line)
                #expect(try Self.report(outcome) == expected, "\(line)")
                #expect(outcome.notices.first?.channel == .system)
            }
            #expect(expected.contains("belongs to no checkout"))
            #expect(!FileManager.default.fileExists(atPath: MemoryGraphLocation.globalGraphURL().path))
            // The workspace graph of the folder is not the Assistant's, and its entries are not named.
            #expect(!expected.contains(seeded.decision.id.uuidString))
            let malformed = await controller.runMemoryCommand(line: "/memory verify nope")
            #expect(malformed.notices == [.operationFailed(description: "Invalid memory identifier: nope.")])
            #expect(try Self.fileStates(in: fixture.support, fixture.workspace) == before)
        }
    }

    // MARK: - Text bounds and wording

    @Test("A huge or hostile outcome is shown bounded, on one line per piece, and terminal-safe")
    func aHostileOutcomeIsBounded() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let hostile = "Evil\u{1B}]0;owned\u{7}\u{202E} title\r\nsecond line " + String(repeating: "x", count: 500)
        let longPath = String(repeating: "p", count: 300) + "\u{1B}[31m.swift"
        func reference(_ title: String = hostile) -> MemoryVerification.Reference {
            MemoryVerification.Reference(id: UUID(), title: title)
        }
        func sources() -> MemoryVerification.Sources {
            MemoryVerification.Sources(
                comparedWith: date,
                missing: (0..<40).map { "Sources/Missing\($0)/" + longPath },
                changed: (0..<40).map { MemoryVerification.ChangedFile(path: "Sources/Changed\($0)/" + longPath, modifiedAt: date) },
                unchanged: (0..<40).map { "Sources/Kept\($0)/" + longPath },
                otherItems: (0..<40).map { "Docs\($0)/\u{202E}" },
                excluded: (0..<40).map { "Links\($0)\u{7}/" + longPath },
                uncheckedPathCount: 17
            )
        }
        let evidence = String(repeating: "e", count: 190) + "\u{1B}[0m"
        let reasons: [MemoryVerification.Reason] = [
            .oppositeValues(
                first: MemoryVerification.Line(number: 3, text: evidence),
                second: MemoryVerification.Line(number: 9, text: evidence)
            ),
            .sameTitle,
            .contradicts,
            .lexicalOverlap(0.8),
        ]
        func pairs(_ count: Int) -> [MemoryVerification.Pair] {
            (0..<count).map { MemoryVerification.Pair(first: reference(), second: reference(), reason: reasons[$0 % reasons.count]) }
        }
        let flagged = (0..<50).map { _ in
            MemoryVerification.Entry(
                reference: reference(), kind: .decision, lastModified: date, sources: sources(),
                consolidation: [], conflicts: [], omittedPairCount: 0
            )
        }
        let summary = MemoryVerification.Summary(
            entryCount: 900, decisionCount: 5, observationCount: 7, signalEntryCount: 500,
            missingSourceEntryCount: 300, changedSourceEntryCount: 250, noSignalEntryCount: 100,
            noCheckableSourceEntryCount: 250, notCheckedEntryCount: 50, flaggedEntries: flagged,
            consolidation: pairs(20), omittedConsolidationCount: 30, conflicts: pairs(20), omittedConflictCount: 7,
            limits: .default
        )
        let text = ChatMemoryVerificationText.summaryText(summary, author: "Dev\u{1B}[0m\nOps")

        #expect(text.hasPrefix("Memory verification for agent Dev\u{241B}[0m Ops: 900 active entries."))
        #expect(text.contains("Entries: 900 (5 decisions, 7 observations, 888 other;"))
        #expect(text.contains("50 not checked (the lookup time ran out)."))
        #expect(text.contains("   ... and 494 more with signals: check them one at a time with /memory verify <id>."))
        #expect(text.contains("Missing: ") && text.contains("(+38 more)"))
        #expect(text.contains("Possible conflicts (27):"))
        #expect(text.contains("  ... and 23 more."))
        #expect(text.contains("Consolidation proposal (50):"))
        #expect(text.contains("  ... and 46 more."))
        #expect(text.contains("(lexical overlap 80%)"))
        // Six entries, four pairs of each list, and the rest only counted.
        #expect(text.components(separatedBy: "\n   ID: ").count - 1 == ChatMemoryVerificationText.Bound.summaryEntries)
        #expect(text.components(separatedBy: "\n    with ").count - 1 == 2 * ChatMemoryVerificationText.Bound.summaryPairs)
        Self.expectBounded(text, characters: 8_000, lines: 110, longestLine: 330)

        let entry = MemoryVerification.Entry(
            reference: reference(), kind: .observation, lastModified: date, sources: sources(),
            consolidation: pairs(20), conflicts: pairs(20), omittedPairCount: 12
        )
        let detail = ChatMemoryVerificationText.entryText(entry, author: "Dev\u{1B}[0m\nOps")
        #expect(detail.contains("Type: observation (from its tags only)"))
        #expect(detail.contains("  Missing (40):"))
        #expect(detail.contains("    - ... and 34 more"))
        #expect(detail.contains("Cited beyond the lookup limit and not looked up: 17 more paths."))
        #expect(detail.contains("(12 more pairs not listed.)"))
        #expect(detail.components(separatedBy: "\n    Why: ").count - 1 == 2 * ChatMemoryVerificationText.Bound.detailPairs)
        Self.expectBounded(detail, characters: 10_000, lines: 120, longestLine: 330)
    }

    @Test("A lexical share that is not a number is not shown, and the sources that were not checked are not claimed")
    func oddValuesNeverCrashNorClaim() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func detail(_ reason: MemoryVerification.Reason, sources: MemoryVerification.Sources) -> String {
            let reference = MemoryVerification.Reference(id: UUID(), title: "Odd values entry")
            let entry = MemoryVerification.Entry(
                reference: reference, kind: .ordinary, lastModified: date, sources: sources,
                consolidation: [MemoryVerification.Pair(first: reference, second: reference, reason: reason)],
                conflicts: [], omittedPairCount: 0
            )
            return ChatMemoryVerificationText.entryText(entry, author: "Developer")
        }
        let notChecked = MemoryVerification.Sources(comparedWith: date, checked: false)
        for (reason, shown) in [
            (MemoryVerification.Reason.lexicalOverlap(.nan), "unknown"), (.lexicalOverlap(.infinity), "unknown"),
            (.lexicalOverlap(-3), "0%"), (.lexicalOverlap(0.456), "46%"), (.lexicalOverlap(25), "999%"),
        ] {
            #expect(detail(reason, sources: notChecked).contains("(lexical overlap \(shown))"), "\(shown)")
        }
        let text = detail(.sameTitle, sources: notChecked)
        #expect(text.contains("  Not checked: the lookup time ran out or the command was cancelled, so nothing is said about its sources."))
        #expect(!text.contains("No signal found"))
        #expect(!text.contains("Missing"))
        // An explicit link names which entry supersedes which.
        let first = MemoryVerification.Reference(id: UUID(), title: "Newer entry")
        let second = MemoryVerification.Reference(id: UUID(), title: "Older entry")
        let superseding = MemoryVerification.Entry(
            reference: first, kind: .decision, lastModified: date, sources: notChecked,
            consolidation: [
                MemoryVerification.Pair(first: first, second: second, reason: .supersedes(superseding: first.id)),
                MemoryVerification.Pair(first: first, second: second, reason: .supersedes(superseding: second.id)),
            ],
            conflicts: [], omittedPairCount: 0
        )
        let linked = ChatMemoryVerificationText.entryText(superseding, author: "Developer")
        #expect(linked.contains("an explicit link says this entry supersedes the other"))
        #expect(linked.contains("an explicit link says the other supersedes this entry"))
    }

    @Test("No report calls an entry confirmed, current or outdated by its date, whatever the dates are")
    func noReportConfirmsAnEntryByItsDate() {
        let reference = MemoryVerification.Reference(id: UUID(), title: "Dated entry about the cache layout")
        let dates = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_800_000_000), Date()]
        for date in dates {
            for status in [
                MemoryVerification.Sources(comparedWith: date, unchanged: ["Sources/A.swift"]),
                MemoryVerification.Sources(comparedWith: date),
                MemoryVerification.Sources(comparedWith: date, checked: false),
                MemoryVerification.Sources(comparedWith: date, otherItems: ["Docs"]),
                MemoryVerification.Sources(comparedWith: date, missing: ["Sources/B.swift"]),
            ] {
                let entry = MemoryVerification.Entry(
                    reference: reference, kind: .ordinary, lastModified: date, sources: status,
                    consolidation: [], conflicts: [], omittedPairCount: 0
                )
                Self.expectNoVerdict(ChatMemoryVerificationText.entryText(entry, author: "Developer"))
            }
        }
        let quiet = MemoryVerification.Summary(
            entryCount: 3, decisionCount: 0, observationCount: 0, signalEntryCount: 0, missingSourceEntryCount: 0,
            changedSourceEntryCount: 0, noSignalEntryCount: 3, noCheckableSourceEntryCount: 0, notCheckedEntryCount: 0,
            flaggedEntries: [], consolidation: [], omittedConsolidationCount: 0, conflicts: [], omittedConflictCount: 0,
            limits: .default
        )
        let text = ChatMemoryVerificationText.summaryText(quiet, author: "Developer")
        #expect(text.contains("Entries with signals: none."))
        #expect(text.contains("Possible conflicts: none found."))
        #expect(text.contains("Consolidation proposal: none."))
        #expect(text.contains("3 with no signal"))
        #expect(text.contains("no signal does not make an entry correct or current"))
        Self.expectNoVerdict(text)
    }

    // MARK: - The model's context

    @Test("The report starts no turn, reaches no backend, and leaves the memory block of the last prompt as it was")
    func theReportStaysOutOfTheModelContext() async throws {
        try await ChatFixture.run { fixture in
            let block = "<project-memory>\nnote\n</project-memory>"
            let seeded = try await Self.seed(fixture)
            let backend = VerifyRecordingBackend(history: [
                AgentRuntimeMessage(role: .user, content: "Earlier"),
                AgentRuntimeMessage(role: .assistant, content: "Done."),
                AgentRuntimeMessage(
                    role: .user,
                    content: "Go",
                    turnAddition: AgentRuntimeMessage.turnAddition(memoryBlock: block, instruction: nil)
                ),
                AgentRuntimeMessage(role: .assistant, content: "Done."),
            ])
            let controller = try fixture.makeController(backendFactory: { _, _ in backend })
            await controller.selectAgentForTesting(Self.profile(AgentProfileStore.developerAgentName))
            // The turn runs without recall, so nothing of it is left pending in the store of the graph.
            try await MemoryAutomationSettings.withEnvironment(
                [MemoryAutomationSettings.environmentAutoRecallKey: "0"]
            ) { try await Self.runTurn(controller) }
            let calls = await backend.calls
            #expect(!calls.isEmpty)

            var reports: [String] = []
            for line in [
                "/memory verify", "/memory verify \(seeded.decision.id.uuidString)", "/memory verify \(seeded.reviewerFlag.id.uuidString)",
                "/memory verify not-an-id", "/memory verify a b",
            ] {
                let outcome = await controller.handleCommandLine(line, context: [])
                // Notices only: no turn to run, no prompt, no command for the channel.
                #expect(outcome.action == .none, "\(line)")
                for notice in outcome.notices {
                    reports.append(ChatSessionNoticeText.text(for: notice))
                }
            }
            #expect(reports.count == 5)
            // The backend heard nothing of it: no session created or updated, no prompt, no snapshot read.
            #expect(await backend.calls == calls)
            for report in reports {
                #expect(!report.contains("<project-memory>"))
                #expect(MemoryTurnCoordinator.memoryBlock(inTurnAddition: report) == nil)
            }
            // The block of the last prompt is the stored one, before and after.
            #expect(await controller.handleCommandLine("/memory context", context: []).notices == [.turnMemoryBlock(block)])
        }
    }

    // MARK: - Fixtures

    /// The entries of a synthetic project and what the checkout holds.
    private struct Seeded {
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

    private static func target(_ fixture: ChatFixture) -> MemoryGraphTarget {
        .workspace(fixture.workspace.standardizedFileURL)
    }

    private static func profile(_ name: String) -> AgentProfile? {
        AgentProfileStore.defaultProfiles().first { $0.name == name }
    }

    @discardableResult
    private static func write(
        _ content: String,
        in fixture: ChatFixture,
        author: String = AgentProfileStore.developerAgentName,
        tags: [String] = []
    ) async throws -> MemoryEntry {
        try await MemoryService().writeEntry(content: content, target: target(fixture), author: author, tags: tags)
    }

    /// Two cited files, one an hour older than any entry written now and one an hour newer; seven
    /// entries of the Developer (and an archived one that is not counted) and two of the Reviewer.
    private static func seed(_ fixture: ChatFixture) async throws -> Seeded {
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
    private static func report(_ outcome: ChatCommandOutcome) throws -> String {
        guard outcome.notices.count == 1, case .memoryVerification = outcome.notices[0] else {
            throw ReportExpectationFailure(notices: outcome.notices)
        }
        return ChatSessionNoticeText.text(for: outcome.notices[0])
    }

    /// What a report must never say: that an entry is confirmed, valid, current, or out of date.
    private static func expectNoVerdict(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let lowered = text.lowercased()
        for word in ["confirm", "up to date", "up-to-date", "still valid", "is valid", "outdated", "stale", "obsolete", "expired"] {
            #expect(!lowered.contains(word), "\(word)", sourceLocation: sourceLocation)
        }
    }

    /// No control character but the line break, and none of the bidirectional or line-separator ones.
    private static func expectTerminalSafe(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let forbidden: Set<UInt32> = [0x202E, 0x2028, 0x2029, 0x7F]
        #expect(
            !text.unicodeScalars.contains { ($0.value < 0x20 && $0.value != 0x0A) || forbidden.contains($0.value) },
            sourceLocation: sourceLocation
        )
        #expect(!text.contains("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"), sourceLocation: sourceLocation)
    }

    private static func expectBounded(
        _ text: String, characters: Int, lines: Int, longestLine: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        expectTerminalSafe(text, sourceLocation: sourceLocation)
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(text.count <= characters, "\(text.count) characters", sourceLocation: sourceLocation)
        #expect(rows.count <= lines, "\(rows.count) lines", sourceLocation: sourceLocation)
        #expect((rows.map(\.count).max() ?? 0) <= longestLine, "longest line \(rows.map(\.count).max() ?? 0)", sourceLocation: sourceLocation)
    }

    private static func runTurn(_ controller: ChatSessionController) async throws {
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
    private static func fileStates(in directories: URL...) throws -> [String: FileState] {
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

extension ChatSessionController {
    fileprivate func selectAgentForTesting(_ agent: AgentProfile?) {
        selection.agent = agent
    }
}

/// Answers every prompt, reports a fixed history as the session snapshot, and records each call, so a
/// test sees whether a command reached the model's side at all.
private actor VerifyRecordingBackend: AgentRuntimeBackend {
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
