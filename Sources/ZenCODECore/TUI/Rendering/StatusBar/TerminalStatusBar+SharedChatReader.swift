//
//  TerminalStatusBar+SharedChatReader.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ZenCODERuntime

extension TerminalStatusBar {
    /// Shows or refreshes the open shared-chat reader inside the existing
    /// bottom panel. No raw-input loop, terminal ownership, or alternate
    /// screen is involved, and closing the reader (``removeSharedChatReader(ownedBy:)``)
    /// leaves nothing on screen: there is no compact state any more.
    func setSharedChatReader(
        entries: [TerminalSharedChatReaderEntry],
        unreadCount: Int,
        selection: TerminalSharedChatReaderDock.Selection = .preserve,
        observationID: UUID? = nil
    ) {
        withOutputBatch {
            var dock = state.sharedChatReaderDock ?? TerminalSharedChatReaderDock()
            dock.replace(entries: entries, unreadCount: unreadCount, selection: selection)
            state.sharedChatReaderDock = dock
            if let observationID {
                state.sharedChatReaderObservationID = observationID
            }
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    /// Removes the reader when its observation is no longer active.
    func removeSharedChatReader() {
        removeSharedChatReader(ownedBy: nil)
    }

    /// Removes the reader, which draws nothing and reserves no row from now
    /// on, only when it still belongs to the terminating observer. This makes
    /// stream completion safe to handle directly from its producer, while a
    /// replacement attachment is concurrently installing its reader on this
    /// actor.
    func removeSharedChatReader(ownedBy observationID: UUID?) {
        withOutputBatch {
            if let observationID,
               state.sharedChatReaderObservationID != observationID {
                return
            }
            guard state.sharedChatReaderDock != nil || state.sharedChatReaderObservationID != nil else { return }
            state.sharedChatReaderDock = nil
            state.sharedChatReaderObservationID = nil
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    /// Authoritatively closes the active observation's reader on screen, after
    /// a resize or a suspended refresh installed it again; unlike the resize
    /// producer it is safe to run from the FIFO reconciliation.
    ///
    /// This intentionally does not call `sharedChatReaderCollapseHandler`.
    /// That handler is producer-to-FIFO delivery only, and notifying from the
    /// FIFO reconciliation would create a callback cycle.
    func closeSharedChatReader(ownedBy observationID: UUID) {
        withOutputBatch {
            guard state.sharedChatReaderObservationID == observationID,
                  state.sharedChatReaderDock != nil else {
                return
            }
            state.sharedChatReaderDock = nil
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }

    /// Installs the one-way delivery used when a productive resize makes an
    /// open reader impossible to display. The handler should enqueue work
    /// only; calling this actor back from it would create a resize callback
    /// loop.
    func setSharedChatReaderCollapseHandler(
        _ handler: (@Sendable (UUID?) async -> Void)?
    ) {
        sharedChatReaderCollapseHandler = handler
    }

    /// Opens the reader as one indivisible status-bar transaction.
    ///
    /// Viewport validation, state commit and repaint happen in a single actor
    /// operation with no suspension point between them, so a concurrent
    /// SIGWINCH resize is observed either entirely before or entirely after the
    /// commit and can no longer land between a separate "can expand" check and
    /// the write that depended on it.
    ///
    /// Returns `true` when opening committed a visible reader state. With
    /// messages, at least one payload row must be paintable before unread state
    /// may be consumed. With no messages, the `0 messages` header itself (or
    /// its minimum-height mode-row fallback) is the visible open state.
    @discardableResult
    func expandSharedChatReader(
        entries: [TerminalSharedChatReaderEntry],
        unreadCount: Int,
        selection: TerminalSharedChatReaderDock.Selection = .preserve,
        observationID: UUID? = nil,
        availableTranscriptGapRows: Int = 0
    ) -> Bool {
        withOutputBatch {
            let previousDock = state.sharedChatReaderDock
            let previousObservationID = state.sharedChatReaderObservationID
            var dock = previousDock ?? TerminalSharedChatReaderDock()
            dock.replace(entries: entries, unreadCount: unreadCount, selection: selection)
            state.sharedChatReaderDock = dock
            if let observationID {
                state.sharedChatReaderObservationID = observationID
            }
            // Measure the candidate layout rather than a previous one: this is
            // the geometry the commit below would paint. A pending resize is a
            // known-stale measurement whose render is suppressed. A populated
            // reader therefore needs payload space; an empty reader only needs
            // the input panel where its `0 messages` header is rendered. A
            // hidden bottom layout shows neither.
            let payloadRows = min(
                sharedChatReaderViewportRowsLocked(state: &state),
                dock.rows(width: statusBoxContentWidthLocked(state: &state)).count
            )
            let hasVisibleOpenState = entries.isEmpty
                ? state.inputPanelState != nil
                : payloadRows >= 1
            guard state.isStarted, !state.isResizePending, !state.isFooterHidden, hasVisibleOpenState else {
                state.sharedChatReaderDock = previousDock
                state.sharedChatReaderObservationID = previousObservationID
                return false
            }
            repaintSharedChatLayoutLocked(state: &state)
            return true
        }
    }

    func navigateSharedChatReader(_ action: TerminalSharedChatReaderAction) {
        withOutputBatch {
            guard var dock = state.sharedChatReaderDock else { return }
            let width = statusBoxContentWidthLocked(state: &state)
            dock.navigate(action, viewportRows: sharedChatReaderViewportRowsLocked(state: &state), width: width)
            state.sharedChatReaderDock = dock
            guard state.isStarted else { return }
            repaintSharedChatLayoutLocked(state: &state)
        }
    }
}
