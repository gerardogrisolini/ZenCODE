//
//  ZenFolderPanel.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The panel that asks for a folder, and the Add Project command.
//

import AppKit
import Foundation
import ZenAppSession

/// The folder panel of Add Project.
@MainActor
enum ZenFolderPanel {
    /// Asks for one folder, starting at `startingAt` when there is one;
    /// `nil` on cancel.
    private static func choose(message: String, startingAt: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Open"
        panel.message = message
        if let startingAt {
            panel.directoryURL = startingAt
        }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Add Project: asks for a folder and adds it to `window`
    /// (``ZenWorkspaceWindow/addProject(_:)``). Nothing with a closed window,
    /// nor with one that closed or began to close while the panel was up.
    static func addProject(to window: ZenWorkspaceWindow) {
        guard !window.isClosed,
              let url = choose(
                  message: "Choose the project folder to add to this window.",
                  startingAt: window.newSessionWorkspace
              ),
              !window.isClosed, !window.isClosingWindow, !window.closeRequested else { return }
        Task { await window.addProject(url.standardizedFileURL) }
    }
}
