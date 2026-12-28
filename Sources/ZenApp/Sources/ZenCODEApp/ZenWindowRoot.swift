//
//  ZenWindowRoot.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The app's window: opens its first session when it appears, closes the
//  sessions when the window closes, and lays out the sidebar and the
//  conversation on screen, a session's or Live's, or what stands for it
//  without a session.
//

import AppKit
import Foundation
import SwiftUI
import ZenAppControls
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript
import ZenCODECore

/// The app's window once the runtime is up. Its sessions live as long as the
/// NSWindow (``ZenWindowLifetime``): hiding the content (a minimized or
/// ordered-out window) keeps them. The launcher owns that lifetime, since
/// SwiftUI keeps the state of this view when the window closes and opens
/// again, while its sessions start anew.
///
/// After a `--worktree` launch, closing the window opens the Worktree window
/// (``ZenWorktreeClosureWindow``) to ask how to close the worktree before the
/// app quits.
struct ZenWindowRoot: View {
    let launcher: ZenAppLauncher
    let runtime: ZenAppRuntime

    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let lifetime = launcher.windowLifetime
        let workspaceWindow = lifetime.workspaceWindow
        let session = workspaceWindow?.shownSession
        let isShowingLive = workspaceWindow?.isShowingLive == true
        // Live works in the home folder, which is no project to name.
        let folder = isShowingLive ? nil : session?.workspace ?? workspaceWindow?.workspace
        content(window: workspaceWindow, session: session)
            .navigationTitle(isShowingLive ? "Live" : session?.sessionTitle ?? "ZenCODE")
            .navigationSubtitle(folder.map(Self.abbreviatedPath(of:)) ?? "")
            .focusedSceneValue(\.zenWindowSession, session)
            .focusedSceneValue(\.zenWorkspaceWindow, workspaceWindow)
            .background {
                ZenWindowAccessor { window in
                    lifetime.attach(to: window)
                }
            }
            .onAppear {
                let show = openWindow
                runtime.showWorktreeClosure = { show(id: ZenWorktreeClosureWindow.id) }
                launcher.windowDidAppear(runtime: runtime)
            }
            .sheet(item: Binding(
                get: { workspaceWindow?.worktreeRequest },
                set: { workspaceWindow?.worktreeRequest = $0 }
            )) { request in
                if let workspaceWindow {
                    ZenWorktreeSessionSheet(runtime: runtime, window: workspaceWindow, request: request)
                }
            }
            .onChange(of: workspaceWindow?.closeRequested ?? false) { _, requested in
                guard requested else { return }
                dismissWindow()
            }
    }

    @ViewBuilder
    private func content(window: ZenWorkspaceWindow?, session: ZenWindowSession?) -> some View {
        if let window {
            ZenSessionWindow(runtime: runtime, window: window, session: session)
        } else {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The workspace path with the home folder abbreviated to `~`, without a
    /// trailing slash.
    static func abbreviatedPath(of workspace: URL) -> String {
        ZenTranscriptText.abbreviatedPath(workspace.standardizedFileURL.path)
    }
}

/// The detail of a window with no session when one could not open.
struct ZenWindowOpenFailureView: View {
    /// The folder that could not open, shown under the message when there is
    /// one.
    let workspace: URL?
    let message: String

    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 32))
                .foregroundStyle(palette.failureMessage)
            Text(message)
                .font(ZenFonts.text)
                .foregroundStyle(palette.failureMessage)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let workspace {
                Text(ZenWindowRoot.abbreviatedPath(of: workspace))
                    .font(ZenFonts.text)
                    .foregroundStyle(palette.textMuted)
                    .textSelection(.enabled)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The split view of a window: the projects and their sessions in the
/// sidebar, with Live above them; in the detail the conversation of the
/// session on screen, else the progress while Live starts, why no session
/// could open, the progress while one opens or while the last one closes with
/// the window, or ``ZenProjectsPlaceholderView``.
///
/// With a session it presents the pending requests over any tab as sheets of
/// the window, except the menus, which are a popover over the composer
/// (``ZenBottomChrome``), or over the toolbar button that launched their
/// command (``ZenWindowToolbar``), and the stop question as an alert
/// (``ZenStopQuestionAlert``).
struct ZenSessionWindow: View {
    let runtime: ZenAppRuntime
    let window: ZenWorkspaceWindow
    /// The session on screen (``ZenWorkspaceWindow/shownSession``); `nil` when
    /// there is none.
    let session: ZenWindowSession?

    @Environment(\.zenPalette) private var palette

    var body: some View {
        NavigationSplitView {
            ZenSessionSidebar(runtime: runtime, window: window, session: window.selectedSession)
                .navigationSplitViewColumnWidth(min: 200, ideal: 300, max: 380)
        } detail: {
            detail
        }
    }

    @ViewBuilder
    private var detail: some View {
        // One branch for every session, so switching sessions keeps the
        // identity of the conversation view.
        if let session {
            ZenConversationScreen(session: session)
                .zenPendingRequests(session.presentedRequest) { requestID, answer in
                    session.answer(requestID, with: answer)
                }
                .modifier(ZenStopQuestionAlert(session: session))
        } else if window.isShowingLive {
            ProgressView("Starting Live…")
                .controlSize(.large)
                .tint(palette.accent)
                .foregroundStyle(palette.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let openFailure = window.openFailure {
            ZenWindowOpenFailureView(workspace: window.openFailureWorkspace, message: openFailure)
        } else if window.isAwaitingFirstSession || window.isOpeningSession || window.isClosingLastSession {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZenProjectsPlaceholderView(window: window)
        }
    }
}

extension FocusedValues {
    /// The session on screen in the key window, for the menu bar commands.
    @Entry var zenWindowSession: ZenWindowSession?
    /// The session container of the key window, for New Session and Add
    /// Project.
    @Entry var zenWorkspaceWindow: ZenWorkspaceWindow?
}
