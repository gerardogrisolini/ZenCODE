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
/// (``ProjectAgentSelectionStore``). ``remove(_:)`` takes a folder out of both,
/// without ever touching the folder itself.
///
/// Only existing directories are listed, never the support directory, a
/// temporary directory, or anything inside them. Folders are told apart by
/// their standardized path, never by comparing URLs, which differ with and
/// without a trailing slash.
@MainActor
@Observable
public final class ZenProjectRegistry {
    /// What ``remove(_:)`` does with the agents and the subscription accounts
    /// chosen for a project.
    public enum RemovedChoices: Equatable, Sendable {
        /// Their files are deleted.
        case forgotten
        /// Another listed folder of the same name, also one that does not
        /// exist now, shares them: they stay.
        case keptForNamesake
        /// `project.json` cannot be read, or has another version, so who
        /// shares them is not known: they stay.
        case keptUnread
    }

    /// `<support>/projects`, the directory of the app's registry.
    public static var defaultDirectoryURL: URL {
        AppStorageDirectory.appSupportDirectoryURL()
            .appending(path: ProjectAgentSelectionStore.directoryName, directoryHint: .isDirectory)
    }

    /// The known project folders, by project name, then by path.
    public private(set) var projects: [URL] = []
    /// The saved sessions of each project, by project name, as last read.
    private var savedSessionsByName: [String: [ChatSavedSessionSummary]] = [:]
    /// What the files of each per-project folder say, by the name of the
    /// folder (the project key), as last read.
    private var filesByKey: [String: ProjectFiles] = [:]

    @ObservationIgnored private let directoryURL: URL
    /// The folders ``record(_:)`` accepted and ``remove(_:)`` did not remove,
    /// each once, in the order first accepted. Every read takes them as
    /// candidates, so one whose file is still being written stays listed.
    @ObservationIgnored private var recordedPaths: [String] = []
    /// The latest read of the projects; an earlier one, or one that
    /// ``remove(_:)`` made stale, is discarded.
    @ObservationIgnored private var projectsRead = 0
    /// The last successful read of each saved-session store, by project name.
    @ObservationIgnored private var savedSessionStores: [String: SavedSessionStore] = [:]
    /// A read of the saved sessions runs, and another one was asked for.
    @ObservationIgnored private var isReadingSavedSessions = false
    @ObservationIgnored private var needsSavedSessionsRead = false
    /// The latest change of the files, by ``record(_:)`` or ``remove(_:)``;
    /// each one waits for the one before it, since folders with the same name
    /// share the files.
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

    /// Who shares the files of a per-project folder.
    private struct ProjectFiles: Equatable, Sendable {
        /// The standardized paths the files mention, but for the excluded
        /// ones; also of folders that do not exist now.
        var folders: Set<String>
        /// `project.json` is there and says nothing.
        var isUnread: Bool
    }

    /// A read of the files of the projects.
    private struct Listing: Sendable {
        /// The folders that can be projects now.
        var paths: Set<String>
        var filesByKey: [String: ProjectFiles]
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
    /// sessions. The changes of the files under way are waited for first, so
    /// that a removal is not undone by what was there before it.
    public func reload() async {
        projectsRead += 1
        let read = projectsRead
        await latestWrite?.value
        guard read == projectsRead else { return }
        let recordedBefore = recordedPaths.count
        let listing = await Self.readProjects(in: directoryURL, recorded: recordedPaths)
        guard read == projectsRead else { return }
        if listing.filesByKey != filesByKey {
            filesByKey = listing.filesByKey
        }
        // A folder first recorded during the read passed its checks in `record`.
        list(listing.paths.union(recordedPaths.dropFirst(recordedBefore)))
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

    /// What ``remove(_:)`` of `workspace` does with the agents and the
    /// subscription accounts chosen for its project, as the files were last
    /// read.
    public func choicesAfterRemoving(_ workspace: URL) -> RemovedChoices {
        let path = workspace.standardizedFileURL.path
        let name = ProjectStorageKey.projectName(for: workspace)
        let files = filesByKey[ProjectStorageKey.key(for: workspace)]
        // A folder recorded since the read shares them too.
        let sharing = (files?.folders ?? []).union(
            recordedPaths.filter { ProjectStorageKey.projectName(forPath: $0) == name }
        )
        if sharing.contains(where: { $0 != path }) {
            return .keptForNamesake
        }
        return files?.isUnread == true ? .keptUnread : .forgotten
    }

    /// Removes a project: it is unlisted at once, and taken out of the files
    /// of `<support>/projects` off the main actor. The project folder is never
    /// touched. ``reload()`` then shows what the files say, so a project they
    /// could not be changed for comes back.
    public func remove(_ workspace: URL) {
        let path = workspace.standardizedFileURL.path
        recordedPaths.removeAll { $0 == path }
        filesByKey[ProjectStorageKey.key(for: workspace)]?.folders.remove(path)
        // A read under way may have seen the files as they were.
        projectsRead += 1
        list(Set(projects.map(\.path)).subtracting([path]))
        let previousWrite = latestWrite
        latestWrite = Task {
            await previousWrite?.value
            await Self.removeProject(at: path, from: directoryURL)
        }
        Task { await reload() }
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
    /// `recorded` and those the files under `directoryURL` list, and who
    /// shares the files of each per-project folder. A file that is missing or
    /// cannot be decoded lists nothing.
    @concurrent
    private nonisolated static func readProjects(
        in directoryURL: URL,
        recorded: [String]
    ) async -> Listing {
        let roots = excludedRoots()
        var listed = recorded
        var filesByKey: [String: ProjectFiles] = [:]
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        for entry in entries {
            let folder = directoryURL.appending(path: entry, directoryHint: .isDirectory)
            let manifest = manifestPaths(in: folder)
            var mentioned = manifest ?? []
            if let selected = selectedWorkspacePath(in: folder) {
                mentioned.append(selected)
            }
            listed += mentioned
            filesByKey[entry] = ProjectFiles(
                folders: Set(mentioned.compactMap(standardizedPath).filter { !isExcluded($0, by: roots) }),
                isUnread: manifest == nil && hasManifest(in: folder)
            )
        }
        let paths = listed
            .compactMap(standardizedPath)
            .filter { isProject($0, outside: roots) }
        return Listing(paths: Set(paths), filesByKey: filesByKey)
    }

    /// Whether `folder` has a `project.json`, readable or not.
    private nonisolated static func hasManifest(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: manifestFilename).path)
    }

    /// The `paths` of the `project.json` of `folder`; `nil` when it is missing,
    /// cannot be decoded, or has another version.
    private nonisolated static func manifestPaths(in folder: URL) -> [String]? {
        guard let data = try? Data(contentsOf: folder.appending(path: manifestFilename)),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == manifestVersion else {
            return nil
        }
        return manifest.paths
    }

    /// The `workspacePath` of the `agents.json` of `folder`; `nil` when it is
    /// missing or cannot be decoded.
    private nonisolated static func selectedWorkspacePath(in folder: URL) -> String? {
        let file = folder.appending(path: ProjectAgentSelectionStore.manifestFilename)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(AgentSelectionPath.self, from: data).workspacePath
    }

    /// The contents of a `project.json` that lists `paths`.
    private nonisolated static func encodedManifest(paths: [String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Manifest(paths: paths.sorted(), version: manifestVersion))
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
            reportFailure(to: "record", path, error)
            return
        }
        guard !paths.contains(where: { standardizedPath($0) == path }) else {
            return
        }
        paths.append(path)
        do {
            let data = try encodedManifest(paths: paths)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: file, options: .atomic)
        } catch {
            reportFailure(to: "record", path, error)
        }
    }

    /// Takes `path` out of every per-project folder of `directoryURL` that
    /// lists it, also one named by a key of an earlier format. The files of a
    /// folder are read and changed under the lock the agent selection is saved
    /// with. A failure is reported on standard error.
    @concurrent
    private nonisolated static func removeProject(at path: String, from directoryURL: URL) async {
        let roots = excludedRoots()
        do {
            for entry in try FileManager.default.contentsOfDirectory(atPath: directoryURL.path) {
                let folder = directoryURL.appending(path: entry, directoryHint: .isDirectory)
                do {
                    // The support directory is the parent of the projects one.
                    try ProjectAgentSelectionStore.withExclusiveLock(
                        supportDirectoryURL: directoryURL.deletingLastPathComponent()
                    ) {
                        try removeReferences(to: path, in: folder, outside: roots)
                    }
                } catch {
                    reportFailure(to: "remove", path, error)
                }
            }
        } catch CocoaError.fileReadNoSuchFile {
            // No project has a file yet.
        } catch {
            reportFailure(to: "remove", path, error)
        }
    }

    /// Takes `path` out of the files of `folder`; nothing when they do not list
    /// it. Folders of the same name share the files, so these stay while they
    /// list another folder, also one that does not exist now, such as one on a
    /// disk that is not connected. Otherwise `project.json`, `agents.json`, and
    /// `subscriptions.json` are deleted, and the folder only if that leaves it
    /// empty. When `project.json` cannot be read, or has another version, who
    /// shares the files is not known: they stay, and only `agents.json` stops
    /// mentioning `path`.
    private nonisolated static func removeReferences(
        to path: String,
        in folder: URL,
        outside roots: [String]
    ) throws {
        let listed = manifestPaths(in: folder)
        let selected = selectedWorkspacePath(in: folder).flatMap(standardizedPath)
        var cited = (listed ?? []).compactMap(standardizedPath)
        if let selected {
            cited.append(selected)
        }
        guard cited.contains(path) else { return }
        let others = cited.filter { $0 != path && !isExcluded($0, by: roots) }
        let manifest = folder.appending(path: manifestFilename, directoryHint: .notDirectory)
        let selection = folder.appending(
            path: ProjectAgentSelectionStore.manifestFilename,
            directoryHint: .notDirectory
        )

        // One that exists, when there is one, takes the place of `path`.
        guard let replacement = others.filter({ isProject($0, outside: roots) }).min() ?? others.min() else {
            // A `project.json` of another version, or unreadable, is not ours.
            if listed == nil, hasManifest(in: folder) {
                // Here `agents.json` alone mentions `path`; an empty
                // `workspacePath` names no folder.
                try moveSelection(at: selection, to: "")
                return
            }
            try deleteFile(manifest)
            try deleteFile(selection)
            try deleteFile(folder.appending(
                path: ProjectSubscriptionSelectionStore.manifestFilename,
                directoryHint: .notDirectory
            ))
            // Never recursive: it fails, as meant, while anything else is left.
            _ = rmdir(folder.path)
            return
        }

        if let listed {
            let kept = listed.filter { standardizedPath($0) != path }
            if kept.count < listed.count {
                if kept.isEmpty {
                    try deleteFile(manifest)
                } else {
                    try encodedManifest(paths: kept).write(to: manifest, options: .atomic)
                }
            }
        }
        if selected == path {
            try moveSelection(at: selection, to: replacement)
        }
    }

    /// Deletes the file at `file`, if there is one; never a directory.
    private nonisolated static func deleteFile(_ file: URL) throws {
        if unlink(file.path) != 0, errno != ENOENT {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    /// Makes `path` the `workspacePath` of the `agents.json` at `file`, keeping
    /// every other field.
    private nonisolated static func moveSelection(at file: URL, to path: String) throws {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        guard var selection = object as? [String: Any] else { return }
        selection["workspacePath"] = path
        try JSONSerialization
            .data(withJSONObject: selection, options: [.prettyPrinted, .sortedKeys])
            .write(to: file, options: .atomic)
    }

    private nonisolated static func reportFailure(to action: String, _ path: String, _ error: any Error) {
        let line = "ZenCODE: cannot \(action) the project \(path): \(error.localizedDescription)\n"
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

    /// `path` standardized, as folders are told apart; `nil` when it is not
    /// absolute.
    private nonisolated static func standardizedPath(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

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
        return !isExcluded(path, by: roots)
    }

    /// Whether `path`, existing or not, is one of `roots` or is inside one.
    private nonisolated static func isExcluded(_ path: String, by roots: [String]) -> Bool {
        let resolved = resolvedPath(path)
        return roots.contains { resolved == $0 || resolved.hasPrefix($0 + "/") }
    }

    /// `path` with its symbolic links resolved. `realpath`, unlike Foundation,
    /// spells `/tmp` and `/private/tmp` the same way whatever exists under
    /// them; what of a path does not exist follows its resolved part as is.
    private nonisolated static func resolvedPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else {
            let text = path as NSString
            let parent = text.deletingLastPathComponent
            guard !parent.isEmpty, parent != path else { return path }
            return (resolvedPath(parent) as NSString).appendingPathComponent(text.lastPathComponent)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
