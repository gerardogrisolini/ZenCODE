//
//  SwiftFeatureRuntime+ReadOnlyGrant.swift
//  ZenCODE
//
//  The tools of features under the grant of a read-only profile.
//

import Foundation
import ToolCore

/// The part of a tool grant that restricts the tools of features for a
/// read-only profile.
///
/// Such a grant carries ``marker``, a reserved entry that names no tool, so the
/// restriction travels with the grant through sessions, sub-agents, and saved
/// snapshots. Only ``AgentProfile/resolvedAllowedToolNames(_:)`` adds or
/// removes it, for the profile that composes the grant; an empty grant never
/// carries it. It makes no feature relevant and grants no tool.
///
/// Under it a tool of a feature is offered and run only when
/// ``SwiftFeatureRuntime/ToolListing/isAdmittedByReadOnlyGrant(_:)`` admits it.
enum ReadOnlyToolGrant {
    static let marker = "policy:read-only-feature-tools"

    static func isReadOnly(_ allowedToolNames: Set<String>?) -> Bool {
        allowedToolNames?.contains(marker) == true
    }

    /// The entries of `allowedToolNames` that can name tools.
    static func toolNames(in allowedToolNames: Set<String>) -> Set<String> {
        allowedToolNames.subtracting([marker])
    }
}

extension SwiftFeatureRuntime.ToolListing {
    /// Whether a read-only grant offers and runs `toolName`, a tool of the
    /// feature these tools belong to.
    ///
    /// It does not when the list of the tools could not be read, when the name
    /// is not in it, or when a contract of the tool declares file edits. When
    /// the feature classifies its tools (at least one of them declares an
    /// effect), the tool must also declare one: it only observes, or verifies.
    func isAdmittedByReadOnlyGrant(_ toolName: String) -> Bool {
        let named = tools.filter { $0.name == toolName }
        let contracts = named.compactMap(\.hostContract)
        guard isComplete,
              !named.isEmpty,
              !contracts.contains(where: { $0.fileAccess?.editsFilesWhen != nil }) else {
            return false
        }
        guard tools.contains(where: { $0.hostContract?.effect != nil }) else {
            return true
        }
        return contracts.contains { contract in
            switch contract.effect {
            case .observation, .verification: true
            case nil: false
            }
        }
    }
}

extension SwiftFeatureRuntime {
    /// The known tools of `feature` (``knownTools(for:)``) as a listing: it is
    /// incomplete while a feature that discovers its tools at runtime has no
    /// successful discovery cached.
    func knownListing(for feature: SwiftFeatureBundle) -> ToolListing {
        ToolListing(
            tools: knownTools(for: feature),
            isComplete: !feature.discoversToolsAtRuntime
                || runtimeDiscoveredToolsByFeatureID[feature.id] != nil
        )
    }

    /// `tools` of one feature as a grant offers them: under a read-only one,
    /// only those that `listing`, the whole list of that feature, admits.
    func offered(
        _ tools: [ToolDescriptor],
        from listing: ToolListing,
        allowedToolNames: Set<String>?
    ) -> [ToolDescriptor] {
        guard ReadOnlyToolGrant.isReadOnly(allowedToolNames) else {
            return tools
        }
        return tools.filter { listing.isAdmittedByReadOnlyGrant($0.name) }
    }

    /// The entries of `allowedToolNames` that can be named as tools of a
    /// session: never the read-only marker and, under it, no tool of a feature
    /// that the grant does not admit, as far as its tools are already known. A
    /// feature's prefix names no tool and is kept. Never starts a feature's
    /// tool discovery.
    func presentableToolNames(in allowedToolNames: Set<String>) -> Set<String> {
        let toolNames = ReadOnlyToolGrant.toolNames(in: allowedToolNames)
        guard ReadOnlyToolGrant.isReadOnly(allowedToolNames) else {
            return toolNames
        }
        return toolNames.filter { toolName in
            guard let feature = features.first(where: { $0.contains(toolName: toolName) }),
                  !feature.toolNamePrefixes.contains(toolName) else {
                return true
            }
            return knownListing(for: feature).isAdmittedByReadOnlyGrant(toolName)
        }
    }
}
