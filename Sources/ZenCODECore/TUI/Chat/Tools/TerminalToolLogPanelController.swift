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
/// The records are a snapshot taken when the panel opens: the controller polls
/// nothing, and the operator reads the log again by running `/tools logs`
/// again, which replaces the panel. A single record opens its detail directly,
/// where `Esc` closes the panel; with more records the list comes first, a
/// record's detail opened from it goes back to it with `Esc`, and `Esc` or `q`
/// close the list.
///
/// The texts of a record are already redacted and free of terminal control
/// characters (``TerminalToolLogRecord``), so the controller draws them as
/// they are, only styled on a terminal: the title, with the tool it names in
/// the color the chat gives tool names, the multi-line detail wrapped to the
/// panel, its JSON highlighted, and the muted position line of its own. A
/// record's detail also shows the result of its call: it is read through
/// ``Environment/resultLookup`` when the detail opens, and released when the
/// detail closes, so the list reads nothing and the panel holds the output of
/// the open detail alone. Until the read answers, the section says it is
/// reading; a call no history holds shows the reason instead.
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
        /// Reads the result of a record's call when its detail opens, and only
        /// then (``TerminalToolLogResults``); `nil` when the panel shows no
        /// result at all, as a record opened on its own detail in a test does.
        var resultLookup: (@ChatSessionActor (TerminalToolLogRecord) async -> TerminalToolLogRecord.Result)?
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
            resultLookup: (@ChatSessionActor (TerminalToolLogRecord) async -> TerminalToolLogRecord.Result)? = nil,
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
            self.resultLookup = resultLookup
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
    /// The label of the result section of a detail, in the color of the
    /// metadata labels.
    nonisolated static let resultLabel = "Result:"
    /// The row of a result the tool returned empty.
    nonisolated static let emptyResultRow = "The tool returned no output."
    /// The row of a detail whose result is being read.
    nonisolated static let readingResultRow = "Reading the result…"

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
    /// The result of the record whose detail is open, once its read answered:
    /// the only tool output the panel holds, released when the detail closes
    /// (``showList(focusing:)``, ``stop()``).
    private(set) var shownResult: TerminalToolLogRecord.Result?
    /// Whether the read of ``shownResult`` is still running.
    private(set) var isLoadingResult = false

    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    private let viewportWatch: TerminalPanelViewportWatch
    private var detailRows: DetailRows?
    /// The read of ``shownResult``, and the generation that tells a current read
    /// from one the panel abandoned (another detail, the list, a close).
    private var resultTask: Task<Void, Never>?
    private var resultGeneration: UInt64 = 0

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
    /// subscription, and releases the result of the detail that was open. The
    /// controller calls nothing from now on. Idempotent.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        releaseResult()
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
    /// (the first when `nil`), and leaves a record's detail, releasing the
    /// result it held.
    private func showList(focusing focusedIndex: Int?) {
        releaseResult()
        shownIndex = nil
        panel = TerminalSubAgentDetailPanel(
            mode: .choosing(
                entries: Self.choiceEntries(records, standardErrorIsTerminal: environment.standardErrorIsTerminal),
                focusedIndex: min(max(0, focusedIndex ?? 0), max(0, records.count - 1))
            ),
            availability: .available,
            title: Self.title
        )
        render()
    }

    /// Shows the detail of the record at `index`, from its first rows, and
    /// starts the read of that one call's result.
    private func show(index: Int) {
        releaseResult()
        shownIndex = index
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .available, title: Self.title)
        // A detail opens at its first rows.
        panel.isFollowing = false
        render()
        readResult(for: index)
    }

    // MARK: - Result

    /// Starts the read of the result of the record at `index`, when the panel
    /// can read one. Nothing is read for the record list, and nothing is read
    /// again for a detail already open.
    private func readResult(for index: Int) {
        guard let resultLookup = environment.resultLookup, records.indices.contains(index) else { return }
        let record = records[index]
        resultGeneration &+= 1
        let generation = resultGeneration
        isLoadingResult = true
        render()
        resultTask = Task { [weak self] in
            let result = await resultLookup(record)
            self?.apply(result, for: index, generation: generation)
        }
    }

    /// Waits for the read of the open detail's result; returns at once when no
    /// read is running. For a host that closes the panel after the read, and for
    /// tests.
    func waitForResultRead() async {
        await resultTask?.value
    }

    /// Shows the result a read answered, unless the panel moved on: another
    /// record, the list, a close, or a later read of the same detail.
    private func apply(_ result: TerminalToolLogRecord.Result, for index: Int, generation: UInt64) {
        guard !isStopped, generation == resultGeneration, shownIndex == index else { return }
        isLoadingResult = false
        shownResult = result
        resultTask = nil
        render()
    }

    /// Abandons the read in flight and releases the result the panel held.
    private func releaseResult() {
        resultGeneration &+= 1
        resultTask?.cancel()
        resultTask = nil
        isLoadingResult = false
        shownResult = nil
        detailRows = nil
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
            let record = displayedRecord(at: shownIndex)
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

    /// The record at `index` as its detail draws it: with the result the read
    /// answered, or with the row that says it is being read while it runs. A
    /// record that carries its own result (a test, or a reader that knew it)
    /// keeps it when the panel reads nothing.
    private func displayedRecord(at index: Int) -> TerminalToolLogRecord {
        let record = records[index]
        if let shownResult {
            return record.withResult(shownResult)
        }
        guard isLoadingResult, environment.resultLookup != nil else { return record }
        return record.withResult(.unavailable(Self.readingResultRow))
    }

    /// The rows of the detail of `record` at `width`, rendered again only when
    /// the record, its result, or the width changed.
    private func renderedDetail(_ record: TerminalToolLogRecord, index: Int, width: Int) -> [String] {
        if let detailRows, detailRows.index == index, detailRows.width == width, detailRows.result == record.result {
            return detailRows.rows
        }
        detailRenderCount += 1
        let rows = Self.bodyRows(record, width: width, standardErrorIsTerminal: environment.standardErrorIsTerminal)
        detailRows = DetailRows(index: index, width: width, result: record.result, rows: rows)
        return rows
    }

    // MARK: - Rows

    /// The list's entries: one row per record, its title
    /// (``styledTitle(_:standardErrorIsTerminal:)``), in the order of
    /// `records`. An entry's id is the index of its record.
    nonisolated static func choiceEntries(
        _ records: [TerminalToolLogRecord],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        records.enumerated().map { index, record in
            TerminalSubAgentDetailPanel.ChoiceEntry(
                id: String(index),
                title: styledTitle(record, standardErrorIsTerminal: standardErrorIsTerminal)
            )
        }
    }

    /// `record`'s title with the tool it names
    /// (``TerminalToolLogRecord/tool``) in the color of the tool names of the
    /// chat (`TerminalStyle.Tool.title`). The title as it is without a
    /// terminal, without a tool, or when no part of the title is the tool (a
    /// title cut before it ends).
    nonisolated static func styledTitle(_ record: TerminalToolLogRecord, standardErrorIsTerminal: Bool) -> String {
        guard standardErrorIsTerminal, let tool = record.tool, !tool.isEmpty else { return record.title }
        let separator = TerminalToolLogReader.titleSeparator
        var parts = record.title.components(separatedBy: separator)
        guard let index = parts.firstIndex(of: tool) else { return record.title }
        parts[index] = TerminalStyle.Tool.title + tool + TerminalStyle.reset
        return parts.joined(separator: separator)
    }

    /// The header of a record's detail: its title
    /// (``styledTitle(_:standardErrorIsTerminal:)``), in full (wrapped at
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
    ///
    /// A record with a result (``TerminalToolLogRecord/result``) has a section
    /// after the detail, set apart by a blank line: ``resultLabel`` (colored
    /// like the metadata labels), then the result's lines (highlighted as JSON
    /// when they open with `{` or `[`), or the reason it is not shown, muted.
    /// A record without one has no section.
    nonisolated static func bodyRows(
        _ record: TerminalToolLogRecord,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        let palette = TerminalMarkdownPalette.detected
        var rows = detailRows(record, width: width, palette: palette, standardErrorIsTerminal: standardErrorIsTerminal)
        if let result = record.result {
            rows += [""] + resultRows(
                result,
                width: width,
                palette: palette,
                standardErrorIsTerminal: standardErrorIsTerminal
            )
        }
        return rows
    }

    /// The rows of the record's detail alone (see ``bodyRows(_:width:standardErrorIsTerminal:)``).
    private nonisolated static func detailRows(
        _ record: TerminalToolLogRecord,
        width: Int,
        palette: TerminalMarkdownPalette,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        guard !record.detail.allSatisfy(\.isWhitespace) else { return [noDetailRow] }
        guard standardErrorIsTerminal else {
            return TerminalANSIText.wrapPreservingWhitespace(record.detail, width: width)
        }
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

    /// The result section of a detail, without its leading blank line: the
    /// ``resultLabel`` row, then the rows of `result`.
    private nonisolated static func resultRows(
        _ result: TerminalToolLogRecord.Result,
        width: Int,
        palette: TerminalMarkdownPalette,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let label = standardErrorIsTerminal ? styledMetadataLine(resultLabel, palette: palette) : resultLabel
        let lines: [String]
        switch result {
        case let .found(text):
            if text.allSatisfy(\.isWhitespace) {
                lines = [muted(emptyResultRow, standardErrorIsTerminal: standardErrorIsTerminal)]
            } else {
                let rows = text.components(separatedBy: "\n")
                if standardErrorIsTerminal, opensJSON(rows[...]) {
                    lines = rows.map { TerminalCodeBlockRenderer.renderLine($0, language: "json", palette: palette) }
                } else {
                    lines = rows
                }
            }
        case let .unavailable(reason):
            lines = reason.components(separatedBy: "\n").map {
                muted($0, standardErrorIsTerminal: standardErrorIsTerminal)
            }
        }
        return TerminalANSIText.wrapPreservingWhitespace(label, width: width)
            + lines.flatMap { TerminalANSIText.wrapPreservingWhitespace($0, width: width) }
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

    private nonisolated static func muted(_ text: String, standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(text)\(TerminalStyle.reset)" : text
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
        /// The result the rows were rendered with.
        let result: TerminalToolLogRecord.Result?
        let rows: [String]
    }
}
