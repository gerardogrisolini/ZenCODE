//
//  CommandSandboxHelper.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//

import FeatureKit

/// Lets a program confine the commands of `local.exec` that the user has not
/// approved, which run in a sandbox of the system.
///
/// A program cannot confine a process it starts, only itself. So for each command
/// it starts itself again as the helper, which enters the sandbox and becomes the
/// command.
public enum CommandSandboxHelper {
    /// To be called first in the `main` of every program that uses `local.exec`,
    /// before it reads its configuration, writes anything, or creates a thread.
    /// Without this call there is no sandbox: the authorization handler is asked
    /// for every command, and without a handler every command runs unconfined.
    ///
    /// It returns only when the program was not started as the helper: the helper
    /// becomes the command, or ends without running it.
    public static func runIfRequested() {
        #if os(macOS) || os(Linux)
        FeatureProcessSandboxHelper.runIfRequested()
        #endif
    }
}
