//
//  ZenWorktreeSessionSheet.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Asks for a worktree before opening a session in its workspace.
//

import Foundation
import SwiftUI
import ZenAppControls
import ZenAppSession
import ZenAppTheme
import ZenCODECore

/// Asks the name of the worktree of ``ZenWorkspaceWindow/worktreeRequest``,
/// prepares it, and opens a new session of the window in its folder.
struct ZenWorktreeSessionSheet: View {
    let runtime: ZenAppRuntime
    let window: ZenWorkspaceWindow
    @Bindable var request: ZenWorktreeSessionRequest
    @State private var blockedMessage: String?
    @State private var isSubmitting = false
    @FocusState private var nameIsFocused: Bool
    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Session with Worktree")
                .font(ZenFonts.title)
            Text(verbatim: "Enter the name of the worktree to create or reuse in \(request.repository.lastPathComponent).")
                .font(ZenFonts.text)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Worktree name", text: $request.name)
                .textFieldStyle(.plain)
                .font(ZenFonts.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .rect(cornerRadius: 10))
                .zenFieldFocused($nameIsFocused)
                .disabled(isSubmitting)
                .onSubmit { confirm() }
            if let error = blockedMessage ?? request.errorMessage {
                Text(error)
                    .font(ZenFonts.text)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                if isSubmitting { ProgressView().controlSize(.small) }
                Spacer()
                Button {
                    window.worktreeRequest = nil
                } label: {
                    Text("Cancel")
                        .font(ZenFonts.button)
                }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .disabled(isSubmitting)
                Button {
                    confirm()
                } label: {
                    Text("Create Session")
                        .font(ZenFonts.button)
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting || isNameBlank)
            }
        }
        .padding(24)
        .frame(width: 420)
        .interactiveDismissDisabled(isSubmitting)
        .onAppear { nameIsFocused = true }
    }

    private var isNameBlank: Bool {
        request.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The window still asks for this worktree.
    private var isCurrent: Bool {
        window.worktreeRequest === request && !window.isClosed && !window.closeRequested
    }

    private func confirm() {
        guard !isSubmitting, !isNameBlank else { return }
        isSubmitting = true
        Task { @MainActor in
            defer { isSubmitting = false }
            guard let workspace = await prepareWorktree() else { return }
            // The sheet closes first: the session may ask something as soon as
            // it opens. The window shows a failure to open it.
            window.worktreeRequest = nil
            await window.openNewSession(in: workspace)
        }
    }

    /// Prepares the worktree and tracks it for its closing; returns its
    /// folder, or `nil` when the sheet says why, or closed meanwhile.
    private func prepareWorktree() async -> URL? {
        guard isCurrent else { return nil }
        blockedMessage = nil
        guard runtime.beginWorktreePreparation() else {
            blockedMessage = "Wait for the current worktree operation to finish, then try again."
            return nil
        }
        defer { runtime.endWorktreePreparation() }
        let name = request.name
        guard let workspace = await request.confirm(), isCurrent, !runtime.isShutDown else { return nil }
        guard runtime.trackMenuWorktree(AgentWorktree(name: name, directory: workspace)) else {
            blockedMessage = "Finish the open Worktree dialog before opening this workspace."
            return nil
        }
        return workspace
    }
}
