//
//  ChatSessionController+ComposedToolSelection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension ChatSessionController {
    // MARK: - Tools

    package func selectedAllowedToolNames(
        discoverExternalTools: Bool = true
    ) async -> Set<String> {
        let intrinsicToolNames = intrinsicAllowedToolNamesForSelectedAgent()
        let baseItems = await toolSelectionItems()
        guard !selection.toolKeys.isEmpty else {
            return allowedToolNamesIncludingSelectedPromptSkills(
                intrinsicToolNames
            )
        }

        selection.toolKeys = TerminalToolSelectionCatalog.normalizedSelectionKeys(
            selection.toolKeys,
            items: baseItems
        )
        _ = discoverExternalTools
        let items = baseItems
        var allowedToolNames = TerminalToolSelectionCatalog.allowedToolNames(
            for: selection.toolKeys,
            items: items
        )
        allowedToolNames.formUnion(intrinsicToolNames)
        return allowedToolNamesIncludingSelectedPromptSkills(allowedToolNames)
    }

    /// The tool groups the session can select: the feature tools of the
    /// environment's feature runtime, the MCP tools known to the management
    /// runtime, and its session tools
    /// (``ChatSessionManagementRuntime/sessionToolDescriptors``), plus
    /// `additionalDescriptors`.
    package func toolSelectionItems(
        additionalDescriptors: [DirectToolDescriptor] = []
    ) async -> [TerminalToolSelectionItem] {
        let knownMCPDescriptors = await managementRuntime?.knownMCPToolDescriptors(
            allowedToolNames: nil,
            preferredWorkspaceRootURL: workingDirectory,
            sessionID: nil
        ) ?? []
        let featureStatuses = await environment.featureRuntime?.featureStatuses(
            includeTools: true,
            includeDisabled: true
        ) ?? []
        return Self.toolSelectionItems(
            featureStatuses: featureStatuses,
            additionalDescriptors: DirectToolExecutor.canonicalized(
                knownMCPDescriptors + additionalDescriptors
            ),
            sessionToolDescriptors: managementRuntime?.sessionToolDescriptors ?? []
        )
    }

    nonisolated static func toolSelectionItems(
        featureStatuses: [SwiftFeatureStatus],
        additionalDescriptors: [DirectToolDescriptor] = [],
        sessionToolDescriptors: [DirectToolDescriptor] = []
    ) -> [TerminalToolSelectionItem] {
        TerminalToolSelectionCatalog.items(
            featureStatuses: featureStatuses,
            additionalDescriptors: additionalDescriptors,
            sessionToolDescriptors: sessionToolDescriptors
        )
    }

    func intrinsicAllowedToolNamesForSelectedAgent() -> Set<String> {
        AgentProfileStore.isBuilderAgent(selection.agent)
            ? AgentProfileStore.featureManagementToolNames
            : []
    }

    /// The tool selection keys that `rawValues` (tool references such as an
    /// agent profile's `tools`) name among `items`.
    package nonisolated static func toolSelectionKeys(
        from rawValues: [String],
        items: [TerminalToolSelectionItem]
    ) -> Set<String> {
        var selectedKeys = Set<String>()
        for rawValue in rawValues {
            selectedKeys.formUnion(
                TerminalToolSelectionCatalog.selectionKeys(
                    for: rawValue,
                    items: items
                )
            )
        }
        return selectedKeys
    }
}
