//
//  SupportDirectoryArchive.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Created by ZenCODE on 2026-08-24.
//

import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Single-file, compressed archive of the entire ZenCODE support directory.
///
/// `exportReplacingExisting` produces one gzip tar with a versioned
/// `manifest.json` (relative paths, SHA-256 digests, sizes) plus one entry per
/// source file under `payload/`. `import` validates the whole archive before
/// mutating the destination, then replaces it in one rename with rollback on
/// failure. Both hold the support directory's coordination lock, and the
/// import swap preserves the lock file's inode so mutual exclusion survives
/// the rename.
///
/// The container is produced and read by the system `tar` through
/// `Foundation.Process`; paths are positional arguments or a NUL-separated
/// `--files-from` list, never interpolated into a shell string.
package enum SupportDirectoryArchive {
    /// Format version written into every archive manifest.
    static let manifestVersion = 1
    static let manifestEntryPath = "manifest.json"
    static let payloadEntryPrefix = "payload/"
    /// Maximum number of file entries accepted from an archive.
    static let maximumEntryCount = 20_000
    /// Maximum total uncompressed payload accepted from an archive (2 GiB).
    static let maximumTotalUncompressedSize: UInt64 = 2 * 1024 * 1024 * 1024
    /// `manifest.json` is the only entry accumulated in memory during validation;
    /// the bound prevents an unbounded allocation before it is decoded.
    static let maximumManifestUncompressedSize: UInt64 = 8 * 1024 * 1024
    package static let defaultArchiveFilename = "zencode-backup.tar.gz"
    /// Matches `SwiftFeatureRegistry.appFeatureRootURL`.
    static let featuresDirectoryName = "features"
    /// SwiftPM build directory inside every installed feature package.
    static let featureBuildDirectoryName = ".build"
    /// Folder left by ZenCODE 10.1.0-10.2.0 for local memory embeddings (the
    /// server checkout and build, GGUF models, API key and server state). No
    /// release reads, writes or deletes it any more, but it may still sit in
    /// the support directory, so the export keeps leaving it out.
    static let retiredEmbeddingsDirectoryName = "embeddings"

    enum SupportDirectoryArchiveError: LocalizedError, Equatable {
        case archiveNotReadable(String)
        case tarUnavailable(String)
        case invalidManifest(String)
        case unsupportedManifestVersion(Int)
        case traversal(String)
        case symlinkEntry(String)
        case unexpectedEntry(String)
        case entryCountExceeded(Int)
        case sizeLimitExceeded(UInt64)
        case manifestSizeLimitExceeded(UInt64)
        case entryMissing(String)
        case checksumMismatch(String)
        case sizeMismatch(String)
        case importFailed(String)
        case rollbackFailed(commit: String, rollback: String)

        var errorDescription: String? {
            switch self {
            case let .archiveNotReadable(reason):
                return "The archive is not a readable tar.gz file: \(reason)"
            case let .tarUnavailable(reason):
                return "The system tar utility is unavailable, so backup archives cannot be created or read: \(reason)"
            case let .invalidManifest(reason):
                return "The archive does not contain a valid backup manifest: \(reason)"
            case let .unsupportedManifestVersion(version):
                return "The archive manifest version \(version) is not supported by this ZenCODE release."
            case let .traversal(path):
                return "The archive contains an unsafe path: \(path)"
            case let .symlinkEntry(path):
                return "The archive contains a symbolic link entry: \(path)"
            case let .unexpectedEntry(path):
                return "The archive contains an entry that is not declared in its manifest: \(path)"
            case let .entryCountExceeded(count):
                return "The archive declares too many entries (\(count))."
            case let .sizeLimitExceeded(bytes):
                return "The archive expands beyond the supported size limit (\(bytes) bytes)."
            case let .manifestSizeLimitExceeded(bytes):
                return "The archive manifest exceeds the supported size limit (\(bytes) bytes)."
            case let .entryMissing(path):
                return "The archive is missing a declared entry: \(path)"
            case let .checksumMismatch(path):
                return "The archive entry '\(path)' does not match its recorded checksum."
            case let .sizeMismatch(path):
                return "The archive entry '\(path)' does not match its recorded size."
            case let .importFailed(reason):
                return "The import failed: \(reason)"
            case let .rollbackFailed(commit, rollback):
                return "The import failed (\(commit)); restoring the previous data also failed: \(rollback)"
            }
        }
    }

    /// Description of one file in the archive manifest.
    package struct ManifestEntry: Codable, Equatable {
        /// Path relative to the payload root. Never absolute, never `..`.
        let path: String
        /// SHA-256 digest of the uncompressed content, lowercase hex.
        let sha256: String
        /// Uncompressed size in bytes.
        package let size: UInt64
    }

    /// Versioned manifest stored as `manifest.json` inside the archive.
    package struct Manifest: Codable, Equatable {
        let version: Int
        package let entries: [ManifestEntry]

        func archivePath(for entry: ManifestEntry) -> String {
            Self.archivePath(forPayloadPath: entry.path)
        }

        static func archivePath(forPayloadPath path: String) -> String {
            payloadEntryPrefix + path
        }

        /// Overflow-safe sum of the declared entry sizes.
        static func totalSize(of entries: [ManifestEntry]) throws -> UInt64 {
            var total: UInt64 = 0
            for entry in entries {
                let (sum, overflow) = total.addingReportingOverflow(entry.size)
                guard !overflow else {
                    throw SupportDirectoryArchiveError.sizeLimitExceeded(SupportDirectoryArchive.maximumTotalUncompressedSize)
                }
                total = sum
            }
            return total
        }
    }

    /// A symbolic link found in the support directory during an export. It is
    /// never archived and never followed: neither the link nor its target enters
    /// the archive.
    package struct SkippedSymbolicLink: Equatable {
        /// Path relative to the support directory, like `ManifestEntry.path`.
        package let path: String
        /// Raw `readlink` value (not resolved), or nil when it cannot be read.
        package let destination: String?
    }

    package struct ExportResult: Equatable {
        package let archiveURL: URL
        package let fileCount: Int
        package let totalBytes: UInt64
        /// Symbolic links left out of the archive, sorted by path.
        package let skippedSymbolicLinks: [SkippedSymbolicLink]
    }

    /// What an export walk found: the regular files to archive and the symbolic
    /// links it left out.
    struct ExportCollection: Equatable {
        let entries: [ManifestEntry]
        let skippedSymbolicLinks: [SkippedSymbolicLink]
    }

    package struct ImportResult: Equatable {
        package let fileCount: Int
        package let totalBytes: UInt64
    }

    // MARK: - Export

    /// Writes a single compressed archive of the whole support directory to
    /// `archiveURL`. The caller holds the exclusive coordination lock, so the
    /// archive is a coherent snapshot.
    ///
    /// Symbolic links are never followed or archived: each one outside the
    /// silent exclusions is skipped and reported in
    /// `ExportResult.skippedSymbolicLinks`, and the export goes on. An
    /// unreadable file still fails the export. Coordination artifacts (lock,
    /// journal, import staging) and an archive written inside the source
    /// directory are never included.
    ///
    /// The archived `settings.json` has every API key and sign-in in it, also
    /// where the file has none because they are in the secret store of the
    /// system, which cannot be copied to another computer: the backup alone
    /// must be enough to go on there. Not being able to read them fails the
    /// export.
    static func writeArchive(
        sourceURL: URL,
        archiveURL: URL,
        additionalExcludedArchiveURL: URL?
    ) throws -> ExportResult {
        let collection = try collectExportEntries(
            sourceURL: sourceURL,
            archiveURL: archiveURL,
            additionalExcludedArchiveURL: additionalExcludedArchiveURL,
            fileManager: .default
        )
        let completeSettings = try CompleteSettingsCopy(
            sourceURL: sourceURL,
            isArchived: collection.entries.contains { $0.path == AgentSettingsManifestStore.settingsFilename }
        )
        defer { completeSettings?.remove() }
        let entries = collection.entries.map { entry in
            guard let completeSettings, entry.path == completeSettings.entry.path else { return entry }
            return completeSettings.entry
        }

        let manifest = Manifest(version: manifestVersion, entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)

        // Stage manifest and file list in a fresh 0700 directory next to the
        // archive. tar reads NUL-separated member names from the list instead of
        // walking the directory, keeping exclusion rules and ordering explicit.
        let stagingURL = archiveURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                "\(importStagingNamePrefix)export-metadata-\(UUID().uuidString)",
                isDirectory: true
            )
        var stagingCreated = false
        defer {
            if stagingCreated {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }
        do {
            try FileManager.default.createPrivateDirectory(at: stagingURL)
            stagingCreated = true
            let manifestURL = stagingURL
                .appendingPathComponent(manifestEntryPath)
            try manifestData.write(to: manifestURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: manifestURL.path
            )

            // Private snapshot tree: tar reads the exact bytes hashed above under
            // their final `payload/...` names. Copies, not hard links, which could
            // change if a writer ignores the coordination lock.
            let payloadRootURL = stagingURL.appendingPathComponent(
                String(payloadEntryPrefix.dropLast()),
                isDirectory: true
            )
            try FileManager.default.createPrivateDirectory(at: payloadRootURL)

            var fileList = Data()
            for entry in entries where entry != completeSettings?.entry {
                let memberPath = Manifest.archivePath(forPayloadPath: entry.path)
                let stagedFileURL = stagingURL.appendingPathComponent(memberPath)
                try FileManager.default.createPrivateDirectory(at: stagedFileURL.deletingLastPathComponent())
                try FileManager.default.copyItem(
                    at: sourceURL.appendingPathComponent(entry.path),
                    to: stagedFileURL
                )
                try FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: 0o600)],
                    ofItemAtPath: stagedFileURL.path
                )
                fileList.append(Data(memberPath.utf8))
                fileList.append(0)
            }

            // `--no-recursion` + an explicit list archives exactly the collected
            // files. A `-C` after the first member moves to another directory for
            // the ones that follow, with both GNU tar and bsdtar.
            _ = try runTar(
                [
                    "--create",
                    "--gzip",
                    "--file=\(archiveURL.path)",
                    "--directory=\(stagingURL.path)",
                    "--no-recursion",
                    "--null",
                    "--files-from=-",
                    manifestEntryPath
                ] + (completeSettings.map {
                    ["-C", $0.directoryURL.path, Manifest.archivePath(forPayloadPath: $0.entry.path)]
                } ?? []),
                standardInput: fileList,
                fileManager: .default
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: archiveURL.path
            )
        } catch {
            try? FileManager.default.removeItem(at: archiveURL)
            throw error
        }

        return ExportResult(
            archiveURL: archiveURL,
            fileCount: entries.count,
            totalBytes: try Manifest.totalSize(of: entries),
            skippedSymbolicLinks: collection.skippedSymbolicLinks
        )
    }

    /// The complete `settings.json` that an export adds to the archive, for as
    /// long as tar needs a file to read it from.
    ///
    /// It is in the support directory, whose permissions keep others out, and
    /// not next to the archive: whatever stops an export, the next start of
    /// `zen` finds it there and deletes it (``removeAbandonedSettingsCopies(in:)``).
    private struct CompleteSettingsCopy {
        static let directoryNamePrefix = importStagingNamePrefix + "settings-"

        let directoryURL: URL
        let entry: ManifestEntry

        /// `nil` when the file itself is complete, or is not archived.
        init?(sourceURL: URL, isArchived: Bool) throws {
            guard isArchived else { return nil }
            let settingsURL = sourceURL.appendingPathComponent(AgentSettingsManifestStore.settingsFilename)
            guard let data = try AgentSettingsSecretsStore(settingsURL: settingsURL).completeData() else {
                return nil
            }
            entry = ManifestEntry(
                path: AgentSettingsManifestStore.settingsFilename,
                sha256: data.sha256Hex(),
                size: UInt64(data.count)
            )
            directoryURL = sourceURL.appendingPathComponent(
                "\(Self.directoryNamePrefix)\(UUID().uuidString)",
                isDirectory: true
            )
            let fileURL = directoryURL.appendingPathComponent(Manifest.archivePath(forPayloadPath: entry.path))
            do {
                try FileManager.default.createPrivateDirectory(at: fileURL.deletingLastPathComponent())
                try SensitiveFilePermissions.write(data, to: fileURL)
            } catch {
                remove()
                throw error
            }
        }

        func remove() {
            try? FileManager.default.removeItem(at: directoryURL)
        }
    }

    /// Deletes what an export that was stopped left of ``CompleteSettingsCopy``.
    /// The caller holds the lock that every export holds.
    static func removeAbandonedSettingsCopies(in supportDirectoryURL: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: supportDirectoryURL.path)) ?? []
        for name in names where name.hasPrefix(CompleteSettingsCopy.directoryNamePrefix) {
            try? FileManager.default.removeItem(at: supportDirectoryURL.appendingPathComponent(name))
        }
    }

    /// Prefix of `exportReplacingExisting` temporaries; in the reserved
    /// `.zencode-import-` namespace so a stale one is never captured in a backup.
    static let exportTemporaryNamePrefix = importStagingNamePrefix + "export-"

    /// Exports to a temporary sibling, then publishes it with a rollbackable
    /// replacement so overwriting an archive can never lose both files: the old
    /// archive is renamed aside and any failure restores it.
    package static func exportReplacingExisting(
        from sourceDirectoryURL: URL,
        to archiveURL: URL
    ) throws -> ExportResult {
        let sourceURL = sourceDirectoryURL.standardizedFileURL
        let destinationURL = archiveURL.standardizedFileURL
        let parentURL = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true
        )
        let temporaryURL = parentURL.appendingPathComponent(
            "\(exportTemporaryNamePrefix)\(UUID().uuidString).tmp"
        )
        let exported: ExportResult
        do {
            exported = try SensitiveManifestCoordination.withExclusiveLock(
                supportDirectoryURL: sourceURL,
                fileManager: .default
            ) {
                try writeArchive(
                    sourceURL: sourceURL,
                    archiveURL: temporaryURL,
                    additionalExcludedArchiveURL: destinationURL
                )
            }
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }

        let quarantineURL = parentURL.appendingPathComponent(
            "\(importStagingNamePrefix)replaced-\(UUID().uuidString).tar.gz"
        )
        var previousMovedAside = false
        defer {
            if previousMovedAside {
                try? FileManager.default.removeItem(at: quarantineURL)
            }
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.moveItem(at: destinationURL, to: quarantineURL)
                previousMovedAside = true
            }
            try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
        } catch {
            let commitError = error
            var rollbackFailures: [String] = []
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            if previousMovedAside {
                do {
                    try FileManager.default.moveItem(at: quarantineURL, to: destinationURL)
                    previousMovedAside = false
                } catch {
                    rollbackFailures.append(
                        "could not restore the previous archive: \(error.localizedDescription)"
                    )
                }
            }
            try? FileManager.default.removeItem(at: temporaryURL)
            guard rollbackFailures.isEmpty else {
                throw SupportDirectoryArchiveError.rollbackFailed(
                    commit: commitError.localizedDescription,
                    rollback: rollbackFailures.joined(separator: "; ")
                )
            }
            throw commitError
        }

        return ExportResult(
            archiveURL: destinationURL,
            fileCount: exported.fileCount,
            totalBytes: exported.totalBytes,
            skippedSymbolicLinks: exported.skippedSymbolicLinks
        )
    }
}

extension FileManager {
    /// Creates a 0700 directory (and intermediates) for archive staging.
    func createPrivateDirectory(at url: URL) throws {
        try createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
    }

    /// Removes the item at `url`; `false` when there is none.
    func removeItemIfExists(at url: URL) throws -> Bool {
        guard fileExists(atPath: url.path) else { return false }
        try removeItem(at: url)
        return true
    }
}
