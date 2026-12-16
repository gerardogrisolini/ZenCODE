//
//  ChatSessionController+MemoryCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension ChatSessionController {
    /// The most entries the text index of `/memory` lists.
    nonisolated static let memoryIndexEntryLimit = 50

    /// `/memory` and `/memory context`: the shared, read-only memory command.
    ///
    /// - `/memory` answers with ``ChatSessionNotice/memoryIndex(_:)``, the
    ///   index of the project memory of the selected agent as text, archived
    ///   entries included and marked, as the terminal's panel lists them
    ///   (``memoryIndexCommand()``); a channel with an interactive browser
    ///   opens it first and falls back to this where it has none.
    /// - `/memory context` answers with the memory block the last prompt was
    ///   sent with (``sessionMemoryCommand()``).
    ///
    /// Nothing is written: no entry, no graph file, no recall maintenance. Any
    /// other argument answers ``ChatSessionNotice/memoryUsage``, so a channel
    /// that opens a browser for the bare command never opens it for a wrong
    /// line; a line that does not name `/memory` names no command.
    package func runMemoryCommand(line: String) async -> ChatCommandOutcome {
        let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ChatCommandRegistry.commandToken(from: command) == "/memory" else {
            return ChatCommandOutcome(notices: [.unknownCommand(line: command)])
        }
        let arguments = ChatCommandRegistry.arguments(from: command, commandPrefix: "/memory")
            .split(whereSeparator: \.isWhitespace)
            .map { $0.lowercased() }
        switch arguments {
        case []:
            return await memoryIndexCommand()
        case ["context"]:
            return await sessionMemoryCommand()
        default:
            return ChatCommandOutcome(notices: [.memoryUsage])
        }
    }

    /// `/memory`: the newest entries of the selected agent in its memory graph
    /// (``MemoryGraphTarget/forSession(agent:workingDirectory:)``: the
    /// Assistant's global graph, otherwise the workspace graph of the working
    /// directory), archived ones included and marked, as an
    /// index of titles, IDs, tags, and dates (``ChatMemoryIndex``): the entries
    /// the terminal's panel lists. It reads through
    /// ``MemoryService`` as the agent's own `memory.read` does, so the author
    /// is the name of the selected agent (without one, the author of a session
    /// without a profile) and another agent's entries are not listed. A read
    /// that fails is ``ChatSessionNotice/operationFailed(description:)``.
    func memoryIndexCommand() async -> ChatCommandOutcome {
        let target = MemoryGraphTarget.forSession(agent: selection.agent, workingDirectory: workingDirectory)
        let agentName = selection.agent?.name
        do {
            // One entry more than the page tells whether the journal goes on.
            let page = try await MemoryService().readEntries(
                target: target,
                author: agentName,
                includeArchived: true,
                offset: 0,
                limit: Self.memoryIndexEntryLimit + 1,
                filter: .none
            )
            let index = ChatMemoryIndex(
                author: MemoryAuthorScope(profileName: agentName, graphTarget: target).author,
                entries: page.prefix(Self.memoryIndexEntryLimit).map { ChatMemoryIndex.Entry($0) },
                hasMore: page.count > Self.memoryIndexEntryLimit
            )
            return ChatCommandOutcome(notices: [.memoryIndex(index)])
        } catch {
            return ChatCommandOutcome(notices: [.operationFailed(description: error.localizedDescription)])
        }
    }

    /// `/memory context`, and its unadvertised alias `/sessions memory`: the
    /// project-memory block the last prompt of the session was sent with,
    /// taken as it was stored with the prompt
    /// (``AgentRuntimeMessage/turnAddition``); nothing is recalled again. A
    /// session with no prompt yet, a last prompt sent without a block, or no
    /// snapshot of the session is ``ChatSessionNotice/noTurnMemoryBlock``.
    func sessionMemoryCommand() async -> ChatCommandOutcome {
        let snapshot = await runtime.snapshotSession(id: sessionID)
        let lastPrompt = snapshot?.history.last { $0.role == .user }
        guard let block = MemoryTurnCoordinator.memoryBlock(
            inTurnAddition: lastPrompt?.turnAddition
        ) else {
            return ChatCommandOutcome(notices: [.noTurnMemoryBlock])
        }
        return ChatCommandOutcome(notices: [.turnMemoryBlock(block)])
    }
}
