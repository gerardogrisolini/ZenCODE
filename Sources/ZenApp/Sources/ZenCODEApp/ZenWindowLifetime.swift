//
//  ZenWindowLifetime.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Ties the sessions of the app's window to the NSWindow that shows them:
//  they open once and close when that window really closes, never when SwiftUI
//  only hides the content (a minimized or ordered-out window). It also tells
//  the runtime when that window becomes the key one, so the app's voice mode
//  follows its selected session.
//

import AppKit
import Foundation
import Observation
import SwiftUI
import ZenAppSession

/// The sessions of the app's window, from when it opens to when it closes: a
/// window that opens again has a lifetime of its own
/// (``ZenAppLauncher/windowDidAppear(runtime:)``).
///
/// ``open(runtime:workspace:)`` opens their ``ZenWorkspaceWindow`` once, and
/// its first session when the window has a folder. ``attach(to:)`` observes
/// `NSWindow.willCloseNotification` of the hosting window: when it fires every
/// session is closed, and one still opening is closed as soon as it opens. The
/// observer holds this object until the window closes, so the sessions are
/// closed even when SwiftUI tore the window's views down first.
///
/// It also observes `NSWindow.didBecomeKeyNotification` of the same window:
/// whenever the window becomes the key one, changes its selected session, or
/// opens its first session while already key, the runtime hears of it
/// (``ZenAppRuntime/windowDidBecomeActive(_:)``), so voice mode follows the
/// session the operator works in, and goes back to the selected one when Live
/// stops. The notification of the hosting NSWindow,
/// rather than SwiftUI's active state, says exactly when this window became
/// key, whether a click or the Window menu brought it forward, and keeps
/// firing while SwiftUI hides the content; a sheet or a panel that takes the
/// key status moves voice mode nowhere. The notification also reads the app's
/// projects again (``ZenProjectRegistry/reload()``) and its live models
/// (``ZenLiveModels/refresh()``).
@MainActor
@Observable
final class ZenWindowLifetime {
    /// The window's session container, once opening starts.
    private(set) var workspaceWindow: ZenWorkspaceWindow?
    /// The hosting window closed.
    @ObservationIgnored private(set) var isWindowClosed = false
    /// Runs first when the hosting window closes, once, before the sessions
    /// close.
    @ObservationIgnored var onWindowWillClose: (@MainActor () -> Void)?

    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var closeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var keyObserver: (any NSObjectProtocol)?
    /// The runtime the sessions opened in, told when the window becomes key.
    @ObservationIgnored private var runtime: ZenAppRuntime?

    init() {}

    /// Makes the window's ``ZenWorkspaceWindow`` and opens its first session
    /// on `workspace`, if any, once. A failure is kept by
    /// ``ZenWorkspaceWindow/openFailure``.
    func open(runtime: ZenAppRuntime, workspace: URL?) {
        guard openTask == nil, !isWindowClosed else { return }
        self.runtime = runtime
        let workspaceWindow = ZenWorkspaceWindow(runtime: runtime, workspace: workspace)
        self.workspaceWindow = workspaceWindow
        workspaceWindow.selectionDidChange = { [weak self] _ in
            self?.windowDidBecomeKey()
        }
        workspaceWindow.bringToFront = { [weak self] in
            guard self?.bringToFront() == true else { return }
            NSApp.activate()
        }
        workspaceWindow.isUserTyping = { Self.isTyping(in: NSApp.keyWindow) }
        openTask = Task { @MainActor in
            await workspaceWindow.openFirstSession()
            // The window may have become key before its session opened, as
            // it usually does at launch.
            if self.window?.isKeyWindow == true {
                self.windowDidBecomeKey()
            }
        }
    }

    /// Returns once the first session opened, or could not; at once in a
    /// window without a folder.
    func waitForFirstSession() async {
        await openTask?.value
    }

    /// Observes the closing of `window`, the window that hosts the sessions,
    /// and when it becomes the key one.
    func attach(to window: NSWindow) {
        guard !isWindowClosed, window !== self.window else { return }
        stopObserving()
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                self.windowWillClose()
            }
        }
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                self.windowDidBecomeKey()
                // The projects, their saved sessions, and the configured
                // models may have changed while the window was not the key
                // one.
                Task { await self.runtime?.projects.reload() }
                self.runtime?.liveModels.refresh()
            }
        }
        if window.isKeyWindow {
            windowDidBecomeKey()
        }
    }

    /// The hosting window became the key one or changed its selection: voice
    /// mode follows its shown session from now on. Nothing before the first
    /// session opened and once the window closed.
    func windowDidBecomeKey() {
        guard !isWindowClosed, window?.isKeyWindow == true,
              let workspaceWindow, let runtime else { return }
        // With Live on screen the selected session too: voice mode stays on
        // Live and goes back to that one.
        for session in [workspaceWindow.selectedSession, workspaceWindow.shownSession].compactMap(\.self) {
            runtime.windowDidBecomeActive(session)
        }
    }

    /// The hosting window closes: ``onWindowWillClose`` runs, then every
    /// session closes, and one still opening closes when it opens.
    func windowWillClose() {
        guard !isWindowClosed else { return }
        isWindowClosed = true
        workspaceWindow?.beginSystemWindowClose()
        onWindowWillClose?()
        stopObserving()
        closeSessions()
    }

    /// Closes every session (``ZenWorkspaceWindow/close()``); the system
    /// window is already closing.
    func closeSessions() {
        guard let workspaceWindow else { return }
        Task { await workspaceWindow.close() }
    }

    /// Brings the hosting window forward, out of the Dock when it is
    /// minimized; `false` when there is none.
    func bringToFront() -> Bool {
        guard !isWindowClosed, let window else { return false }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// Whether a field of `window`, which may be a sheet, has text or a
    /// composition in progress. Every field of the app is a `TextField`, which
    /// is edited in the field editor of its window.
    static func isTyping(in window: NSWindow?) -> Bool {
        guard let editor = window?.firstResponder as? NSTextView, editor.isEditable else { return false }
        return editor.hasMarkedText() || !editor.string.isEmpty
    }

    private func stopObserving() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        if let keyObserver {
            NotificationCenter.default.removeObserver(keyObserver)
        }
        closeObserver = nil
        keyObserver = nil
        window = nil
    }
}

/// Hands the window that hosts it to `onWindow`, each time it moves into
/// one. It draws nothing and takes no clicks.
struct ZenWindowAccessor: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> ZenWindowAccessorView {
        let view = ZenWindowAccessorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: ZenWindowAccessorView, context: Context) {
        view.onWindow = onWindow
        if let window = view.window {
            onWindow(window)
        }
    }
}

/// The view of ``ZenWindowAccessor``.
final class ZenWindowAccessorView: NSView {
    var onWindow: (@MainActor (NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            onWindow?(window)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
