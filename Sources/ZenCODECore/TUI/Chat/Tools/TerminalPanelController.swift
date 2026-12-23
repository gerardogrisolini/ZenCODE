//
//  TerminalPanelController.swift
//  ZenCODE
//
//  What the full-screen detail panels (the `/subagent` detail, `/tools logs`,
//  `/artifacts`, and `/memory`) do alike: the keys that move the focus of a list
//  and scroll a detail, the viewport checks, and the presentation of a frame.
//

import Foundation
import ZenCODERuntime

/// The part of a panel controller's `Environment` that draws and closes a panel.
protocol TerminalPanelEnvironment {
    /// The rows and columns of the panel's frame, read at every frame.
    var viewport: @ChatSessionActor () -> (rows: Int, columns: Int) { get }
    /// Shows a frame: exactly `viewport().rows` lines, each
    /// `viewport().columns` wide.
    var present: @ChatSessionActor (_ lines: [String]) -> Void { get }
    /// Whether the screen fell back to append-only output.
    var isCancelled: @ChatSessionActor () -> Bool { get }
    /// Called once when the controller closes itself.
    var onClosed: @ChatSessionActor (TerminalSubAgentDetailController.CloseReason) async -> Void { get }
    /// Waits for a duration; throws when its task is cancelled.
    var sleep: @Sendable (Duration) async throws -> Void { get }
    /// How often the viewport is compared with the last frame's.
    var viewportPollInterval: Duration { get }
    /// Subscribes `observer` to the terminal resize signals and returns the
    /// cancellation of the subscription.
    var subscribeResize: (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void) { get }
}

extension TerminalPanelEnvironment {
    @ChatSessionActor
    func makeViewportWatch() -> TerminalPanelViewportWatch {
        TerminalPanelViewportWatch(
            viewport: viewport,
            isCancelled: isCancelled,
            sleep: sleep,
            pollInterval: viewportPollInterval,
            subscribeResize: subscribeResize
        )
    }
}

@ChatSessionActor
protocol TerminalPanelController: AnyObject {
    associatedtype Environment: TerminalPanelEnvironment

    var environment: Environment { get }
    /// The panel as the last frame drew it.
    var panel: TerminalSubAgentDetailPanel { get set }
    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    var viewportWatch: TerminalPanelViewportWatch { get }
    /// `stop()` ran: the controller calls nothing from now on.
    var isStopped: Bool { get }
    /// The panel still reads what it shows: only closing acts.
    var isLoading: Bool { get }
    /// Whether a detail goes on following its end after the operator scrolls.
    var detailFollowsItsEnd: Bool { get }
    /// What the bottom border says now.
    var border: TerminalSubAgentDetailPanel.BorderStatus { get }

    func render()
    func stop()
}

extension TerminalPanelController {
    var isLoading: Bool { false }
    var detailFollowsItsEnd: Bool { false }

    /// Applies the keys every panel treats alike: while it loads only `Esc` and
    /// the list's `q` act, closing it; in a list ↑/↓ move the focus and stop at
    /// its ends; in a detail the scrolling keys scroll. Returns false for a key
    /// the controller still has to handle; every key after `stop()` is ignored.
    func handleShared(_ action: TerminalSubAgentDetailAction) async -> Bool {
        guard !isStopped else { return true }
        if isLoading {
            switch action {
            case .close, .closeList: await close(reason: .dismissed)
            default: break
            }
            return true
        }
        switch (panel.mode, action) {
        case (.choosing, .scrollUp), (.choosing, .focusPrevious):
            moveFocus(.focusPrevious)
        case (.choosing, .scrollDown), (.choosing, .focusNext):
            moveFocus(.focusNext)
        case (.showing, .scrollUp), (.showing, .scrollDown), (.showing, .pageUp), (.showing, .pageDown),
             (.showing, .top), (.showing, .bottom):
            panel.apply(action, frameRows: environment.viewport().rows)
            if !detailFollowsItsEnd { panel.isFollowing = false }
            render()
        default:
            return false
        }
        return true
    }

    private func moveFocus(_ action: TerminalSubAgentDetailAction) {
        let previousMode = panel.mode
        panel.apply(action, frameRows: environment.viewport().rows)
        if panel.mode != previousMode { render() }
    }

    /// Stops the controller, then reports `reason` through
    /// `Environment.onClosed`. Only the first call after the controller opened
    /// reports; a call after `stop()` does nothing.
    func close(reason: TerminalSubAgentDetailController.CloseReason) async {
        guard !isStopped else { return }
        stop()
        await environment.onClosed(reason)
    }

    /// Starts the viewport checks: a poll every
    /// `Environment.viewportPollInterval` and one at every resize signal.
    func watchViewport() {
        guard !isStopped else { return }
        viewportWatch.start(
            isActive: { [weak self] in self.map { !$0.isStopped } ?? false },
            layoutUnavailable: { [weak self] in await self?.close(reason: .layoutUnavailable) },
            redraw: { [weak self] in self?.render() }
        )
    }

    /// Draws the panel again for the current viewport: what changed is outside
    /// the panel's own data, the shared-chat badge of the bottom border. Does
    /// nothing after `stop()`.
    func redraw() {
        render()
    }

    /// Presents the panel for `viewport`, with ``border`` in its bottom border.
    func present(headerRows: [String], bodyRows: [String], viewport: TerminalPanelViewportWatch.Viewport) {
        panel.replace(headerRows: headerRows, bodyRows: bodyRows, frameRows: viewport.rows)
        environment.present(panel.frameLines(rows: viewport.rows, columns: viewport.columns, border: border))
    }
}
