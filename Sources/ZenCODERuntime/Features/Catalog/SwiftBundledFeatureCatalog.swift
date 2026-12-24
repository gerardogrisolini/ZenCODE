//
//  SwiftBundledFeatureCatalog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import ZenPackageMetadata

/// Runtime view of the optional feature packages shipped in the ZenCODE source
/// tree.
///
/// These are **not** executables distributed next to `zen`. Each entry is a
/// self-contained SwiftPM package under `sourceRelativePath` that the user can
/// install from source into `~/.zencode/features/<id>/`, where it behaves
/// exactly like a package created by the local feature Builder.
///
/// No feature is described here: every package declares itself in its
/// `feature-distribution.json`, `Scripts/GenerateFeatureCatalog.swift` collects
/// the declarations in `ZenBundledFeatureCatalog`, and this type decodes them.
/// What the declarations ask of the host is in
/// `SwiftBundledFeatureCatalog+Host.swift`.
package enum SwiftBundledFeatureCatalog {
    /// Optional feature packages that this catalog no longer ships because
    /// their tools are now built into the ZenCODE core, mapped to the core
    /// `/tools` group key that replaced them.
    ///
    /// This is the single list of retired feature ids. Feature discovery
    /// ignores a package installed under the user feature root with one of
    /// these ids, so it is never loaded, listed, or run, and its folder is
    /// left on disk untouched. Persisted `feature:<id>` and `<id>` tool
    /// selections stay readable as aliases of the replacing core group and
    /// are rewritten to its key only when agent profiles are saved.
    static let retiredFeatureCoreGroupKeys: [String: String] = [
        "search-tools": "search"
    ]

    static func isRetiredFeatureID(_ id: String) -> Bool {
        retiredFeatureCoreGroupKeys[id] != nil
    }

    /// Runtime definitions of the optional feature packages, sorted by id.
    static func definitions() -> [SwiftFeatureRuntime.BundledFeatureDefinition] {
        entries.map(\.definition)
    }

    struct Entry: Sendable {
        let metadata: ZenBundledFeatureMetadata
        let definition: SwiftFeatureRuntime.BundledFeatureDefinition
        let host: SwiftFeatureHostDeclaration?
    }

    /// The catalog is static data, so it is decoded once and shared by every
    /// caller. A record that does not decode is a build error of the catalog,
    /// never a user error: skipping it would also drop its consent rules.
    static let entries: [Entry] = ZenBundledFeatureCatalog.all.map { metadata in
        do {
            return try entry(for: metadata)
        } catch {
            preconditionFailure("Invalid bundled feature declaration for \(metadata.id): \(error)")
        }
    }

    static func entry(for metadata: ZenBundledFeatureMetadata) throws -> Entry {
        let declaration = try JSONDecoder().decode(
            Declaration.self,
            from: Data(metadata.declarationJSON.utf8)
        )
        return Entry(
            metadata: metadata,
            definition: SwiftFeatureRuntime.BundledFeatureDefinition(
                id: metadata.id,
                executableName: metadata.productName,
                description: declaration.description,
                sourceRelativePath: metadata.sourceRelativePath,
                tools: [],
                toolNamePrefixes: declaration.toolNamePrefixes ?? [],
                toolNameAliases: declaration.toolNameAliases ?? [],
                discoversToolsAtRuntime: declaration.discoversToolsAtRuntime ?? false,
                supportsPersistentSession: declaration.supportsPersistentSession ?? false,
                invocationTimeoutSeconds: declaration.invocationTimeoutSeconds
            ),
            host: declaration.host
        )
    }

    /// The part of `ZenBundledFeatureMetadata.declarationJSON` that the
    /// metadata does not already expose.
    private struct Declaration: Decodable {
        let description: String?
        let toolNamePrefixes: [String]?
        let toolNameAliases: [String]?
        let discoversToolsAtRuntime: Bool?
        let supportsPersistentSession: Bool?
        let invocationTimeoutSeconds: TimeInterval?
        let host: SwiftFeatureHostDeclaration?
    }
}
