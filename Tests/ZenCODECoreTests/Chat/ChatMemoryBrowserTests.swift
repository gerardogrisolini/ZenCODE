//
//  ChatMemoryBrowserTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The memory browser of the public Chat API (`ChatMemoryBrowser`), what a host
//  app's memory sidebar reads and writes through: the pages of the entries of
//  one author (newest first, archived ones included, `hasMore`), the rule of
//  the actions a grant allows (shared with the terminal's panel), the writes,
//  and `memoryBrowser()` of a controller, which follows the selected agent,
//  the working directory, and the grant. Every case runs on a throwaway
//  support directory and workspace (`ChatFixture`), never on `~/.zencode`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatMemoryBrowserTests {
    private static let readTools: Set<String> = ["memory.read", "memory.search", "memory.get"]
    private static let writeTools: Set<String> = ["memory.write", "memory.update", "memory.archive", "memory.restore"]
    private static let allActions: ChatMemoryEntryActions = [.archive, .restore, .delete]

    // MARK: - Pages

    @Test("A page holds the author's entries newest first, archived ones included, and tells whether more follow")
    func pagesFollowTheJournal() async throws {
        try await ChatFixture.run { fixture in
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            let service = MemoryService()
            var written: [MemoryEntry] = []
            for number in 0..<5 {
                written.append(try await service.writeEntry(
                    content: "Summary: Decision \(number)\nState: Distinct body \(number)",
                    target: target,
                    author: "Developer",
                    tags: ["decision"]
                ))
            }
            try await service.setArchived(true, id: written[1].id.uuidString, target: target, author: "Developer")
            let other = try await service.writeEntry(
                content: "Summary: Reviewer finding\nState: Distinct reviewer body", target: target, author: "Reviewer"
            )

            let browser = ChatMemoryBrowser(workspace: fixture.workspace, author: "Developer", actions: [])
            // The order of the journal: the one of memory.read with the archived entries.
            let journal = try await service.readEntries(
                target: target, author: "Developer", includeArchived: true, offset: 0, limit: 100, filter: .none
            )
            #expect(journal.count == 5)
            #expect(zip(journal, journal.dropFirst()).allSatisfy { $0.createdAt >= $1.createdAt })

            let first = try await browser.page(offset: 0, limit: 2)
            #expect(first.entries.map(\.id) == journal.prefix(2).map(\.id))
            #expect(first.hasMore)
            let second = try await browser.page(offset: 2, limit: 2)
            #expect(second.entries.map(\.id) == journal.dropFirst(2).prefix(2).map(\.id))
            #expect(second.hasMore)
            let last = try await browser.page(offset: 4, limit: 2)
            #expect(last.entries.map(\.id) == [journal[4].id])
            #expect(!last.hasMore)
            let past = try await browser.page(offset: 5, limit: 2)
            #expect(past == ChatMemoryPage(entries: [], hasMore: false))

            // One page with them all: the archived entry is there, marked, and the other author's is not.
            let all = try await browser.page(offset: 0, limit: 30)
            #expect(all.entries.map(\.id) == journal.map(\.id))
            #expect(!all.hasMore)
            #expect(all.entries.filter(\.isArchived).map(\.id) == [written[1].id])
            #expect(!all.entries.contains { $0.id == other.id })
            #expect(all.entries.allSatisfy { $0.embedding == nil })

            // Edges: a negative offset reads from the start, a limit of zero reads nothing but still tells.
            #expect(try await browser.page(offset: -3, limit: 2) == first)
            #expect(try await browser.page(offset: 0, limit: 0) == ChatMemoryPage(entries: [], hasMore: true))
            #expect(try await browser.page(offset: 5, limit: 0) == ChatMemoryPage(entries: [], hasMore: false))
            #expect(try await browser.page(offset: 0, limit: .max).entries.map(\.id) == journal.map(\.id))

            // The reviewer sees its own entry only, and a session without a profile reads as the Developer.
            let reviewer = ChatMemoryBrowser(workspace: fixture.workspace, author: "Reviewer", actions: [])
            #expect(try await reviewer.page(offset: 0, limit: 30).entries.map(\.id) == [other.id])
            let fallback = ChatMemoryBrowser(workspace: fixture.workspace, author: nil, actions: [])
            #expect(fallback.authorDisplayName == MemoryAuthorScope.fallbackAuthor)
            #expect(try await fallback.page(offset: 0, limit: 30).entries.map(\.id) == journal.map(\.id))
        }
    }

    @Test("A browser on a workspace without memory reads empty and creates no graph")
    func anEmptyWorkspaceReadsEmpty() async throws {
        try await ChatFixture.run { fixture in
            let browser = ChatMemoryBrowser(workspace: fixture.workspace, author: "  Reviewer ", actions: [])
            #expect(browser.workspace == fixture.workspace.standardizedFileURL)
            #expect(browser.author == "  Reviewer ")
            #expect(browser.authorDisplayName == "Reviewer")
            let page = try await browser.page(offset: 0, limit: 30)
            #expect(page == ChatMemoryPage(entries: [], hasMore: false))
            let missing = try await browser.entry(id: UUID())
            #expect(missing == nil)
            #expect(!FileManager.default.fileExists(
                atPath: MemoryGraphLocation.graphURL(for: fixture.workspace.standardizedFileURL).path
            ))
        }
    }

    // MARK: - Actions

    @Test("The grant decides the actions: archive, restore, and delete with archive and write")
    func grantDecidesTheActions() {
        func actions(_ names: Set<String>) -> ChatMemoryEntryActions {
            ChatMemoryEntryActions(allowedToolNames: names)
        }
        #expect(actions(Self.readTools.union(Self.writeTools)) == Self.allActions)
        #expect(actions(Self.readTools).isEmpty)
        #expect(actions([]).isEmpty)
        #expect(actions(["files"]).isEmpty)
        #expect(actions(["memory.archive"]) == [.archive])
        #expect(actions(["memory.restore"]) == [.restore])
        // Delete has no tool of its own: it needs both archive and write.
        #expect(actions(["memory.archive", "memory.write"]) == [.archive, .delete])
        #expect(actions(["memory.archive", "memory.restore"]) == [.archive, .restore])
        #expect(actions(["memory.write", "memory.restore"]) == [.restore])
    }

    @Test("The terminal's panel applies the shared rule")
    func theTerminalSharesTheRule() {
        let tools = Array(Self.readTools.union(Self.writeTools).union(["files"])).sorted()
        // Every subset of the memory tools, and one unrelated tool.
        for mask in 0..<(1 << tools.count) {
            let names = Set(tools.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
            let shared = ChatMemoryEntryActions(allowedToolNames: names)
            let terminal = TerminalChat.memoryEntryActions(allowedToolNames: names)
            #expect(shared.contains(.archive) == terminal.contains(.archive), "\(names.sorted())")
            #expect(shared.contains(.restore) == terminal.contains(.restore), "\(names.sorted())")
            #expect(shared.contains(.delete) == terminal.contains(.delete), "\(names.sorted())")
        }
    }

    // MARK: - Writes

    @Test("The browser archives, restores, and deletes its author's entries by ID, and never another author's")
    func writesGoThroughTheBrowser() async throws {
        try await ChatFixture.run { fixture in
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            let service = MemoryService()
            let own = try await service.writeEntry(
                content: "Summary: Own decision\nState: Distinct own body", target: target, author: "Developer"
            )
            let foreign = try await service.writeEntry(
                content: "Summary: Foreign decision\nState: Distinct foreign body", target: target, author: "Reviewer"
            )
            let browser = ChatMemoryBrowser(workspace: fixture.workspace, author: "Developer", actions: Self.allActions)

            let shown = try #require(try await browser.entry(id: own.id))
            #expect(shown.id == own.id)
            #expect(shown.content == own.content)
            #expect(shown.fullTitle == "Own decision")
            #expect(!shown.isArchived)

            let archived = try await browser.setArchived(true, id: own.id)
            #expect(archived.id == own.id)
            #expect(archived.isArchived)
            #expect(try await browser.entry(id: own.id)?.isArchived == true)
            #expect(try await browser.page(offset: 0, limit: 30).entries.map(\.isArchived) == [true])

            let restored = try await browser.setArchived(false, id: own.id)
            #expect(!restored.isArchived)
            #expect(try await service.entry(id: own.id.uuidString, target: target, author: "Developer")?.isArchived == false)

            // Another author's entry is not found, not changed, and not deleted.
            #expect(try await browser.entry(id: foreign.id) == nil)
            await #expect(throws: MemoryServiceError.self) {
                try await browser.setArchived(true, id: foreign.id)
            }
            await #expect(throws: MemoryServiceError.self) {
                try await browser.delete(id: foreign.id)
            }
            let untouched = try await service.entry(id: foreign.id.uuidString, target: target, author: "Reviewer")
            #expect(untouched?.isArchived == false)

            try await browser.delete(id: own.id)
            #expect(try await browser.entry(id: own.id) == nil)
            #expect(try await browser.page(offset: 0, limit: 30) == ChatMemoryPage(entries: [], hasMore: false))
            // A second delete of the same entry finds nothing.
            await #expect(throws: MemoryServiceError.self) {
                try await browser.delete(id: own.id)
            }
        }
    }

    // MARK: - The controller's browser

    @Test("memoryBrowser() reads the selected agent, the working directory, and the session's grant")
    func theControllerBrowserFollowsTheSession() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let developer = try #require(Self.profile(AgentProfileStore.developerAgentName))
            let reviewer = try #require(Self.profile(AgentProfileStore.reviewerAgentName))
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            let note = try await MemoryService().writeEntry(
                content: "Summary: Reviewer note\nState: Distinct reviewer note", target: target, author: reviewer.name
            )

            await controller.selectAgentForBrowserTesting(developer)
            let developerBrowser = await controller.memoryBrowser()
            #expect(developerBrowser.workspace == fixture.workspace.standardizedFileURL)
            #expect(developerBrowser.author == developer.name)
            #expect(developerBrowser.authorDisplayName == developer.name)
            let developerGrant = await controller.selectedAllowedToolNames(discoverExternalTools: false)
            #expect(developerBrowser.actions == ChatMemoryEntryActions(allowedToolNames: developerGrant))
            #expect(developerBrowser.actions == Self.allActions)
            #expect(try await developerBrowser.page(offset: 0, limit: 30).entries.isEmpty)

            // A read-only profile reads its own entries and may change none.
            await controller.selectAgentForBrowserTesting(reviewer)
            let reviewerBrowser = await controller.memoryBrowser()
            #expect(reviewerBrowser.author == reviewer.name)
            let reviewerGrant = await controller.selectedAllowedToolNames(discoverExternalTools: false)
            #expect(reviewerBrowser.actions == ChatMemoryEntryActions(allowedToolNames: reviewerGrant))
            #expect(reviewerBrowser.actions.isEmpty)
            #expect(try await reviewerBrowser.page(offset: 0, limit: 30).entries.map(\.id) == [note.id])

            // Without an agent the session reads as the Developer.
            await controller.selectAgentForBrowserTesting(nil)
            let fallbackBrowser = await controller.memoryBrowser()
            #expect(fallbackBrowser.author == nil)
            #expect(fallbackBrowser.authorDisplayName == MemoryAuthorScope.fallbackAuthor)
            #expect(fallbackBrowser.workspace == fixture.workspace.standardizedFileURL)
        }
    }

    // MARK: - Helpers

    private static func profile(_ name: String) -> AgentProfile? {
        AgentProfileStore.defaultProfiles().first { $0.name == name }
    }
}

extension ChatSessionController {
    /// Selects `agent` with the tools and skills its profile declares, as `/agents` does; `nil` selects none.
    fileprivate func selectAgentForBrowserTesting(_ agent: AgentProfile?) async {
        selection.agent = agent
        if let agent {
            await applyAgentProfile(agent)
        }
    }
}
