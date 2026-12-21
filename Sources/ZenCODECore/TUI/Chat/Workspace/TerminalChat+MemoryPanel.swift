//
//  TerminalChat+MemoryPanel.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    // MARK: - /memory

    /// Whether `command`, a line the terminal resolved as `/memory`, asks for
    /// the panel: the exact token `/memory` and nothing after it. The token is
    /// the first word of the trimmed line and the arguments are what follows,
    /// split on any whitespace, so `/memory`, `/memory ` and a line ending in
    /// a tab or a newline all open the panel, while `/memory context` (also
    /// as `/memory   context` or `/memory<TAB>context`) and a wrong argument
    /// never do: they go to the shared command
    /// (``ChatSessionController/runMemoryCommand(line:)``), which answers the
    /// block of the last prompt, the read-only report of `/memory verify [id]`,
    /// or the usage line `/memory [context|verify [id]]`.
    nonisolated static func memoryCommandOpensPanel(_ command: String) -> Bool {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard commandToken(from: line) == "/memory" else { return false }
        return slashCommandArguments(from: line, commandPrefix: "/memory").isEmpty
    }

    /// `/memory`: opens the panel of the memory of the current agent (the
    /// Assistant's global memory, otherwise the project memory)
    /// (``TerminalMemoryPanelController``), archived entries included: the
    /// list of the entries, or directly the only one, with the layout and the
    /// keys of `/subagent`, `/artifacts` and `/tools logs`. Like them it is
    /// modal, hiding the bottom layout (the draft in the input panel is kept
    /// as it was) and owning every key but end-of-input, and it replaces a
    /// panel already open, keeping the bottom layout hidden from one panel to
    /// the other. Like `/artifacts`, every form of `/memory` runs while a
    /// prompt is generating (the registry's ``memoryCommandDescriptor``), the
    /// panel included. In the list `/` searches the entries the panel read
    /// (the Search of ``TerminalMemoryPanelController``) with the search of
    /// `memory.search` (`ChatMemoryBrowser.search(_:)`), archived entries
    /// included, `ChatMemorySearchQuery.typingDelay` after the last key: the
    /// list shows the entries read that it finds, at most
    /// `ChatMemorySearchQuery.resultLimit`, the most relevant first. While
    /// typing every character goes to the search (`q` included), and `Esc`
    /// clears the search before it closes the panel. Where the session's
    /// tools allow it, the detail of an
    /// entry archives (`A`), restores (`R`) and deletes (`D`, after a
    /// confirmation) it (``memoryPanelPermissions()``); otherwise it is
    /// read-only.
    ///
    /// The panel opens at once on ``TerminalMemoryPanelController/loadingRow``
    /// and reads the entries in the background
    /// (``TerminalMemoryPanelController/load(_:)``): the command returns at
    /// once, and the loop goes on handling the keys (`Esc` or `q` close the
    /// panel and cancel the read). A read that finds no entry or fails closes
    /// the panel and says why (``memoryLoadDidFail(_:author:workspace:session:)``).
    ///
    /// `/memory context` and every other argument are not the panel's: they
    /// run the shared command, which writes the memory block of the last
    /// prompt, the report of `/memory verify [id]`, or the usage line
    /// `/memory [context|verify [id]]`, and open nothing
    /// (``memoryCommandOpensPanel(_:)``); like the bare command they run while
    /// a prompt is generating, and write their answer in the transcript.
    /// Without the interactive layout
    /// (``detailPanelScreen()``) the bare `/memory` runs the shared command
    /// as well, which writes the text index of the same entries, the only way
    /// to see them there.
    func handleMemoryCommand(_ command: String) async {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.memoryCommandOpensPanel(line), let screen = detailPanelScreen() else {
            _ = await terminalAction(presenting: await chatSession.runMemoryCommand(line: line))
            return
        }
        await closeDetailPanel(reason: .replaced, keepsFooterHidden: true)
        await openDetailPanel(.memory, on: screen)
    }

    /// The `/memory` part of ``openDetailPanel(_:on:)``: creates the
    /// controller of the panel drawn in `session`, makes it the open panel,
    /// routes the panel keys to it as for the list (whose `Esc` and `q`
    /// close the panel while it loads) and starts reading the entries of the
    /// current agent in its memory graph
    /// (``MemoryGraphTarget/forSession(agent:workingDirectory:)``, read by
    /// ``TerminalMemoryPanelController/memoryRead(service:workspace:author:graphTarget:)``
    /// and searched by
    /// ``TerminalMemoryPanelController/memorySearch(service:workspace:author:graphTarget:)``),
    /// which then open on the only entry or on the list.
    ///
    /// The routing is set before the read starts, and the read starts only if
    /// the panel is still the one open once the routing is set: a close that
    /// arrived meanwhile (a consent request, the session ending, another
    /// panel) stopped the controller already and no read is left behind.
    ///
    /// The workspace, the graph, and the author are captured here, once: the
    /// read, every search and every write of the panel use them and never
    /// what the session selects later.
    func openMemoryPanel(in session: TerminalModalSession) async {
        let author = selectedAgent?.name
        let agentID = selectedAgent?.id
        let owner = chatSession
        let workspace = chatSession.workingDirectory
        let graphTarget = MemoryGraphTarget.forSession(agent: selectedAgent, workingDirectory: workspace)
        let controller = TerminalMemoryPanelController(environment: .init(
            viewport: { session.dialogViewport() },
            present: { lines in
                session.updateDialog(TerminalDialogPresentation(prompt: lines.joined(separator: "\n")))
            },
            isCancelled: { session.isCancelled },
            onClosed: { [weak self] reason in
                await self?.closeDetailPanel(reason: reason)
            },
            modeDidChange: { [weak self] _ in
                await self?.memoryPanelModeDidChange(session: session)
            },
            loadDidFail: { [weak self] failure in
                await self?.memoryLoadDidFail(failure, author: author, workspace: workspace, session: session)
            },
            sharedChatUnreadCount: { [weak self] in self?.sharedChatUnreadCount ?? 0 },
            permissions: { [weak self] in
                await self?.memoryPanelPermissions(owner: owner, agentID: agentID, author: author) ?? []
            },
            operations: TerminalMemoryPanelController.memoryOperations(
                workspace: workspace,
                author: author,
                graphTarget: graphTarget
            ),
            search: TerminalMemoryPanelController.memorySearch(
                workspace: workspace,
                author: author,
                graphTarget: graphTarget
            ),
            standardErrorIsTerminal: AgentOutput.standardErrorIsTerminal
        ))
        detailPanel = TerminalDetailPanel(content: .memory(controller), session: session)
        // The routing is set before the read starts: a read that ends at once
        // routes the keys for what it opens, and this call never overrides it.
        await setDetailPanelMode(.list, kind: .memory)
        guard detailPanel?.session === session else { return }
        controller.load(TerminalMemoryPanelController.memoryRead(
            workspace: workspace,
            author: author,
            graphTarget: graphTarget
        ))
    }

    /// Routes the keys of the memory panel opened in `session` as its
    /// controller says now (``TerminalMemoryPanelController/readerMode``) and
    /// shows the help of that mode, while the panel is still the one open. The
    /// controller tells it when the panel moves between its list and a detail,
    /// whenever the keys of a detail change: a write starts or ends, the
    /// delete confirmation opens or closes, and whenever the search of the
    /// list starts or stops being typed or applied to the list.
    func memoryPanelModeDidChange(session: TerminalModalSession) async {
        guard let panel = detailPanel, panel.session === session,
              case let .memory(controller) = panel.content else { return }
        await setDetailPanelMode(controller.readerMode, kind: .memory, detailReturnsToList: controller.returnsToList)
    }

    /// The actions on a memory entry that the effective tool grant of the
    /// session allows right now (``memoryEntryActions(allowedToolNames:)``):
    /// the grant the session's own model runs with, so a read-only profile, or
    /// one without the memory tools, gets none. The panel belongs to the session
    /// (`owner`) and the agent (`agentID`, `author`) it opened for: if either
    /// is not the current one any more, before or after the grant is read, the
    /// grant is not the panel's and nothing is allowed.
    func memoryPanelPermissions(
        owner: ChatSessionController,
        agentID: String?,
        author: String?
    ) async -> TerminalInteractiveLineReader.MemoryEntryActions {
        func isOwner() -> Bool {
            chatSession === owner && selectedAgent?.id == agentID && selectedAgent?.name == author
        }
        guard isOwner() else { return [] }
        let allowedToolNames = await selectedAllowedToolNames(discoverExternalTools: false)
        guard isOwner() else { return [] }
        return Self.memoryEntryActions(allowedToolNames: allowedToolNames)
    }

    /// The actions on a memory entry that `allowedToolNames` allows: the shared
    /// rule of every host that browses the memory
    /// (`ChatMemoryEntryActions.init(allowedToolNames:)`), as the panel's keys:
    /// archive with `memory.archive`, restore with `memory.restore`, and
    /// delete, which has no tool of its own, only with both `memory.archive`
    /// and `memory.write`.
    nonisolated static func memoryEntryActions(
        allowedToolNames: Set<String>
    ) -> TerminalInteractiveLineReader.MemoryEntryActions {
        let allowed = ChatMemoryEntryActions(allowedToolNames: allowedToolNames)
        var actions: TerminalInteractiveLineReader.MemoryEntryActions = []
        if allowed.contains(.archive) { actions.insert(.archive) }
        if allowed.contains(.restore) { actions.insert(.restore) }
        if allowed.contains(.delete) { actions.insert(.delete) }
        return actions
    }

    /// The read of the panel opened in `session` opened nothing: closes the
    /// panel, while it is still the one open, and says why, as the text index
    /// of `/memory` does. A panel closed or replaced meanwhile writes nothing.
    ///
    /// - An author without entries is the empty index of `author`.
    /// - A read that threw is a failure notice with the error's description,
    ///   already on one line and free of terminal control characters.
    func memoryLoadDidFail(
        _ failure: TerminalMemoryPanelController.LoadFailure,
        author: String?,
        workspace: URL,
        session: TerminalModalSession
    ) async {
        guard detailPanel?.session === session else { return }
        await closeDetailPanel(reason: .dismissed)
        await writeSessionNotice(Self.memoryLoadFailureNotice(failure, author: author, workspace: workspace))
    }

    /// The notice that tells why the read of the panel opened nothing.
    nonisolated static func memoryLoadFailureNotice(
        _ failure: TerminalMemoryPanelController.LoadFailure,
        author: String?,
        workspace: URL
    ) -> ChatSessionNotice {
        switch failure {
        case .noEntries:
            let scope = MemoryAuthorScope(
                profileName: author,
                graphTarget: .workspace(workspace.standardizedFileURL)
            )
            return .memoryIndex(ChatMemoryIndex(author: scope.author, entries: []))
        case let .unreadable(description):
            return .operationFailed(description: description)
        }
    }
}
