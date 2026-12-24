//
//  DeclaredSupportDirectory.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  A directory a feature declares in the support directory, checked before the
//  backup leaves entries of it out or the cleanup deletes inside it.
//

import Foundation

/// A declared support directory whose every path passed the checks.
///
/// A declaration is all or nothing: one rule it breaks and it is ignored whole.
///
/// - Every path is relative and made of entry names: no leading, trailing or
///   doubled `/`, no `.` or `..`.
/// - Every entry name, of a path or on its own, is ASCII without control
///   characters: a name outside ASCII can be read by the file system as
///   another one.
/// - The directory is strictly below the support directory, and neither hidden
///   nor one the application keeps its own data in (see
///   ``reservedDirectoryNames``).
/// - The entry of the process lock and the excluded entries are single names,
///   directly inside the directory.
/// - The cleanup paths are inside the directory.
///
/// The checks are about the spelling only. Whoever deletes must also refuse a
/// path reached through a symbolic link, which could leave the directory.
package struct DeclaredSupportDirectory: Hashable, Sendable {
    /// Data the feature creates again when it needs it.
    package struct CleanupGroup: Hashable, Sendable {
        package let title: String
        package let detail: String
        /// The components of each path, relative to the declared directory.
        package let paths: [[String]]
    }

    /// The components of the path, relative to the support directory.
    package let components: [String]
    /// Run-time entries directly inside the directory that never enter a backup.
    package let archiveExcludedEntries: Set<String>
    /// While its owner is alive, nothing of the directory is deleted.
    package let processLock: SwiftFeatureHostDeclaration.ProcessLock?
    /// What the cleanup offers to delete, in menu order.
    package let cleanupGroups: [CleanupGroup]

    /// The top-level directories of the support directory that hold data of the
    /// application: a feature can declare neither one of them nor anything in it.
    static let reservedDirectoryNames: Set<String> = [
        SupportDirectoryArchive.featuresDirectoryName,
        SupportDirectoryArchive.retiredEmbeddingsDirectoryName,
        SwiftFeatureRuntime.supportSourceCheckoutDirectoryName,
        MemoryGraphLocation.directoryName,
        UsageStatisticsStore.directoryName,
        ProjectAgentSelectionStore.directoryName,
        SherpaOnnxVoiceInstallation.directoryName,
        ZenCRONInstallation.binDirectoryName,
        ZenCRONInstallation.workingDirectoryName,
        "app", // ZenAppInstallation, which only macOS compiles
        "ds4", // DS4EngineLibraryLocator
        "sessions", // TerminalSessionStore
        "skills", // PromptSkillCatalog
        "task-graphs", // SessionTaskGraphStore
        "worktrees" // AgentWorktreeManager
    ]

    package init?(_ declaration: SwiftFeatureHostDeclaration.SupportDirectory) {
        // Reserved names are compared without case: a case-insensitive file
        // system would otherwise open a reserved directory under another
        // spelling.
        guard let components = Self.components(ofRelativePath: declaration.path),
              let first = components.first,
              !first.hasPrefix("."),
              !Self.reservedDirectoryNames.contains(first.lowercased()),
              declaration.archiveExcludedEntries.allSatisfy(Self.isEntryName),
              declaration.processLock.map({ Self.isEntryName($0.entry) }) ?? true else {
            return nil
        }
        var cleanupGroups: [CleanupGroup] = []
        for group in declaration.cleanupGroups {
            var paths: [[String]] = []
            for path in group.paths {
                guard let pathComponents = Self.components(ofRelativePath: path) else {
                    return nil
                }
                paths.append(pathComponents)
            }
            cleanupGroups.append(CleanupGroup(title: group.title, detail: group.detail, paths: paths))
        }
        self.components = components
        self.archiveExcludedEntries = Set(declaration.archiveExcludedEntries)
        self.processLock = declaration.processLock
        self.cleanupGroups = cleanupGroups
    }

    /// The valid declarations among `declarations`, in the same order.
    package static func validated(
        _ declarations: [SwiftFeatureHostDeclaration.SupportDirectory]
    ) -> [DeclaredSupportDirectory] {
        declarations.compactMap(DeclaredSupportDirectory.init)
    }

    /// The directory under `supportDirectoryURL`.
    package func url(in supportDirectoryURL: URL) -> URL {
        components.reduce(supportDirectoryURL) {
            $0.appendingPathComponent($1, isDirectory: true)
        }
    }

    /// The entry names of `path`, or `nil` when it is not a relative path made
    /// of them. It splits the scalars, as the file system does: a `/` followed
    /// by a combining mark separates too.
    private static func components(ofRelativePath path: String) -> [String]? {
        let components = path.unicodeScalars
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0) }
        return components.allSatisfy(isEntryName) ? components : nil
    }

    /// Whether `name` names one entry of a directory, in ASCII. A NUL would
    /// cut the path short of what was checked; the other control characters
    /// have no use in a declaration.
    private static func isEntryName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && name.unicodeScalars.allSatisfy {
                $0.isASCII && $0 != "/" && $0.properties.generalCategory != .control
            }
    }
}
