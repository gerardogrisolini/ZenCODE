//
//  TerminalSessionStore+Lookup.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

// MARK: - Lookup by session id

/// The saved sessions are indexed by name; a channel that knows a session
/// only by its id (an ACP client) finds and lists them here. These reads
/// decode only the header of every file (``TerminalSavedSessionHeader``),
/// rename, migrate, and harden nothing, and skip the files a listing would not
/// read as sessions (hidden and temporary files, DS4 checkpoints and their
/// temporary files, directories) and every file that cannot be read as a
/// session of the current version, without failing.
extension TerminalSessionStore {
    /// The saved session files of `directoryURL`, one project's directory,
    /// with their headers, in no particular order; empty when the directory
    /// does not exist or cannot be listed.
    package static func savedSessionFiles(in directoryURL: URL) -> [TerminalSavedSessionFile] {
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        let decoder = PropertyListDecoder()
        return fileURLs.compactMap { url in
            guard !isEngineCheckpointArtifact(url), !isHiddenOrTemporaryFile(url) else {
                return nil
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  // Mapped, not copied: only the header of every file is read.
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let header = try? decoder.decode(TerminalSavedSessionHeader.self, from: data),
                  header.version == TerminalSavedSession.currentVersion,
                  header.name.nilIfBlank != nil,
                  header.sessionID.nilIfBlank != nil,
                  header.workingDirectoryPath.nilIfBlank != nil else {
                return nil
            }
            return TerminalSavedSessionFile(url: url, header: header)
        }
    }

    /// The saved session of the session `sessionID` that a channel restoring
    /// it starts from, in the project of `workingDirectory` and among the
    /// sessions a listing of that project shows: the one saved by
    /// `preferredAutosaveChannel` when there is one, else the most recently
    /// saved, loaded in full. A file that cannot be loaded gives way to the
    /// next one; `nil` when none is left.
    package static func savedSession(
        sessionID rawSessionID: String,
        workingDirectory: URL,
        preferringAutosaveChannel preferredAutosaveChannel: String
    ) -> TerminalSavedSession? {
        let sessionID = rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName = ProjectStorageKey.projectName(for: workingDirectory)
        let candidates = savedSessionFiles(
            in: sessionsDirectoryURL(
                for: workingDirectory,
                fileManager: FileManager.default,
                supportDirectoryURL: nil
            )
        )
        .filter {
            $0.header.sessionID == sessionID
                && ProjectStorageKey.projectName(forPath: $0.header.workingDirectoryPath) == projectName
        }
        .sorted { lhs, rhs in
            let lhsPreferred = lhs.header.autosaveChannel == preferredAutosaveChannel
            let rhsPreferred = rhs.header.autosaveChannel == preferredAutosaveChannel
            if lhsPreferred != rhsPreferred {
                return lhsPreferred
            }
            if lhs.header.savedAt != rhs.header.savedAt {
                return lhs.header.savedAt > rhs.header.savedAt
            }
            return lhs.header.name.localizedStandardCompare(rhs.header.name) == .orderedAscending
        }
        for candidate in candidates {
            do {
                let session = try load(from: candidate.url)
                if session.sessionID == sessionID {
                    return session
                }
            } catch {
                ZenLogger.warning(
                    .sessionService,
                    "Failed to load saved session \(candidate.url.lastPathComponent): \(error.localizedDescription)"
                )
            }
        }
        return nil
    }

    /// The saved session files of the session `sessionID` that
    /// `autosaveChannel` saved by itself, in every project.
    package static func autosavedSessionFiles(
        sessionID rawSessionID: String,
        autosaveChannel: String
    ) -> [TerminalSavedSessionFile] {
        let sessionID = rawSessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        return projectDirectoryURLs()
            .flatMap { savedSessionFiles(in: $0) }
            .filter {
                $0.header.sessionID == sessionID && $0.header.autosaveChannel == autosaveChannel
            }
    }

    /// The saved session files that `autosaveChannel` saved by itself, in no
    /// particular order. With `workingDirectory`, only those of its project
    /// saved in exactly that working directory: the standardized paths are
    /// compared, so another folder with the same name, whose sessions share
    /// the project's directory, is not included. With `nil`, those of every
    /// project, each one only in the directory of its own project, where a
    /// lookup of its working directory finds it.
    package static func autosavedSessionFiles(
        autosaveChannel: String,
        workingDirectory: URL?
    ) -> [TerminalSavedSessionFile] {
        guard let workingDirectory else {
            return projectDirectoryURLs()
                .flatMap { directoryURL in
                    savedSessionFiles(in: directoryURL).filter {
                        $0.header.autosaveChannel == autosaveChannel
                            && projectKey(for: URL(fileURLWithPath: $0.header.workingDirectoryPath))
                                == directoryURL.lastPathComponent
                    }
                }
        }
        let workingDirectoryPath = normalizedWorkingDirectoryPath(workingDirectory)
        return savedSessionFiles(
            in: sessionsDirectoryURL(
                for: workingDirectory,
                fileManager: FileManager.default,
                supportDirectoryURL: nil
            )
        )
        .filter {
            $0.header.autosaveChannel == autosaveChannel
                && normalizedWorkingDirectoryPath(URL(fileURLWithPath: $0.header.workingDirectoryPath))
                    == workingDirectoryPath
        }
    }

    /// The directory of every project under ``sessionsRootDirectoryURL(fileManager:supportDirectoryURL:)``,
    /// sorted by name, without hidden entries and files; empty when the
    /// `sessions` directory does not exist or cannot be listed.
    private static func projectDirectoryURLs() -> [URL] {
        let rootURL = sessionsRootDirectoryURL(
            fileManager: FileManager.default,
            supportDirectoryURL: nil
        )
        guard let projectURLs = try? FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        return projectURLs
            .filter { url in
                var isDirectory: ObjCBool = false
                return !url.lastPathComponent.hasPrefix(".")
                    && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Deletes the saved session `file` with its engine checkpoint, as
    /// ``delete(name:workingDirectory:fileManager:supportDirectoryURL:)``
    /// does: the checkpoint first, best effort, then the session file, whose
    /// removal throws. Returns whether the session file was there.
    @discardableResult
    package static func deleteSavedSessionFile(_ file: TerminalSavedSessionFile) throws -> Bool {
        let checkpointURL = file.url
            .deletingLastPathComponent()
            .appendingPathComponent(filename(for: file.header.name))
            .deletingPathExtension()
            .appendingPathExtension(engineCheckpointFileExtension)
        removeEngineCheckpoint(at: checkpointURL, fileManager: FileManager.default)
        guard FileManager.default.fileExists(atPath: file.url.path) else {
            return false
        }
        try FileManager.default.removeItem(at: file.url)
        return true
    }
}
