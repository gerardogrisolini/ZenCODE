//
//  ZenWindowScene.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The content of the app's window: the launch progress, the launch failure,
//  or the window itself once the runtime is up.
//

import AppKit
import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript

/// The root of the app's window, following the launcher's phase. Once the
/// operator is asked how to close the worktree of a `--worktree` launch (a
/// quit), it opens the Worktree window.
struct ZenWindowScene: View {
    /// The identifier of the window scene.
    static let id = "zen-workspace"

    let launcher: ZenAppLauncher
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch launcher.phase {
            case .launching:
                ZenLaunchingView()
            case let .failed(failure):
                ZenLaunchFailureView(failure: failure)
            case let .ready(runtime):
                ZenWindowRoot(launcher: launcher, runtime: runtime)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        // The text of a view that sets no font of its own.
        .font(ZenFonts.text)
        .tracking(ZenFonts.tracking)
        .environment(\.zenMarkdownRenderer, .zenMarkdownView)
        .environment(\.zenCodeHighlighter, .zenSyntaxHighlighter)
        .onAppear {
            launcher.start()
        }
        .onChange(of: launcher.readyRuntime?.worktreeClosure?.isRequested ?? false) { _, requested in
            if requested {
                openWindow(id: ZenWorktreeClosureWindow.id)
            }
        }
    }
}

/// The window while the runtime launches.
struct ZenLaunchingView: View {
    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(palette.accent)
            Text("Starting ZenCODE…")
                .font(ZenFonts.text)
                .foregroundStyle(palette.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("ZenCODE")
    }
}

/// The window when the runtime could not launch.
struct ZenLaunchFailureView: View {
    let failure: ZenAppLaunchFailure

    @Environment(\.zenPalette) private var palette

    /// The hint under the message of ``ZenAppLaunchFailure/startFailed(_:)``.
    nonisolated static let startFailedHint =
        "Run `zen --setup` in a terminal to set up ZenCODE, or `zen --doctor` to check it, then start the app again."

    /// The hint under the message of `failure`, if any: only a failed start
    /// has one. The message of ``ZenAppLaunchFailure/notConfigured(_:)``
    /// already asks to run `zen --setup`, the one of the keychain says what to
    /// do, and a wrong argument is shown alone.
    nonisolated static func hint(for failure: ZenAppLaunchFailure) -> String? {
        switch failure {
        case .startFailed:
            startFailedHint
        case .notConfigured, .secretsUnavailable, .invalidArguments:
            nil
        }
    }

    /// `hint` with its Markdown parsed and its commands in bold instead of
    /// `code`: SwiftUI would draw them in a monospaced font, not in the one of
    /// the app.
    nonisolated static func styledHint(_ hint: String) -> AttributedString {
        var text = (try? AttributedString(markdown: hint)) ?? AttributedString(hint)
        let commands = text.runs
            .filter { $0.inlinePresentationIntent?.contains(.code) == true }
            .map(\.range)
        for range in commands {
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(palette.failureMessage)
            Text(failure.message)
                .font(ZenFonts.text)
                .foregroundStyle(palette.failureMessage)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 560)
            if let hint = Self.hint(for: failure) {
                Text(Self.styledHint(hint))
                    .font(ZenFonts.small)
                    .foregroundStyle(palette.textMuted)
                    .multilineTextAlignment(.center)
            }
            Button {
                NSApp.terminate(nil)
            } label: {
                Text("Quit ZenCODE")
                    .font(ZenFonts.button)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("ZenCODE")
    }
}
