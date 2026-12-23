//
//  TerminalSessionStore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

public enum TerminalSessionStore {
    public static let fileExtension = "session"
    /// Extension of the optional engine checkpoint (DS4 KV cache) stored next
    /// to a `.session` file. It is written only by an explicit session save
    /// (`ChatSessionController.saveSession(…)`) and removed together with the session.
    public static let engineCheckpointFileExtension = "ds4kv"

    public static func save(
        _ session: TerminalSavedSession,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) throws -> URL {
        try validate(session)
        let fileURL = sessionFileURL(
            name: session.name,
            workingDirectory: URL(fileURLWithPath: session.workingDirectoryPath),
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(session)
        try SensitiveFilePermissions.write(data, to: fileURL, fileManager: fileManager)
        return fileURL
    }

    public static func load(
        name: String,
        workingDirectory: URL,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) throws -> TerminalSavedSession {
        let directoryURL = sessionsDirectoryURL(
            for: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        try migrateNonCurrentSessionFiles(
            in: directoryURL,
            fileManager: fileManager
        )
        return try load(
            from: directoryURL.appendingPathComponent(filename(for: name))
        )
    }

    public static func load(
        from fileURL: URL
    ) throws -> TerminalSavedSession {
        try SensitiveFilePermissions.hardenExistingFile(at: fileURL)
        let data = try Data(contentsOf: fileURL)
        let session = try PropertyListDecoder().decode(
            TerminalSavedSession.self,
            from: data
        )
        try validate(session)
        return session
    }

    /// The saved sessions of the project of `workingDirectory`, most recently
    /// saved first. With `migrating` (the default) the session files of the
    /// directory that do not have their current name are renamed first;
    /// `false` only lists, moving nothing, for a reader that runs beside the
    /// saves (the shell snapshot of ``ChatSessionHost``).
    public static func savedSessions(
        for workingDirectory: URL,
        migrating: Bool = true,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) throws -> [TerminalSavedSession] {
        let directoryURL = sessionsDirectoryURL(
            for: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        guard fileManager.fileExists(atPath: directoryURL.path) else {
            return []
        }

        var migratedSessions: [String: TerminalSavedSession] = [:]
        if migrating {
            migratedSessions = try migrateNonCurrentSessionFiles(
                in: directoryURL,
                fileManager: fileManager
            )
        }
        let fileURLs = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )
        // The directory is keyed by project name: every session saved from a
        // folder with this name belongs to the project, whatever its path.
        let projectName = ProjectStorageKey.projectName(for: workingDirectory)
        return fileURLs
            .filter { $0.pathExtension == fileExtension }
            .compactMap { url in
                if let session = migratedSessions[url.lastPathComponent] {
                    return session
                }
                do {
                    return try load(from: url)
                } catch {
                    ZenLogger.warning(
                        .sessionService,
                        "Failed to load saved session \(url.lastPathComponent): \(error.localizedDescription)"
                    )
                    return nil
                }
            }
            .filter {
                ProjectStorageKey.projectName(forPath: $0.workingDirectoryPath) == projectName
            }
            .sorted {
                if $0.savedAt == $1.savedAt {
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                return $0.savedAt > $1.savedAt
            }
    }

    @discardableResult
    public static func delete(
        name: String,
        workingDirectory: URL,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) throws -> Bool {
        // The engine checkpoint lives and dies with its session (best effort:
        // an orphan checkpoint is removed even when the `.session` is gone).
        deleteEngineCheckpoint(
            name: name,
            workingDirectory: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        let fileURL = sessionFileURL(
            name: name,
            workingDirectory: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        return try fileManager.removeItemIfExists(at: fileURL)
    }

    /// URL of the engine checkpoint of the saved session `name`: the session
    /// file URL with the `ds4kv` extension (same directory, same stem).
    public static func engineCheckpointURL(
        name: String,
        workingDirectory: URL,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) -> URL {
        sessionFileURL(
            name: name,
            workingDirectory: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        .deletingPathExtension()
        .appendingPathExtension(engineCheckpointFileExtension)
    }

    /// Removes the engine checkpoint of the saved session `name`, if any.
    /// Best effort: a missing file is not an error and a failure is logged.
    /// Returns whether a file was removed.
    @discardableResult
    public static func deleteEngineCheckpoint(
        name: String,
        workingDirectory: URL,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) -> Bool {
        let checkpointURL = engineCheckpointURL(
            name: name,
            workingDirectory: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        return removeEngineCheckpoint(at: checkpointURL, fileManager: fileManager)
    }

    /// Removes the engine checkpoint at `checkpointURL`, if any, as
    /// ``deleteEngineCheckpoint(name:workingDirectory:fileManager:supportDirectoryURL:)``
    /// does.
    @discardableResult
    static func removeEngineCheckpoint(
        at checkpointURL: URL,
        fileManager: FileManager
    ) -> Bool {
        guard fileManager.fileExists(atPath: checkpointURL.path) else {
            return false
        }
        do {
            try fileManager.removeItem(at: checkpointURL)
            return true
        } catch {
            ZenLogger.warning(
                .sessionService,
                "Failed to remove engine checkpoint \(checkpointURL.lastPathComponent): \(error.localizedDescription)"
            )
            return false
        }
    }

    public static func sessionFileURL(
        name: String,
        workingDirectory: URL,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) -> URL {
        sessionsDirectoryURL(
            for: workingDirectory,
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        .appendingPathComponent(filename(for: name))
    }

    public static func sessionsDirectoryURL(
        for workingDirectory: URL,
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) -> URL {
        sessionsRootDirectoryURL(
            fileManager: fileManager,
            supportDirectoryURL: supportDirectoryURL
        )
        .appendingPathComponent(projectKey(for: workingDirectory), isDirectory: true)
    }

    /// The `sessions` directory of the support directory, which holds one
    /// directory per project key.
    static func sessionsRootDirectoryURL(
        fileManager: FileManager = .default,
        supportDirectoryURL: URL? = nil
    ) -> URL {
        (supportDirectoryURL?.standardizedFileURL
            ?? AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager))
            .appendingPathComponent("sessions", isDirectory: true)
    }

    public static func filename(for name: String) -> String {
        "\(filenameStem(for: name))-\(filenameHash(for: name)).\(fileExtension)"
    }

    public static func filenameStem(for name: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var output = ""
        var lastWasSeparator = false
        for scalar in trimmedName.unicodeScalars {
            let isAllowed = CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-"
                || scalar == "_"
                || scalar == "."
            if isAllowed {
                output.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !lastWasSeparator {
                output.append("_")
                lastWasSeparator = true
            }
        }
        let sanitized = output
            .trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
            .nilIfBlank
        return sanitized ?? "session"
    }

    /// Keeps the readable stem while disambiguating distinct names that share a
    /// sanitized spelling (for example, `review/a` and `review:a`).
    public static func filenameHash(for name: String) -> String {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(Data(normalizedName.utf8).sha256Hex().prefix(24))
    }

    /// Name-based key of the project (see ``ProjectStorageKey``): the saved
    /// sessions, the task graphs and the saved-plan library of a project
    /// follow its folder when it is moved.
    public static func projectKey(for workingDirectory: URL) -> String {
        ProjectStorageKey.key(for: workingDirectory)
    }

    public static func normalizedWorkingDirectoryPath(_ workingDirectory: URL) -> String {
        workingDirectory.standardizedFileURL.path
    }

    /// Returns the sessions it decoded, keyed by the file name each file has after
    /// the migration (the name the listing sees), so `savedSessions` does not
    /// decode them again: its list reflects what this same call read.
    @discardableResult
    private static func migrateNonCurrentSessionFiles(
        in directoryURL: URL,
        fileManager: FileManager
    ) throws -> [String: TerminalSavedSession] {
        guard fileManager.fileExists(atPath: directoryURL.path) else {
            return [:]
        }
        var decodedSessions: [String: TerminalSavedSession] = [:]

        let fileURLs = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )
        for sourceURL in fileURLs {
            // Engine checkpoints (and their temporary files, `<name>.ds4kv.tmp.*`)
            // are not sessions and can weigh gigabytes: never read them here.
            guard !isEngineCheckpointArtifact(sourceURL) else {
                continue
            }
            // A save in progress, of this process or another one, writes
            // `.<name>.<UUID>.tmp` before it renames it: moving it would make
            // that rename fail.
            guard !isHiddenOrTemporaryFile(sourceURL) else {
                continue
            }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(
                atPath: sourceURL.path,
                isDirectory: &isDirectory
            ), !isDirectory.boolValue,
            let session = try? load(from: sourceURL) else {
                continue
            }

            let destinationURL = directoryURL.appendingPathComponent(
                filename(for: session.name)
            )
            guard sourceURL.standardizedFileURL != destinationURL.standardizedFileURL,
                  !fileManager.fileExists(atPath: destinationURL.path) else {
                decodedSessions[sourceURL.lastPathComponent] = session
                continue
            }
            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                decodedSessions[destinationURL.lastPathComponent] = session
            } catch {
                ZenLogger.warning(
                    .sessionService,
                    "Failed to import session \(sourceURL.lastPathComponent): \(error.localizedDescription)"
                )
                decodedSessions[sourceURL.lastPathComponent] = session
            }
        }
        return decodedSessions
    }

    static func isEngineCheckpointArtifact(_ url: URL) -> Bool {
        url.lastPathComponent.contains(".\(engineCheckpointFileExtension)")
    }

    /// A hidden file or a `*.tmp`: never a session to migrate.
    static func isHiddenOrTemporaryFile(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(".") || url.pathExtension == "tmp"
    }

    private static func validate(_ session: TerminalSavedSession) throws {
        guard session.version == TerminalSavedSession.currentVersion else {
            throw TerminalSessionStoreError.unsupportedVersion(session.version)
        }
        guard session.name.nilIfBlank != nil else {
            throw TerminalSessionStoreError.emptyName
        }
        guard session.sessionID.nilIfBlank != nil else {
            throw TerminalSessionStoreError.emptySessionID
        }
        guard session.workingDirectoryPath.nilIfBlank != nil else {
            throw TerminalSessionStoreError.emptyWorkingDirectory
        }
    }
}
