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
    // MARK: - Menu worktrees

    /// The ZenCODE worktree whose folder is `folder`,
    /// `<support>/worktrees/<project key>/<name>/<repository folder name>`
    /// (`AgentWorktreeManager.directory(name:repositoryRoot:)`); `nil` for any
    /// other folder, also for one inside a worktree.
    static func worktree(at folder: URL) -> AgentWorktree? {
        let path = workspacePath(folder)
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        // A worktree keeps the folder name of its repository, so its own
        // folder gives the same project key.
        let name = directory.deletingLastPathComponent().lastPathComponent
        let expected = AgentWorktreeManager.directory(name: name, repositoryRoot: directory)
        guard workspacePath(expected) == path else { return nil }
        return AgentWorktree(name: name, directory: folder.standardizedFileURL)
    }

    /// Keeps the name and directory of `worktree`, so that the operator is
    /// asked what to do with it once the last session that uses it closed. The
    /// worktree of the launch already has a decision of its own.
    ///
    /// - Returns: `false`, with nothing kept, while its closing is being
    ///   decided (no session opens in it meanwhile) and after ``shutdown()``.
    @discardableResult
    package func trackMenuWorktree(_ worktree: AgentWorktree) -> Bool {
        let path = Self.workspacePath(worktree.directory)
        guard !isShutDown, canOpenWorkspace(at: path) else { return false }
        if worktreeClosure.map({ Self.workspacePath($0.worktree.directory) }) != path {
            menuWorktrees[path] = worktree
            if windows.contains(where: { Self.isInside(Self.workspacePath($0.workspace), directory: path) }) {
                usedMenuWorktrees.insert(path)
            }
        }
        return true
    }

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
