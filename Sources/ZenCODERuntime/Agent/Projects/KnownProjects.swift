//
//  KnownProjects.swift
//  ZenCODE
//
//  The projects ZenCODE knows: the folders in which sessions were opened.
//

import Foundation

/// A folder in which a ZenCODE session was opened.
public struct KnownProject: Sendable, Equatable {
    /// The project name: the name of the folder (see ``ProjectStorageKey``).
    public let name: String
    /// Standardized path of the folder, with symbolic links left unresolved.
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// The projects ZenCODE knows, read from the support directory.
///
/// A project is known when a session was opened in its folder (see
/// `KnownProjectRegistry`: `project.json`) or when it has a saved agent
/// selection (``ProjectAgentSelectionStore``: `agents.json`). Only folders
/// that still exist are listed, and never the support directory, a temporary
/// directory, or anything inside them.
public struct KnownProjects: Sendable, Equatable {
    /// Maximum number of projects listed; the rest are only counted.
    public static let defaultLimit = 100

    /// The projects, sorted by name case-insensitively, then by name, then by
    /// path, and capped to the limit.
    public let projects: [KnownProject]
    /// Number of further projects that were found but are not in ``projects``.
    public let omittedCount: Int

    public init(projects: [KnownProject], omittedCount: Int) {
        self.projects = projects
        self.omittedCount = omittedCount
    }

    // MARK: - Reading

    /// Reads the known projects from the support directory. A missing or
    /// unreadable registry yields an empty list; a `project.json` of a newer
    /// version or that cannot be decoded, and an `agents.json` that
    /// ``ProjectAgentSelectionStore/load(workspaceRootURL:fileManager:)`` would
    /// not accept, contribute nothing. Nothing is modified.
    public static func load(
        limit: Int = defaultLimit,
        fileManager: FileManager = .default
    ) -> KnownProjects {
        let all = allProjects(fileManager: fileManager)
        let kept = max(limit, 0)
        return KnownProjects(
            projects: Array(all.prefix(kept)),
            omittedCount: max(all.count - kept, 0)
        )
    }

    /// Every known project, with no limit, in the order of ``projects``.
    static func allProjects(fileManager: FileManager = .default) -> [KnownProject] {
        let projectsDirectory = AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(ProjectAgentSelectionStore.directoryName, isDirectory: true)
        let entries = (try? fileManager.contentsOfDirectory(atPath: projectsDirectory.path)) ?? []

        var recordedPaths: [String] = []
        for entry in entries {
            let directory = projectsDirectory.appendingPathComponent(entry, isDirectory: true)
            if let data = fileManager.contents(
                atPath: directory
                    .appendingPathComponent(KnownProjectRegistry.manifestFilename).path
            ), let paths = KnownProjectRegistry.recordedPaths(in: data) {
                recordedPaths += paths
            }
            if let data = fileManager.contents(
                atPath: directory
                    .appendingPathComponent(ProjectAgentSelectionStore.manifestFilename).path
            ), let manifest = try? JSONDecoder().decode(
                ProjectAgentSelectionStore.Manifest.self,
                from: data
            ), manifest.version == ProjectAgentSelectionStore.currentVersion {
                recordedPaths.append(manifest.workspacePath)
            }
        }

        let eligibility = KnownProjectEligibility(fileManager: fileManager)
        var seenPaths = Set<String>()
        var projects: [KnownProject] = []
        for recordedPath in recordedPaths {
            guard let path = KnownProjectRegistry.standardizedPath(recordedPath),
                  seenPaths.insert(path).inserted,
                  eligibility.isEligible(URL(fileURLWithPath: path), fileManager: fileManager) else {
                continue
            }
            projects.append(KnownProject(
                name: ProjectStorageKey.projectName(forPath: path),
                path: path
            ))
        }
        return projects.sorted { lhs, rhs in
            let lhsKey = lhs.name.lowercased()
            let rhsKey = rhs.name.lowercased()
            if lhsKey != rhsKey { return lhsKey < rhsKey }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.path < rhs.path
        }
    }

    // MARK: - Resolution

    /// The known projects a reference names: every one when it is a name
    /// (folders with the same name are the same project), at most one when it
    /// is a path, none when it matches nothing. Every known project is
    /// considered, not only those ``load(limit:fileManager:)`` lists.
    ///
    /// The reference is trimmed and a leading `~` is expanded.
    /// - One that starts with `/` is a path: it is compared with the
    ///   standardized path of each project, a trailing `/` ignored, and only
    ///   when none is equal with the paths after resolving symbolic links.
    /// - Anything else is a name: the projects with exactly that name, and
    ///   only when there is none the projects whose name differs just by case.
    /// - A relative path, a reference with a `/` that does not start with
    ///   one, never matches.
    public static func matches(
        for reference: String,
        fileManager: FileManager = .default
    ) -> [KnownProject] {
        matches(for: reference, in: allProjects(fileManager: fileManager))
    }

    static func matches(for reference: String, in projects: [KnownProject]) -> [KnownProject] {
        var reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if reference == "~" || reference.hasPrefix("~/") {
            reference = NSString(string: reference).expandingTildeInPath
        }
        guard !reference.isEmpty else { return [] }

        if reference.hasPrefix("/") {
            let path = URL(fileURLWithPath: reference).standardizedFileURL.path
            let exact = projects.filter { $0.path == path }
            if !exact.isEmpty { return exact }
            let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return projects.filter {
                URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == resolvedPath
            }
        }
        guard !reference.contains("/") else { return [] }

        let name = reference.precomposedStringWithCanonicalMapping
        let exact = projects.filter { $0.name == name }
        if !exact.isEmpty { return exact }
        let lowercasedName = name.lowercased()
        return projects.filter { $0.name.lowercased() == lowercasedName }
    }

    /// The single known project a reference names (see
    /// ``matches(for:fileManager:)``).
    ///
    /// - Throws: ``KnownProjectResolutionError`` when nothing matches or when
    ///   several folders do.
    public static func resolve(
        _ reference: String,
        fileManager: FileManager = .default
    ) throws -> KnownProject {
        let matches = matches(for: reference, fileManager: fileManager)
        guard let first = matches.first else {
            throw KnownProjectResolutionError.notKnown(
                reference: reference.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        guard matches.count == 1 else {
            throw KnownProjectResolutionError.ambiguous(
                reference: reference.trimmingCharacters(in: .whitespacesAndNewlines),
                paths: matches.map(\.path)
            )
        }
        return first
    }
}

/// Why a reference does not name exactly one known project. The descriptions
/// are written for the model that gave the reference.
public enum KnownProjectResolutionError: LocalizedError, Equatable, Sendable {
    case notKnown(reference: String)
    case ambiguous(reference: String, paths: [String])

    public var errorDescription: String? {
        switch self {
        case let .notKnown(reference):
            return "'\(reference)' is not a known project. Use the name or the absolute path "
                + "of a folder in which a ZenCODE session was opened."
        case let .ambiguous(reference, paths):
            return "'\(reference)' matches more than one known project: "
                + paths.joined(separator: ", ")
                + ". Use the absolute path of the one you mean."
        }
    }
}
