//
//  MemoryGraphLocation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Resolves where a workspace's MemoryEngine graph is persisted.
//

import Foundation

/// Resolves the on-disk location of the per-workspace memory graphs.
///
/// The graph is a machine-readable blob (it embeds float vectors), so it is
/// deliberately kept out of the workspace working tree and stored beside the
/// other ZenCODE state in the support directory. This honours
/// `ZENCODE_SUPPORT_DIRECTORY` and the `~/.zencode` default, including the
/// task-local override used by tests.
package enum MemoryGraphLocation {
    package static let directoryName = "memory"
    package static let graphFilename = "memory.graph.json"
    /// The folder of the graph an earlier version shared between workspaces. No
    /// session reads it any more, but it stays on disk until deleted.
    package static let legacyGlobalDirectoryName = "global"

    /// A workspace graph lives under the project's name-based key, so it
    /// follows a project whose folder is moved.
    static func graphDirectoryURL(
        for workspaceRootURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(ProjectStorageKey.key(for: workspaceRootURL), isDirectory: true)
    }

    static func graphURL(
        for workspaceRootURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        graphDirectoryURL(for: workspaceRootURL, fileManager: fileManager)
            .appendingPathComponent(graphFilename, isDirectory: false)
            .standardizedFileURL
    }
}
