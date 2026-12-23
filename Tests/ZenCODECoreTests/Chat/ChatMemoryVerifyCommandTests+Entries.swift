//
//  ChatMemoryVerifyCommandTests+Entries.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 20/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ChatMemoryVerifyCommandTests {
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
        #expect(text.contains("   ... and 494 more with signals: /memory verify page 2 lists the next ones (84 pages of 6)."))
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
}
