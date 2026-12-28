//
//  ZenSidebarProject.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  What the sidebar shows of one project, and the saved sessions of it that
//  are marked for deletion.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenCODECore

/// One project of the sidebar, with the lists its group shows, read once per
/// update of the sidebar.
struct ZenSidebarProject: Identifiable {
    let workspace: URL
    /// The standardized path of ``workspace``, which tells folders apart.
    let path: String
    /// Another project has a folder of the same name.
    let sharesName: Bool
    /// The sessions of the window of the project: in its folder, or in a
    /// ZenCODE worktree of its repository.
    let sessions: [ZenWindowSession]
    /// The saved sessions of the folder that the filter keeps.
    let saved: [ChatSavedSessionSummary]
    /// The session that deletes saved sessions of the folder: the selected one
    /// when it is one of ``sessions``, else the first open one of them.
    let deleter: ZenWindowSession?
    /// The window can remove the project now
    /// (``ZenWorkspaceWindow/canRemoveProject(_:)``).
    let canRemove: Bool

    var id: String { path }

    /// The help of what waits for a session that runs a line.
    static let busyHelp = "Wait for the current line to finish before managing sessions"

    /// Why the saved sessions of the project cannot be deleted now; `nil` when
    /// they can.
    @MainActor
    var deletionBlock: String? {
        guard let deleter else { return "Open a session in this project to delete its saved sessions" }
        return deleter.canManageSessions ? nil : Self.busyHelp
    }

    /// Why the project cannot be removed now; `nil` when it can.
    var removalBlock: String? {
        canRemove ? nil : "Close the sessions of this project and of its worktrees to remove it"
    }
}

/// Saved sessions of one project marked for deletion.
struct ZenSavedSessionSelection {
    /// The folder of the project.
    let workspace: URL
    var names: Set<String>

    /// The standardized path of ``workspace``.
    var path: String { workspace.standardizedFileURL.path }
}

/// `Delete (N)…`: asks to confirm the deletion of the selected saved sessions.
struct ZenDeleteSelectedButton: View {
    let selection: ZenSavedSessionSelection
    /// Why deletion is blocked (``ZenSidebarProject/deletionBlock``).
    let block: String?
    @Binding var pendingDeletion: ZenSavedSessionSelection?

    var body: some View {
        Button("Delete (\(selection.names.count))…", role: .destructive) {
            pendingDeletion = selection
        }
        .disabled(selection.names.isEmpty || block != nil)
        .help(block ?? "")
    }
}
