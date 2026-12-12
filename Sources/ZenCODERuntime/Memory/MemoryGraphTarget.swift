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
/// Every session addresses the workspace graph of its working directory. Both
/// cases share the same store, registry, and on-disk format: they differ only
/// in the file they resolve to (see `MemoryGraphLocation`).
public enum MemoryGraphTarget: Hashable, Sendable {
    /// The graph owned by one workspace, keyed by the project name of its root
    /// folder (see ``ProjectStorageKey``).
    case workspace(URL)
    /// The single graph shared by every workspace on the machine, independent
    /// of the current working directory. No session addresses it any longer:
    /// `<support>/memory/global/` stays on disk, neither read, written nor
    /// migrated, until the user deletes it.
    @available(*, deprecated, message: "No session addresses the global memory graph any longer: every session uses the workspace graph of its working directory. Use .workspace(_:).")
    case global
}

extension MemoryGraphTarget {
    /// The graph a session addresses: always the workspace graph of
    /// `workingDirectory`, whatever `profileRole` is.
    @available(*, deprecated, message: "Every session addresses the workspace graph of its working directory, whatever its role. Use .workspace(workingDirectory.standardizedFileURL).")
    public static func resolved(
        profileRole: AgentProfileRole?,
        workingDirectory: URL
    ) -> MemoryGraphTarget {
        .workspace(workingDirectory.standardizedFileURL)
    }
}
