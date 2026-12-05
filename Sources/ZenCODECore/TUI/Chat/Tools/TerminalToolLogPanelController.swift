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
/// tool execution records of the session, oldest first
/// (``TerminalToolLogReader/recent(sessionID:toolDescriptors:)``),
/// lets the operator pick one, shows its detail wrapped to the panel, and
/// presents the framed panel through its ``Environment``.
///
/// The panel opens at once on ``loadingRow`` (``load(_:)``) and reads the log
/// in the background, since the read may take seconds: only `Esc` and `q`,
/// which close the panel and cancel the read, act meanwhile. The records are
/// a snapshot taken when the read ends: the controller polls nothing, and the
/// operator reads the log again by running `/tools logs` again, which
/// replaces the panel. A single record opens its detail directly,
/// where `Esc` closes the panel; with more records the list opens focused on
/// the newest (last) record, a record's detail opened from it goes back to it
/// with `Esc`, and `Esc` or `q` close the list.
///
/// The texts of a record are already redacted and free of terminal control
/// characters (``TerminalToolLogRecord``), so the controller draws them as
/// they are, only styled on a terminal: the title, with the tool it names in
/// the color the chat gives tool names, the multi-line detail wrapped to the
/// panel, its JSON highlighted, and the muted position line of its own. A
/// record's detail is the record alone, the metadata of the log and the JSON of
/// the writer: the log carries no tool result, and the description of a failed
/// call's error is already the `summary` of that JSON, so the panel reads
/// nothing when a detail opens.
///
/// Every frame is drawn for the viewport of the moment
/// (``Environment/viewport``), checked every
/// ``Environment/viewportPollInterval`` and at every resize signal; the check
/// closes the controller with ``CloseReason/layoutUnavailable`` once the screen
/// fell back to append-only output (``Environment/isCancelled``), as the
/// `/subagent` detail and the `/artifacts` panel do.
///
/// After ``stop()`` the controller never calls ``Environment/present``,
/// ``Environment/onClosed``, ``Environment/modeDidChange`` or
/// ``Environment/loadDidFail`` again, not even from a read still in flight.
@ChatSessionActor
final class TerminalToolLogPanelController {
    /// Why the panel closed: the reasons of the `/subagent` detail, since the
    /// terminal closes every panel in one teardown.
    typealias CloseReason = TerminalSubAgentDetailController.CloseReason

    /// Why a read of ``load(_:)`` shows no record.
    enum LoadFailure: Sendable, Equatable {
        /// The log holds no tool execution record of the session yet.
        case empty
        /// The log could not be read: the description of the error.
        case unreadable(String)
    }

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
        /// and a record's detail, and when a read of ``load(_:)`` opens the
        /// records.
        var modeDidChange: @ChatSessionActor (_ isChoosing: Bool) async -> Void
        /// Called once when a read of ``load(_:)`` ends without records,
        /// while the panel still shows ``loadingRow``: the terminal closes the
        /// panel and says why.
        var loadDidFail: @ChatSessionActor (LoadFailure) async -> Void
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
            loadDidFail: @escaping @ChatSessionActor (LoadFailure) async -> Void = { _ in },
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
            self.loadDidFail = loadDidFail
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
    /// The body of the panel while ``load(_:)`` reads the log.
    nonisolated static let loadingRow = "Loading… please wait."
    /// The help of the bottom border while ``load(_:)`` reads the log: only
    /// `Esc` (and `q`) act, closing the panel.
    nonisolated static let loadingHelpText = "Esc close"

    // MARK: State

    private let environment: Environment
    /// The panel as the last frame drew it.
    private(set) var panel = TerminalSubAgentDetailPanel(title: TerminalToolLogPanelController.title)
    /// The records in display order, the oldest first.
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
    /// The panel shows ``loadingRow`` while ``load(_:)`` reads the log.
    private(set) var isLoading = false
    /// The renderings of a detail (the cache missed), for tests.
    private(set) var detailRenderCount = 0

    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    private let viewportWatch: TerminalPanelViewportWatch
    /// The rows of the detail last rendered, kept for its record index and its
    /// width.
    private var detailRows: DetailRows?
    /// The read of ``load(_:)`` in flight.
    private var loadTask: Task<Void, Never>?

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

    /// Draws the panel at once on ``loadingRow``, then runs `read` in the
    /// background. Its newest-first records open as ``open(_:)`` opens them,
    /// and ``Environment/modeDidChange`` tells whether the list or the only
    /// record's detail is shown. A read without records, or that fails, is
    /// reported through ``Environment/loadDidFail``; a cancelled one closes
    /// the panel with ``CloseReason/dismissed``. While the read runs only
    /// `Esc` and `q` act: they close the panel, and ``stop()`` cancels the
    /// read. Does nothing after ``stop()``, or while a read runs.
    func load(_ read: @escaping @Sendable () async throws -> [TerminalToolLogRecord]) {
        guard !isStopped, loadTask == nil else { return }
        isLoading = true
        records = []
        returnsToList = false
        shownIndex = nil
        detailRows = nil
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .loading, title: Self.title)
        panel.isFollowing = false
        render()
        watchViewport()
        loadTask = Task { [weak self] in
            let result: Result<[TerminalToolLogRecord], any Error>
            do {
                result = .success(try await read())
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            await self?.finishLoading(result)
        }
    }

    /// Applies the outcome of the read of ``load(_:)``, unless the controller
    /// stopped meanwhile.
    private func finishLoading(_ result: Result<[TerminalToolLogRecord], any Error>) async {
        guard !isStopped, isLoading else { return }
        isLoading = false
        loadTask = nil
        switch result {
        case let .success(newestFirst) where !newestFirst.isEmpty:
            open(newestFirst)
            await environment.modeDidChange(newestFirst.count > 1)
        case .success:
            await environment.loadDidFail(.empty)
        case let .failure(error) where error is CancellationError:
            await close(reason: .dismissed)
        case let .failure(error):
            await environment.loadDidFail(.unreadable(error.localizedDescription))
        }
    }

    /// Takes the reader's newest-first records and opens the list on the
    /// newest record at the bottom, or its detail directly if it is the only
    /// record. Does nothing after ``stop()``, or without records.
    func open(_ newestFirst: [TerminalToolLogRecord]) {
        guard !isStopped, !newestFirst.isEmpty else { return }
        endLoading()
        records = Array(newestFirst.reversed())
        if records.count == 1 {
            returnsToList = false
            show(index: 0)
        } else {
            returnsToList = true
            showList(focusing: nil)
        }
        watchViewport()
    }

    /// Applies a key of the panel. In the record list ↑/↓ move the focus and
    /// stop at the first and the last record (they never wrap around), Enter
    /// shows the focused record and Esc/`q` close; in a record's detail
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
        if isLoading {
            // Nothing to choose or scroll yet: only closing acts.
            switch action {
            case .close, .closeList:
                await close(reason: .dismissed)
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom,
                 .focusPrevious, .focusNext, .confirm:
                return
            }
            return
        }
        switch panel.mode {
        case let .choosing(choices, focusedIndex):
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

    /// Stops the controller: cancels the read of ``load(_:)`` in flight, the
    /// viewport checks and the resize subscription, and drops the rows of the
    /// detail that was open. The controller calls nothing from now on.
    /// Idempotent.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        endLoading()
        detailRows = nil
        viewportWatch.stop()
    }

    /// Leaves the loading state, cancelling the read still in flight.
    private func endLoading() {
        isLoading = false
        loadTask?.cancel()
        loadTask = nil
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
    /// (the newest when `nil`), and leaves a record's detail, dropping its rows.
    private func showList(focusing focusedIndex: Int?) {
        detailRows = nil
        shownIndex = nil
        let lastIndex = max(0, records.count - 1)
        panel = TerminalSubAgentDetailPanel(
            mode: .choosing(
                entries: Self.choiceEntries(records, standardErrorIsTerminal: environment.standardErrorIsTerminal),
                focusedIndex: min(max(0, focusedIndex ?? lastIndex), lastIndex)
            ),
            availability: .available,
            title: Self.title,
            keepsChoiceSpacingWhenClipped: true
        )
        render()
    }

    /// Shows the detail of the record at `index`, from its first rows.
    private func show(index: Int) {
        detailRows = nil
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
        if isLoading {
            bodyRows = [Self.loadingBodyRow(standardErrorIsTerminal: environment.standardErrorIsTerminal)]
        } else if case .showing = panel.mode, let shownIndex, records.indices.contains(shownIndex) {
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
        guard !isLoading else {
            return TerminalSubAgentDetailPanel.BorderStatus(
                unreadSharedChatCount: environment.sharedChatUnreadCount(),
                help: Self.loadingHelpText
            )
        }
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
        let rows = Self.bodyRows(record, width: width, standardErrorIsTerminal: environment.standardErrorIsTerminal)
        detailRows = DetailRows(index: index, width: width, rows: rows)
        return rows
    }

    // MARK: - Rows

    /// ``loadingRow``, muted on a terminal.
    nonisolated static func loadingBodyRow(standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal
            ? "\(TerminalStyle.Text.muted)\(loadingRow)\(TerminalStyle.reset)"
            : loadingRow
    }

    /// The list's entries: one row per record, its title
    /// (``styledTitle(_:standardErrorIsTerminal:mutesTime:)``), in the order of
    /// `records`. An entry's id is the index of its record. On a terminal the
    /// title opens with a reset: the panel draws the focused entry in its
    /// accent, which so colors its `▸` alone, not the time or any other text of
    /// the title left in the default color.
    nonisolated static func choiceEntries(
        _ records: [TerminalToolLogRecord],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        records.enumerated().map { index, record in
            let title = styledTitle(record, standardErrorIsTerminal: standardErrorIsTerminal, mutesTime: true)
            return TerminalSubAgentDetailPanel.ChoiceEntry(
                id: String(index),
                title: standardErrorIsTerminal ? TerminalStyle.reset + title : title
            )
        }
    }

    /// `record`'s title with the tool it names
    /// (``TerminalToolLogRecord/tool``) in the color of the tool names of the
    /// chat (`TerminalStyle.Tool.title`) and the parameter that follows it
    /// (``TerminalToolLogRecord/parameter``) in the color of the chat's tool
    /// targets (`TerminalStyle.Tool.value`), as far as the title shows it. The
    /// marker of the outcome that opens the title
    /// (``TerminalToolLogReader/succeededMarker``,
    /// ``TerminalToolLogReader/failedMarker``) stays in front, in the opaque
    /// green or red of its outcome (`TerminalStyle.Status.toolLogSucceeded`,
    /// `TerminalStyle.Status.toolLogFailed`), and the tool is colored whether
    /// a time comes before it or not. The timestamp is gray when `mutesTime`
    /// is true (the list). Without a terminal, the title is unchanged.
    nonisolated static func styledTitle(
        _ record: TerminalToolLogRecord,
        standardErrorIsTerminal: Bool,
        mutesTime: Bool = false
    ) -> String {
        guard standardErrorIsTerminal else { return record.title }
        let separator = TerminalToolLogReader.titleSeparator
        // The marker of the outcome, when the title opens with one, is set
        // apart: with no time before it, it would stick to the tool's part.
        // The panel colors it with the outcome of the record.
        var title = record.title
        var prefix = ""
        let marker = TerminalToolLogReader.succeededMarker
        if title.hasPrefix(marker + " ") {
            title.removeFirst(marker.count + 1)
            switch record.callCompleted {
            case true?:
                prefix = "\(TerminalStyle.Status.toolLogSucceeded)\(marker)\(TerminalStyle.reset) "
            case false?:
                prefix = "\(TerminalStyle.Status.toolLogFailed)\(marker)\(TerminalStyle.reset) "
            case nil:
                prefix = marker + " "
            }
        }
        if mutesTime, let time = record.time, title.hasPrefix(time + separator) {
            prefix += "\(TerminalStyle.Text.muted)\(time)\(TerminalStyle.reset)\(separator)"
            title.removeFirst(time.count + separator.count)
        }
        guard let tool = record.tool, !tool.isEmpty else { return prefix + title }
        var parts = title.components(separatedBy: separator)
        guard let index = parts.firstIndex(of: tool) else { return prefix + title }
        parts[index] = TerminalStyle.Tool.title + tool + TerminalStyle.reset
        let head = prefix + parts[...index].joined(separator: separator)
        guard index + 1 < parts.count else { return head }
        // The parameter may hold the separator itself: it is looked for in
        // all the text after the tool, not in one part.
        let rest = parts[(index + 1)...].joined(separator: separator)
        return head + separator + styledParameter(record.parameter, openingRest: rest)
    }

    /// `rest`, the text of a title after its tool, with the `parameter` that
    /// opens it in `TerminalStyle.Tool.value`: whole, or up to the `…` that ends
    /// a title cut inside it, `…` included. `rest` as it is when `parameter` is
    /// `nil` or empty, or does not open it.
    private nonisolated static func styledParameter(_ parameter: String?, openingRest rest: String) -> String {
        guard let parameter, !parameter.isEmpty else { return rest }
        let end: String.Index
        if let range = rest.range(of: parameter, options: .anchored) {
            end = range.upperBound
        } else if rest.hasSuffix("…"), parameter.hasPrefix(rest.dropLast()) {
            end = rest.endIndex
        } else {
            return rest
        }
        return "\(TerminalStyle.Tool.value)\(rest[..<end])\(TerminalStyle.reset)\(rest[end...])"
    }

    /// The header of a record's detail: its title
    /// (``styledTitle(_:standardErrorIsTerminal:mutesTime:)``), in full (wrapped at
    /// `width`), then its place among the records, muted.
    nonisolated static func headerRows(
        _ record: TerminalToolLogRecord,
        position: Int,
        count: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let place = "Record \(position) of \(count)"
        let title = styledTitle(record, standardErrorIsTerminal: standardErrorIsTerminal)
        return TerminalANSIText.wrapPreservingWhitespace(title, width: max(1, width))
            + [standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(place)\(TerminalStyle.reset)" : place]
    }

    /// The body of a record's detail: its lines wrapped at `width`, with their
    /// indentation and blank lines kept; ``noDetailRow`` for a record without
    /// detail.
    ///
    /// On a terminal the lines are styled as the reader lays them out
    /// (``TerminalToolLogRecord/detail``): before the first blank line the
    /// `Label: value` metadata, its labels in the color of the JSON keys; after
    /// it the body, highlighted as JSON (`TerminalCodeBlockRenderer`, whose
    /// tokenizer also takes a record cut short) when it opens with `{` or `[`,
    /// drawn as it is otherwise. A detail without a blank line is all body.
    nonisolated static func bodyRows(
        _ record: TerminalToolLogRecord,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        guard !record.detail.allSatisfy(\.isWhitespace) else { return [noDetailRow] }
        guard standardErrorIsTerminal else {
            return TerminalANSIText.wrapPreservingWhitespace(record.detail, width: width)
        }
        let palette = TerminalMarkdownPalette.detected
        let lines = record.detail.components(separatedBy: "\n")
        let metadataEnd = lines.firstIndex { $0.allSatisfy(\.isWhitespace) } ?? 0
        let bodyIsJSON = opensJSON(lines[metadataEnd...])
        return lines.enumerated().flatMap { index, line in
            let styled: String
            if index < metadataEnd {
                styled = styledMetadataLine(line, palette: palette)
            } else if bodyIsJSON {
                styled = TerminalCodeBlockRenderer.renderLine(line, language: "json", palette: palette)
            } else {
                styled = line
            }
            return TerminalANSIText.wrapPreservingWhitespace(styled, width: width)
        }
    }

    /// Whether the first line of `lines` that is not blank opens a JSON object
    /// or array.
    private nonisolated static func opensJSON(_ lines: ArraySlice<String>) -> Bool {
        let opening = lines
            .first { !$0.allSatisfy(\.isWhitespace) }?
            .trimmingCharacters(in: .whitespaces)
            .first
        return opening == "{" || opening == "["
    }

    /// A metadata line of a detail with its label, the letters before its
    /// first `:`, in the color of the JSON keys; any other line as it is.
    private nonisolated static func styledMetadataLine(_ line: String, palette: TerminalMarkdownPalette) -> String {
        guard let colon = line.firstIndex(of: ":"), colon > line.startIndex,
              line[..<colon].allSatisfy(\.isLetter) else {
            return line
        }
        return "\(palette.syntaxProperty)\(line[...colon])\(TerminalStyle.reset)\(line[line.index(after: colon)...])"
    }

    private struct DetailRows {
        let index: Int
        let width: Int
        let rows: [String]
    }
}
