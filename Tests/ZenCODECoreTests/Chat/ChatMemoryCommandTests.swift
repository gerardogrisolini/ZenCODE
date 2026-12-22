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

    static func profile(_ name: String) -> AgentProfile? {
        AgentProfileStore.defaultProfiles().first { $0.name == name }
    }

    /// The index `/memory` answers with.
    static func indexNotice(_ controller: ChatSessionController) async throws -> ChatMemoryIndex {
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

    /// Every file and folder under `directory` with its bytes and modification date, by relative path:
    /// what a read-only command leaves as it found it.
    static func fileStates(in directory: URL) throws -> [String: FileState] {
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
    func selectAgentForTesting(_ agent: AgentProfile?) {
        selection.agent = agent
    }
}

/// Answers every prompt and reports a fixed history as the session snapshot, so the last prompt of the
/// session carries the turn addition a test chose, without any recall.
private actor ScriptedHistoryBackend: InertAgentBackend {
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
