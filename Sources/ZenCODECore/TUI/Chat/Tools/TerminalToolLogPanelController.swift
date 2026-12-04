//
//  TerminalToolLogPanelController.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 09/11/26.
//

import Foundation
import ZenCODERuntime

/// Drives the `/tools logs` panel on the layout of the `/subagent` detail
/// (``TerminalSubAgentDetailPanel``, titled ``title``): it lists the recent
/// tool execution records (``TerminalToolLogReader/recent()``, newest first),
/// lets the operator pick one, shows its detail wrapped to the panel, and
/// presents the framed panel through its ``Environment``.
///
/// The records are a snapshot taken when the panel opens: the controller reads
/// nothing and never polls, and the operator reads the log again by running
/// `/tools logs` again, which replaces the panel. A single record opens its
/// detail directly, where `Esc` closes the panel; with more records the list
/// comes first, a record's detail opened from it goes back to it with `Esc`,
/// and `Esc` or `q` close the list.
///
/// The texts of a record are already redacted and free of terminal control
/// characters (``TerminalToolLogRecord``), so the controller draws them as
/// they are: the title, the multi-line detail wrapped to the panel, and the
/// muted position line of its own.
///
/// Every frame is drawn for the viewport of the moment
/// (``Environment/viewport``), checked every
/// ``Environment/viewportPollInterval`` and at every resize signal; the check
/// closes the controller with ``CloseReason/layoutUnavailable`` once the screen
/// fell back to append-only output (``Environment/isCancelled``), as the
/// `/subagent` detail and the `/artifacts` panel do.
///
/// After ``stop()`` the controller never calls ``Environment/present``,
/// ``Environment/onClosed`` or ``Environment/modeDidChange`` again.
@ChatSessionActor
final class TerminalToolLogPanelController {
    /// Why the panel closed: the reasons of the `/subagent` detail, since the
    /// terminal closes every panel in one teardown.
    typealias CloseReason = TerminalSubAgentDetailController.CloseReason

    /// Everything the controller waits for and draws through.
    struct Environment {
        /// The rows and columns of the panel's frame, read at every frame.
        var viewport: @ChatSessionActor () -> (rows: Int, columns: Int)
        /// Shows a frame: exactly `viewport().rows` lines, each
        /// `viewport().columns` wide.
        var present: @ChatSessionActor (_ lines: [String]) -> Void
        /// Whether the screen fell back to append-only output.
        var isCancelled: @ChatSessionActor () -> Bool
        /// Called once when the controller closes itself (``close(reason:)``).
        var onClosed: @ChatSessionActor (CloseReason) async -> Void
        /// Called when the panel moves between the record list (`isChoosing`)
        /// and a record's detail.
        var modeDidChange: @ChatSessionActor (_ isChoosing: Bool) async -> Void
        /// The shared-chat messages not read yet, read at every frame for the
        /// badge of the bottom border
        /// (``TerminalSubAgentDetailPanel/BorderStatus/unreadSharedChatCount``).
        var sharedChatUnreadCount: @ChatSessionActor () -> Int
        /// Whether the rows carry ANSI styling.
        var standardErrorIsTerminal: Bool
        /// Waits for a duration; throws when its task is cancelled.
        var sleep: @Sendable (Duration) async throws -> Void
        /// How often the viewport is compared with the last frame's.
        var viewportPollInterval: Duration
        /// Subscribes `observer` to the terminal resize signals and returns
        /// the cancellation of the subscription.
        var subscribeResize: (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)

        init(
            viewport: @escaping @ChatSessionActor () -> (rows: Int, columns: Int),
            present: @escaping @ChatSessionActor (_ lines: [String]) -> Void,
            isCancelled: @escaping @ChatSessionActor () -> Bool,
            onClosed: @escaping @ChatSessionActor (CloseReason) async -> Void,
            modeDidChange: @escaping @ChatSessionActor (_ isChoosing: Bool) async -> Void = { _ in },
            sharedChatUnreadCount: @escaping @ChatSessionActor () -> Int = { 0 },
            standardErrorIsTerminal: Bool,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            viewportPollInterval: Duration = .milliseconds(200),
            subscribeResize: @escaping (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)
                = TerminalPanelViewportWatch.subscribeToTerminalResize
        ) {
            self.viewport = viewport
            self.present = present
            self.isCancelled = isCancelled
            self.onClosed = onClosed
            self.modeDidChange = modeDidChange
            self.sharedChatUnreadCount = sharedChatUnreadCount
            self.standardErrorIsTerminal = standardErrorIsTerminal
            self.sleep = sleep
            self.viewportPollInterval = viewportPollInterval
            self.subscribeResize = subscribeResize
        }
    }

    /// The label of the panel's top border.
    nonisolated static let title = " 🧾 Tool logs "
    /// The body of the detail of a record that has none.
    nonisolated static let noDetailRow = "No detail recorded for this record."

    // MARK: State

    private let environment: Environment
    /// The panel as the last frame drew it.
    private(set) var panel = TerminalSubAgentDetailPanel(title: TerminalToolLogPanelController.title)
    /// The records the panel was opened on, the most recent first.
    private(set) var records: [TerminalToolLogRecord] = []
    /// Whether the panel opened on the list (``open(_:)`` with several
    /// records), so that `Esc` in a record's detail goes back to it. `false`
    /// for a panel that opened directly on the only record, which `Esc`
    /// closes.
    private(set) var returnsToList = false
    /// The index in ``records`` of the record shown; `nil` while the operator
    /// chooses one.
    private(set) var shownIndex: Int?
    /// ``stop()`` ran: the controller calls nothing from now on.
    private(set) var isStopped = false
    /// The renderings of a detail (the cache missed), for tests.
    private(set) var detailRenderCount = 0

    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    private let viewportWatch: TerminalPanelViewportWatch
    private var detailRows: DetailRows?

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

    /// Opens the panel on `records`: the detail of the only record, which
    /// `Esc` closes, or the list of the records focused on the first, from
    /// which a record's detail goes back to it with `Esc`. Does nothing after
    /// ``stop()``, or without records.
    func open(_ records: [TerminalToolLogRecord]) {
        guard !isStopped, !records.isEmpty else { return }
        self.records = records
        if records.count == 1 {
            returnsToList = false
            show(index: 0)
        } else {
            returnsToList = true
            showList(focusing: nil)
        }
        watchViewport()
    }

    /// Applies a key of the panel. In the record list ↑/↓ move the focus,
    /// Enter shows the focused record and Esc/`q` close; in a record's detail
    /// the scrolling keys scroll and Esc goes back to the list when the panel
    /// opened on it (``returnsToList``, with the focus on that record, and
    /// ``Environment/modeDidChange`` told), otherwise it closes (the panel is
    /// modal: `q` and Enter never reach the prompt there, the routing swallows
    /// them). The list's `q`
    /// (``TerminalSubAgentDetailAction/closeList``) that reaches a record's
    /// detail was typed ahead of the switch to it and is ignored. Every other
    /// key is ignored, and so is every key after ``stop()``.
    func handle(_ action: TerminalSubAgentDetailAction) async {
        guard !isStopped else { return }
        switch panel.mode {
        case let .choosing(choices, focusedIndex):
            switch action {
            case .scrollUp, .focusPrevious:
                panel.apply(.focusPrevious, frameRows: environment.viewport().rows)
                render()
            case .scrollDown, .focusNext:
                panel.apply(.focusNext, frameRows: environment.viewport().rows)
                render()
            case .confirm:
                guard !choices.isEmpty else { return }
                let focused = min(max(0, focusedIndex), choices.count - 1)
                guard let index = Int(choices[focused].id) else { return }
                show(index: index)
                await environment.modeDidChange(false)
            case .close, .closeList:
                await close(reason: .dismissed)
            case .pageUp, .pageDown, .top, .bottom:
                return
            }
        case .showing:
            switch action {
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom:
                panel.apply(action, frameRows: environment.viewport().rows)
                // A detail keeps its position: it never follows its end.
                panel.isFollowing = false
                render()
            case .close:
                guard returnsToList, !records.isEmpty else {
                    await close(reason: .dismissed)
                    return
                }
                showList(focusing: shownIndex)
                await environment.modeDidChange(true)
            case .focusPrevious, .focusNext, .confirm, .closeList:
                return
            }
        }
    }

    /// Stops the controller: cancels the viewport checks and the resize
    /// subscription. The controller calls nothing from now on. Idempotent.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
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

    // MARK: - Modes

    /// Draws the list of the records, focused on the record `focusedIndex`
    /// (the first when `nil`), and leaves a record's detail.
    private func showList(focusing focusedIndex: Int?) {
        shownIndex = nil
        panel = TerminalSubAgentDetailPanel(
            mode: .choosing(
                entries: Self.choiceEntries(records),
                focusedIndex: min(max(0, focusedIndex ?? 0), max(0, records.count - 1))
            ),
            availability: .available,
            title: Self.title
        )
        render()
    }

    /// Shows the detail of the record at `index`, from its first rows.
    private func show(index: Int) {
        shownIndex = index
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .available, title: Self.title)
        // A detail opens at its first rows.
        panel.isFollowing = false
        render()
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

    /// Draws the panel again for the current viewport: what changed is outside
    /// the panel's own data, the shared-chat badge of the bottom border. Does
    /// nothing after ``stop()``.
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
        if case .showing = panel.mode, let shownIndex, records.indices.contains(shownIndex) {
            // The interior width of `TerminalSubAgentDetailPanel.frameLines`.
            let width = max(1, viewport.columns - 4)
            let record = records[shownIndex]
            headerRows = Self.headerRows(
                record,
                position: shownIndex + 1,
                count: records.count,
                width: width,
                standardErrorIsTerminal: environment.standardErrorIsTerminal
            )
            bodyRows = renderedDetail(record, index: shownIndex, width: width)
        }
        panel.replace(headerRows: headerRows, bodyRows: bodyRows, frameRows: viewport.rows)
        environment.present(panel.frameLines(rows: viewport.rows, columns: viewport.columns, border: border))
    }

    /// What the bottom border says now: the unread shared-chat messages and
    /// the help of the mode the panel shows (the list, or a record's detail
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
            help: TerminalDetailPanel.Kind.toolLogs
                .panelModeOverride(for: mode, detailReturnsToList: returnsToList)?.helpText
        )
    }

    /// The rows of the detail of `record` at `width`, rendered again only when
    /// the record or the width changed.
    private func renderedDetail(_ record: TerminalToolLogRecord, index: Int, width: Int) -> [String] {
        if let detailRows, detailRows.index == index, detailRows.width == width {
            return detailRows.rows
        }
        detailRenderCount += 1
        let rows = Self.bodyRows(record, width: width)
        detailRows = DetailRows(index: index, width: width, rows: rows)
        return rows
    }

    // MARK: - Rows

    /// The list's entries: one row per record, its title, in the order of
    /// `records`. An entry's id is the index of its record.
    nonisolated static func choiceEntries(
        _ records: [TerminalToolLogRecord]
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        records.enumerated().map { index, record in
            TerminalSubAgentDetailPanel.ChoiceEntry(id: String(index), title: record.title)
        }
    }

    /// The header of a record's detail: its title, in full (wrapped at
    /// `width`), then its place among the records, muted.
    nonisolated static func headerRows(
        _ record: TerminalToolLogRecord,
        position: Int,
        count: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let place = "Record \(position) of \(count)"
        return TerminalANSIText.wrapPreservingWhitespace(record.title, width: max(1, width))
            + [standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(place)\(TerminalStyle.reset)" : place]
    }

    /// The body of a record's detail: its lines wrapped at `width`, with their
    /// indentation and blank lines kept; ``noDetailRow`` for a record without
    /// detail. The text is drawn as the reader gave it, with no assumption on
    /// its format.
    nonisolated static func bodyRows(_ record: TerminalToolLogRecord, width: Int) -> [String] {
        guard !record.detail.allSatisfy(\.isWhitespace) else { return [noDetailRow] }
        return TerminalANSIText.wrapPreservingWhitespace(record.detail, width: max(1, width))
    }

    private struct DetailRows {
        let index: Int
        let width: Int
        let rows: [String]
    }
}
