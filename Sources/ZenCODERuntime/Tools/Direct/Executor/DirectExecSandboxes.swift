//
//  DirectExecSandboxes.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//

import FeatureKit
import Foundation
import Synchronization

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
    ///   but in the tests, which do not run in `zen`.
    init(helperExecutable: URL?) {
        self.helperExecutable = helperExecutable
    }

    /// The sandbox of a command of `sessionID`, whose working directory is
    /// `workingDirectory`, or `nil` when no command can be confined now: the
    /// settings turn the sandbox off
    /// (``AgentSettingsManifest/commandSandboxEnabled``), or the system has none
    /// that works. The diagnostic log gets each reason once for the process.
    mutating func usableSandbox(sessionID: String?, workingDirectory: URL) -> FeatureProcessSandbox? {
        guard AgentSettingsManifestStore.load()?.commandSandboxEnabled != false else {
            Self.log("commandSandboxEnabled is false in \(AgentSettingsManifestStore.settingsFilename).")
            return nil
        }
        let sandbox = sandbox(sessionID: sessionID, workingDirectory: workingDirectory)
        if let reason = sandbox.unavailabilityReason() {
            Self.log(reason)
            return nil
        }
        return sandbox
    }

    private static let loggedReasons = Mutex<Set<String>>([])

    private static func log(_ reason: String) {
        guard loggedReasons.withLock({ $0.insert(reason).inserted }) else { return }
        ZenLogger.warning(.diagnostics, "The commands of local.exec run without a sandbox. \(reason)")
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

/// What `Process` starts for a command of `local.exec`: the shell that runs it,
/// or the helper that becomes that shell in the sandbox.
struct DirectExecLaunch {
    let executableURL: URL
    let arguments: [String]
    /// `nil` is the one of this process.
    let environment: [String: String]?

    init(
        command: String,
        shellPath: String,
        environment: [String: String]?,
        sandbox: FeatureProcessSandbox?
    ) throws {
        let shell = URL(fileURLWithPath: shellPath)
        let shellArguments = ["-lc", command]
        if let sandbox {
            let launch = try sandbox.launch(executableURL: shell, arguments: shellArguments)
            executableURL = launch.executableURL
            arguments = launch.arguments
            self.environment = FeatureProcessSandbox.launchEnvironment(environment)
        } else {
            executableURL = shell
            arguments = shellArguments
            self.environment = environment
        }
    }
}
