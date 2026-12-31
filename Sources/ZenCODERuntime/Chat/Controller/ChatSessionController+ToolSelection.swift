//
//  ChatSessionController+ToolSelection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Tool selection: the tool menu, `/tools`, and keeping the running
//  session's tool options in step with the selection.
//

import Foundation

extension ChatSessionController {
    // MARK: - Tools

    /// The selection keys (`feature:<id>`) of the features the feature runtime
    /// exposes to this session because one of its Builder sub-agents built
    /// them. Empty without a feature runtime. A read: it never changes the
    /// selection or the exposures.
    private func exposedFeatureSelectionKeys() async -> Set<String> {
        guard let featureRuntime = environment.featureRuntime else {
            return []
        }
        return Set(
            await featureRuntime.exposedFeatureIDs(sessionID: sessionID)
                .map(TerminalToolSelectionCatalog.featurePackageKey(id:))
        )
    }

    /// The tool menu: every tool group, the selected ones ticked. A feature
    /// exposed to the session counts as selected.
    func toolChoices() async -> ChatChoiceList {
        let items = await toolSelectionItems()
        let exposedKeys = await exposedFeatureSelectionKeys()
        return ChatChoiceList(
            title: "Tools",
            items: items.map { item in
                ChatChoiceItem(
                    id: item.key,
                    title: item.title,
                    detail: item.detail,
                    group: item.groupTitle
                )
            },
            selectedIDs: TerminalToolSelectionCatalog.normalizedSelectionKeys(
                selection.toolKeys.union(exposedKeys),
                items: items
            )
        )
    }

    /// `/tools`: asks the host for the tool groups and applies them.
    public func chooseTools() async -> ChatSelectionOutcome {
        guard host.capabilities.contains(.multipleChoice) else {
            return ChatSelectionOutcome(notices: [
                .requiresInteractiveHost(.toolSelection(await activeToolsSummary())),
            ])
        }

        let choices = await toolChoices()
        guard let selectedKeys = await host.chooseMany(
            title: choices.title,
            items: choices.items,
            selectedIDs: choices.selectedIDs
        ) else {
            return ChatSelectionOutcome(notices: [.activeTools(await activeToolsSummary())])
        }
        return await selectTools(keys: selectedKeys)
    }

    /// Selects the tool groups `rawSelection` names (`all`, `none`, names,
    /// packages, numbers).
    public func selectTools(rawSelection: String) async throws -> ChatSelectionOutcome {
        let items = await toolSelectionItems()
        let selectedKeys = try TerminalToolSelectionCatalog.parseSelection(
            rawSelection,
            items: items
        )
        return await selectTools(keys: selectedKeys)
    }

    /// Selects the tool groups `keys` and keeps the session in step: a
    /// changed allowlist rebuilds it (keeping the conversation and telling
    /// the model what changed), otherwise its options are updated.
    ///
    /// The selection is authoritative: the exposures of the session's
    /// features are revoked. A feature the menu showed ticked is in `keys`
    /// and so stays selected; one the user unticked is no longer exposed.
    public func selectTools(keys: Set<String>) async -> ChatSelectionOutcome {
        let previousKeys = selection.toolKeys
        let items = await toolSelectionItems()
        selection.toolKeys = TerminalToolSelectionCatalog.normalizedSelectionKeys(
            keys,
            items: items
        )
        await environment.featureRuntime?.revokeExposures(sessionID: sessionID)
        renewSystemPrompt()
        composedTools = nil
        _ = await requestWorkspaceAccessIfNeeded()
        let shouldDiscoverExternalTools = Self.shouldDiscoverExternalTools(
            previousKeys: previousKeys,
            selectedKeys: selection.toolKeys,
            items: items
        )
        await presentSessionStateChanged()
        let update = await updateSessionToolOptionsReportingChange(
            discoverExternalTools: shouldDiscoverExternalTools
        )
        let activeToolNames = await resolvedActiveToolNames(
            fallbackAllowedToolNames: update.allowedToolNames
        )
        let renderItems = await toolSelectionItems()
        return ChatSelectionOutcome(
            change: update.change,
            notices: [
                .activeTools(
                    ChatActiveToolsSummary(
                        toolNames: activeToolNames,
                        items: renderItems,
                        selectedKeys: selection.toolKeys
                    )
                ),
            ]
        )
    }

    /// The tool groups the session exposes now, as the terminal's startup
    /// summary and `/tools` list them. A feature exposed to the session
    /// counts among the selected groups.
    public func activeToolsSummary() async -> ChatActiveToolsSummary {
        let allowedToolNames = await selectedAllowedToolNames(
            discoverExternalTools: false
        )
        let activeToolNames = await resolvedActiveToolNames(
            fallbackAllowedToolNames: allowedToolNames
        )
        let items = await toolSelectionItems()
        let exposedKeys = await exposedFeatureSelectionKeys()
        return ChatActiveToolsSummary(
            toolNames: activeToolNames,
            items: items,
            selectedKeys: selection.toolKeys.union(exposedKeys)
        )
    }

    /// Uses the backend's resolved descriptor set so runtime-discovered
    /// feature prefixes such as `git.` are not presented as active groups
    /// with zero tools.
    package func resolvedActiveToolNames(
        fallbackAllowedToolNames: Set<String>
    ) async -> [String] {
        let activeDescriptors = await managementRuntime?.activeToolDescriptors(
            sessionID: sessionID
        ) ?? []
        return Self.resolvedActiveToolNames(
            fallbackAllowedToolNames: await presentableToolNames(fallbackAllowedToolNames),
            activeDescriptors: activeDescriptors
        )
    }

    /// `allowedToolNames` as the tools of this session can be named to the
    /// user or to the model (``SwiftFeatureRuntime/presentableToolNames(in:)``).
    private func presentableToolNames(_ allowedToolNames: Set<String>) async -> Set<String> {
        await environment.featureRuntime?.presentableToolNames(in: allowedToolNames)
            ?? ReadOnlyToolGrant.toolNames(in: allowedToolNames)
    }

    nonisolated static func resolvedActiveToolNames(
        fallbackAllowedToolNames: Set<String>,
        activeDescriptors: [DirectToolDescriptor]
    ) -> [String] {
        let activeToolNames = Set(activeDescriptors.map(\.name))
        return (activeToolNames.isEmpty ? fallbackAllowedToolNames : activeToolNames)
            .sorted()
    }

    nonisolated static func shouldDiscoverExternalTools(
        previousKeys: Set<String>,
        selectedKeys: Set<String>,
        items: [TerminalToolSelectionItem]
    ) -> Bool {
        let previousPrefixes = TerminalToolSelectionCatalog.externalDiscoveryPrefixes(
            for: previousKeys,
            items: items
        )
        let selectedPrefixes = TerminalToolSelectionCatalog.externalDiscoveryPrefixes(
            for: selectedKeys,
            items: items
        )
        return !selectedPrefixes.subtracting(previousPrefixes).isEmpty
    }

    /// Applies the current tool selection to the running session and returns
    /// the allowed tool names. A changed allowlist rebuilds the session,
    /// keeping its conversation, unless live voice is attached to it; otherwise
    /// its options are updated. A runtime failure is presented, not thrown.
    @discardableResult
    package func updateSessionToolOptions(
        discoverExternalTools: Bool = true
    ) async -> Set<String> {
        await updateSessionToolOptionsReportingChange(
            discoverExternalTools: discoverExternalTools
        ).allowedToolNames
    }

    func updateSessionToolOptionsReportingChange(
        discoverExternalTools: Bool
    ) async -> (allowedToolNames: Set<String>, change: ChatSelectionChange) {
        let previousSnapshot = await managementRuntime?.snapshotSession(id: sessionID)
        let previousAllowedToolNames = previousSnapshot?.allowedToolNames
        let allowedToolNames = await selectedAllowedToolNames(
            discoverExternalTools: discoverExternalTools
        )
        guard let managementRuntime else {
            return (allowedToolNames, .sessionUpdated)
        }

        // A live session takes its new tools in place, on another connection:
        // a new one would close its voice.
        let rebuildsSession = previousSnapshot != nil
            && previousAllowedToolNames != .some(allowedToolNames)
            && realtimeVoiceLink?.isOpen != true
        do {
            if rebuildsSession {
                cacheKey = previousSnapshot?.cacheKey ?? cacheKey
                history = previousSnapshot?.history ?? history
                if !history.isEmpty {
                    let previousToolNames = await presentableToolNames(previousAllowedToolNames ?? [])
                    let currentToolNames = await presentableToolNames(allowedToolNames)
                    history.append(
                        Self.toolSelectionChangedMessage(
                            previousAllowedToolNames: previousToolNames,
                            currentAllowedToolNames: currentToolNames
                        )
                    )
                }
                await managementRuntime.rebuildSession(id: sessionID)
                try await managementRuntime.createSession(
                    configuration: currentSessionConfiguration(
                        allowedToolNames: allowedToolNames,
                        responseLanguageSection: channelResponseLanguageSection()
                    )
                )
                // The rebuild dropped the session's prompt-skill provider.
                await managementRuntime.updatePromptSkillSelection(
                    selectedPromptSkills(),
                    sessionID: sessionID
                )
            } else {
                try await managementRuntime.updateSessionOptions(
                    configuration: currentSessionConfiguration(
                        allowedToolNames: allowedToolNames,
                        responseLanguageSection: channelResponseLanguageSection()
                    )
                )
            }
        } catch {
            await effectivePresenter(for: nil).presentSessionNotice(
                .operationFailed(description: error.localizedDescription)
            )
        }
        return (allowedToolNames, rebuildsSession ? .sessionRecreated : .sessionUpdated)
    }

    nonisolated static func toolSelectionChangedMessage(
        previousAllowedToolNames: Set<String>,
        currentAllowedToolNames: Set<String>
    ) -> AgentRuntimeMessage {
        let addedToolNames = currentAllowedToolNames.subtracting(previousAllowedToolNames)
        let removedToolNames = previousAllowedToolNames.subtracting(currentAllowedToolNames)
        let currentTools = toolSelectionChangedToolList(currentAllowedToolNames)
        let addedTools = toolSelectionChangedToolList(addedToolNames)
        let removedTools = toolSelectionChangedToolList(removedToolNames)

        return AgentRuntimeMessage(
            role: .system,
            content: """
            Tool selection changed during this session.
            Current available tool names: \(currentTools).
            Added tool names: \(addedTools).
            Removed tool names: \(removedTools).
            Only call tools currently exposed by the native tool interface. Treat earlier calls or results for removed tools as historical context, not as available capabilities.
            """
        )
    }

    private nonisolated static func toolSelectionChangedToolList(
        _ toolNames: Set<String>
    ) -> String {
        let names = toolNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
        guard !names.isEmpty else {
            return "none"
        }
        return names.joined(separator: ", ")
    }
}
