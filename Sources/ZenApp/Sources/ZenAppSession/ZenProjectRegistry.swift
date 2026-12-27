//
//  ZenProjectRegistry.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The projects the app knows: the folders in which sessions were opened, and
//  the saved sessions of each.
//

import Foundation
import Observation
import ZenCODECore

/// The folders the app knows as projects, read from the per-project folders of
/// `<support>/projects`: the `paths` of each `project.json`, which
/// ``record(_:)`` writes, and the `workspacePath` of each `agents.json`
/// (``ProjectAgentSelectionStore``).
///
/// Only existing directories are listed, never the support directory, a
/// temporary directory, or anything inside them. Folders are told apart by
/// their standardized path, never by comparing URLs, which differ with and
/// without a trailing slash.
@MainActor
@Observable
public final class ZenProjectRegistry {
    /// `<support>/projects`, the directory of the app's registry.
    public static var defaultDirectoryURL: URL {
        AppStorageDirectory.appSupportDirectoryURL()
            .appending(path: ProjectAgentSelectionStore.directoryName, directoryHint: .isDirectory)
    }

    /// The known project folders, by project name, then by path.
    public private(set) var projects: [URL] = []
    /// The saved sessions of each project, by project name, as last read.
    private var savedSessionsByName: [String: [ChatSavedSessionSummary]] = [:]

    @ObservationIgnored private let directoryURL: URL
    /// The folders ``record(_:)`` accepted, each once, in the order first
    /// accepted. Every read takes them as candidates, so one whose file is
    /// still being written stays listed.
    @ObservationIgnored private var recordedPaths: [String] = []
    /// The latest read of the projects; an earlier one is discarded.
    @ObservationIgnored private var projectsRead = 0
    /// The last successful read of each saved-session store, by project name.
    @ObservationIgnored private var savedSessionStores: [String: SavedSessionStore] = [:]
    /// A read of the saved sessions runs, and another one was asked for.
    @ObservationIgnored private var isReadingSavedSessions = false
    @ObservationIgnored private var needsSavedSessionsRead = false
    /// The latest write of a `project.json`; each one waits for the one
    /// before it, since folders with the same name share the file.
    @ObservationIgnored private var latestWrite: Task<Void, Never>?

    private nonisolated static let manifestFilename = "project.json"
    private nonisolated static let manifestVersion = 1

    /// On-disk representation of `project.json`.
    private struct Manifest: Codable {
        var paths: [String]
        var version: Int
    }

    /// Just the version, readable from a file whose other fields changed.
    private struct VersionProbe: Decodable {
        var version: Int
    }

    /// The only field of `agents.json` the registry reads.
    private struct AgentSelectionPath: Decodable {
        var workspacePath: String
    }

    /// A `.session` file as its folder lists it: enough to tell that it
    /// changed without decoding it.
    private struct SessionFile: Equatable, Sendable {
        var name: String
        var size: Int?
        var modified: Date?
    }

    /// A read of the saved-session store of a project.
    private struct SavedSessionStore: Sendable {
        /// The files listed before they were decoded, so that a change made
        /// meanwhile is read the next time.
        var files: [SessionFile]
        var sessions: [ChatSavedSessionSummary]
    }

    /// - Parameter directoryURL: The folder of the per-project folders,
    ///   ``defaultDirectoryURL`` in the app.
    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    // MARK: - Projects

    /// Reads ``projects`` again, off the main actor, then their saved
    /// sessions.
    public func reload() async {
        projectsRead += 1
        let read = projectsRead
        let recordedBefore = recordedPaths.count
        let paths = await Self.readProjectPaths(in: directoryURL, recorded: recordedPaths)
        guard read == projectsRead else { return }
        // A folder first recorded during the read passed its checks in `record`.
        list(paths.union(recordedPaths.dropFirst(recordedBefore)))
        refreshSavedSessions()
    }

    /// Records a folder a session was opened in: it is listed at once, and
    /// added to its project's `project.json` off the main actor. A folder
    /// that cannot be a project is skipped.
    public func record(_ workspace: URL) {
        let path = workspace.standardizedFileURL.path
        guard Self.isProject(path, outside: Self.excludedRoots()) else { return }
        if !recordedPaths.contains(path) {
            recordedPaths.append(path)
        }
        if list(Set(projects.map(\.path)).union([path])) {
            refreshSavedSessions()
        }
        let file = directoryURL
            .appending(path: ProjectStorageKey.key(for: workspace), directoryHint: .isDirectory)
            .appending(path: Self.manifestFilename, directoryHint: .notDirectory)
        let previousWrite = latestWrite
        latestWrite = Task {
            await previousWrite?.value
            await Self.write(path, to: file)
        }
    }

    /// Lists the folders of the standardized `paths` as ``projects``, in
    /// order, assigning only a change; returns whether there was one.
    @discardableResult
    private func list(_ paths: Set<String>) -> Bool {
        let next = paths
            .map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
            .sorted { lhs, rhs in
                let order = ProjectStorageKey.projectName(for: lhs)
                    .localizedStandardCompare(ProjectStorageKey.projectName(for: rhs))
                return order == .orderedSame ? lhs.path < rhs.path : order == .orderedAscending
            }
        guard next.map(\.path) != projects.map(\.path) else { return false }
        projects = next
        return true
    }

    // MARK: - Saved sessions

    /// The saved sessions of the project of `workspace`, most recently saved
    /// first, as last read; empty when they were not read. They are kept by
    /// project name (``ProjectStorageKey``), as the store is, so folders with
    /// the same name list the same ones.
    public func savedSessions(in workspace: URL) -> [ChatSavedSessionSummary] {
        savedSessionsByName[ProjectStorageKey.projectName(for: workspace)] ?? []
    }

    /// Reads the saved sessions of every project again, off the main actor.
    /// One read runs at a time: the requests that arrive while it runs are
    /// served by one more after it, on the projects of that moment. A project
    /// whose store cannot be read keeps what was read before.
    public func refreshSavedSessions() {
        needsSavedSessionsRead = true
        guard !isReadingSavedSessions else { return }
        isReadingSavedSessions = true
        Task { [weak self] in
            while let next = self?.takeSavedSessionsRead() {
                let stores = await Self.readSavedSessions(of: next.workspaces, last: next.stores)
                self?.keep(stores)
            }
        }
    }

    /// The read asked for, on the projects of this moment; `nil`, which ends
    /// the reader, when nothing asked for one.
    private func takeSavedSessionsRead() -> (workspaces: [URL], stores: [String: SavedSessionStore])? {
        guard needsSavedSessionsRead else {
            isReadingSavedSessions = false
            return nil
        }
        needsSavedSessionsRead = false
        return (projects, savedSessionStores)
    }

    /// Keeps what a read returned, assigning only a change of the sessions.
    private func keep(_ stores: [String: SavedSessionStore]) {
        savedSessionStores = stores
        let next = stores.mapValues(\.sessions)
        if next != savedSessionsByName {
            savedSessionsByName = next
        }
    }

    // MARK: - Files

    /// The standardized paths of the folders that can be projects, among
    /// `recorded` and those the files under `directoryURL` list. A file that
    /// is missing or cannot be decoded is ignored.
    @concurrent
    private nonisolated static func readProjectPaths(
        in directoryURL: URL,
        recorded: [String]
    ) async -> Set<String> {
        let decoder = JSONDecoder()
        var listed = recorded
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        for entry in entries {
            let folder = directoryURL.appending(path: entry, directoryHint: .isDirectory)
            if let data = try? Data(contentsOf: folder.appending(path: manifestFilename)),
               let manifest = try? decoder.decode(Manifest.self, from: data),
               manifest.version == manifestVersion {
                listed += manifest.paths
            }
            let selection = folder.appending(path: ProjectAgentSelectionStore.manifestFilename)
            if let data = try? Data(contentsOf: selection),
               let selected = try? decoder.decode(AgentSelectionPath.self, from: data) {
                listed.append(selected.workspacePath)
            }
        }
        let roots = excludedRoots()
        return Set(
            listed
                .filter { $0.hasPrefix("/") }
                .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
                .filter { isProject($0, outside: roots) }
        )
    }

    /// Adds `path` to the `paths` of the `project.json` at `file`. A file that
    /// lists it already, or has another version, is not touched, nor is one
    /// that exists and cannot be read (reported on standard error); one that
    /// cannot be decoded is replaced.
    @concurrent
    private nonisolated static func write(_ path: String, to file: URL) async {
        var paths: [String] = []
        do {
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            if let probe = try? decoder.decode(VersionProbe.self, from: data),
               probe.version != manifestVersion {
                return
            }
            paths = (try? decoder.decode(Manifest.self, from: data))?.paths ?? []
        } catch CocoaError.fileReadNoSuchFile {
            // The project has no file yet.
        } catch {
            reportRecordingFailure(of: path, error)
            return
        }
        guard !paths.contains(where: {
            URL(fileURLWithPath: $0).standardizedFileURL.path == path
        }) else {
            return
        }
        paths.append(path)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(Manifest(paths: paths.sorted(), version: manifestVersion))
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: file, options: .atomic)
        } catch {
            reportRecordingFailure(of: path, error)
        }
    }

    private nonisolated static func reportRecordingFailure(of path: String, _ error: any Error) {
        let line = "ZenCODE: cannot record the project \(path): \(error.localizedDescription)\n"
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
    }

    /// The saved-session stores of the projects of `workspaces`, by project
    /// name, each read once. A store whose files are those of its read in
    /// `last` is not decoded again, and one that cannot be read keeps that
    /// read. The store is only listed: migrating its files would move a save
    /// in progress.
    @concurrent
    private nonisolated static func readSavedSessions(
        of workspaces: [URL],
        last: [String: SavedSessionStore]
    ) async -> [String: SavedSessionStore] {
        var stores: [String: SavedSessionStore] = [:]
        var names: Set<String> = []
        for workspace in workspaces {
            let name = ProjectStorageKey.projectName(for: workspace)
            guard names.insert(name).inserted else { continue }
            let previous = last[name]
            stores[name] = previous
            guard let files = sessionFiles(of: workspace), files != previous?.files,
                  let saved = try? TerminalSessionStore.savedSessions(for: workspace, migrating: false) else {
                continue
            }
            stores[name] = SavedSessionStore(files: files, sessions: saved.map(ChatSavedSessionSummary.init))
        }
        return stores
    }

    /// The `.session` files of the store of `workspace`, by name: none when
    /// the store does not exist, `nil` when it cannot be listed.
    private nonisolated static func sessionFiles(of workspace: URL) -> [SessionFile]? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        do {
            return try FileManager.default
                .contentsOfDirectory(
                    at: TerminalSessionStore.sessionsDirectoryURL(for: workspace),
                    includingPropertiesForKeys: Array(keys)
                )
                .filter { $0.pathExtension == TerminalSessionStore.fileExtension }
                .map { url in
                    let values = try? url.resourceValues(forKeys: keys)
                    return SessionFile(
                        name: url.lastPathComponent,
                        size: values?.fileSize,
                        modified: values?.contentModificationDate
                    )
                }
                .sorted { $0.name < $1.name }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
    }

    // MARK: - Eligibility

    /// The support and temporary directories, with symbolic links resolved.
    private nonisolated static func excludedRoots() -> [String] {
        [
            AppStorageDirectory.appSupportDirectoryURL().path,
            FileManager.default.temporaryDirectory.path,
            "/tmp"
        ].map(resolvedPath)
    }

    /// Whether `path` is an existing directory that is none of `roots` and is
    /// inside none of them.
    private nonisolated static func isProject(_ path: String, outside roots: [String]) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        let resolved = resolvedPath(path)
        return !roots.contains { resolved == $0 || resolved.hasPrefix($0 + "/") }
    }

    /// `path` with its symbolic links resolved. `realpath`, unlike Foundation,
    /// spells `/tmp` and `/private/tmp` the same way whatever exists under
    /// them; a path that does not exist is returned as is.
    private nonisolated static func resolvedPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
