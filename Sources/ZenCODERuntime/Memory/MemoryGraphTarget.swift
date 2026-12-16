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
/// Every session addresses the workspace graph of its working directory (see
/// `MemoryGraphLocation` for the file it resolves to).
public enum MemoryGraphTarget: Hashable, Sendable {
    /// The graph owned by one workspace, keyed by the project name of its root
    /// folder (see ``ProjectStorageKey``).
    case workspace(URL)
}
