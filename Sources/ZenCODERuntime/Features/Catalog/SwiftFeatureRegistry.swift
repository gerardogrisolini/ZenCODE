//
//  SwiftFeatureRegistry.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import ToolCore

public enum SwiftFeatureStateStore {
    public static let stateFilename = "feature-state.json"

    public static func stateURL(fileManager: FileManager = .default) -> URL {
        AppStorageDirectory
            .appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(stateFilename)
            .standardizedFileURL
    }

    public static func load(
        fileManager: FileManager = .default
    ) -> SwiftFeatureState {
        let url = stateURL(fileManager: fileManager)
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SwiftFeatureState.self, from: data) else {
            return SwiftFeatureState()
        }
        return SwiftFeatureState(
            version: SwiftFeatureState.currentVersion,
            disabledBundledFeatureIDs: state.disabledBundledFeatureIDs,
            enabledBundledFeatureIDs: state.enabledBundledFeatureIDs
        )
    }

    public static func setBundledFeature(
        id rawID: String,
        enabled: Bool,
        fileManager: FileManager = .default
    ) throws {
        guard let id = rawID.nilIfBlank else {
            throw DirectToolError.missingArgument("id")
        }

        let state = load(fileManager: fileManager)
        var disabledIDs = Set(state.disabledBundledFeatureIDs)
        var enabledIDs = Set(state.enabledBundledFeatureIDs)
        if SwiftFeatureState.defaultDisabledBundledFeatureIDs.contains(id) {
            if enabled {
                enabledIDs.insert(id)
                disabledIDs.remove(id)
            } else {
                enabledIDs.remove(id)
                disabledIDs.insert(id)
            }
        } else if enabled {
            disabledIDs.remove(id)
            enabledIDs.remove(id)
        } else {
            disabledIDs.insert(id)
            enabledIDs.remove(id)
        }
        try save(
            SwiftFeatureState(
                disabledBundledFeatureIDs: Array(disabledIDs),
                enabledBundledFeatureIDs: Array(enabledIDs)
            ),
            fileManager: fileManager
        )
    }

    private static func save(
        _ state: SwiftFeatureState,
        fileManager: FileManager
    ) throws {
        let url = stateURL(fileManager: fileManager)
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(state).write(to: url, options: [.atomic])
    }
}

public enum SwiftFeatureRegistry {
    public static let manifestFilename = "feature.json"
    /// Source packages promoted into ZenCODE carry distribution metadata rather
    /// than the Builder-only runtime manifest.
    public static let distributionManifestFilename = "feature-distribution.json"

    public static func appFeatureRootURL(
        fileManager: FileManager = .default
    ) -> URL {
        AppStorageDirectory
            .appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent("features", isDirectory: true)
            .standardizedFileURL
    }

    /// Every feature package installed under `searchRoots`, sorted by id.
    ///
    /// A package whose id belongs to a retired optional feature (see
    /// `SwiftBundledFeatureCatalog.retiredFeatureCoreGroupKeys`) is skipped
    /// here, at the single point shared by every discovery path, so it is
    /// never loaded, listed, or run. Its folder is left on disk untouched.
    public static func discoverFeatureRecords(
        searchRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> [SwiftFeatureRecord] {
        let roots = searchRoots ?? [appFeatureRootURL(fileManager: fileManager)]
        return roots.flatMap { root in
            discoverFeatureRecords(
                under: root.standardizedFileURL,
                fileManager: fileManager
            )
        }.sorted { lhs, rhs in
            lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    private static func discoverFeatureRecords(
        under rootURL: URL,
        fileManager: FileManager
    ) -> [SwiftFeatureRecord] {
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var records: [SwiftFeatureRecord] = []
        while let url = enumerator.nextObject() as? URL {
            guard url.lastPathComponent == manifestFilename,
                  let record = featureRecord(
                      manifestURL: url.standardizedFileURL,
                      fileManager: fileManager
                  ),
                  !SwiftBundledFeatureCatalog.isRetiredFeatureID(record.id) else {
                continue
            }
            records.append(record)
        }
        return records
    }

    public static func featureRecord(
        manifestURL: URL,
        fileManager: FileManager
    ) -> SwiftFeatureRecord? {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(SwiftFeatureManifest.self, from: data) else {
            return nil
        }

        let executableURL = resolvedExecutableURL(
            manifest.executable,
            relativeTo: manifestURL.deletingLastPathComponent()
        )
        let executableAvailable = fileManager.isExecutableFile(atPath: executableURL.path)
        return SwiftFeatureRecord(
            id: manifest.id,
            displayName: manifest.displayName,
            description: manifest.description,
            source: .generated,
            isCore: false,
            executableURL: executableURL,
            manifestURL: manifestURL,
            manifestEnabled: manifest.enabled,
            executableAvailable: executableAvailable,
            tools: manifest.tools.map(\.toolDescriptor),
            toolNamePrefixes: manifest.toolNamePrefixes,
            toolNameAliases: manifest.toolNameAliases,
            discoversToolsAtRuntime: manifest.discoversToolsAtRuntime,
            supportsPersistentSession: manifest.supportsPersistentSession,
            invocationTimeoutSeconds: manifest.invocationTimeoutSeconds,
            build: manifest.build,
            generated: manifest.generated,
            adoptedFrom: manifest.generated?.adoptedFrom,
            issue: executableAvailable ? nil : "Executable not found or not executable.",
            manifestHost: manifest.host
        )
    }

    /// The installed feature package whose manifest declares `id`.
    ///
    /// The canonical `<root>/<id>/feature.json` written by `feature.install` and
    /// optional-feature installation is read directly, root by root, and is
    /// accepted only when it passes the same filters as the recursive scan.
    /// `feature.scaffold` may place a package elsewhere under the root (or under
    /// a folder name that differs from its manifest id), so a missing or
    /// rejected canonical manifest falls back to the full scan.
    public static func featureRecord(
        id: String,
        searchRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> SwiftFeatureRecord? {
        let roots = searchRoots ?? [appFeatureRootURL(fileManager: fileManager)]
        for root in roots {
            if let record = canonicalFeatureRecord(
                id: id,
                under: root.standardizedFileURL,
                fileManager: fileManager
            ) {
                return record
            }
        }
        return discoverFeatureRecords(
            searchRoots: searchRoots,
            fileManager: fileManager
        ).first { $0.id == id }
    }

    /// Reads `<root>/<id>/feature.json` and returns its record only when the
    /// recursive scan in `discoverFeatureRecords(under:fileManager:)` would
    /// also have accepted it: `id` is a single, non-hidden path component, the
    /// package folder is a real (non-symlinked), non-hidden directory that is
    /// not a bundle package, the manifest itself is not hidden, its declared id
    /// equals `id`, and the id is not retired.
    private static func canonicalFeatureRecord(
        id: String,
        under rootURL: URL,
        fileManager: FileManager
    ) -> SwiftFeatureRecord? {
        guard !id.isEmpty,
              !id.hasPrefix("."),
              !id.contains("/"),
              !SwiftBundledFeatureCatalog.isRetiredFeatureID(id) else {
            return nil
        }
        let directoryURL = rootURL.appendingPathComponent(id, isDirectory: true)
        guard let directoryValues = try? directoryURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .isPackageKey]
        ),
            directoryValues.isDirectory == true,
            directoryValues.isSymbolicLink != true,
            directoryValues.isHidden != true,
            directoryValues.isPackage != true else {
            return nil
        }
        let manifestURL = directoryURL.appendingPathComponent(manifestFilename)
        guard let manifestValues = try? manifestURL.resourceValues(forKeys: [.isHiddenKey]),
              manifestValues.isHidden != true,
              let record = featureRecord(
                  manifestURL: manifestURL.standardizedFileURL,
                  fileManager: fileManager
              ),
              record.id == id else {
            return nil
        }
        return record
    }

    public static func setFeatureManifestEnabled(
        manifestURL: URL,
        enabled: Bool,
        fileManager: FileManager = .default
    ) throws {
        let data = try Data(contentsOf: manifestURL)
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        guard var dictionary = value.objectValue?.mapValues(\.jsonObject) else {
            throw DirectToolError.permissionDenied(
                "Feature manifest is not a JSON object: \(manifestURL.path)"
            )
        }
        dictionary["enabled"] = enabled
        let outputData = try JSONValue(jsonObject: dictionary).jsonData(
            outputFormatting: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try fileManager.createDirectory(
            at: manifestURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try outputData.write(to: manifestURL, options: [.atomic])
    }

    public static func resolvedExecutableURL(
        _ path: String,
        relativeTo directoryURL: URL
    ) -> URL {
        let expandedPath = NSString(string: path).expandingTildeInPath
        if expandedPath.hasPrefix("/") {
            return URL(fileURLWithPath: expandedPath).standardizedFileURL
        }
        return directoryURL
            .appendingPathComponent(expandedPath)
            .standardizedFileURL
    }
}
