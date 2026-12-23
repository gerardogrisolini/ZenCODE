//
//  ZenAppRuntime+WorktreeClosure.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Observation
import ToolCore
import ZenCODECore

extension ZenAppRuntime {
    // MARK: - Menu worktree closure

    /// Hold automatic quit even during the gap between a native window close
    /// and its last slot finishing teardown, before the dialog can open.
    package var hasPendingMenuWorktreeClosure: Bool {
        !usedMenuWorktrees.isEmpty || !menuWorktreeClosures.isEmpty
    }

    package var displayedWorktreeClosure: ZenWorktreeClosure? {
        if let worktreeClosure, worktreeClosure.isRequested, worktreeClosure.isRunning || isShutDown {
            return worktreeClosure
        }
        return menuWorktreeClosures.first ?? worktreeClosure.flatMap { $0.isRequested ? $0 : nil }
    }

    package var hasMenuWorktreeDialog: Bool { !isShutDown && !menuWorktreeClosures.isEmpty }

    package func requestLaunchWorktreeClosure() {
        guard let worktreeClosure, worktreeClosure.isPending else { return }
        worktreeClosure.request()
        showWorktreeClosure?()
    }

    /// A native close without a choice is Keep: discard the decision without
    /// running Git, but keep tracking the worktree if it is used again.
    package func dismissMenuWorktreeClosure(_ closure: ZenWorktreeClosure) {
        guard !closure.isRunning, menuWorktreeClosures.first === closure else { return }
        closure.dismissWithoutDecision()
        menuWorktreeClosures.removeFirst()
        // Only reopen after the native window has finished closing.
        Task { [weak self] in
            guard let self, self.displayedWorktreeClosure != nil else { return }
            self.showWorktreeClosure?()
        }
    }

    package func beginWorktreePreparation() -> Bool {
        guard !isShutDown, worktreeClosure?.isRunning != true,
              !menuWorktreeClosures.contains(where: \.isRunning) else { return false }
        worktreePreparations += 1
        return true
    }

    package func endWorktreePreparation() {
        worktreePreparations -= 1
        worktreeOperationDidEnd()
    }

    func worktreeOperationDidEnd() {
        guard worktreePreparations == 0, workspaceOpenings.isEmpty, sessionsClosing == 0 else { return }
        let waiting = worktreeOperationsDidEnd
        worktreeOperationsDidEnd.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    package func canOpenWorkspace(_ workspace: URL) -> Bool {
        canOpenWorkspace(at: Self.workspacePath(workspace))
    }

    func canOpenWorkspace(at path: String) -> Bool {
        !menuWorktreeClosures.contains {
            ($0.isPending || $0.isRunning) && Self.isInside(path, directory: Self.workspacePath($0.worktree.directory))
        }
    }

    /// Called at completion of session opening or teardown. Closing sessions
    /// stay in `windows` until their host slot and observer have stopped.
    func evaluateMenuWorktreeClosures() {
        guard !isShutDown, worktreeClosure?.isRunning != true else { return }
        let wasEmpty = menuWorktreeClosures.isEmpty
        for path in usedMenuWorktrees.sorted() {
            guard let worktree = menuWorktrees[path], !usesMenuWorktree(at: path) else { continue }
            usedMenuWorktrees.remove(path)
            let closure = ZenWorktreeClosure(
                worktree: worktree,
                shutdown: {},
                canModify: { [weak self] in
                    guard let self, !self.isShutDown, self.worktreePreparations == 0,
                          self.worktreeClosure?.isRunning != true else { return false }
                    return !self.usesMenuWorktree(at: path)
                }
            )
            closure.request()
            menuWorktreeClosures.append(closure)
        }
        if wasEmpty, !menuWorktreeClosures.isEmpty { showWorktreeClosure?() }
    }

    private func usesMenuWorktree(at path: String) -> Bool {
        windows.contains { Self.isInside(Self.workspacePath($0.workspace), directory: path) }
            || workspaceOpenings.keys.contains { Self.isInside($0, directory: path) }
            || pendingWorktreeWindows.keys.contains { Self.isInside($0, directory: path) }
            || workspaceWindows.contains {
                guard let window = $0.value, !window.isClosed, window.isAwaitingFirstSession else { return false }
                return Self.isInside(Self.workspacePath(window.workspace), directory: path)
            }
    }

    static func workspacePath(_ workspace: URL) -> String {
        workspace.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func isInside(_ workspace: String, directory: String) -> Bool {
        // Treat case-only differences as in use even on case-sensitive
        // volumes: a false positive is safer than removing an open checkout.
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        return workspace.caseInsensitiveCompare(directory) == .orderedSame
            || workspace.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil
    }

    package enum MenuWorktreeError: LocalizedError {
        case closing

        package var errorDescription: String? {
            "Finish the open Worktree dialog before opening this workspace."
        }
    }
}
