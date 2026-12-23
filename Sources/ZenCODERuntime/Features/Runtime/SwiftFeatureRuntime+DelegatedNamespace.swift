//
//  SwiftFeatureRuntime+DelegatedNamespace.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ToolCore

extension SwiftFeatureRuntime {
    // MARK: - Delegated namespace

    /// One name a feature routes, as the delegated namespace check sees it.
    private struct DelegatedNamespaceEntry {
        let value: String
        /// How the entry is named in a refusal.
        let label: String
        /// Whether the entry routes every name it prefixes.
        let isPrefix: Bool
    }

    /// Refuses a feature that a delegated Builder builds, scaffolds, or
    /// installs when one of its tool names, aliases, or declared tool name
    /// prefixes, or the prefix derived from one of its tool names
    /// (``toolNamePrefix(from:)``), takes a namespace it does not own:
    /// - the core catalog: the entry is not exposable
    ///   (``isExposableToolName(_:)``), starts with the namespace of a core
    ///   tool (``coreToolNamespaces``: `local.read.pdf`, `skills.list.x`),
    ///   or, as a prefix, covers a core tool name;
    /// - a name of another loaded feature (one with a different ID): the entry
    ///   is one of its tools or aliases, falls under one of its prefixes, or,
    ///   as a prefix, covers one of its tools, aliases, or prefixes, or
    ///   extends one of its tools or aliases (`foo.bar.` against the tool
    ///   `foo.bar`).
    /// Called only for a delegated Builder, before anything is written or
    /// built; every other caller keeps the general validation alone.
    func ensureDelegatedFeatureNamespace(
        featureID: String,
        toolNames: [String],
        toolNameAliases: [String],
        toolNamePrefixes: [String]
    ) throws {
        if let refusal = delegatedNamespaceRefusal(
            featureID: featureID,
            action: "built",
            toolNames: toolNames,
            toolNameAliases: toolNameAliases,
            toolNamePrefixes: toolNamePrefixes
        ) {
            throw DirectToolError.permissionDenied(refusal)
        }
    }

    /// Refuses a delegated Builder's `feature.enable` of `featureID` when the
    /// manifest that `setFeature(id:enabled:)` would enable fails the check
    /// of ``ensureDelegatedFeatureNamespace(featureID:toolNames:toolNameAliases:toolNamePrefixes:)``
    /// with its tool names, aliases, and prefixes. Without such a manifest (a
    /// catalog feature that is not installed, an unknown ID, an explicitly
    /// constructed runtime) there is nothing to check, and the enable reports
    /// as it always did.
    func ensureDelegatedFeatureNamespace(enabling featureID: String) throws {
        guard explicitFeatures == nil,
              let record = SwiftFeatureRegistry
                  .discoverFeatureRecords(searchRoots: featureSearchRoots, fileManager: fileManager)
                  .first(where: { $0.id == featureID }) else {
            return
        }
        if let refusal = delegatedNamespaceRefusal(
            featureID: record.id,
            action: "enabled",
            toolNames: record.tools.map(\.name),
            toolNameAliases: record.toolNameAliases,
            toolNamePrefixes: record.toolNamePrefixes
        ) {
            throw DirectToolError.permissionDenied(refusal)
        }
    }

    /// The refusal of the delegated namespace check, or `nil` when the
    /// feature passes it; `action` names what the refused call does.
    func delegatedNamespaceRefusal(
        featureID: String,
        action: String,
        toolNames: [String],
        toolNameAliases: [String],
        toolNamePrefixes: [String]
    ) -> String? {
        let entries = toolNames.map {
            DelegatedNamespaceEntry(value: $0, label: "its tool '\($0)'", isPrefix: false)
        } + toolNameAliases.map {
            DelegatedNamespaceEntry(value: $0, label: "its alias '\($0)'", isPrefix: false)
        } + toolNamePrefixes.map {
            DelegatedNamespaceEntry(value: $0, label: "its tool prefix '\($0)'", isPrefix: true)
        } + toolNames.map { toolName in
            let prefix = Self.toolNamePrefix(from: toolName)
            return DelegatedNamespaceEntry(
                value: prefix,
                label: "the namespace '\(prefix)' of its tool '\(toolName)'",
                isPrefix: true
            )
        }
        let refusal = "Feature '\(featureID)' cannot be \(action) by a delegated Builder"
        let remedy = "Give the feature a namespace of its own."
        for entry in entries {
            if let coreOwner = Self.coreNamespaceOwner(of: entry) {
                return "\(refusal): \(entry.label) \(coreOwner). \(remedy)"
            }
            for feature in features where feature.id != featureID {
                if let collision = namespaceCollision(of: entry, with: feature) {
                    return "\(refusal): \(entry.label) \(collision) of the loaded feature '\(feature.id)'. \(remedy)"
                }
            }
        }
        return nil
    }

    /// How `entry` collides with the core catalog, for a refusal, or `nil`
    /// when it does not: it is not exposable (``isExposableToolName(_:)``),
    /// it starts with a core namespace (``coreToolNamespaces``), which a
    /// session allowing a core tool would find relevant
    /// (`SwiftFeatureBundle.isRelevant(allowedToolNames:)`), or, as a
    /// prefix, it covers a core tool name (a declared prefix that does not
    /// end in `.` routes every name it starts).
    private static func coreNamespaceOwner(of entry: DelegatedNamespaceEntry) -> String? {
        guard isExposableToolName(entry.value) else {
            return coreCatalogOverlap(of: entry.value) ?? "overlaps the core tools"
        }
        if let namespace = coreToolNamespaces.first(where: { entry.value.hasPrefix($0) }) {
            return "falls in the namespace '\(namespace)' of the core tools"
        }
        if entry.isPrefix,
           let coreToolName = sortedExposureReservedToolNames.first(where: { $0.hasPrefix(entry.value) }) {
            return "covers the core tool '\(coreToolName)'"
        }
        return nil
    }

    /// How `entry` collides with `feature`, or `nil` when it does not. A
    /// prefix that extends one of its tools or aliases (`foo.bar.` against
    /// `foo.bar`) collides because a session allowing that name would find
    /// the prefix relevant (`SwiftFeatureBundle.isRelevant(allowedToolNames:)`).
    private func namespaceCollision(
        of entry: DelegatedNamespaceEntry,
        with feature: SwiftFeatureBundle
    ) -> String? {
        let names = knownTools(for: feature).map { ("tool", $0.name) }
            + feature.toolNameAliases.map { ("alias", $0) }
        if let (kind, name) = names.first(where: { $0.1 == entry.value }) {
            return "is also the \(kind) '\(name)'"
        }
        if let prefix = feature.toolNamePrefixes.first(where: { entry.value.hasPrefix($0) }) {
            return "falls under the tool prefix '\(prefix)'"
        }
        guard entry.isPrefix else {
            return nil
        }
        if let (kind, name) = (names + feature.toolNamePrefixes.map { ("tool prefix", $0) })
            .first(where: { $0.1.hasPrefix(entry.value) }) {
            return "covers the \(kind) '\(name)'"
        }
        if let (kind, name) = names.first(where: { !$0.1.isEmpty && entry.value.hasPrefix($0.1) }) {
            return "extends the \(kind) '\(name)'"
        }
        return nil
    }
}
