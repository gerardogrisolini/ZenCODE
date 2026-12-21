//
//  TerminalSubAgentDetailController.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 06/11/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Drives the `/subagent` detail panel (``TerminalSubAgentDetailPanel``): it
/// lets the operator pick an agent, follows the selected agent, reads its
/// transcript, and presents the framed panel through its ``Environment``.
///
/// The controller keeps the history it shows, not the Core: the Core only
/// reads the live history of the agent's backend (``Environment/transcript``)
/// and answers `nil` once the agent ended and its backend was shut down. A
/// read that answers `nil` never clears the rows, so after the agent ends the
/// panel keeps its last read. Nothing is saved.
///
/// While it shows an agent the controller follows the snapshots of the
/// session's sub-agents (``Environment/snapshotEvents``), keeps the one of its
/// agent (the last one stays when the agent leaves the snapshots), and reads
/// the transcript:
///
/// - When the agent opens, without waiting for the stream. The reload key
///   starts from the snapshot the agent opened with, so the first value of the
///   stream, which repeats it, reads nothing more.
/// - At once on a change of the agent's lifecycle (its status, whether it is
///   pending, its execution revision) from the last snapshot applied.
/// - Whenever an applied snapshot changes the reload key (the lifecycle, the
///   completed execution, the tool and whether it still runs, the latest
///   event, the latest update).
///
/// The updates other than the lifecycle changes, header and live activity
/// included, are applied at most once per ``Environment/updateInterval``: a
/// child task iterates the stream and keeps only the newest value while the
/// controller waits (``TerminalSubAgentSnapshotMailbox``), so the latest value
/// is never lost, and it ends the wait early for a lifecycle change. A stream
/// that finishes is subscribed again after
/// ``Environment/resubscribeInterval``; a `nil` stream (the session is gone)
/// ends the following.
///
/// Every frame is drawn for the viewport of the moment
/// (``Environment/viewport``). The primary screen commits a new geometry, and
/// possibly a new footer height, only after the resize signal, so a light task
/// compares the viewport every ``Environment/viewportPollInterval`` and draws
/// again when it changed; a resize signal triggers the same check at once. The
/// check closes the controller with ``CloseReason/layoutUnavailable`` once the
/// screen fell back to append-only output (``Environment/isCancelled``).
///
/// In the detail of an agent picked from the list `Esc` goes back to the list,
/// focused on that agent, and closes the panel from there; in the detail the
/// panel opened on directly (an agent named in the command, or the only one in
/// progress) `Esc` closes the panel. The list is the one the panel opened with:
/// going back to it does not update it.
///
/// After ``stop()`` the controller never calls ``Environment/present``,
/// ``Environment/onClosed``, ``Environment/modeDidChange`` or
/// ``Environment/readAloud`` again, not even from a read still in flight.
@ChatSessionActor
final class TerminalSubAgentDetailController {
    /// Why the panel closed.
    enum CloseReason: Sendable, Equatable {
        /// The operator dismissed the panel (Esc in the agent list or in the
        /// detail the panel opened on directly, or `q` in the agent list).
        case dismissed
        /// A consent request needs the input panel.
        case consent
        /// The chat session ended.
        case sessionEnded
        /// Another panel or command took the panel's place.
        case replaced
        /// The terminal layout fell back to append-only output.
        case layoutUnavailable
    }

    /// The body row shown while no read returned a transcript.
    nonisolated static let unavailableRow = SubAgentPresentation.transcriptUnavailableText

    // MARK: State

    private let environment: Environment
    /// The panel as the last frame drew it.
    private(set) var panel = TerminalSubAgentDetailPanel()
    /// Whether the panel opened on the agent list (``open(choosing:)``), so
    /// that `Esc` in an agent's detail goes back to it. `false` for a panel
    /// that opened directly on an agent (``open(agentID:snapshot:)``), which
    /// `Esc` closes.
    private(set) var returnsToList = false
    /// The agent shown; `nil` while the operator chooses one.
    private(set) var agentID: String?
    /// The latest snapshot of the agent shown. It stays when the agent leaves
    /// the snapshots.
    private(set) var snapshot: DirectSubAgentRuntime.AgentSnapshot?
    /// ``stop()`` ran: the controller calls nothing from now on.
    private(set) var isStopped = false
    /// The transcript reads, for tests.
    private(set) var transcriptReadCount = 0
    /// The transcript renderings (the cache missed), for tests.
    private(set) var transcriptRenderCount = 0

    /// The snapshots the agent list opened with.
    private var choiceSnapshots: [DirectSubAgentRuntime.AgentSnapshot] = []
    /// The latest applied snapshot of the agent, as the reads decide on it.
    private var reloadKey: TerminalSubAgentReloadKey?
    /// The kinds and the tool durations of the latest transcript applied, and
    /// their revision.
    private var kinds: [ChatTurnEntry.Kind]?
    private var toolDurations: [String: Duration] = [:]
    private var kindsRevision: UInt64 = 0
    private var transcriptRows: TranscriptRows?
    /// The reads started, and the one whose transcript is applied: a read
    /// that answers after a later one was applied is stale.
    private var startedReadCount: UInt64 = 0
    private var appliedRead: UInt64 = 0
    /// The answer blocks of the agent shown that were already handed to
    /// ``Environment/readAloud``: the first read applied after a selection
    /// only sets where it starts, each later one hands over the blocks it
    /// adds. A new selection, the agent list included, starts it again.
    private var readAloudCursor = ChatSubAgentReadAloudCursor()
    /// Changes whenever the following ends: the work of an earlier agent is
    /// stale.
    private var following: UInt64 = 0
    private var followTask: Task<Void, Never>?
    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    private let viewportWatch: TerminalPanelViewportWatch

    init(environment: Environment) {
        self.environment = environment
        viewportWatch = TerminalPanelViewportWatch(
            viewport: environment.viewport,
            isCancelled: environment.isCancelled,
            sleep: environment.sleep,
            pollInterval: environment.viewportPollInterval,
            subscribeResize: environment.subscribeResize
        )
    }

    // MARK: - Opening and closing

    /// Shows the agent list, one entry per snapshot, focused on the first
    /// (``choiceEntries(_:modelTitleResolver:)``). The entries are built once
    /// from `snapshots`: the list does not follow the updates. No transcript
    /// is read until an agent is confirmed, and an agent's detail opened from
    /// it goes back to it with `Esc`. Does nothing after ``stop()``.
    func open(choosing snapshots: [DirectSubAgentRuntime.AgentSnapshot]) {
        guard !isStopped else { return }
        choiceSnapshots = snapshots
        returnsToList = true
        showList(focusing: nil)
        watchViewport()
    }

    /// Shows the agent `agentID`, from `snapshot` until the first update, and
    /// starts following it; `Esc` closes the panel there, which has no list to
    /// go back to. Does nothing after ``stop()``.
    func open(agentID: String, snapshot: DirectSubAgentRuntime.AgentSnapshot?) {
        guard !isStopped else { return }
        returnsToList = false
        show(agentID: agentID, snapshot: snapshot)
        watchViewport()
    }

    /// Applies a key of the panel. In the agent list ↑/↓ move the focus,
    /// stopping at the first and last agents; Enter shows the focused agent
    /// and Esc/`q` close; in an agent's detail
    /// the scrolling keys scroll and Esc goes back to the list when the panel
    /// opened on it (``returnsToList``, with the focus on that agent, the
    /// following ended, and ``Environment/modeDidChange`` told), otherwise it
    /// closes (the panel is modal: `q` and Enter never reach the prompt there,
    /// the routing swallows them). The list's `q`
    /// (``TerminalSubAgentDetailAction/closeList``) that reaches an agent's
    /// detail was typed ahead of the switch to it and is ignored, so it never
    /// closes the detail just opened. Every other key is ignored, and so is
    /// every key after ``stop()``.
    func handle(_ action: TerminalSubAgentDetailAction) async {
        guard !isStopped else { return }
        switch panel.mode {
        case let .choosing(entries, focusedIndex):
            switch action {
            case .scrollUp, .focusPrevious:
                let previousMode = panel.mode
                panel.apply(.focusPrevious, frameRows: environment.viewport().rows)
                guard panel.mode != previousMode else { return }
                render()
            case .scrollDown, .focusNext:
                let previousMode = panel.mode
                panel.apply(.focusNext, frameRows: environment.viewport().rows)
                guard panel.mode != previousMode else { return }
                render()
            case .confirm:
                guard !entries.isEmpty else { return }
                let agentID = entries[min(max(0, focusedIndex), entries.count - 1)].id
                show(agentID: agentID, snapshot: choiceSnapshots.first { $0.id == agentID })
                await environment.modeDidChange(false)
            case .close, .closeList:
                await close(reason: .dismissed)
            case .pageUp, .pageDown, .top, .bottom, .memoryEntry, .memorySearch, .toggleWholeFile:
                return
            }
        case .showing:
            switch action {
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom:
                panel.apply(action, frameRows: environment.viewport().rows)
                render()
            case .close:
                guard returnsToList, !choiceSnapshots.isEmpty else {
                    await close(reason: .dismissed)
                    return
                }
                showList(focusing: agentID)
                await environment.modeDidChange(true)
            case .focusPrevious, .focusNext, .confirm, .closeList, .memoryEntry, .memorySearch, .toggleWholeFile:
                return
            }
        }
    }

    /// Stops the controller: cancels the following, the viewport checks, and
    /// the resize subscription. The controller calls nothing from now on.
    /// Idempotent.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        endFollowing()
        viewportWatch.stop()
    }

    /// Stops the controller, then reports `reason` through
    /// ``Environment/onClosed``. Only the first call after the controller
    /// opened reports; a call after ``stop()`` does nothing.
    func close(reason: CloseReason) async {
        guard !isStopped else { return }
        stop()
        await environment.onClosed(reason)
    }

    // MARK: - Following

    /// Draws the agent list of the snapshots it opened with, focused on the
    /// agent `focusedID` (the first when `nil` or not listed), and leaves the
    /// agent shown: the following ends, and what was read of its transcript
    /// is dropped. The entries are rebuilt from those snapshots, not from the
    /// latest of the agent.
    private func showList(focusing focusedID: String?) {
        endFollowing()
        agentID = nil
        snapshot = nil
        reloadKey = nil
        kinds = nil
        toolDurations = [:]
        transcriptRows = nil
        readAloudCursor = ChatSubAgentReadAloudCursor()
        let choices = Self.choiceEntries(choiceSnapshots, modelTitleResolver: environment.modelTitleResolver)
        panel = TerminalSubAgentDetailPanel(
            mode: .choosing(
                entries: choices,
                focusedIndex: focusedID.flatMap { id in choices.firstIndex { $0.id == id } } ?? 0
            )
        )
        render()
    }

    private func show(agentID: String, snapshot: DirectSubAgentRuntime.AgentSnapshot?) {
        endFollowing()
        self.agentID = agentID
        self.snapshot = snapshot
        // The read at the opening covers the snapshot the agent opened with:
        // the stream's first value, which repeats it, reads nothing more.
        reloadKey = snapshot.map(TerminalSubAgentReloadKey.init)
        kinds = nil
        toolDurations = [:]
        transcriptRows = nil
        readAloudCursor = ChatSubAgentReadAloudCursor()
        panel = TerminalSubAgentDetailPanel(mode: .showing)
        render()

        let following = following
        let snapshotEvents = environment.snapshotEvents
        let sleep = environment.sleep
        let updateInterval = environment.updateInterval
        let resubscribeInterval = environment.resubscribeInterval
        followTask = Task { [weak self] in
            await self?.reloadTranscript(following: following)
            while !Task.isCancelled {
                // `nil`: the session is gone, there is nothing to follow.
                guard let stream = await snapshotEvents() else { return }
                // `self` stays weak while the stream is followed: only an
                // update being applied holds it.
                guard self?.isFollowing(following) == true else { return }
                let mailbox = TerminalSubAgentSnapshotMailbox(
                    agentID: agentID,
                    lifecycle: self?.reloadKey?.lifecycle
                )
                // `self` stays weak while the stream is followed: only an
                // update being applied holds it.
                let sleepFailed = await mailbox.follow(
                    stream,
                    updateInterval: updateInterval,
                    sleep: sleep
                ) { delivery in
                    guard let self, self.isFollowing(following), !Task.isCancelled else { return false }
                    await self.apply(delivery, following: following)
                    return true
                }
                guard !sleepFailed, !Task.isCancelled else { return }
                // The stream finished (no backend yet, or a cancellation).
                do {
                    try await sleep(resubscribeInterval)
                } catch {
                    return
                }
                guard self?.isFollowing(following) == true else { return }
            }
        }
    }

    /// Cancels the following of the current agent; its work still in flight
    /// becomes stale.
    private func endFollowing() {
        following &+= 1
        followTask?.cancel()
        followTask = nil
    }

    private func isFollowing(_ following: UInt64) -> Bool {
        !isStopped && following == self.following
    }

    /// Applies the snapshots of one update: the agent's snapshot, then a read
    /// of the transcript when the reload key changed. An update without the
    /// agent changes nothing.
    private func apply(_ delivery: TerminalSubAgentSnapshotMailbox.Delivery, following: UInt64) async {
        guard isFollowing(following), let agentID,
              let agent = delivery.snapshots.first(where: { $0.id == agentID }) else { return }
        snapshot = agent
        let key = TerminalSubAgentReloadKey(agent)
        let changesLifecycle = delivery.changesLifecycle || key.lifecycle != reloadKey?.lifecycle
        guard changesLifecycle || key != reloadKey else {
            render()
            return
        }
        reloadKey = key
        await reloadTranscript(following: following)
    }

    /// Reads the agent's transcript, applies it, and draws the panel. A read
    /// without a transcript keeps the rows, and so does a read that answers
    /// after a later one was applied. The rows are rendered again when the
    /// kinds or the tool durations changed: the backend records a tool result
    /// before the runtime records the call's duration, so a later read can add
    /// only the duration of a call already shown completed.
    ///
    /// After the frame, the answer blocks the applied read added
    /// (``readAloudCursor``) go to ``Environment/readAloud`` one at a time, in
    /// order, while the agent is still the one followed: a stale read, or one
    /// of an agent no longer shown, reads nothing.
    private func reloadTranscript(following: UInt64) async {
        guard isFollowing(following), let agentID else { return }
        startedReadCount &+= 1
        let read = startedReadCount
        transcriptReadCount += 1
        let transcript = await environment.transcript(agentID)
        guard isFollowing(following), !Task.isCancelled else { return }
        var answers: [String] = []
        if let transcript {
            guard read > appliedRead else { return }
            appliedRead = read
            answers = readAloudCursor.newAssistantTexts(in: transcript)
            if kinds != transcript.kinds || toolDurations != transcript.toolDurations {
                kinds = transcript.kinds
                toolDurations = transcript.toolDurations
                kindsRevision &+= 1
            }
            panel.availability = .available
        } else if panel.availability == .loading {
            panel.availability = .unavailable
        }
        render()
        for answer in answers {
            guard isFollowing(following) else { return }
            await environment.readAloud(agentID, answer)
        }
    }

    // MARK: - Viewport

    /// Starts the viewport checks: a poll every
    /// ``Environment/viewportPollInterval`` and one at every resize signal.
    private func watchViewport() {
        guard !isStopped else { return }
        viewportWatch.start(
            isActive: { [weak self] in self.map { !$0.isStopped } ?? false },
            layoutUnavailable: { [weak self] in await self?.close(reason: .layoutUnavailable) },
            redraw: { [weak self] in self?.render() }
        )
    }

    // MARK: - Rendering

    /// Draws the panel again for the current viewport, without reading
    /// anything: what changed is outside the panel's own data, the
    /// shared-chat badge of the bottom border. Does nothing after ``stop()``.
    func redraw() {
        render()
    }

    /// Draws the panel for the current viewport and presents it, with
    /// ``border`` in its bottom border.
    private func render() {
        guard !isStopped else { return }
        let viewport = viewportWatch.frameViewport()
        var headerRows: [String] = []
        var bodyRows: [String] = []
        if case .showing = panel.mode {
            // The interior width of `TerminalSubAgentDetailPanel.frameLines`.
            let width = max(1, viewport.columns - 4)
            headerRows = header(width: width)
            bodyRows = body(width: width)
        }
        panel.replace(headerRows: headerRows, bodyRows: bodyRows, frameRows: viewport.rows)
        environment.present(panel.frameLines(rows: viewport.rows, columns: viewport.columns, border: border))
    }

    /// What the bottom border says now: the unread shared-chat messages and
    /// the help of the mode the panel shows (the list, or an agent's detail
    /// that goes back to it or closes the panel).
    var border: TerminalSubAgentDetailPanel.BorderStatus {
        let mode: TerminalInteractiveLineReader.SubAgentDetailMode
        if case .choosing = panel.mode {
            mode = .list
        } else {
            mode = .detail
        }
        return TerminalSubAgentDetailPanel.BorderStatus(
            unreadSharedChatCount: environment.sharedChatUnreadCount(),
            help: TerminalDetailPanel.Kind.subAgent
                .panelModeOverride(for: mode, detailReturnsToList: returnsToList)?.helpText
        )
    }

    private func header(width: Int) -> [String] {
        guard let snapshot else { return [] }
        return TerminalChat.subAgentDetailHeaderRows(
            snapshot,
            modelTitleResolver: environment.modelTitleResolver,
            width: width
        )
    }

    /// The transcript (or the unavailable row), then the live activity of a
    /// pending agent (``TerminalChat/subAgentLiveActivityRows(_:width:standardErrorIsTerminal:)``:
    /// the reasoning in progress or the thinking placeholder, nothing while
    /// the agent runs a tool), one blank row apart when both have rows.
    private func body(width: Int) -> [String] {
        var rows: [String]
        switch panel.availability {
        case .available:
            rows = renderedTranscript(width: width)
        case .unavailable:
            rows = [Self.unavailableRow]
        case .loading:
            rows = []
        }
        if let snapshot, snapshot.pending {
            let activity = TerminalChat.subAgentLiveActivityRows(
                snapshot,
                width: width,
                standardErrorIsTerminal: environment.standardErrorIsTerminal
            )
            if !rows.isEmpty, !activity.isEmpty {
                rows.append("")
            }
            rows += activity
        }
        return rows
    }

    /// The rows of the applied transcript at `width`, rendered again only
    /// when the transcript (its kinds or its tool durations) or the width
    /// changed.
    private func renderedTranscript(width: Int) -> [String] {
        guard let kinds else { return [] }
        if let transcriptRows, transcriptRows.revision == kindsRevision, transcriptRows.width == width {
            return transcriptRows.rows
        }
        transcriptRenderCount += 1
        let rows = TerminalChat.renderSubAgentTranscriptRows(
            kinds,
            toolDurations: toolDurations,
            width: width,
            standardErrorIsTerminal: environment.standardErrorIsTerminal
        )
        transcriptRows = TranscriptRows(revision: kindsRevision, width: width, rows: rows)
        return rows
    }

    // MARK: - Keys

    private struct TranscriptRows {
        let revision: UInt64
        let width: Int
        let rows: [String]
    }
}
