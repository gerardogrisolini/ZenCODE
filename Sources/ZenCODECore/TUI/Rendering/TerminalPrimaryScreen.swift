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
/// screen, which hides the main screen and its tail until it ends.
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
    private enum Presentation: Equatable, Sendable {
        case menu(Modal)
        case dialog(TerminalDialogPresentation)
    }
    struct Anchor: Equatable, Sendable {
        var screenID: UUID
        var revision: UInt64
        var resizeGeneration: UInt64
    }
    private static let registered = Mutex<TerminalPrimaryScreen?>(nil)
    static var active: TerminalPrimaryScreen? { registered.withLock { $0 } }
    private let id = UUID()
    private let output: @Sendable (String) -> Void
    private let reports: TerminalCursorReport
    private let resizeGeneration: @Sendable () -> UInt64
    private var fileDescriptor: Int32?
    private var geometry = Geometry(rows: 24, columns: 100)
    private var footerRows = 0
    private var footer = ""
    private var reservedRows = 0
    private var modals: [(id: UUID, value: Presentation?)] = [] { didSet { modalsRevision &+= 1 } }
    /// Bumped by every mutation of `modals`: identifies the presentation a
    /// memoized modal sequence was drawn from without comparing its contents.
    private var modalsRevision: UInt64 = 0
    /// Last `modalSequence()` output with the inputs it was drawn from.
    private var modalMemo: (key: ModalKey, sequence: String)?
    private var revision: UInt64 = 0
    private var installed = false
    private var standalone = false
    private var cursorRow = 1
    private var stream = TerminalStreamingText()
    private var seenResize: UInt64
    /// Physical generation of the latest committed footer/geometry.
    private var committedGeneration: UInt64
    private var queryGeneration: UInt64?
    private var queuedOutput: [String] = []
    private var disabled = false
    private var lastAppendOnlyInput: String?
    private var draft: (text: String, cursor: Int)?
    private var subscription: TerminalResizeCoordinator.Subscription?
    /// The full-screen modal (``beginFullScreenModal()``), drawn on the
    /// terminal's alternate screen rather than in the reserved tail; its
    /// dialog is `nil` until the first presentation.
    private var fullScreen: (id: UUID, dialog: TerminalDialogPresentation?)?
    /// `ESC[?1049h` was written for ``fullScreen`` and not undone yet: the
    /// main screen is hidden, with its cursor saved where `park()` left it.
    private var isAlternateScreenActive = false
    /// A geometry was committed while the alternate screen was up: the main
    /// screen is anchored again when the full-screen modal ends.
    private var alternateScreenSawNewGeometry = false
    private var chromeTop: Int { max(2, min(geometry.rows, geometry.rows - reservedRows + 1)) }
    private var height: Int { chromeTop - 1 }
    var isAppendOnly: Bool { TerminalOutputSynchronization.withTransaction { disabled } }
    var anchor: Anchor { TerminalOutputSynchronization.withTransaction {
        Anchor(screenID: id, revision: revision, resizeGeneration: resizeGeneration())
    } }
    var validReceipt: Anchor? { usableAnchor }
    private var usableAnchor: Anchor? { TerminalOutputSynchronization.withTransaction {
        guard installed, !disabled, !isAlternateScreenActive, queryGeneration == nil,
              seenResize == resizeGeneration() else { return nil }
        return anchor
    } }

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
            reports.recordDiagnostic("screen.resize seen=\(seenResize) physical=\(resizeGeneration()) query=\(queryGeneration.map(String.init) ?? "none")")
            // Behind the full-screen modal no anchor is resolved until it
            // ends, and its frame is drawn whole for each geometry: the keys
            // keep reaching it, and leaving it suspends them if the main
            // screen still has to be anchored.
            if seenResize != resizeGeneration(), !isAlternateScreenActive { reports.suspendInput() }
            // A query in flight is superseded, not failed: completeAnchor
            // discards its reply and then queries the committed geometry once.
            revision &+= 1
        }
    }

    func commitFooter(geometry: Geometry, reservedRows: Int, sequence: String, rebuild: Bool = false) {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled else { return }
            // Always record the latest geometry, even while a query is in
            // flight. That query writes nothing until its reply is consumed.
            let oldTop = chromeTop
            let changedGeometry = self.geometry != geometry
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

    private func requestAnchor() {
        guard !disabled, queryGeneration == nil else { return }
        let generation = resizeGeneration()
        queryGeneration = generation
        reports.recordDiagnostic("screen.query generation=\(generation) rows=\(geometry.rows) columns=\(geometry.columns) reserved=\(reservedRows)")
        revision &+= 1
        // request only arms the demultiplexer. It never reads or acquires the
        // raw-input lock, and this transaction is NOT held while waiting.
        guard reports.request(completion: { [weak self] result in
            self?.completeAnchor(result, generation: generation)
        }) else {
            enterAppendOnly(reason: "cursor report unavailable")
            return
        }
        output("\u{1B}[6n")
        reports.recordDiagnostic("screen.query.written generation=\(generation)")
    }

    private func completeAnchor(_ result: Result<TerminalCursorReport.Position, TerminalCursorReport.Failure>, generation: UInt64) {
        reports.recordDiagnostic("screen.completion.wait generation=\(generation) result=\(result)")
        TerminalOutputSynchronization.withTransaction {
            reports.recordDiagnostic("screen.completion.locked generation=\(generation) physical=\(resizeGeneration()) query=\(queryGeneration.map(String.init) ?? "none") disabled=\(disabled) rows=\(geometry.rows) columns=\(geometry.columns) reserved=\(reservedRows)")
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
                reports.recordDiagnostic("screen.query.superseded generation=\(generation) physical=\(resizeGeneration()) committed=\(committedGeneration) requery=\(requery)")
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
            let pending = queuedOutput
            queuedOutput.removeAll(keepingCapacity: true)
            for text in pending { append(text) }
            enterAlternateScreenIfReady()
        }
    }
    private var parkedGap = 1

    private func relocateChrome(from oldTop: Int, afterResize: Bool = false) {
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
        output(sequence + margins + surfaces() + park())
        // Without a resize the owned tail keeps its geometry: growing the chrome
        // scrolls the transcript by the same rows `cursorRow` moves, and shrinking
        // it moves neither. The owned rows stay the ones just above `cursorRow`,
        // so receipts stay valid. After a resize the terminal reflowed the text
        // and they no longer are.
        if afterResize { revision &+= 1 }
    }

    /// The receipt is captured INSIDE the write transaction. A later diagnostic
    /// invalidates it instead of becoming part of a caller's owned tail.
    @discardableResult
    func append(_ text: String) -> Anchor? {
        TerminalOutputSynchronization.withTransaction {
            guard !text.isEmpty else { return usableAnchor }
            revision &+= 1
            if disabled { output(text); return nil }
            if isAlternateScreenActive {
                // Held behind the full-screen modal, written when it ends.
                queuedOutput.append(text)
                return nil
            }
            if queryGeneration != nil || seenResize != resizeGeneration() {
                reports.suspendInput()
                queuedOutput.append(text)
                return nil
            }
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
            output(sequence + TerminalStyle.reset + "\u{1B}]8;;\u{1B}\\" + surfaces() + park())
            return usableAnchor
        }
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

    @discardableResult
    func removeOwnedTail(rows: Int, expectedAnchor: Anchor? = nil) -> Bool {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled, let expectedAnchor, expectedAnchor == usableAnchor,
                  rows > 0, rows < cursorRow, stream.glyphs.isEmpty else { return false }
            cursorRow -= rows
            revision &+= 1
            output(cup(cursorRow) + "\u{1B}[0J" + surfaces() + park())
            return true
        }
    }

    @discardableResult func beginModal() -> UUID {
        TerminalOutputSynchronization.withTransaction {
            let id = UUID(); modals.append((id, nil)); return id
        }
    }
    /// Begins the full-screen modal: one dialog that takes the whole screen,
    /// drawn on the terminal's alternate screen (`ESC[?1049h`) instead of in
    /// the reserved tail. The `/subagent`, `/artifacts` and `/tools logs`
    /// panels use it.
    ///
    /// A modal as tall as the screen does not survive a resize in the main
    /// screen: the terminal reflows its rows below the parked cursor, pushes
    /// the cursor's own row into the scrollback and moves the cursor (to the
    /// end of the content on Terminal.app, to the top elsewhere), so the
    /// cursor report no longer marks where the chrome starts. The alternate
    /// screen is never reflowed and keeps no scrollback: a new geometry only
    /// draws the frame again. Meanwhile the main screen keeps the transcript
    /// and its chrome (the hidden footer reserves no row, so nothing lies
    /// below its parked cursor) and holds the transcript output; it is drawn
    /// again, anchored first after a resize, when the modal ends
    /// (``endModal(_:)``).
    ///
    /// The alternate screen is entered with the first presentation, and only
    /// from an anchored main screen (no cursor report in flight, no resize
    /// left to resolve), so the cursor it saves is the parked one. One
    /// full-screen modal at a time: a new one takes the place of the old.
    @discardableResult func beginFullScreenModal() -> UUID {
        TerminalOutputSynchronization.withTransaction {
            let id = UUID(); fullScreen = (id, nil); return id
        }
    }
    func updateModal(_ id: UUID, value: Modal) {
        updatePresentation(id, value: .menu(value))
    }
    func updateDialog(_ id: UUID, value: TerminalDialogPresentation) {
        TerminalOutputSynchronization.withTransaction {
            guard fullScreen?.id == id else {
                updatePresentation(id, value: .dialog(value))
                return
            }
            guard fullScreen?.dialog != value else { return }
            fullScreen?.dialog = value
            guard !disabled else { return }
            if isAlternateScreenActive {
                output(alternateFrame())
            } else {
                enterAlternateScreenIfReady()
            }
        }
    }
    private func updatePresentation(_ id: UUID, value: Presentation) {
        TerminalOutputSynchronization.withTransaction {
            guard !disabled, let index = modals.firstIndex(where: { $0.id == id }), modals[index].value != value else { return }
            let oldTop = chromeTop
            modals[index].value = value
            reservedRows = footerRows + modalRowCount()
            guard !isAlternateScreenActive, queryGeneration == nil, seenResize == resizeGeneration() else { return }
            relocateChrome(from: oldTop)
        }
    }
    func endModal(_ id: UUID) {
        TerminalOutputSynchronization.withTransaction {
            if fullScreen?.id == id {
                endFullScreenModal()
                return
            }
            guard let index = modals.firstIndex(where: { $0.id == id }) else { return }
            let oldTop = chromeTop
            modals.remove(at: index)
            reservedRows = footerRows + modalRowCount()
            guard !disabled, !isAlternateScreenActive, queryGeneration == nil,
                  seenResize == resizeGeneration() else { return }
            relocateChrome(from: oldTop)
        }
    }

    /// Enters the alternate screen for the full-screen modal and draws its
    /// frame, once the modal has a presentation and the main screen is
    /// anchored: no cursor report in flight and no resize left to resolve,
    /// so the cursor `ESC[?1049h` saves is the one `park()` left. Does
    /// nothing otherwise: the anchor that completes calls it again.
    private func enterAlternateScreenIfReady() {
        guard let fullScreen, fullScreen.dialog != nil, !isAlternateScreenActive,
              installed, !disabled, !standalone,
              queryGeneration == nil, seenResize == resizeGeneration() else { return }
        isAlternateScreenActive = true
        alternateScreenSawNewGeometry = false
        TerminalSignalRestoration.shared.setAlternateScreenActive(true, owner: ObjectIdentifier(self))
        output("\u{1B}[?1049h" + alternateFrame())
    }

    /// Ends the full-screen modal and gives the main screen back: leaving the
    /// alternate screen restores it with its parked cursor. Without a resize
    /// meanwhile it is as it was left: its margins (which the alternate
    /// screen shares) are set again, its chrome drawn, and the held output
    /// written. After a resize the terminal reflowed it, so it is anchored
    /// first, as after any resize, with the held output and the keys waiting
    /// for that anchor; nothing lies below its parked cursor, so the cursor
    /// report still marks where its chrome starts.
    private func endFullScreenModal() {
        fullScreen = nil
        guard isAlternateScreenActive else { return }
        isAlternateScreenActive = false
        TerminalSignalRestoration.shared.setAlternateScreenActive(false, owner: ObjectIdentifier(self))
        guard !disabled else { return }
        output("\u{1B}[?1049l")
        guard seenResize == resizeGeneration(), !alternateScreenSawNewGeometry else {
            reports.suspendInput()
            // Until the geometry of the last resize is committed, the next
            // commitFooter queries instead.
            if committedGeneration == resizeGeneration() { requestAnchor() }
            return
        }
        output(margins + surfaces() + park())
        let pending = queuedOutput
        queuedOutput.removeAll(keepingCapacity: true)
        for text in pending { append(text) }
    }

    /// The whole alternate screen of the full-screen modal: every row drawn,
    /// those below its dialog cleared, with full-screen margins and without
    /// autowrap. The cursor stays hidden.
    private func alternateFrame() -> String {
        guard let dialog = fullScreen?.dialog else { return "" }
        let rows = max(1, geometry.rows)
        let lines = dialog.visibleLines(columns: geometry.columns, capacity: rows)
        var sequence = "\u{1B}[?25l\u{1B}[r\u{1B}[?7l"
        for row in 1...rows {
            sequence += cup(row) + "\u{1B}[0m\u{1B}[2K" + (row <= lines.count ? lines[row - 1] : "")
        }
        return sequence + "\u{1B}[0m\u{1B}[?7h" + cup(1)
    }
    func resizeStandalone(_ size: Geometry) {
        TerminalOutputSynchronization.withTransaction {
            standalone = true
            geometry = size
            seenResize = resizeGeneration()
            reservedRows = modalRowCount()
            installed = true
            cursorRow = 1
            output("\u{1B}[r\u{1B}[2J\u{1B}[H" + surfaces() + park())
        }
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
    private func drainQueuedOutput() {
        let pending = queuedOutput
        queuedOutput.removeAll(keepingCapacity: true)
        pending.forEach(output)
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

    private var margins: String { "\u{1B}[1;\(height)r" }
    private func cup(_ row: Int, _ column: Int = 1) -> String { "\u{1B}[\(row);\(column)H" }
    private func park() -> String {
        let position = stream.position(columns: geometry.columns)
        let end = stream.finalPosition(columns: geometry.columns)
        parkedGap = max(1, chromeTop - cursorRow - max(0, end.row - position.row))
        return cup(chromeTop) + "\u{1B}[?25l"
    }
    private func surfaces() -> String { "\u{1B}[?7l" + footer + modalSequence() + "\u{1B}[0m\u{1B}[?7h" }
    /// Numbers shared by rendering and the scroll-limit query, so both always
    /// agree on how many rows the header and the items get.
    private struct MenuLayout {
        let fixed: [String]
        let items: [TerminalCheckboxMenu.RenderedMenuLine]
        let focusedIndex: Int
        let capacity: Int
        let itemCapacity: Int
        let header: TerminalCheckboxMenu.HeaderLayout
    }
    private func menuLayout(for modal: Modal) -> MenuLayout {
        let width = max(1, geometry.columns - 4)
        var items = modal.lines
        var focusedIndex = modal.focusedIndex
        if let input = modal.input {
            let marker = input.index(input.startIndex, offsetBy: min(max(0, modal.inputCursor ?? input.count), input.count))
            let prefix = (items.first?.text ?? "") + String(input[..<marker])
            let wrapped = TerminalANSIText.wrapPreservingWhitespace(prefix + "▏" + String(input[marker...]), width: width)
            focusedIndex = max(0, TerminalANSIText.wrapPreservingWhitespace(prefix + "▏", width: width).count - 1)
            items = wrapped.enumerated().map { .init(text: $0.element, itemIndex: $0.offset) }
        }
        let capacity = max(1, geometry.rows - footerRows - 4)
        let fixed = Self.menuFixedLines(
            title: modal.title, help: modal.help, keys: modal.keys, frameTitle: modal.frameTitle
        )
        let itemCapacity = max(1, capacity - fixed.count)
        // A header that does not fit scrolls inside a share of the rows; the
        // items keep the rest.
        let header = TerminalCheckboxMenu.headerLayout(
            modal.header,
            offset: modal.headerScrollOffset,
            itemLineCount: items.count,
            itemCapacity: itemCapacity
        )
        return MenuLayout(
            fixed: fixed, items: items, focusedIndex: focusedIndex,
            capacity: capacity, itemCapacity: itemCapacity, header: header
        )
    }
    /// The lines a menu shows above its items. Without a frame title they are
    /// the title, the help, the key help and a blank separator. With one, the
    /// body always opens with a blank line under the top border; the key help
    /// goes to the bottom border (see ``menuBottomBorder(keys:columns:)``);
    /// the title is left out when it is empty or the same as the frame title,
    /// which already shows it in the top border; and a blank separator follows
    /// the title and the help only when there is one of them.
    static func menuFixedLines(
        title: String,
        help: [String],
        keys: [String] = [],
        frameTitle: String?
    ) -> [String] {
        guard let frame = framedTitle(frameTitle) else { return [title] + help + keys + [""] }
        let shown = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = (shown.isEmpty || shown == frame ? [] : [title]) + help
        return [""] + (lines.isEmpty ? [] : lines + [""])
    }
    /// `frameTitle` without surrounding blanks, or `nil` when there is none:
    /// only a menu with a frame title draws labels in its borders.
    private static func framedTitle(_ frameTitle: String?) -> String? {
        let frame = frameTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return frame.isEmpty ? nil : frame
    }
    /// The top border of a menu frame `columns` wide. Plain (`╭───╮`) without a
    /// title, or with fewer than 6 columns, where a label does not fit; with one,
    /// `╭─ Title ───╮`, the title cut to fit. The whole line is in the border
    /// colour, the title included.
    static func menuTopBorder(title: String?, columns: Int) -> String {
        let border = TerminalStyle.Chrome.border, reset = TerminalStyle.reset
        let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !label.isEmpty, columns >= 6 else {
            return border + "╭" + String(repeating: "─", count: max(0, columns - 2)) + "╮" + reset
        }
        let fitted = TerminalCheckboxMenu.fitLine(label, width: columns - 5)
        let rule = String(repeating: "─", count: max(0, columns - TerminalANSIText.visibleWidth(fitted) - 5))
        return border + "╭─ " + fitted + " " + rule + "╮" + reset
    }
    /// The bottom border of a menu frame `columns` wide. Plain (`╰───╯`)
    /// without key help, or with fewer than 6 columns, where it does not fit;
    /// with it, the key help on the right, `╰─── Keys ─╯`, cut to fit. The
    /// whole line is in the border colour, the key help included.
    static func menuBottomBorder(keys: String?, columns: Int) -> String {
        let border = TerminalStyle.Chrome.border, reset = TerminalStyle.reset
        let label = keys?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !label.isEmpty, columns >= 6 else {
            return border + "╰" + String(repeating: "─", count: max(0, columns - 2)) + "╯" + reset
        }
        let fitted = TerminalCheckboxMenu.fitLine(label, width: columns - 5)
        let rule = String(repeating: "─", count: max(0, columns - TerminalANSIText.visibleWidth(fitted) - 5))
        return border + "╰" + rule + " " + fitted + " ─╯" + reset
    }
    /// Largest header scroll offset `modal` accepts with the current geometry
    /// and footer; `0` when the header is not scrollable.
    func menuHeaderScrollLimit(for modal: Modal) -> Int {
        TerminalOutputSynchronization.withTransaction {
            menuLayout(for: modal).header.scrollLimit
        }
    }
    /// Rows and columns a dialog may fill with the current geometry and
    /// footer: a ``TerminalDialogPresentation`` with at most `rows` lines, each
    /// at most `columns` wide, is shown whole, without the `…` elision. Same
    /// budget `dialogLines` applies. The full-screen modal `id`
    /// (``beginFullScreenModal()``) has the whole screen.
    func dialogViewport(for id: UUID? = nil) -> (rows: Int, columns: Int) {
        TerminalOutputSynchronization.withTransaction {
            if let id, fullScreen?.id == id { return (geometry.rows, geometry.columns) }
            return (max(0, geometry.rows - footerRows - 2), geometry.columns)
        }
    }
    private func modalLines() -> [String] {
        guard let presentation = modals.last?.value, case let .menu(modal) = presentation else { return [] }
        let layout = menuLayout(for: modal)
        let header = layout.header.lines
        let selected = TerminalCheckboxMenu.visibleItemLines(
            layout.items,
            focusedIndex: layout.focusedIndex,
            capacity: max(1, layout.itemCapacity - header.count)
        )
        return Array(layout.fixed.prefix(max(0, layout.capacity - selected.count - header.count))) + header + selected
    }
    private func dialogLines(_ dialog: TerminalDialogPresentation) -> [String] {
        dialog.visibleLines(columns: geometry.columns, capacity: max(0, geometry.rows - footerRows - 2))
    }
    private func modalRowCount() -> Int {
        guard let presentation = modals.last?.value else { return 0 }
        switch presentation {
        case .menu:
            return menuRowCount(lineCount: modalLines().count)
        case let .dialog(dialog):
            return dialogLines(dialog).count
        }
    }
    /// Rows a menu frame takes for `lineCount` content lines, borders
    /// included, within the rows the footer leaves.
    private func menuRowCount(lineCount: Int) -> Int {
        min(max(0, geometry.rows - footerRows - 2), lineCount + 2)
    }
    /// Every input of `modalSequence()`. The frame style is static and every
    /// layout helper is pure, so equal keys always draw the same bytes. The
    /// presentation is identified by `modalsRevision` rather than compared:
    /// `String ==` is canonical equivalence, so "é" would match "e\u{301}"
    /// and reuse the bytes drawn for another presentation.
    private struct ModalKey: Equatable {
        let modalsRevision: UInt64
        let geometry: Geometry
        let footerRows: Int
        let chromeTop: Int
    }
    /// Every write repaints the modal area. It is redrawn only when an input
    /// differs from the memoized key, so no mutation has to invalidate it.
    private func modalSequence() -> String {
        let key = ModalKey(modalsRevision: modalsRevision, geometry: geometry, footerRows: footerRows, chromeTop: chromeTop)
        if let modalMemo, modalMemo.key == key { return modalMemo.sequence }
        let sequence = drawnModalSequence()
        modalMemo = (key, sequence)
        return sequence
    }
    private func drawnModalSequence() -> String {
        guard let presentation = modals.last?.value else { return "" }
        switch presentation {
        case .menu:
            return menuSequence()
        case let .dialog(dialog):
            return dialogLines(dialog).enumerated().map {
                cup(chromeTop + $0.offset) + "\u{1B}[2K" + $0.element
            }.joined()
        }
    }
    private func menuSequence() -> String {
        let width = max(1, geometry.columns - 4)
        let border = TerminalStyle.Chrome.border, reset = TerminalStyle.reset
        let lines = modalLines()
        let frameTitle: String?
        let keys: String?
        if case let .menu(modal)? = modals.last?.value {
            frameTitle = modal.frameTitle
            // Only a framed menu moves its key help to the bottom border.
            keys = Self.framedTitle(modal.frameTitle) == nil ? nil : modal.keys.joined(separator: " · ")
        } else {
            frameTitle = nil
            keys = nil
        }
        let box = [Self.menuTopBorder(title: frameTitle, columns: geometry.columns)]
            + lines.map { border + "│" + reset + " " + TerminalCheckboxMenu.padded(TerminalCheckboxMenu.fitLine($0, width: width), width: width) + " " + border + "│" + reset }
            + [Self.menuBottomBorder(keys: keys, columns: geometry.columns)]
        return Array(box.suffix(menuRowCount(lineCount: lines.count))).enumerated().map { cup(chromeTop + $0.offset) + "\u{1B}[2K" + $0.element }.joined()
    }
}
