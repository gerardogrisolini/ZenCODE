//
//  TerminalModalSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

/// A blocking input owner publishes presentation snapshots; it never owns a
/// second screen or writes cursor/erase commands over the persistent footer.
/// A full-screen session (`fullScreen`) is drawn by the primary screen on the
/// terminal's alternate screen (``TerminalPrimaryScreen/beginFullScreenModal()``).
final class TerminalModalSession {
    private let screen: TerminalPrimaryScreen
    private let ownsScreen: Bool
    private let id: UUID
    private let resizeSubscription: TerminalResizeCoordinator.Subscription
    private var resizeGeneration: UInt64
    private var isClosed = false

    var cancellationCheck: @Sendable () -> Bool { { [screen] in screen.isAppendOnly } }
    var isCancelled: Bool { screen.isAppendOnly }
    func accepted<Value>(_ value: Value) -> Value? {
        TerminalOutputSynchronization.withTransaction { screen.isAppendOnly ? nil : value }
    }

    /// - Parameters:
    ///   - injectedScreen: The screen to present on; the active one, or a
    ///     standalone overlay when there is none.
    ///   - fullScreen: The session's dialog takes the whole screen, on the
    ///     alternate screen of an active session's primary screen. A
    ///     standalone overlay already owns its screen: there it is a plain
    ///     dialog.
    init(screen injectedScreen: TerminalPrimaryScreen? = nil, fullScreen: Bool = false) {
        let resolvedScreen: TerminalPrimaryScreen
        let standalone: Bool
        if let active = injectedScreen ?? TerminalPrimaryScreen.active {
            resolvedScreen = active
            standalone = false
        } else {
            resolvedScreen = TerminalPrimaryScreen {
                TerminalOutputSynchronization.writeOverlay($0, to: AgentOutput.standardError)
            }
            standalone = true
            // Before/after an active chat session there is no owned primary
            // viewport to reconstruct. Keep the existing temporary alternate
            // overlay rather than erasing unknown shell/setup output.
            TerminalSignalRestoration.shared.setAlternateScreenActive(true, owner: ObjectIdentifier(resolvedScreen))
            TerminalOutputSynchronization.writeOverlay(
                "\u{1B}[?1049h\u{1B}[r\u{1B}[2J\u{1B}[H\u{1B}[?25l",
                to: AgentOutput.standardError
            )
            let geometry = TerminalCheckboxMenu.terminalGeometry()
            resolvedScreen.resizeStandalone(.init(rows: geometry.rows, columns: geometry.columns))
        }
        screen = resolvedScreen
        ownsScreen = standalone
        resizeSubscription = TerminalResizeCoordinator.shared.subscribe()
        resizeGeneration = TerminalResizeCoordinator.shared.currentGeneration()
        id = fullScreen && !standalone ? resolvedScreen.beginFullScreenModal() : resolvedScreen.beginModal()
    }

    func update(_ value: TerminalPrimaryScreen.Modal) {
        guard prepareUpdate() else { return }
        screen.updateModal(id, value: value)
    }

    /// Largest header scroll offset `value` accepts with the screen's current
    /// geometry and footer; `0` when its header is not scrollable.
    func headerScrollLimit(for value: TerminalPrimaryScreen.Modal) -> Int {
        screen.menuHeaderScrollLimit(for: value)
    }

    /// Rows and columns a dialog may fill without elision, from the screen's
    /// current geometry and footer; the whole screen for a full-screen
    /// session.
    func dialogViewport() -> (rows: Int, columns: Int) {
        screen.dialogViewport(for: id)
    }

    func updateDialog(_ value: TerminalDialogPresentation) {
        guard prepareUpdate() else { return }
        screen.updateDialog(id, value: value)
    }

    private func prepareUpdate() -> Bool {
        guard !isClosed else { return false }
        let generation = TerminalResizeCoordinator.shared.currentGeneration()
        if ownsScreen, generation != resizeGeneration {
            let geometry = TerminalCheckboxMenu.terminalGeometry()
            screen.resizeStandalone(.init(rows: geometry.rows, columns: geometry.columns))
        }
        resizeGeneration = generation
        return true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        resizeSubscription.cancel()
        screen.endModal(id)
        if ownsScreen {
            screen.stop()
            TerminalOutputSynchronization.writeOverlay(
                "\u{1B}[?1049l\u{1B}[?25h", to: AgentOutput.standardError
            )
            TerminalSignalRestoration.shared.setAlternateScreenActive(false, owner: ObjectIdentifier(screen))
        }
    }

    deinit { close() }
}
