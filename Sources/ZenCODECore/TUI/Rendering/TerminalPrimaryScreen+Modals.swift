import Foundation
import ZenCODERuntime

extension TerminalPrimaryScreen {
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
                redrawAlternateScreen()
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
    func enterAlternateScreenIfReady() {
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
        alternateRows = nil
        TerminalSignalRestoration.shared.setAlternateScreenActive(false, owner: ObjectIdentifier(self))
        guard !disabled else { return }
        output("\u{1B}[?1049l")
        // Its tail is drawn again below, or unknown until anchored: the
        // terminal reflowed the restored main screen after a resize.
        shownSurfaces = nil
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
    /// autowrap. The cursor stays hidden. It is written on entering and for a
    /// new geometry, and records its rows (``alternateRows``) so that later
    /// updates write only what changed (``redrawAlternateScreen()``).
    func alternateFrame() -> String {
        alternateRows = nil
        guard let dialog = fullScreen?.dialog else { return "" }
        let rows = max(1, geometry.rows)
        let lines = dialog.visibleLines(columns: geometry.columns, capacity: rows)
        alternateRows = (geometry, lines)
        var sequence = ""
        for row in 1...rows {
            sequence += cup(row) + "\u{1B}[0m\u{1B}[2K" + (row <= lines.count ? lines[row - 1] : "")
        }
        return Self.alternateDrawing(sequence)
    }
    /// Draws the new dialog over the alternate screen: only the differences
    /// while its rows are known for the current geometry, the whole frame
    /// otherwise, also between a physical resize and its commit.
    private func redrawAlternateScreen() {
        guard let dialog = fullScreen?.dialog, let shown = alternateRows, shown.geometry == geometry,
              committedGeneration == resizeGeneration() else {
            output(alternateFrame())
            return
        }
        let lines = dialog.visibleLines(columns: geometry.columns, capacity: max(1, geometry.rows))
        let sequence = Self.alternateDiff(from: shown.lines, to: lines, geometry: geometry)
        alternateRows = (geometry, lines)
        if !sequence.isEmpty { output(sequence) }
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
}
