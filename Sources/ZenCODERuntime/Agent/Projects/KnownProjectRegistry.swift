//
//  KnownProjectRegistry.swift
//  ZenCODE
//
//  Per-project record of the folders in which a session was opened: the
//  write side of the known projects.
//

import Foundation

/// Records the folders in which ZenCODE sessions were opened, per project, so
/// an agent that works above the projects (see
/// ``AgentProfileRole/worksAcrossProjects``) can know them.
///
/// The record lives in the support directory, next to the project's
/// ``ProjectAgentSelectionStore`` manifest and keyed by the same name-based
/// ``ProjectStorageKey``: `<support>/projects/<project key>/project.json`.
/// Two folders with the same name are the same project, so the file lists
/// each of their paths. It is written the same way `agents.json` is: pretty
/// printed with sorted keys, atomically replaced, default permissions.
///
/// Semantics:
/// - A path is written once: a session opened in a folder the file already
///   lists does not touch it.
/// - A file of a newer version is neither read nor overwritten; one that
///   cannot be decoded is replaced.
/// - Every path is the standardized path of the folder as the session
///   received it, with symbolic links left unresolved.
enum KnownProjectRegistry {
    static let currentVersion = 1
    static let manifestFilename = "project.json"

    /// On-disk representation of a project's known folders.
    struct Manifest: Codable, Equatable, Sendable {
        var paths: [String]
        var version: Int
    }

    /// Just the version, readable from a file whose other fields changed.
    private struct VersionProbe: Decodable {
        var version: Int
    }

    // MARK: - Location

    static func manifestURL(
        workingDirectory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(ProjectAgentSelectionStore.directoryName, isDirectory: true)
            .appendingPathComponent(
                ProjectStorageKey.key(for: workingDirectory),
                isDirectory: true
            )
            .appendingPathComponent(manifestFilename, isDirectory: false)
            .standardizedFileURL
    }

    // MARK: - Reading

    /// The paths a `project.json` records, as written. `nil` when the file is
    /// not one this version reads: it cannot be decoded or has another version.
    static func recordedPaths(in data: Data) -> [String]? {
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == currentVersion else {
            return nil
        }
        return manifest.paths
    }

    /// The standardized form of a recorded path, or `nil` when it is not an
    /// absolute path.
    static func standardizedPath(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    // MARK: - Registration

    /// Records the working directory of a session that was opened in it, and
    /// returns whether the file was written. Nothing is recorded for a role
    /// that works across projects or for a folder that is not eligible (see
    /// ``KnownProjectEligibility``), nor when the folder is already listed or
    /// the file comes from a newer version.
    @discardableResult
    static func register(
        workingDirectory: URL,
        role: AgentProfileRole?,
        fileManager: FileManager = .default
    ) throws -> Bool {
        if role?.worksAcrossProjects == true {
            return false
        }
        let directory = workingDirectory.standardizedFileURL
        guard KnownProjectEligibility(fileManager: fileManager)
            .isEligible(directory, fileManager: fileManager) else {
            return false
        }

        let url = manifestURL(workingDirectory: directory, fileManager: fileManager)
        var paths: [String] = []
        if let data = fileManager.contents(atPath: url.path) {
            if let recorded = recordedPaths(in: data) {
                paths = recorded.compactMap(standardizedPath)
                guard !paths.contains(directory.path) else { return false }
            } else if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
                      probe.version > currentVersion {
                return false
            }
        }
        paths.append(directory.path)

        let manifest = Manifest(paths: Set(paths).sorted(), version: currentVersion)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        return true
    }
}
