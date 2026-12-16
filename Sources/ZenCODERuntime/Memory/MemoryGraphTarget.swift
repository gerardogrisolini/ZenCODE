//
//  MemoryGraphTarget.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/10/26.
//
//  Names which MemoryEngine graph a memory operation addresses.
//

import Foundation

/// The persisted graph a memory operation reads from or writes to.
///
/// A session addresses the graph
/// ``forSession(profileID:role:workingDirectory:)`` resolves: the global graph
/// for the Assistant, the workspace graph of its working directory for every
/// other session. Both cases share the same store, registry, and on-disk
/// format: they differ only in the file they resolve to (see
/// `MemoryGraphLocation`).
public enum MemoryGraphTarget: Hashable, Sendable {
    /// The graph owned by one workspace, keyed by the project name of its root
    /// folder (see ``ProjectStorageKey``).
    case workspace(URL)
    /// The Assistant's graph: one per machine, independent of the working
    /// directory, so the Assistant keeps one memory inside and outside the
    /// projects.
    case global
}

extension MemoryGraphTarget {
    /// The graph of a session whose profile has `profileID` and `role`: the
    /// global graph for the Assistant
    /// (``AgentProfileStore/isAssistant(profileID:role:)``), the workspace
    /// graph of `workingDirectory` for every other session, custom `generic`
    /// profiles and sessions without a profile included.
    public static func forSession(
        profileID: String?,
        role: AgentProfileRole?,
        workingDirectory: URL
    ) -> MemoryGraphTarget {
        AgentProfileStore.isAssistant(profileID: profileID, role: role)
            ? .global
            : .workspace(workingDirectory.standardizedFileURL)
    }

    /// The graph of a session whose selected profile is `agent` (`nil`: no
    /// profile), as ``forSession(profileID:role:workingDirectory:)``.
    public static func forSession(
        agent: AgentProfile?,
        workingDirectory: URL
    ) -> MemoryGraphTarget {
        forSession(profileID: agent?.id, role: agent?.role, workingDirectory: workingDirectory)
    }
}
