//
//  DirectExecSandboxes.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//

import FeatureKit
import Foundation

/// The sandboxes of the commands that `local.exec` starts for one executor: one
/// for each session and the workspace it has.
///
/// The workspace is the one of the file tools
/// (``DirectToolExecutor/isInsideWorkspace(_:workingDirectory:additionalRoots:)``):
/// the working directory of the session and the roots its client added
/// (``SessionWorkspaceRoots``), never the directory a command asks to run in.
///
/// A sandbox resolves its paths when it is created, which is at the first command
/// of the session and not when the session starts. Each one is kept until the
/// session or the executor closes: created again for every command, it would
/// follow a link put meanwhile in the place of the workspace.
struct DirectExecSandboxes {
    private struct Key: Hashable {
        let sessionID: String?
        let workspacePaths: [String]
    }

    private var sandboxes: [Key: FeatureProcessSandbox] = [:]
    private let helperExecutable: URL?

    /// - Parameter helperExecutable: The one of ``FeatureProcessSandbox``, `nil`
    ///   but in the tests, which on Linux do not run in `zen`.
    init(helperExecutable: URL?) {
        self.helperExecutable = helperExecutable
    }

    /// The sandbox of a command of `sessionID`, whose working directory is
    /// `workingDirectory`.
    mutating func sandbox(sessionID: String?, workingDirectory: URL) -> FeatureProcessSandbox {
        let workspaceRoots = [workingDirectory]
            + SessionWorkspaceRoots.additionalDirectories(forSessionID: sessionID)
        let key = Key(sessionID: sessionID, workspacePaths: workspaceRoots.map(\.path))
        if let sandbox = sandboxes[key] {
            return sandbox
        }
        let sandbox = FeatureProcessSandbox(
            workspaceRoots: workspaceRoots,
            supportDirectory: AppStorageDirectory.appSupportDirectoryURL(),
            helperExecutable: helperExecutable
        )
        sandboxes[key] = sandbox
        return sandbox
    }

    mutating func remove(sessionID: String) {
        sandboxes = sandboxes.filter { $0.key.sessionID != sessionID }
    }

    mutating func removeAll() {
        sandboxes.removeAll()
    }
}
