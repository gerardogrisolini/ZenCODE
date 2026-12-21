//
//  TerminalChat+ArtifactsPanel.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 08/11/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// The input panel's mode while the `/artifacts` panel shows a file's
    /// diff. As with the `/subagent` detail the panel is modal and hides the
    /// input panel, so its help is drawn in the bottom border of the panel
    /// (``TerminalDetailPanel/Kind/panelModeOverride(for:detailReturnsToList:)``).
    nonisolated static let artifactsDetailPanelOverride = TerminalPanelModeOverride(
        modeText: "Artifacts",
        helpText: subAgentDetailPanelOverride.helpText
    )

    /// The input panel's mode while the `/artifacts` panel shows a file's
    /// diff that it opened from the list of the files: `Esc` goes back to the
    /// list instead of closing the panel.
    nonisolated static let artifactsListDetailPanelOverride = TerminalPanelModeOverride(
        modeText: "Artifacts",
        helpText: subAgentListDetailPanelOverride.helpText
    )

    /// The input panel's mode while the `/artifacts` panel lists the changed
    /// files.
    nonisolated static let artifactsListPanelOverride = TerminalPanelModeOverride(
        modeText: "Artifacts",
        helpText: subAgentListPanelOverride.helpText
    )

    /// The help of the `/artifacts` detail of a file whose whole file can be
    /// shown: the scrolling keys, then `F` for the view it switches to
    /// (`showsWholeFile` tells which one is shown now), then `Esc` (back to the
    /// list when `detailReturnsToList`, else close). The key is written in
    /// capitals, as the `/memory` detail writes its own.
    nonisolated static func artifactsWholeFileHelpText(
        showsWholeFile: Bool,
        detailReturnsToList: Bool
    ) -> String {
        let view = showsWholeFile ? "F changes" : "F whole file"
        return "↑↓ PgUp PgDn Home End scroll · \(view) · Esc \(detailReturnsToList ? "back" : "close")"
    }

    /// The input panel's mode that goes with each routing of the panel keys
    /// to the `/artifacts` panel: ``artifactsListPanelOverride`` for the file
    /// list, ``artifactsDetailPanelOverride`` for a file's diff (or
    /// ``artifactsListDetailPanelOverride`` when `detailReturnsToList`: the diff
    /// was opened from the list), the same with the key of the whole file for a
    /// file that can show it (``artifactsWholeFileHelpText(showsWholeFile:detailReturnsToList:)``),
    /// none once the panel is closed.
    nonisolated static func artifactsPanelModeOverride(
        for mode: TerminalInteractiveLineReader.SubAgentDetailMode,
        detailReturnsToList: Bool = false
    ) -> TerminalPanelModeOverride? {
        switch mode {
        case .closed: nil
        case .list: artifactsListPanelOverride
        case .detail: detailReturnsToList ? artifactsListDetailPanelOverride : artifactsDetailPanelOverride
        case let .artifactDetail(showsWholeFile):
            TerminalPanelModeOverride(
                modeText: "Artifacts",
                helpText: artifactsWholeFileHelpText(
                    showsWholeFile: showsWholeFile,
                    detailReturnsToList: detailReturnsToList
                )
            )
        // The keys of a `/memory` list and entry are the memory panel's alone.
        case .memoryList, .memoryDetail, .memoryDeleteConfirmation: nil
        }
    }

    // MARK: - /artifacts

    /// `/artifacts`: opens the panel of the files the session changed
    /// (``TerminalArtifactsPanelController``), the turn in progress
    /// included, with the layout and the keys of `/subagent`: the list of the
    /// files, or directly the diff of the only one. Like the `/subagent`
    /// detail it is modal, hiding the bottom layout and owning every key but
    /// end-of-input. It replaces a panel already open (the `/subagent`
    /// detail, or another `/artifacts` panel), keeping the bottom layout
    /// hidden from one panel to the other, and runs while a prompt is
    /// generating.
    ///
    /// As `/tools logs` does, the panel opens at once on
    /// ``TerminalArtifactsPanelController/loadingRow`` and reads the snapshot
    /// in the background (``TerminalArtifactsPanelController/load()``): the
    /// command returns at once, and the loop goes on handling the keys (`Esc`
    /// or `q` close the panel and cancel the read) and the generation. A
    /// snapshot without artifacts closes the panel and writes the notice of the
    /// shared `/artifacts` (``artifactsLoadFoundNothing(session:)``).
    ///
    /// It accepts no arguments (``ChatSessionNotice/artifactsTakeNoArguments``).
    /// Without the interactive layout (``detailPanelScreen()``) it prints the
    /// artifact history as the shared command does (which writes
    /// ``ChatSessionNotice/noFileArtifacts`` when there is none), the only way
    /// to see the artifacts there.
    func handleArtifactsCommand(_ command: String) async {
        guard Self.slashCommandArguments(from: command, commandPrefix: "/artifacts").isEmpty else {
            await writeSessionNotice(.artifactsTakeNoArguments)
            return
        }
        guard let screen = detailPanelScreen() else {
            _ = await terminalAction(presenting: await chatSession.runArtifactsCommand(line: command))
            return
        }
        await closeDetailPanel(reason: .replaced, keepsFooterHidden: true)
        await openDetailPanel(.artifacts, on: screen)
    }

    /// The `/artifacts` part of ``openDetailPanel(_:on:)``: creates the
    /// controller of the panel drawn in `session`, makes it the open panel,
    /// routes the panel keys to it as for the list (whose `Esc` and `q`
    /// close the panel while it loads) and starts reading the snapshot
    /// (``TerminalArtifactsPanelController/load()``), which then opens on the
    /// diff of the only file or on the list. A change reported meanwhile
    /// (``fileArtifactsDidChange()``) is read again once the panel has
    /// loaded.
    ///
    /// The panel marks the rows the operator opened as read, in
    /// ``fileArtifactsReadState`` under the epoch of the incarnation the panel
    /// opened in, so the list flags the rows not opened yet, also after the
    /// panel was closed and opened again, and a panel of an incarnation that
    /// ended records nothing in the next one.
    func openArtifactsPanel(in session: TerminalModalSession) async {
        let chatSession = chatSession
        let epoch = currentIncarnation.epoch
        let controller = TerminalArtifactsPanelController(environment: .init(
            snapshot: {
                await chatSession.fileArtifactSnapshot()
            },
            viewport: { session.dialogViewport() },
            present: { lines in
                session.updateDialog(TerminalDialogPresentation(prompt: lines.joined(separator: "\n")))
            },
            isCancelled: { session.isCancelled },
            onClosed: { [weak self] reason in
                await self?.closeDetailPanel(reason: reason)
            },
            modeDidChange: { [weak self] _ in
                await self?.artifactsPanelModeDidChange(session: session)
            },
            loadFoundNoArtifacts: { [weak self] in
                await self?.artifactsLoadFoundNothing(session: session)
            },
            sharedChatUnreadCount: { [weak self] in self?.sharedChatUnreadCount ?? 0 },
            readEntryIDs: { [weak self] in self?.fileArtifactsReadState.readEntryIDs(epoch: epoch) ?? [] },
            markEntryRead: { [weak self] entryID in
                self?.fileArtifactsReadState.markRead(entryID, epoch: epoch)
                // The row is read: the composer's badge follows, from the
                // history and the live paths, not from a new worktree read.
                self?.refreshArtifactsUnreadBadge()
            },
            standardErrorIsTerminal: AgentOutput.standardErrorIsTerminal
        ))
        detailPanel = TerminalDetailPanel(content: .artifacts(controller), session: session)
        // The routing is set before the read starts: a read that ends at once
        // routes the keys for what it opens, and this call never overrides it.
        await setDetailPanelMode(.list, kind: .artifacts)
        guard detailPanel?.session === session else { return }
        controller.load()
    }

    /// Routes the keys of the `/artifacts` panel opened in `session` as its
    /// controller says now (``TerminalArtifactsPanelController/readerMode``) and
    /// shows the help of that mode, while the panel is still the one open. The
    /// controller tells it when the panel moves between its list and a file's
    /// diff, and whenever the keys of a diff change: the file can or cannot
    /// show its whole file any more, or the view switched.
    func artifactsPanelModeDidChange(session: TerminalModalSession) async {
        guard let panel = detailPanel, panel.session === session,
              case let .artifacts(controller) = panel.content else { return }
        await setDetailPanelMode(
            controller.readerMode,
            kind: .artifacts,
            detailReturnsToList: controller.returnsToList
        )
    }

    /// The read of the panel opened in `session` found no artifact: closes the
    /// panel, while it is still the one open, and says so.
    func artifactsLoadFoundNothing(session: TerminalModalSession) async {
        guard detailPanel?.session === session else { return }
        await closeDetailPanel(reason: .dismissed)
        await writeSessionNotice(.noFileArtifacts)
    }

    /// The session's file artifacts may have changed: a live or sealed
    /// artifact was recorded, or a turn finished after its file-change summary
    /// was collected. The terminal writes none of them in the transcript; an
    /// open `/artifacts` panel reads them again
    /// (``TerminalArtifactsPanelController/reload()``) and the composer's
    /// `Artifacts N` badge is counted again
    /// (``refreshArtifactsUnreadBadge()``).
    func fileArtifactsDidChange() {
        refreshArtifactsUnreadBadge()
        guard case let .artifacts(controller)? = detailPanel?.content else { return }
        controller.reload()
    }

    // MARK: - Artifacts badge

    /// Records the live artifacts of the turn in progress, for the
    /// `Artifacts N` badge of the composer
    /// (``TerminalArtifactsUnreadCounter``). The turn's number is the one it
    /// reserved in the session history, which is the `activeTurnNumber` of the
    /// snapshot in progress; the paths are all the badge needs, since an entry
    /// id is the turn number and the path. Nothing is read from the worktree.
    func recordLiveFileArtifacts(_ turns: [SessionFileArtifactHistory.Turn]) {
        let epoch = currentIncarnation.epoch
        for turn in turns {
            artifactsUnreadCounter.recordLiveTurn(turn, epoch: epoch)
        }
    }

    /// The turn in progress ended, with its summary sealed: its live paths go,
    /// and the badge counts the finished turns of the history only, exactly.
    /// The `/goal` turns that continue automatically do not end here.
    func finishArtifactsTurn() {
        artifactsUnreadCounter.endTurn(epoch: currentIncarnation.epoch)
    }

    /// A new incarnation (`/sessions new`, `/sessions load`) starts unread:
    /// the accumulation of the previous one goes with its count.
    func resetArtifactsUnreadBadge() async {
        artifactsUnreadCounter.reset()
        artifactsUnreadCount = 0
        await publishComposerBadges()
    }

    /// Asks for the `Artifacts N` badge to be counted again: the request
    /// coalesces with the count in flight, which then serves one more
    /// (``updateArtifactsUnreadBadge()``), as the panel's `reload()` does.
    func refreshArtifactsUnreadBadge() {
        artifactsUnreadRefreshRequested = true
        guard artifactsUnreadRefreshTask == nil else { return }
        artifactsUnreadRefreshTask = Task(name: "ZenCODE.TUI.artifacts-unread-badge") {
            [weak self] in
            await self?.serveArtifactsUnreadRefreshes()
        }
    }

    /// Serves the requested counts, one at a time, until none is left.
    private func serveArtifactsUnreadRefreshes() async {
        while artifactsUnreadRefreshRequested, !Task.isCancelled {
            artifactsUnreadRefreshRequested = false
            await updateArtifactsUnreadBadge()
        }
        artifactsUnreadRefreshTask = nil
    }

    /// Counts the rows the `/artifacts` panel would list unread and publishes
    /// them. The finished turns come from the history, without the peek of the
    /// turn in progress that ``ChatSessionController/fileArtifactSnapshot()``
    /// takes; the turn in progress comes from the paths its live artifacts
    /// reported. The epoch read here is the fence: a count that an incarnation
    /// change overtook writes nothing.
    private func updateArtifactsUnreadBadge() async {
        let epoch = currentIncarnation.epoch
        let finishedTurns = await chatSession.finishedFileArtifactTurns()
        guard epoch == currentIncarnation.epoch else { return }
        let count = artifactsUnreadCounter.unreadCount(
            epoch: epoch,
            finishedTurns: finishedTurns,
            readEntryIDs: fileArtifactsReadState.readEntryIDs(epoch: epoch)
        )
        guard count != artifactsUnreadCount else { return }
        artifactsUnreadCount = count
        await publishComposerBadges()
    }
}
