//
//  ChatMemoryCommandTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  `/memory` and `/memory context`: registration, routing, the read-only text
//  index (archived entries included and marked, as the terminal's panel lists
//  them), the usage line of a wrong argument, the exact block of the last
//  prompt, the unadvertised `/sessions memory` alias, and the terminal's
//  integration that needs no terminal (its registry entry, the line that opens
//  the panel, the panel's mode and the notice of a read that opens nothing).
//  Every case runs on a throwaway support directory and workspace
//  (`ChatFixture`), never on `~/.zencode`.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatMemoryCommandTests {
    private static let block = "<project-memory>\nnote\n</project-memory>"

    // MARK: - Registration

    @Test("/memory is a shared command after /sessions, and /sessions no longer advertises memory")
    func theRegistryOffersMemoryAndHidesTheAlias() throws {
        let commands = ChatCommandRegistry.sharedDescriptors.map(\.command)
        let sessionsIndex = try #require(commands.firstIndex(of: "/sessions"))
        #expect(commands[sessionsIndex + 1] == "/memory")

        let descriptor = try #require(ChatCommandRegistry.sharedDescriptors.first { $0.command == "/memory" })
        #expect(descriptor.scope == .shared)
        #expect(descriptor.availability.isEmpty)
        #expect(!descriptor.requiresArgument)
        #expect(!descriptor.availableDuringGeneration)
        #expect(descriptor.help.contains("/memory context"))

        let sessions = try #require(ChatCommandRegistry.sharedDescriptors.first { $0.command == "/sessions" })
        #expect(!sessions.help.contains("memory"))
        #expect(!ChatSessionNoticeText.text(for: .sessionSelectionUsage).contains("memory"))

        let registry = ChatCommandRegistry(shared: ChatCommandRegistry.sharedDescriptors)
        #expect(registry.descriptor(forLine: "/memory context")?.command == "/memory")
        #expect(registry.descriptor(forLine: "/sessions memory")?.command == "/sessions")
        #expect(registry.descriptor(forLine: "/session memory")?.command == "/sessions")
    }

    @Test("The terminal registry shows /memory to every agent as its own command, and its completion offers only context")
    func theTerminalCompletesMemory() throws {
        let registry = TerminalChat.commandRegistry
        let visible = registry.visibleDescriptors(in: []).map(\.command)
        #expect(visible.contains("/memory"))
        // The terminal runs the bare command itself (the panel), so the line reaches it as a channel command.
        let descriptor = try #require(registry.descriptor(forLine: "/memory context"))
        #expect(descriptor.command == "/memory")
        #expect(descriptor.scope == .channel)
        #expect(descriptor.availability.isEmpty)
        #expect(!descriptor.requiresArgument)
        // Like /artifacts it runs while a prompt is generating, whatever follows the command.
        #expect(descriptor.availableDuringGeneration)
        #expect(descriptor.generationActions == nil)
        #expect(descriptor.help.contains("/memory context"))
        // It sits where the shared registry puts it, after /sessions.
        let commands = registry.visibleDescriptors(in: []).map(\.command)
        let sessionsIndex = try #require(commands.firstIndex(of: "/sessions"))
        #expect(commands[sessionsIndex + 1] == "/memory")
        // Every /memory line runs while a prompt is generating, as /artifacts does: the bare command opens
        // the panel, /memory context writes the block of the last prompt, and a wrong argument answers
        // with the usage. Only another command token (/memoryx) is not /memory.
        for line in [
            "/memory", "/memory ", "  /memory", "\t/memory\n", "/memory context", "  /memory   context",
            "/memory CONTEXT", "/memory foo", "/memory x",
        ] {
            #expect(TerminalChat.isAvailableDuringGeneration(for: line), "\(line.debugDescription)")
        }
        #expect(!TerminalChat.isAvailableDuringGeneration(for: "/memoryx"))
        #expect(TerminalChat.isAvailableDuringGeneration(for: "/artifacts"))
        #expect(TerminalChat.shouldSuspendPanelInput(for: "/memory"))

        let memory = ChannelCommandCompletion.argumentSuggestions(for: "/memory", includingTerminalOnly: true)
        #expect(memory.map(\.command) == ["context", "verify"])
        #expect(memory.allSatisfy { !$0.requiresArgument && !$0.isGuide })
        // The alias is not advertised, and `tree`, `branches`, `checkpoint` stay the terminal's.
        let sessions = ChannelCommandCompletion.argumentSuggestions(for: "/sessions", includingTerminalOnly: true)
            .map(\.command)
        #expect(!sessions.contains("memory"))
        #expect(sessions.contains("restore"))

        let suggestions = visible.map { TerminalCommandSuggestion(command: $0, summary: "") }
        func completions(_ draft: String) -> [String] {
            TerminalPromptCompletion
                .matches(buffer: Array(draft), cursorIndex: draft.count, commands: suggestions)
                .map(\.command)
        }
        #expect(completions("/mem") == ["/memory"])
        #expect(completions("/memory c") == ["context"])
        #expect(completions("/memory ") == ["context", "verify"])
        #expect(completions("/sessions mem") == [])
    }

    @Test("Only the exact /memory token and no argument opens the panel, whatever the whitespace")
    func onlyTheBareCommandOpensThePanel() {
        for line in ["/memory", "/memory ", "  /memory  ", "/memory\t", "/memory\n", "\t/memory \n "] {
            #expect(TerminalChat.memoryCommandOpensPanel(line), "\(line.debugDescription)")
        }
        for line in [
            "/memory context", "/memory   context", "/memory\tcontext", "/memory\ncontext", "/memory CONTEXT",
            "/memory context now", "/memory x", "/memory --all", "/memoryx", "/memory-context", "/memor",
            "/memory verify", "/memory VERIFY", "/memory verify 3F2504E0-4F89-11D3-9A0C-0305E82C3301",
            "/sessions memory", "memory", "", "  ",
        ] {
            #expect(!TerminalChat.memoryCommandOpensPanel(line), "\(line.debugDescription)")
        }
    }

    @Test("The memory panel is a panel kind of its own with the keys of the other panels")
    func theMemoryPanelKindMapsToItsModes() {
        let kind = TerminalDetailPanel.Kind.memory
        #expect(kind.panelModeOverride(for: .closed) == nil)
        #expect(kind.panelModeOverride(for: .list) == TerminalMemoryPanelController.listPanelOverride)
        #expect(kind.panelModeOverride(for: .detail) == TerminalMemoryPanelController.detailPanelOverride)
        #expect(
            kind.panelModeOverride(for: .detail, detailReturnsToList: true)
                == TerminalMemoryPanelController.listDetailPanelOverride
        )
        // The keys are the ones of /artifacts and /tools logs; only the mode text names the panel.
        for other in [TerminalDetailPanel.Kind.artifacts, .toolLogs] {
            for mode in [TerminalInteractiveLineReader.SubAgentDetailMode.list, .detail] {
                #expect(
                    kind.panelModeOverride(for: mode)?.helpText == other.panelModeOverride(for: mode)?.helpText
                )
            }
        }
        #expect(kind.consentClosedMessage == "Memory panel closed: a tool asks for consent.\n")
    }

    @Test("A read that opens nothing says why as the text index does")
    func aReadThatOpensNothingIsTold() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-memory-panel-\(UUID().uuidString)", isDirectory: true)
        func notice(_ failure: TerminalMemoryPanelController.LoadFailure, author: String?) -> ChatSessionNotice {
            TerminalChat.memoryLoadFailureNotice(failure, author: author, workspace: workspace)
        }

        // No entry: the empty index of the author the read ran as, the Developer without a profile.
        let empty = notice(.noEntries, author: "  Reviewer ")
        #expect(empty == .memoryIndex(ChatMemoryIndex(author: "Reviewer", entries: [])))
        #expect(ChatSessionNoticeText.text(for: empty) == "No project memory entries for agent Reviewer.\n")
        #expect(empty.channel == .system)
        for author in [nil, "", "  "] as [String?] {
            #expect(
                ChatSessionNoticeText.text(for: notice(.noEntries, author: author))
                    == "No project memory entries for agent \(MemoryAuthorScope.fallbackAuthor).\n"
            )
        }

        // A read that threw: its description, as a failure line.
        let failed = notice(.unreadable("graph is corrupt"), author: "Developer")
        #expect(failed == .operationFailed(description: "graph is corrupt"))
        #expect(ChatSessionNoticeText.text(for: failed) == "ZenCODE: graph is corrupt\n")
        #expect(failed.channel == .failure)
    }

    @Test("/sessions context is a name to save the session as, and memory stays the one keyword")
    func sessionsDoesNotReserveContext() {
        #expect(ChatSessionController.savedSessionCommandAction(rawArguments: "context") == .saveNamed("context"))
        #expect(ChatSessionController.savedSessionCommandAction(rawArguments: "memory") == .memory)
        #expect(ChatSessionController.savedSessionCommandAction(rawArguments: "MEMORY") == .memory)
    }

    // MARK: - Routing

    @Test("The dispatcher routes /memory, /memory context, and the alias, and refuses anything else")
    func theDispatcherRoutesMemory() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()

            let index = await controller.handleCommandLine("/memory", context: [])
            #expect(index.action == .none)
            guard case .memoryIndex? = index.notices.first, index.notices.count == 1 else {
                Issue.record("/memory did not answer with the index: \(index.notices)")
                return
            }

            // No prompt yet: nothing was sent with a block.
            #expect(await controller.handleCommandLine("/memory context", context: []).notices == [.noTurnMemoryBlock])
            #expect(await controller.handleCommandLine("  /memory   CONTEXT ", context: []).notices == [.noTurnMemoryBlock])
            #expect(await controller.handleCommandLine("/sessions memory", context: []).notices == [.noTurnMemoryBlock])

            // A wrong argument is the usage line, never an index and never an unknown command.
            for line in ["/memory context now", "/memory list", "/memory --all", "/memory index context", "/memory\tx"] {
                let outcome = await controller.handleCommandLine(line, context: [])
                #expect(outcome.notices == [.memoryUsage], "\(line)")
                #expect(outcome.action == .none)
            }
            let usage = ChatSessionNoticeText.text(for: .memoryUsage)
            #expect(usage.hasPrefix("ZenCODE: usage: /memory [context|verify [id]]. "))
            #expect(usage.hasSuffix("\n"))
            #expect(ChatSessionNotice.memoryUsage.channel == .failure)

            // The fallback a channel calls directly takes the same lines, and only for /memory.
            #expect(await controller.runMemoryCommand(line: " /memory context ").notices == [.noTurnMemoryBlock])
            #expect(await controller.runMemoryCommand(line: "/memory\t context\n").notices == [.noTurnMemoryBlock])
            #expect(await controller.runMemoryCommand(line: "/memory nope").notices == [.memoryUsage])
            for line in ["/memoryx", "/sessions memory", "memory", ""] {
                #expect(
                    await controller.runMemoryCommand(line: line).notices == [.unknownCommand(line: line)],
                    "\(line)"
                )
            }
        }
    }

    @Test("/help lists /memory and no /sessions memory")
    func theHelpListsMemory() async throws {
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController()
            let outcome = await controller.handleCommandLine("/help", context: [])
            let notice = try #require(outcome.notices.first)
            let text = ChatSessionNoticeText.text(for: notice)
            #expect(text.contains("/memory                      Browse the project memory"))
            #expect(text.contains("/memory context"))
            #expect(!text.contains("/sessions memory"))
        }
    }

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

    // MARK: - /memory context

    @Test("/memory context shows the block the last prompt was sent with, exactly, and recalls nothing again")
    func theContextIsTheStoredBlock() async throws {
        try await ChatFixture.run { fixture in
            let target = MemoryGraphTarget.workspace(fixture.workspace.standardizedFileURL)
            // An entry the prompt "Go" could recall: it must not appear, since the block is the stored one.
            try await MemoryService().writeEntry(
                content: "Summary: Go recall candidate\nState: RECALL-ONLY-MARKER",
                target: target,
                author: "Developer"
            )
            let backend = ScriptedHistoryBackend(history: [
                AgentRuntimeMessage(role: .user, content: "Earlier"),
                AgentRuntimeMessage(role: .assistant, content: "Done."),
                AgentRuntimeMessage(
                    role: .user,
                    content: "Go",
                    turnAddition: AgentRuntimeMessage.turnAddition(memoryBlock: Self.block, instruction: "Follow the plan.")
                ),
                AgentRuntimeMessage(role: .assistant, content: "Done."),
            ])
            let controller = try fixture.makeController(backendFactory: { _, _ in backend })
            // The history is scripted, so the turn needs no recall of its own. A recall would leave its maintenance
            // pending in the process-wide store registry, and any session a test beside this one closes flushes every
            // open store, writing it into this graph after `before` is taken. The commands below run with recall on,
            // so one that recalled again would show the candidate.
            try await MemoryAutomationSettings.withEnvironment(
                [MemoryAutomationSettings.environmentAutoRecallKey: "0"]
            ) { try await Self.runTurn(controller) }
            let before = try Self.fileStates(in: fixture.support)

            let expected = ChatCommandOutcome(notices: [.turnMemoryBlock(Self.block)])
            #expect(await controller.handleCommandLine("/memory context", context: []) == expected)
            #expect(await controller.handleCommandLine("/sessions memory", context: []) == expected)
            #expect(await controller.runMemoryCommand(line: "/memory context") == expected)

            // The text is the block as sent, then its size and the estimated tokens (four characters each).
            let text = ChatSessionNoticeText.text(for: .turnMemoryBlock(Self.block))
            #expect(text == Self.block + "\nMemory block: 39 characters, ~9 tokens (estimated).\n")
            #expect(!text.contains("RECALL-ONLY-MARKER"))
            #expect(try Self.fileStates(in: fixture.support) == before)
        }
    }

    @Test("/memory context answers that no block was sent when the last prompt had none")
    func theContextWithoutABlock() async throws {
        try await ChatFixture.run { fixture in
            let backend = ScriptedHistoryBackend(history: [
                AgentRuntimeMessage(
                    role: .user,
                    content: "Earlier",
                    turnAddition: AgentRuntimeMessage.turnAddition(memoryBlock: Self.block, instruction: nil)
                ),
                AgentRuntimeMessage(role: .assistant, content: "Done."),
                // The last prompt: an instruction only, and a mention of the tag that is not a block.
                AgentRuntimeMessage(role: .user, content: "Go", turnAddition: "Follow the plan. <project-memory> is not a block."),
            ])
            let controller = try fixture.makeController(backendFactory: { _, _ in backend })
            try await Self.runTurn(controller)

            let outcome = await controller.handleCommandLine("/memory context", context: [])
            #expect(outcome.notices == [.noTurnMemoryBlock])
            #expect(ChatSessionNoticeText.text(for: .noTurnMemoryBlock) == "No memory block was provided with the last prompt.\n")
            #expect(await controller.handleCommandLine("/sessions memory", context: []) == outcome)
        }
    }

    // MARK: - Helpers

    private static func profile(_ name: String) -> AgentProfile? {
        AgentProfileStore.defaultProfiles().first { $0.name == name }
    }

    /// The index `/memory` answers with.
    private static func indexNotice(_ controller: ChatSessionController) async throws -> ChatMemoryIndex {
        let outcome = await controller.runMemoryCommand(line: "/memory")
        guard outcome.notices.count == 1, case let .memoryIndex(index) = outcome.notices[0] else {
            throw IndexExpectationFailure(notices: outcome.notices)
        }
        return index
    }

    private struct IndexExpectationFailure: Error, CustomStringConvertible {
        let notices: [ChatSessionNotice]
        var description: String { "/memory did not answer with the index: \(notices)" }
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

    /// Every file and folder under `directory` with its bytes and modification date, by relative path:
    /// what a read-only command leaves as it found it.
    private static func fileStates(in directory: URL) throws -> [String: FileState] {
        let root = directory.resolvingSymlinksInPath()
        var states: [String: FileState] = [:]
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            return states
        }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count))
            states[relative] = FileState(
                data: values.isRegularFile == true ? try Data(contentsOf: url) : Data(),
                modified: values.contentModificationDate
            )
        }
        return states
    }
}

extension ChatSessionController {
    fileprivate func selectAgentForTesting(_ agent: AgentProfile?) {
        selection.agent = agent
    }
}

/// Answers every prompt and reports a fixed history as the session snapshot, so the last prompt of the
/// session carries the turn addition a test chose, without any recall.
private actor ScriptedHistoryBackend: AgentRuntimeBackend {
    private let history: [AgentRuntimeMessage]
    private var workingDirectory = ""

    init(history: [AgentRuntimeMessage]) {
        self.history = history
    }

    func createSession(
        id _: String, cwd: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) { workingDirectory = cwd }
    func createSessionIfNeeded(
        id _: String, cwd: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) { workingDirectory = cwd }
    func updateSessionOptions(
        id _: String, systemPrompt _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {}
    func closeSession(id _: String) {}
    func shutdown() async {}
    func preloadModel(onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void) async throws -> String { "test-model" }
    func activeToolDescriptors() async -> [DirectToolDescriptor] { [] }

    func sendPrompt(
        sessionID _: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }

    func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? {
        AgentRuntimeSessionSnapshot(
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
