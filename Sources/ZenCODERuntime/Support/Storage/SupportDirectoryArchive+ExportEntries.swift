//
//  SupportDirectoryArchive+ExportEntries.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension SupportDirectoryArchive {
    /// Records every regular file (hidden and nested) in sorted order. A symbolic
    /// link outside the silent exclusions is recorded as skipped instead of
    /// failing the walk; it is never followed, so a link to a directory is not
    /// traversed. `supportDirectories` are the directories the features
    /// declare, whose run-time entries are among the silent exclusions.
    static func collectExportEntries(
        sourceURL: URL,
        archiveURL: URL,
        additionalExcludedArchiveURL: URL?,
        fileManager: FileManager,
        supportDirectories: [SwiftFeatureHostDeclaration.SupportDirectory] =
            SwiftBundledFeatureCatalog.supportDirectories
    ) throws -> ExportCollection {
        var excludedPaths = Set(
            temporaryArtifactPaths(in: sourceURL).map(\.path)
        )
        if isDescendant(archiveURL, of: sourceURL) {
            excludedPaths.insert(archiveURL.path)
        }
        if let additionalExcludedArchiveURL,
           isDescendant(additionalExcludedArchiveURL, of: sourceURL) {
            excludedPaths.insert(additionalExcludedArchiveURL.path)
        }

        func relativePath(of path: String) -> String {
            path.dropFirst(sourceURL.path.count)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }

        /// Whether `directoryURL` is `<sourceURL>/features/<id>`, the root of one
        /// installed feature package. Compares path components relative to the
        /// source, so trailing slashes never matter.
        func isFeaturePackageDirectory(_ directoryURL: URL) -> Bool {
            let components = relativePath(of: directoryURL.path).split(separator: "/")
            return components.count == 2 && components[0] == featuresDirectoryName
        }

        /// The run-time entries of each declared directory, by its path
        /// components relative to the source.
        let runtimeEntryNames: [[String]: Set<String>] = DeclaredSupportDirectory
            .validated(supportDirectories)
            .reduce(into: [:]) { result, directory in
                result[directory.components, default: []].formUnion(directory.archiveExcludedEntries)
            }

        var entries: [ManifestEntry] = []
        var skippedSymbolicLinks: [SkippedSymbolicLink] = []
        var pending = [sourceURL]
        while let directoryURL = pending.popLast() {
            let children = try fileManager.contentsOfDirectory(
                atPath: directoryURL.path
            )
            // Compares path components relative to the source, so trailing
            // slashes never matter.
            let runtimeEntries = runtimeEntryNames[
                relativePath(of: directoryURL.path).split(separator: "/").map(String.init)
            ] ?? []
            for child in children.sorted() {
                let childURL = directoryURL.appendingPathComponent(child)
                // Skip anything in the reserved `.zencode-import-` namespace (import
                // staging, export temporaries) left behind by another operation.
                guard !child.hasPrefix(importStagingNamePrefix) else {
                    continue
                }
                // Downloaded voice-mode programs and models are large and
                // downloaded again with zen --setup; they never enter a
                // backup. The same holds for `embeddings/`, the folder of the
                // retired local embedding server and models (10.1.0-10.2.0):
                // gigabytes that no release reads any more, which may also hold
                // an API key.
                guard directoryURL != sourceURL
                    || (child != SherpaOnnxVoiceInstallation.directoryName
                        && child != retiredEmbeddingsDirectoryName) else {
                    continue
                }
                // The build output of the installed features
                // (`features/<id>/.build`) is regenerable (rebuilt from
                // zen --setup > Features or with feature.build) and its `release`
                // symlink cannot be archived; it never enters a backup.
                guard child != featureBuildDirectoryName
                    || !isFeaturePackageDirectory(directoryURL) else {
                    continue
                }
                // The per-run state a feature declares at the root of its
                // directory is recreated at every launch and may be a
                // dangling symlink; it never enters a backup, whatever its
                // file type.
                guard !runtimeEntries.contains(child) else {
                    continue
                }
                let values = try childURL.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
                )
                if values.isSymbolicLink == true {
                    // Neither the link nor its target is archived. The target
                    // is read verbatim (never resolved) for the export summary.
                    skippedSymbolicLinks.append(
                        SkippedSymbolicLink(
                            path: relativePath(of: childURL.path),
                            destination: try? fileManager.destinationOfSymbolicLink(
                                atPath: childURL.path
                            )
                        )
                    )
                    continue
                }
                if values.isDirectory == true {
                    pending.append(childURL)
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let standardizedPath = childURL.standardizedFileURL.path
                guard !excludedPaths.contains(standardizedPath) else {
                    continue
                }
                let data = try Data(contentsOf: childURL)
                entries.append(
                    ManifestEntry(
                        path: relativePath(of: standardizedPath),
                        sha256: data.sha256Hex(),
                        size: UInt64(data.count)
                    )
                )
            }
        }
        return ExportCollection(
            entries: entries.sorted { $0.path < $1.path },
            skippedSymbolicLinks: skippedSymbolicLinks.sorted { $0.path < $1.path }
        )
    }

    /// Whether `url` is inside `directory` (path-component boundary, so siblings
    /// with a common textual prefix do not match).
    static func isDescendant(_ url: URL, of directory: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let directoryPath = directory.standardizedFileURL.path
        return path.hasPrefix(directoryPath + "/")
    }

    /// Paths a concurrent export/import writes into the source directory and
    /// that must never be captured inside a backup, and the encrypted secrets of
    /// Linux, which only this user of this computer can read: the archived
    /// `settings.json` has them.
    static func temporaryArtifactPaths(in sourceURL: URL) -> [URL] {
        [
            SensitiveManifestCoordination.lockFileURL(in: sourceURL),
            SensitiveManifestCoordination.journalFileURL(in: sourceURL),
            sourceURL.appendingPathComponent(encryptedSecretsFilename).standardizedFileURL
        ]
    }

    /// `SystemdSecretVault.filename`, which exists on Linux only; a directory
    /// that comes from there may still have the file.
    static let encryptedSecretsFilename = AgentSettingsManifestStore.settingsFilename + ".secrets"

    static let importStagingNamePrefix = ".zencode-import-"
}
