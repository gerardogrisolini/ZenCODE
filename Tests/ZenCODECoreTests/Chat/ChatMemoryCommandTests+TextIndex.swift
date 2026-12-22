//
//  ChatMemoryCommandTests+TextIndex.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ChatMemoryCommandTests {
    // MARK: - The text index

    @Test("/memory lists the entries of the selected agent by title, archived ones marked, never their content, and writes nothing")
    func theIndexListsTheSelectedAgentsEntriesReadOnly() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            let service = MemoryService()
            let developer = try #require(Self.profile(AgentProfileStore.developerAgentName))
            let reviewer = try #require(Self.profile(AgentProfileStore.reviewerAgentName))

            let first = try await service.writeEntry(
                content: """
                Timestamp: 2026-12-12 10:00 Europe/Rome
                Summary: Cache layout decision
                State: BODY-ONLY-STATE-MARKER
                Next: None currently
                """,
                target: target,
                author: developer.name,
                tags: ["cache", "layout"]
            )
            let second = try await service.writeEntry(
                content: "Summary: Second decision\nState: BODY-ONLY-SECOND-MARKER",
                target: target,
                author: developer.name
            )
            let archived = try await service.writeEntry(
                content: "Summary: Archived note\nState: BODY-ONLY-ARCHIVED-MARKER",
                target: target,
                author: developer.name
            )
            try await service.setArchived(true, id: archived.id.uuidString, target: target, author: developer.name)
            let other = try await service.writeEntry(
                content: "Summary: Reviewer finding\nState: BODY-ONLY-REVIEWER-MARKER",
                target: target,
                author: reviewer.name
            )

            await controller.selectAgentForTesting(developer)
            let before = try Self.fileStates(in: fixture.support)
            let notice = try await Self.indexNotice(controller)
            let text = ChatSessionNoticeText.text(for: .memoryIndex(notice))

            // The agent's own entries, archived ones included, in the order memory.read gives them.
            let expected = try await service.readEntries(
                target: target, author: developer.name, includeArchived: true, offset: 0, limit: 10, filter: .none
            )
            #expect(notice.author == developer.name)
            #expect(notice.hasMore == false)
            #expect(notice.entries.map(\.id) == expected.map(\.id))
            #expect(Set(notice.entries.map(\.id)) == [first.id, second.id, archived.id])
            #expect(notice.entries.filter(\.isArchived).map(\.id) == [archived.id])
            #expect(text.hasPrefix("Project memory index for agent \(developer.name): 3 entries.\n"))
            #expect(text.contains("[fact] Cache layout decision"))
            #expect(text.contains("   ID: \(first.id.uuidString)"))
            #expect(text.contains("   Tags: cache, layout"))
            #expect(text.contains("   Timestamp: 2026-12-12 10:00 Europe/Rome"))
            #expect(text.contains("[fact] Second decision"))
            // The archived entry is listed with the indicator of the panel; the active ones carry none.
            #expect(text.contains("[fact] [\(MemoryEntry.archivedLabel)] Archived note"))
            #expect(text.contains("   ID: \(archived.id.uuidString)"))
            #expect(text.components(separatedBy: "[\(MemoryEntry.archivedLabel)]").count == 2)
            #expect(text.contains("/memory context"))
            #expect(text.hasSuffix("\n"))
            // No content past the title, and no other agent's entry.
            for marker in ["BODY-ONLY", "Next: None", "Reviewer finding", other.id.uuidString] {
                #expect(!text.contains(marker), "\(marker)")
            }

            // The reviewer sees its own entry only.
            await controller.selectAgentForTesting(reviewer)
            let reviewerNotice = try await Self.indexNotice(controller)
            #expect(reviewerNotice.author == reviewer.name)
            #expect(reviewerNotice.entries.map(\.id) == [other.id])

            // Without an agent the session reads as the Developer.
            await controller.selectAgentForTesting(nil)
            let fallbackNotice = try await Self.indexNotice(controller)
            #expect(fallbackNotice.author == MemoryAuthorScope.fallbackAuthor)
            #expect(Set(fallbackNotice.entries.map(\.id)) == [first.id, second.id, archived.id])

            // Not one file of the support directory was touched.
            #expect(try Self.fileStates(in: fixture.support) == before)
        }
    }

    @Test("/memory on a project without memory says so and creates no graph")
    func theIndexOfAnEmptyProjectCreatesNothing() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let developer = try #require(Self.profile(AgentProfileStore.developerAgentName))
            await controller.selectAgentForTesting(developer)
            let before = try Self.fileStates(in: fixture.support)

            let notice = try await Self.indexNotice(controller)
            #expect(notice.entries.isEmpty)
            #expect(ChatSessionNoticeText.text(for: .memoryIndex(notice)) == "No project memory entries for agent \(developer.name).\n")

            #expect(try Self.fileStates(in: fixture.support) == before)
            #expect(!FileManager.default.fileExists(
                atPath: MemoryGraphLocation.graphURL(for: fixture.workspace.standardizedFileURL).path
            ))
        }
    }

    @Test("The index stops at its limit and says that more entries exist")
    func theIndexIsBounded() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            let service = MemoryService()
            let limit = ChatSessionController.memoryIndexEntryLimit
            for number in 0...limit + 1 {
                try await service.writeEntry(
                    content: "Summary: Decision number \(number)\nState: Distinct body \(number)",
                    target: target,
                    author: "Developer"
                )
            }
            await controller.selectAgentForTesting(nil)

            let notice = try await Self.indexNotice(controller)
            #expect(notice.entries.count == limit)
            #expect(notice.hasMore)
            let text = ChatSessionNoticeText.text(for: .memoryIndex(notice))
            #expect(text.hasPrefix("Project memory index for agent Developer: the newest \(limit) entries.\n"))
            #expect(text.contains("More entries exist than the \(limit) shown."))
        }
    }

    @Test("The panel and the text index list the same entries of the same agent, archived ones included")
    func thePanelAndTheIndexListTheSameEntries() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            let service = MemoryService()
            let developer = try #require(Self.profile(AgentProfileStore.developerAgentName))
            let reviewer = try #require(Self.profile(AgentProfileStore.reviewerAgentName))

            let active = try await service.writeEntry(
                content: "Summary: Active decision\nState: Distinct active body", target: target, author: developer.name
            )
            let old = try await service.writeEntry(
                content: "Summary: Old decision\nState: Distinct old body", target: target, author: developer.name
            )
            try await service.setArchived(true, id: old.id.uuidString, target: target, author: developer.name)
            let review = try await service.writeEntry(
                content: "Summary: Review note\nState: Distinct review body", target: target, author: reviewer.name
            )

            for (agent, owned) in [(developer, [active.id, old.id]), (reviewer, [review.id]), (nil, [active.id, old.id])] {
                await controller.selectAgentForTesting(agent)
                let index = try await Self.indexNotice(controller)
                let panel = try await TerminalMemoryPanelController.memoryRead(
                    workspace: fixture.workspace, author: agent?.name
                )()
                #expect(index.entries.map(\.id) == panel.map(\.id), "\(agent?.name ?? "no agent")")
                #expect(index.entries.map(\.isArchived) == panel.map(\.isArchived), "\(agent?.name ?? "no agent")")
                #expect(Set(index.entries.map(\.id)) == Set(owned), "\(agent?.name ?? "no agent")")
            }
        }
    }

    @Test("A graph that cannot be read is a failure notice, not an empty index")
    func anUnreadableGraphFails() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let graphURL = MemoryGraphLocation.graphURL(for: fixture.workspace.standardizedFileURL)
            try FileManager.default.createDirectory(
                at: graphURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("{ not a memory graph".utf8).write(to: graphURL)
            let before = try Self.fileStates(in: fixture.support)

            let outcome = await controller.runMemoryCommand(line: "/memory")

            guard case let .operationFailed(description)? = outcome.notices.first, outcome.notices.count == 1 else {
                Issue.record("An unreadable graph did not fail: \(outcome.notices)")
                return
            }
            #expect(!description.isEmpty)
            #expect(try Self.fileStates(in: fixture.support) == before)
        }
    }

    @Test("An index entry carries the title and the metadata, never the content or the vector, and one terminal-safe line each")
    func theIndexEntryIsSafe() {
        let entry = MemoryEntry(
            content: "Timestamp: 2026-12-12 10:00 Europe/Rome\nSummary: Visible title\nState: BODY-ONLY-STATE",
            tags: ["alpha", "bad\u{1B}[31m\ntag"],
            embedding: [0.123456, 0.654321],
            embeddingModel: "test-embedder"
        )
        let indexed = ChatMemoryIndex.Entry(entry)
        #expect(indexed.title == "Visible title")
        #expect(!indexed.isArchived)
        #expect(ChatMemoryIndex.Entry(MemoryEntry(content: "Summary: Old note", isArchived: true)).isArchived)
        #expect(!ChatMemoryIndex.Entry(id: UUID(), title: "T", category: .fact).isArchived)
        #expect(indexed.timestamp == "2026-12-12 10:00 Europe/Rome")
        // The escape becomes its visible control picture (U+241B), and the line break a space.
        #expect(indexed.tags == ["alpha", "bad\u{241B}[31m tag"])

        let text = ChatSessionNoticeText.text(for: .memoryIndex(ChatMemoryIndex(author: "Developer", entries: [indexed])))
        for forbidden in ["BODY-ONLY", "0.123456", "0.654321", "test-embedder"] {
            #expect(!text.contains(forbidden), "\(forbidden)")
        }

        // The initializer applies the same rules to a value built from raw text.
        let hostile = ChatMemoryIndex.Entry(
            id: UUID(),
            title: "Hello\u{1B}]0;owned\u{7}\u{202E}evil\r\nsecond   line",
            category: .fact,
            tags: ["  ", "ok", String(repeating: "x", count: 200)],
            timestamp: "2026\u{0}\n12",
            updated: "\n"
        )
        #expect(hostile.title == "Hello\u{241B}]0;owned\u{2407}<U+202E>evil\u{240D} second line")
        #expect(hostile.tags.count == 2)
        #expect(hostile.tags[1].count == 80 && hostile.tags[1].hasSuffix("..."))
        #expect(hostile.timestamp == "2026\u{2400} 12")
        #expect(hostile.updated == nil)
        let hostileText = ChatSessionNoticeText.text(
            for: .memoryIndex(ChatMemoryIndex(author: "Dev\u{1B}[0m\nOps", entries: [hostile]))
        )
        #expect(!hostileText.unicodeScalars.contains { [0x1B, 0x07, 0x0D, 0x202E].contains($0.value) })
        #expect(hostileText.hasPrefix("Project memory index for agent Dev\u{241B}[0m Ops: 1 entry.\n"))
        #expect(ChatSessionNotice.memoryIndex(ChatMemoryIndex(author: "A", entries: [])).channel == .system)
    }
}
