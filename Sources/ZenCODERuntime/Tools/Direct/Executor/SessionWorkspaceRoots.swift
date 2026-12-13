//
//  SessionWorkspaceRoots.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The workspace roots a client added to a session, as the tool layer reads
//  them while the session's turn runs.
//

import Foundation

/// The directories a session works in besides its working directory, which a
/// client added with the standard ACP `additionalDirectories`.
///
/// The session's workspace is `[workingDirectory] + additionalDirectories`.
/// The working directory stays the main one: relative paths are still taken
/// from it, and the tool executor receives it with every call. The additional
/// directories travel apart, bound to the task of the turn the same way the
/// client's text file system (`ClientTextFileSystem.current`) and the turn's
/// identity (``AgentToolAuthorizationContext/turnID``) are, so no generation
/// client, backend, or session configuration has to carry them: they are
/// transient state of the live ACP session, never encoded in a saved session
/// or supplied by the model.
///
/// The value names the session it belongs to, and the executor honors it only
/// for a call of that same session. A delegated agent works in a private
/// session of its own, created inside a task that inherits this value; its
/// calls match no session here and keep the working directory alone as their
/// workspace, as they did before the client added any root.
///
/// The access is `package`: the ACP bridge (`ZenCODECore`) binds it and the
/// executor (`ZenCODERuntime`) reads it, and neither module's public API
/// changes.
package struct SessionWorkspaceRoots: Sendable, Equatable {
    /// The roots of the session whose turn is running, `nil` when the turn
    /// has none (every turn but an ACP session's with additional directories).
    @TaskLocal package static var current: SessionWorkspaceRoots?

    /// The session the roots belong to.
    package let sessionID: String
    /// The standardized absolute directories, the working directory not
    /// included.
    package let additionalDirectories: [URL]

    package init(sessionID: String, additionalDirectories: [URL]) {
        self.sessionID = sessionID
        self.additionalDirectories = additionalDirectories
    }

    /// The additional directories that apply to a tool call of `sessionID`:
    /// the bound ones when the call is of the session they belong to, none
    /// otherwise (a call without a session included), so a mismatch only ever
    /// narrows the workspace to the working directory.
    package static func additionalDirectories(forSessionID sessionID: String?) -> [URL] {
        guard let sessionID,
              let roots = current,
              roots.sessionID == sessionID else {
            return []
        }
        return roots.additionalDirectories
    }
}
