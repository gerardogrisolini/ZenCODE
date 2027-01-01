//  Created by Gerardo Grisolini on 30/05/26.
//
// TerminalPrimaryScreen.swift
import Foundation
import Synchronization
import ZenCODERuntime

/// Owns ONLY the reserved tail. Transcript output uses native LF/DECSTBM
/// scrolling; resize never clears or replays transcript/history. All state and
/// terminal writes are serialized by TerminalOutputSynchronization. The one
/// full-screen modal (``beginFullScreenModal()``) is drawn on the alternate
/// screen, which hides the main screen and its tail until it ends. What is
/// already on screen is not written again where it can be told apart: an
/// unchanged tail while appending, unchanged rows of the full-screen modal.
final class TerminalPrimaryScreen: @unchecked Sendable {
    struct Geometry: Equatable, Sendable { var rows: Int; var columns: Int }
    struct Modal: Equatable, Sendable {
        var title: String
        /// Descriptive lines drawn in the body, below the title (for example
        /// the explanation of a prompt).
        var help: [String]
        var lines: [TerminalCheckboxMenu.RenderedMenuLine]
        var focusedIndex: Int
        var input: String? = nil
        var inputCursor: Int? = nil
        /// Non-selectable context lines (for example a summary table) drawn
        /// inside the menu frame between the help text and the items, so they
        /// stay visible even when a standalone menu owns the alternate screen.
        var header: [String] = []
        /// First header row shown when the header is taller than its share of
        /// the frame. Always clamped while rendering.
        var headerScrollOffset: Int = 0
        /// Whether the header table, not the item list, currently has control.
        var headerFocused: Bool = false
        /// Label drawn in the top border (`╭─ Label ───╮`), in the border
        /// colour: where the menu or prompt was opened from. `nil` draws the
        /// plain border. A `title` equal to it is not repeated in the body.
        var frameTitle: String? = nil
        /// Key-help lines of a menu (`↑/↓ move · Enter select · Esc/Q cancel`).
        /// Without a frame title they follow `help` in the body; with one they
        /// are drawn in the bottom border, on the right (`╰─── Keys ─╯`).
        var keys: [String] = []
    }
    enum Presentation: Equatable, Sendable {
        case menu(Modal)
        case dialog(TerminalDialogPresentation)
    }
    struct Anchor: Equatable, Sendable {
        var screenID: UUID
        var revision: UInt64
    }
    /// Output held until the tail can be drawn again, run in order.
    enum QueuedOperation {
        case text(String)
        /// Rows of the owned tail, counted by the caller for `columns` columns.
        case removal(rows: Int, columns: Int)
    }
    private static let registered = Mutex<TerminalPrimaryScreen?>(nil)
    static var active: TerminalPrimaryScreen? { registered.withLock { $0 } }
    private let id = UUID()
    let output: @Sendable (String) -> Void
    let reports: TerminalCursorReport
    let resizeGeneration: @Sendable () -> UInt64
    private var fileDescriptor: Int32?
    var geometry = Geometry(rows: 24, columns: 100)
    var footerRows = 0
    private var footer = ""
    var reservedRows = 0
    var modals: [(id: UUID, value: Presentation?)] = [] { didSet { modalsRevision &+= 1 } }
    /// Bumped by every mutation of `modals`: identifies the presentation a
    /// memoized modal sequence was drawn from without comparing its contents.
    var modalsRevision: UInt64 = 0
    /// Last `modalSequence()` output with the inputs it was drawn from.
    var modalMemo: (key: ModalKey, sequence: String)?
    /// Advances whenever the owned tail stops being what an earlier receipt
    /// described: new output, a removal, append-only, or reflowed text.
    var revision: UInt64 = 0
    var installed = false
    var standalone = false
    var cursorRow = 1
    private var stream = TerminalStreamingText()
    var seenResize: UInt64
    /// Physical generation of the latest committed footer/geometry.
    var committedGeneration: UInt64
    var queryGeneration: UInt64?
    var queuedOutput: [QueuedOperation] = []
    var disabled = false
    private var lastAppendOnlyInput: String?
    private var draft: (text: String, cursor: Int)?
    private var subscription: TerminalResizeCoordinator.Subscription?
    /// The full-screen modal (``beginFullScreenModal()``), drawn on the
    /// terminal's alternate screen rather than in the reserved tail; its
    /// dialog is `nil` until the first presentation.
    var fullScreen: (id: UUID, dialog: TerminalDialogPresentation?)?
    /// `ESC[?1049h` was written for ``fullScreen`` and not undone yet: the
    /// main screen is hidden, with its cursor saved where `park()` left it.
    var isAlternateScreenActive = false
    /// A geometry was committed while the alternate screen was up: the main
    /// screen is anchored again when the full-screen modal ends.
    var alternateScreenSawNewGeometry = false
    /// The rows on the alternate screen, from the first, with the geometry
    /// they were drawn for; `nil` when they are not known.
    var alternateRows: (geometry: Geometry, lines: [String])?
    /// The ``surfaces()`` bytes on the main screen; `nil` when they are not
    /// known to be there.
    var shownSurfaces: String?
    var chromeTop: Int { max(2, min(geometry.rows, geometry.rows - reservedRows + 1)) }
    private var height: Int { chromeTop - 1 }
    var isAppendOnly: Bool { TerminalOutputSynchronization.withTransaction { disabled } }
    /// The receipt for the owned tail as it is now; `nil` while there is none.
    /// A pending resize keeps it: only a change of columns reflows the rows
    /// above the tail, and ``commitFooter(geometry:reservedRows:sequence:rebuild:)``
    /// records that in ``revision``.
    var validReceipt: Anchor? { TerminalOutputSynchronization.withTransaction {
        guard installed, !disabled, !isAlternateScreenActive else { return nil }
        return Anchor(screenID: id, revision: revision)
    } }
    /// A resize still waits for its cursor report, or for the commit that
    /// requests one.
    private var isResizePending: Bool {
        queryGeneration != nil || seenResize != resizeGeneration()
    }

    convenience init(output: @escaping @Sendable (String) -> Void) {
        self.init(reports: .shared, output: output)
    }
    init(reports: TerminalCursorReport,
         resizeGeneration: @escaping @Sendable () -> UInt64 = { TerminalResizeCoordinator.shared.physicalGeneration() },
         output: @escaping @Sendable (String) -> Void) {
        self.output = output
        self.reports = reports
        self.resizeGeneration = resizeGeneration
        let generation = resizeGeneration()
        self.seenResize = generation
        self.committedGeneration = generation
    }

    func prepareSession() {
        TerminalOutputSynchronization.withTransaction {
            // A restart may arrive before stop/the debounced resize callback.
            // Flush the old session before resetting any ownership state.
            if installed || queryGeneration != nil || !queuedOutput.isEmpty { stop() }
            fullScreen = nil
            isAlternateScreenActive = false
            alternateRows = nil
            shownSurfaces = nil
            disabled = false
            installed = false
            queryGeneration = nil
            modals.removeAll()
            stream = TerminalStreamingText()
            seenResize = resizeGeneration()
            lastAppendOnlyInput = nil
            reports.beginSession()
        }
    }
    func rememberInput(text: String, cursorIndex: Int) {
        TerminalOutputSynchronization.withTransaction {
            draft = (text, cursorIndex)
            showAppendOnlyInput(text: text, cursorIndex: cursorIndex)
        }
    }

    func handles(_ handle: FileHandle) -> Bool {
        guard let fileDescriptor else { return false }
        return handle.fileDescriptor == fileDescriptor
            || TerminalWidth.sharesTerminalCursor(first: fileDescriptor, second: handle.fileDescriptor) == true
    }
    func activate(fileDescriptor: Int32) {
        TerminalOutputSynchronization.withTransaction {
            self.fileDescriptor = fileDescriptor
            Self.registered.withLock { $0 = self }
            TerminalSignalRestoration.shared.setPrimaryScreenActive(true, owner: ObjectIdentifier(self))
            reports.beginSession()
            TerminalOutputSynchronization.installWriter { [weak self] text, handle in
                guard let self, self.handles(handle) else { return false }
                self.append(text)
                return true
            }
            subscription = TerminalResizeCoordinator.shared.subscribe { [weak self] in
                self?.noteResize()
            }
        }
    }
    func deactivate() {
        subscription?.cancel(); subscription = nil
        let removed = Self.registered.withLock { value -> Bool in
            guard value === self else { return false }
            value = nil
            return true
        }
        if removed { TerminalOutputSynchronization.installWriter(nil) }
        TerminalSignalRestoration.shared.setPrimaryScreenActive(false, owner: ObjectIdentifier(self))
    }
    private func noteResize() {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled else { return }
            // Behind the full-screen modal no anchor is resolved until it
            // ends, and its frame is drawn whole for each geometry: the keys
            // keep reaching it, and leaving it suspends them if the main
            // screen still has to be anchored.
            if seenResize != resizeGeneration(), !isAlternateScreenActive { reports.suspendInput() }
            // A query in flight is superseded, not failed: completeAnchor
            // discards its reply and then queries the committed geometry once.
        }
    }

    func commitFooter(geometry: Geometry, reservedRows: Int, sequence: String, rebuild: Bool = false) {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled else { return }
            // Always record the latest geometry, even while a query is in
            // flight. That query writes nothing until its reply is consumed.
            let oldTop = chromeTop
            let changedGeometry = self.geometry != geometry
            // The terminal reflows the text above the tail for new columns.
            if self.geometry.columns != geometry.columns { revision &+= 1 }
            self.geometry = geometry
            footerRows = min(max(0, reservedRows), max(0, geometry.rows - 2))
            footer = sequence.replacingOccurrences(of: "\u{1B}7", with: "")
                .replacingOccurrences(of: "\u{1B}8", with: "")
            self.reservedRows = footerRows + modalRowCount()
            committedGeneration = resizeGeneration()
            if !installed {
                installed = true
                // Allocate blank rows by native scrolling before touching them.
                // Unknown shell/setup output is never erased.
                cursorRow = height
                output("\u{1B}[?6l\u{1B}[r\u{1B}[\(geometry.rows);1H"
                    + String(repeating: "\r\n", count: self.reservedRows + 1)
                    + margins + surfaces() + park())
                return
            }
            if isAlternateScreenActive {
                // The main screen is hidden: its chrome is only recorded, and
                // after a resize it is anchored when the full-screen modal
                // ends. The alternate screen is never reflowed, so the frame
                // there is just drawn again for the new geometry.
                if rebuild || changedGeometry {
                    alternateScreenSawNewGeometry = true
                    output(alternateFrame())
                }
                return
            }
            if !standalone && (rebuild || changedGeometry || seenResize != resizeGeneration()) {
                requestAnchor()
            } else if queryGeneration == nil {
                relocateChrome(from: oldTop)
                enterAlternateScreenIfReady()
            }
        }
    }

    func requestAnchor() {
        guard !disabled, queryGeneration == nil else { return }
        let generation = resizeGeneration()
        queryGeneration = generation
        // request only arms the demultiplexer. It never reads or acquires the
        // raw-input lock, and this transaction is NOT held while waiting.
        guard reports.request(completion: { [weak self] result in
            self?.completeAnchor(result, generation: generation)
        }) else {
            enterAppendOnly(reason: "cursor report unavailable")
            return
        }
        output("\u{1B}[6n")
    }

    private func completeAnchor(_ result: Result<TerminalCursorReport.Position, TerminalCursorReport.Failure>, generation: UInt64) {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled, queryGeneration == generation else { return }
            if isAlternateScreenActive {
                // Not expected: no query is written while the alternate screen
                // is up, and it is entered only from an anchored main screen.
                // A reply could not describe the hidden main screen: it is
                // dropped, and leaving the full-screen modal queries again.
                queryGeneration = nil
                reports.resumeInput()
                return
            }
            if generation != resizeGeneration() {
                // Superseded by a physical resize. The reply describes an
                // intermediate geometry: discard it and keep input and output
                // held. Query again only now that this reply is consumed, and
                // only for a committed current geometry; otherwise the next
                // commitFooter queries. Any failure still fails closed.
                guard case .success = result else {
                    enterAppendOnly(reason: "cursor report failed or stale")
                    return
                }
                queryGeneration = nil
                reports.suspendInput()
                let requery = committedGeneration == resizeGeneration()
                if requery { requestAnchor() }
                return
            }
            guard case let .success(position) = result,
                  position.column == 1, position.row > 1, position.row <= geometry.rows,
                  geometry.rows > reservedRows + 1, geometry.columns > 1 else {
                enterAppendOnly(reason: "cursor report failed or stale")
                return
            }
            // The old chrome start is the only erase authority after reflow.
            // The blank gap above it has no wrap metadata. The final paragraph
            // itself was reflowed by the terminal, not by an application replay.
            let gap = parkedGap
            cursorRow = max(1, position.row - gap)
            let positionInLine = stream.position(columns: geometry.columns)
            let end = stream.finalPosition(columns: geometry.columns)
            cursorRow -= max(0, end.row - positionInLine.row)
            guard cursorRow > 0 else { enterAppendOnly(reason: "cursor anchor outside viewport"); return }
            seenResize = generation
            queryGeneration = nil
            reports.resumeInput()
            relocateChrome(from: position.row, afterResize: true)
            flushQueuedOutput()
            enterAlternateScreenIfReady()
        }
    }
    private var parkedGap = 1

    func relocateChrome(from oldTop: Int, afterResize: Bool = false) {
        // The main screen is hidden behind the full-screen modal, which
        // draws it again when it ends.
        guard !disabled, !isAlternateScreenActive else { return }
        if oldTop == chromeTop, !afterResize {
            output(surfaces() + park())
            return
        }
        var sequence = cup(oldTop) + "\u{1B}[0J"
        if cursorRow >= chromeTop {
            let amount = cursorRow - height
            sequence += "\u{1B}[1;\(oldTop - 1)r" + cup(oldTop - 1)
                + String(repeating: "\r\n", count: amount)
            cursorRow = max(1, cursorRow - amount)
        }
        // With unchanged columns the owned rows stay the ones just above
        // `cursorRow`, so receipts stay valid, also after a resize: growing the
        // chrome scrolls the transcript by the same rows `cursorRow` moves, and
        // shrinking it moves neither. New columns reflow the text, and
        // `commitFooter` has invalidated the receipts for them.
        output(sequence + margins + surfaces() + park())
    }

    /// The receipt is captured INSIDE the write transaction. A later diagnostic
    /// invalidates it instead of becoming part of a caller's owned tail.
    @discardableResult
    func append(_ text: String) -> Anchor? {
        TerminalOutputSynchronization.withTransaction {
            guard !text.isEmpty else { return validReceipt }
            revision &+= 1
            perform(.text(text))
            return validReceipt
        }
    }

    /// Runs `operation`, or holds it in order while the tail cannot be drawn.
    /// It never advances ``revision``: a receipt given for held output stays
    /// valid once that output runs.
    private func perform(_ operation: QueuedOperation) {
        if disabled {
            if case let .text(text) = operation { output(text) }
            return
        }
        if isAlternateScreenActive {
            // Held behind the full-screen modal, run when it ends.
            queuedOutput.append(operation)
            return
        }
        if isResizePending {
            reports.suspendInput()
            queuedOutput.append(operation)
            return
        }
        switch operation {
        case let .text(text):
            write(text)
        case let .removal(rows, columns):
            // Skipped when the rows are no longer where the caller counted
            // them: the text that follows goes below them.
            guard columns == geometry.columns, canErase(rows: rows) else { return }
            erase(rows: rows)
        }
    }

    /// Runs the held operations. Another resize meanwhile holds the remaining
    /// ones again, in the same order.
    func flushQueuedOutput() {
        let pending = queuedOutput
        queuedOutput.removeAll(keepingCapacity: true)
        for operation in pending { perform(operation) }
    }

    private func write(_ text: String) {
        var sequence = "\u{1B}[?25l" + insertion() + stream.rendition
        for token in stream.tokens(text) {
            switch token {
            case let .rendition(value):
                stream.setRendition(value); sequence += value
            case .newline:
                sequence += "\r\n"
                cursorRow = min(height, cursorRow + 1)
                stream.newline()
            case .carriageReturn:
                sequence += "\r"; stream.carriageReturn(columns: geometry.columns)
            case .eraseToEndOfLine:
                // Forwarded only when it can paint the right edge without
                // erasing owned cells: under an active rendition (with the
                // default one it is a no-op on rows allocated blank), with
                // the cursor at the end of the unfinished paragraph, and
                // not in the delayed-wrap column, where the cursor still
                // sits on the last cell. It does not move the cursor.
                if !stream.rendition.isEmpty,
                   stream.index == stream.glyphs.count,
                   stream.position(columns: geometry.columns).column <= geometry.columns {
                    sequence += "\u{1B}[K"
                }
            case .tab:
                let count = 8 - (stream.position(columns: geometry.columns).column - 1) % 8
                for _ in 0..<count { appendGlyph(" ", sequence: &sequence) }
            case let .glyph(value): appendGlyph(value, sequence: &sequence)
            }
        }
        // The text scrolls inside the margins and cannot touch the tail,
        // so it is written again only when it changed. Without it the
        // reset below and the autowrap its last write left on still hold.
        let shown = shownSurfaces
        var tail = surfaces()
        if let shown, Self.sameBytes(shown, tail) { tail = "" }
        output(sequence + TerminalStyle.reset + "\u{1B}]8;;\u{1B}\\" + tail + park())
    }

    private func appendGlyph(_ text: String, sequence: inout String) {
        let before = stream.position(columns: geometry.columns)
        if let merged = stream.mergedGlyph(text) {
            let old = stream.glyphs[stream.index - 1]
            let start = stream.glyphPosition(at: stream.index - 1, columns: geometry.columns)
            sequence += cup(max(1, cursorRow - (before.row - start.row)), start.column)
                + "\u{1B}[\(max(1, old.width))X" + old.style + merged
            stream.replaceLast(with: merged, columns: geometry.columns)
        } else {
            sequence += text
            stream.put(text, columns: geometry.columns)
        }
        let after = stream.position(columns: geometry.columns)
        cursorRow = min(height, cursorRow + after.row - before.row)
    }
    private func insertion() -> String {
        let p = stream.position(columns: geometry.columns)
        if p.column > geometry.columns, stream.index > 0 {
            let glyph = stream.glyphs[stream.index - 1]
            // CUP clears delayed wrap. Repaint exactly the last owned grapheme
            // to restore it; never replay a row or a transcript fragment.
            return cup(cursorRow, max(1, p.column - glyph.width)) + glyph.style + glyph.text
        }
        return cup(cursorRow, p.column)
    }

    /// Removes the `rows` owned rows above the cursor, which the caller counted
    /// for `columns` columns. With a resize pending the removal is held in order
    /// with the transcript output, and checked again when it runs.
    @discardableResult
    func removeOwnedTail(rows: Int, columns: Int, expectedAnchor: Anchor? = nil) -> Bool {
        TerminalOutputSynchronization.withTransaction {
            guard let expectedAnchor, expectedAnchor == validReceipt, rows > 0 else { return false }
            if isResizePending {
                perform(.removal(rows: rows, columns: columns))
            } else {
                guard canErase(rows: rows) else { return false }
                erase(rows: rows)
            }
            revision &+= 1
            return true
        }
    }

    /// Only whole rows below the first cursor-reachable one, with no unfinished
    /// paragraph, can be erased.
    private func canErase(rows: Int) -> Bool { rows < cursorRow && stream.glyphs.isEmpty }

    private func erase(rows: Int) {
        cursorRow -= rows
        output(cup(cursorRow) + "\u{1B}[0J" + surfaces() + park())
    }

    /// Fail closed for all menu/consent consumers. Leave unknown reflowed bytes
    /// intact, notify by appending, and keep this latch until stop/new session.
    func enterAppendOnly(reason: String) {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled else { return }
            disabled = true
            queryGeneration = nil
            revision &+= 1
            reports.cancel()
            alternateRows = nil
            shownSurfaces = nil
            // The notice and the append-only input belong to the main screen.
            let leavesAlternateScreen = isAlternateScreenActive ? "\u{1B}[?1049l" : ""
            if isAlternateScreenActive {
                isAlternateScreenActive = false
                TerminalSignalRestoration.shared.setAlternateScreenActive(false, owner: ObjectIdentifier(self))
            }
            output(leavesAlternateScreen + appendOnlyStart
                + "[ZenCODE] Terminal layout disabled (\(reason)); menu cancelled. Draft preserved.\r\n\u{1B}[?25h")
            drainQueuedOutput()
            if let draft { showAppendOnlyInput(text: draft.text, cursorIndex: draft.cursor) }
        }
    }

    /// Append-only editor projection: visible, usable text input without a fixed
    /// footer or cursor erasure over concurrent output. The reducer still owns
    /// the draft, history, editing and submit semantics.
    func showAppendOnlyInput(text: String, cursorIndex: Int) {
        TerminalOutputSynchronization.withTransaction {
            guard disabled else { return }
            let index = text.index(text.startIndex, offsetBy: min(max(0, cursorIndex), text.count))
            let projection = "> " + String(text[..<index]) + "▏" + String(text[index...])
            guard projection != lastAppendOnlyInput else { return }
            lastAppendOnlyInput = projection
            output("\r\n" + projection + "\r\n")
        }
    }
    // CUP clamps to the terminal's CURRENT physical bounds. Reset origin mode
    // and margins first: geometry can be stale after reflow or during debounce.
    // LF from the clamped bottom allocates a fresh line without erasing history.
    private var appendOnlyStart: String {
        TerminalSignalRestoration.screenModesReset + TerminalSignalRestoration.bottomFreshLine
    }
    /// Leaving the owned layout writes the held text only: nothing is removed.
    private func drainQueuedOutput() {
        let pending = queuedOutput
        queuedOutput.removeAll(keepingCapacity: true)
        for case let .text(text) in pending { output(text) }
    }

    func stop() {
        TerminalOutputSynchronization.withTransaction {
            // The session ends on the main screen, where the transcript is.
            if isAlternateScreenActive {
                isAlternateScreenActive = false
                TerminalSignalRestoration.shared.setAlternateScreenActive(false, owner: ObjectIdentifier(self))
                output("\u{1B}[?1049l")
            }
            fullScreen = nil
            alternateRows = nil
            shownSurfaces = nil
            let hadQuery = queryGeneration != nil
            let stale = seenResize != resizeGeneration()
            // Disarm first so a synchronous cancel callback cannot render or
            // drain twice while shutdown owns the output transaction.
            queryGeneration = nil
            if installed, !disabled, !hadQuery, !stale, queuedOutput.isEmpty {
                output(cup(chromeTop) + "\u{1B}[0J\u{1B}[r" + cup(cursorRow) + "\u{1B}[?25h")
            } else if !disabled, hadQuery || stale || !queuedOutput.isEmpty {
                output(appendOnlyStart + "\u{1B}[?25h")
            } else { output("\u{1B}[r\u{1B}[?25h") }
            if hadQuery || stale { reports.cancel() }
            reports.resumeInput()
            drainQueuedOutput()
            installed = false
            deactivate()
        }
    }

    var margins: String { "\u{1B}[1;\(height)r" }
    func cup(_ row: Int, _ column: Int = 1) -> String { "\u{1B}[\(row);\(column)H" }
    func park() -> String {
        let position = stream.position(columns: geometry.columns)
        let end = stream.finalPosition(columns: geometry.columns)
        parkedGap = max(1, chromeTop - cursorRow - max(0, end.row - position.row))
        return cup(chromeTop) + "\u{1B}[?25l"
    }
    /// The footer and modal bytes, recorded as those on screen: every caller
    /// writes them, but ``write(_:)`` when they are there already.
    func surfaces() -> String {
        let sequence = "\u{1B}[?7l" + footer + modalSequence() + "\u{1B}[0m\u{1B}[?7h"
        shownSurfaces = sequence
        return sequence
    }
}
