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

    /// `/memory`, `/memory context`, and `/memory verify [id|page <n>]`: the
    /// shared, read-only memory command.
    ///
    /// - `/memory` answers with ``ChatSessionNotice/memoryIndex(_:)``, the
    ///   index of the project memory of the selected agent as text, archived
    ///   entries included and marked, as the terminal's panel lists them
    ///   (``memoryIndexCommand()``); a channel with an interactive browser
    ///   opens it first and falls back to this where it has none.
    /// - `/memory context` answers with the memory block the last prompt was
    ///   sent with (``sessionMemoryCommand()``).
    /// - `/memory verify` and `/memory verify <id>` answer with the check of the
    ///   agent's active entries, or of one of them, against the checkout and
    ///   each other (``memoryVerifyCommand(id:page:)``).
    /// - `/memory verify page <n>` (`n` from 1) answers with that page of the
    ///   entries with signals, which the summary only begins.
    ///
    /// Nothing is written: no entry, no graph file, no recall maintenance. Any
    /// other argument answers ``ChatSessionNotice/memoryUsage``, so a channel
    /// that opens a browser for the bare command never opens it for a wrong
    /// line; a line that does not name `/memory` names no command. The
    /// keywords are read in any case; an ID is passed on as it was typed.
    package func runMemoryCommand(line: String) async -> ChatCommandOutcome {
        let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ChatCommandRegistry.commandToken(from: command) == "/memory" else {
            return ChatCommandOutcome(notices: [.unknownCommand(line: command)])
        }
        let arguments = ChatCommandRegistry.arguments(from: command, commandPrefix: "/memory")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard let keyword = arguments.first?.lowercased() else {
            return await memoryIndexCommand()
        }
        switch (keyword, arguments.count) {
        case ("context", 1):
            return await sessionMemoryCommand()
        case ("verify", 1):
            return await memoryVerifyCommand(id: nil)
        case ("verify", 2) where arguments[1].lowercased() != "page":
            return await memoryVerifyCommand(id: arguments[1])
        case ("verify", 3) where arguments[1].lowercased() == "page":
            guard let page = Int(arguments[2]), page > 0 else {
                return ChatCommandOutcome(notices: [.memoryUsage])
            }
            return await memoryVerifyCommand(id: nil, page: page)
        default:
            return ChatCommandOutcome(notices: [.memoryUsage])
        }
    }

    /// The graph `/memory` reads for the selected agent and the author it
    /// reads as, which every form of the command shares
    /// (``MemoryGraphTarget/forSession(agent:workingDirectory:)``): the
    /// Assistant's global graph, otherwise the workspace graph of the working
    /// directory, and the name of the selected agent (without one, the author
    /// of a session without a profile). `author` is that name as the memory
    /// records it, for the texts.
    private func memoryCommandScope() -> (target: MemoryGraphTarget, agentName: String?, author: String) {
        let target = MemoryGraphTarget.forSession(agent: selection.agent, workingDirectory: workingDirectory)
        let agentName = selection.agent?.name
        return (target, agentName, MemoryAuthorScope(profileName: agentName, graphTarget: target).author)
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
        let scope = memoryCommandScope()
        do {
            // One entry more than the page tells whether the journal goes on.
            let page = try await MemoryService().readEntries(
                target: scope.target,
                author: scope.agentName,
                includeArchived: true,
                offset: 0,
                limit: Self.memoryIndexEntryLimit + 1,
                filter: .none
            )
            let index = ChatMemoryIndex(
                author: scope.author,
                entries: page.prefix(Self.memoryIndexEntryLimit).map { ChatMemoryIndex.Entry($0) },
                hasMore: page.count > Self.memoryIndexEntryLimit
            )
            return ChatCommandOutcome(notices: [.memoryIndex(index)])
        } catch {
            return ChatCommandOutcome(notices: [.operationFailed(description: error.localizedDescription)])
        }
    }

    /// `/memory verify [id|page <n>]`: the read-only check of the selected
    /// agent's active entries in its memory graph, or of the one with `id`,
    /// through ``MemoryService/verifyEntries(target:author:flaggedOffset:)``
    /// and ``MemoryService/verifyEntry(id:target:author:)``, on the graph and
    /// as the author `/memory` reads (``memoryCommandScope()``): another
    /// agent's entries are neither checked nor named, the global memory of the
    /// Assistant is not opened, and nothing is written, embedded, or recalled.
    /// `id` is the ID as it was typed, in any case; `page` (from 1, without an
    /// `id`) lists one page of the entries with signals.
    ///
    /// The answer is one text notice (``ChatSessionNotice/memoryVerification(_:)``,
    /// built by ``ChatMemoryVerificationText``) and no action: the report is for
    /// the operator, so it starts no turn and it is not added to the
    /// conversation or to the memory block of any prompt. An ID that is not an
    /// active entry of the agent, or is not an ID, and a read that fails are
    /// ``ChatSessionNotice/operationFailed(description:)``; a cancelled call
    /// answers nothing.
    func memoryVerifyCommand(id: String?, page: Int? = nil) async -> ChatCommandOutcome {
        let scope = memoryCommandScope()
        do {
            let service = MemoryService()
            let outcome: MemoryVerification.Outcome
            if let id {
                outcome = try await service.verifyEntry(id: id, target: scope.target, author: scope.agentName)
            } else {
                outcome = try await service.verifyEntries(
                    target: scope.target,
                    author: scope.agentName,
                    flaggedOffset: page.map { ChatMemoryVerificationText.pageOffset($0) } ?? 0
                )
            }
            return ChatCommandOutcome(notices: [
                ChatMemoryVerificationText.notice(for: outcome, author: scope.author, requestedID: id, page: page),
            ])
        } catch is CancellationError {
            return ChatCommandOutcome()
        } catch {
            return ChatCommandOutcome(notices: [
                .operationFailed(
                    description: ChatMemoryVerificationText.inline(
                        error.localizedDescription, limit: ChatMemoryVerificationText.Bound.failure
                    )
                ),
            ])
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
