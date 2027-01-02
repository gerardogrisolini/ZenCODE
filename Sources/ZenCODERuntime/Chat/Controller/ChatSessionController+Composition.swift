//
//  ChatSessionController+Composition.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

/// Composes what the session runs with from the selection: the session
/// configuration and system prompt, the effective model and thinking level,
/// the allowed tools, and the selected prompt skills.
///
/// The response-language section of the prompt depends on the channel (the
/// terminal locks a language on the first prompt), so the channel supplies it
/// to every composition.
extension ChatSessionController {
    // MARK: - Session configuration and prompt

    public func currentSessionConfiguration(
        discoverExternalTools: Bool = false,
        responseLanguageSection: String?
    ) async -> AgentCoreSessionConfiguration {
        // The catalog is read again only when its revision moved.
        let catalogRevision = environment.featureRuntime?.catalogRevision ?? 0
        let allowedToolNames: Set<String>
        if let composedTools, composedTools.catalogRevision == catalogRevision {
            allowedToolNames = composedTools.names
        } else {
            allowedToolNames = await selectedAllowedToolNames(
                discoverExternalTools: discoverExternalTools
            )
            composedTools = (allowedToolNames, catalogRevision)
        }
        return currentSessionConfiguration(
            allowedToolNames: allowedToolNames,
            responseLanguageSection: responseLanguageSection
        )
    }

    /// The plan progress is not part of the configuration: it travels as a turn
    /// instruction (see ``activePlanProgressToSend(sentInTurn:)``), so a status
    /// change keeps the runtime session and the provider's prompt cache.
    package func currentSessionConfiguration(
        allowedToolNames: Set<String>,
        responseLanguageSection: String?
    ) -> AgentCoreSessionConfiguration {
        let effectiveAllowedToolNames = allowedToolNamesIncludingSelectedPromptSkills(
            allowedToolNames
        )
        let inputs = composedInputs ?? ComposedInputs(
            promptFiles: AgentStandalonePromptFiles.load(
                cwd: workingDirectory.path,
                locksModelToSession: environment.hostedAgentProfiles != nil
            ),
            modelID: currentEffectiveModelID(),
            thinkingSelection: currentAgentThinkingSelection()
        )
        composedInputs = inputs
        let promptSections: SystemPromptSections
        if let restoredSystemPrompt = savedSessionState.systemPromptOverride?.nilIfBlank {
            // Older saved sessions contain one combined prompt. Keep that
            // legacy representation intact, while new snapshots carry the
            // dynamic part explicitly and can retain a stable system prefix.
            promptSections = SystemPromptSections(
                systemPrompt: SystemPromptBuilder.replacingSelectedSkillSection(
                    in: restoredSystemPrompt
                ),
                dynamicContext: savedSessionState.dynamicContextOverride ?? ""
            )
        } else {
            promptSections = currentPromptSections(
                allowedToolNames: effectiveAllowedToolNames,
                responseLanguageSection: responseLanguageSection,
                promptFiles: inputs.promptFiles
            )
        }
        return AgentCoreSessionConfigurationBuilder(
            sessionID: sessionID,
            modelID: inputs.modelID,
            agentID: selection.agent?.id,
            agentName: selection.agent?.name,
            agentRole: selection.agent?.role,
            workingDirectory: workingDirectory,
            systemPrompt: promptSections.systemPrompt,
            dynamicContext: promptSections.dynamicContext,
            cacheKey: cacheKey ?? sessionID,
            sessionRevision: 0,
            history: history,
            allowedToolNames: effectiveAllowedToolNames,
            maxToolRounds: environment.maxToolRounds,
            maxOutputTokens: environment.maxOutputTokens,
            appMode: environment.appMode,
            thinkingSelection: inputs.thinkingSelection,
            preserveThinking: false,
            responseLanguageSection: responseLanguageSection
        )
        .makeConfiguration()
    }

    /// The configuration of one turn with `purpose`: the session grant plus
    /// the purpose's coordinator tools (see ``additionalToolNames(for:)``),
    /// recomposed so the system prompt and the profile tool policy see the
    /// final grant. The plan progress is not part of it: ``runTurn(_:)`` sends
    /// it as a turn instruction (``ChatTurnRequest/includesActivePlanProgress``).
    ///
    /// It is the configuration the terminal sends each turn with, so a
    /// channel that passes it to ``runTurn(_:)`` runs the turn as the
    /// terminal does. `responseLanguageSection` is the channel's
    /// response-language section of the system prompt, `nil` while none is
    /// locked.
    public func turnSessionConfiguration(
        for purpose: ChatTurnPurpose,
        responseLanguageSection: String?
    ) async -> AgentCoreSessionConfiguration {
        let sessionConfiguration = await currentSessionConfiguration(
            responseLanguageSection: responseLanguageSection
        )
        let additionalToolNames = additionalToolNames(for: purpose)
        guard !additionalToolNames.isEmpty else {
            return sessionConfiguration
        }
        var allowedToolNames = sessionConfiguration.allowedToolNames ?? []
        allowedToolNames.formUnion(additionalToolNames)
        return currentSessionConfiguration(
            allowedToolNames: allowedToolNames,
            responseLanguageSection: responseLanguageSection
        )
    }

    func allowedToolNamesIncludingSelectedPromptSkills(
        _ allowedToolNames: Set<String>
    ) -> Set<String> {
        let allowedToolNames = AgentSessionComposition.allowedToolNamesIncludingIntrinsicSkillTools(
            allowedToolNames
        )
        return selection.agent?.resolvedAllowedToolNames(allowedToolNames)
            ?? allowedToolNames
    }

    func currentPromptSections(
        allowedToolNames: Set<String>,
        responseLanguageSection: String?,
        promptFiles: AgentStandalonePromptFiles
    ) -> SystemPromptSections {
        AgentSessionComposition.standardPromptSections(
            cwd: workingDirectory.path,
            allowedToolNames: allowedToolNames,
            selectedAgent: selection.agent,
            locksModelToSession: environment.hostedAgentProfiles != nil,
            responseLanguageSection: responseLanguageSection,
            worktreeSection: worktreeSection(),
            sessionToolsSection: sessionToolsSection(allowedToolNames: allowedToolNames),
            promptFiles: promptFiles
        )
    }

    /// Whether the model of the session can call the `sessions.*` tools now:
    /// its runner has a host for them and the selection includes their group.
    public var offersSessionTools: Bool {
        managementRuntime?.sessionToolDescriptors.isEmpty == false
            && selection.toolKeys.contains(TerminalToolSelectionCatalog.sessionsKey)
    }

    /// The instructions of the host of the `sessions.*` tools
    /// (``ChatSessionManagementRuntime/sessionToolInstructions``) when
    /// `allowedToolNames` allows one of those tools; `nil` otherwise.
    func sessionToolsSection(allowedToolNames: Set<String>) -> String? {
        guard let instructions = managementRuntime?.sessionToolInstructions?.nilIfBlank,
              SessionTool.allCases.contains(where: {
                  DirectToolExecutor.isAllowed($0.rawValue, allowedToolNames: allowedToolNames)
              }) else {
            return nil
        }
        return instructions
    }

    /// Drops the prompt of a restored session, so the next composition builds
    /// it anew. The caller refreshes what it changed.
    func renewSystemPrompt() {
        savedSessionState.systemPromptOverride = nil
    }

    /// Makes the next composition read everything again: prompt files, model,
    /// thinking, and tools. Only a new or loaded session and a change of the
    /// project's profiles need it.
    func recompose() {
        composedInputs = nil
        composedTools = nil
    }

    /// Takes the selection's model and thinking level, keeping the files.
    func refreshComposedModel() {
        composedInputs?.modelID = currentEffectiveModelID()
        composedInputs?.thinkingSelection = currentAgentThinkingSelection()
    }

    /// The Git worktree section of the system prompt when the launch asked
    /// for a worktree (`--worktree`) and this session works in it; `nil`
    /// otherwise. A host shares one environment between sessions that may
    /// work in other folders (an app window opened on another workspace),
    /// which never get the section.
    func worktreeSection() -> String? {
        guard let worktree = environment.worktree,
              Self.resolvedPath(of: worktree.directory) == Self.resolvedPath(of: workingDirectory) else {
            return nil
        }
        return SystemPromptBuilder.worktreeSection(
            name: worktree.name,
            path: worktree.directory.path
        )
    }

    private nonisolated static func resolvedPath(of directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: - Active plan progress

    /// The first line of the progress section: it marks the section in the
    /// turn addition of a history prompt.
    nonisolated static let activePlanProgressHeader = "Active approved plan progress:"

    /// The progress of the active approved plan as the model receives it: goal,
    /// one line per point, and the task graph paragraph; `nil` without progress.
    func activePlanProgressSection() -> String? {
        Self.activePlanProgressSection(for: activePlan)
    }

    /// The progress section of `plan` (see ``activePlanProgressSection()``).
    nonisolated static func activePlanProgressSection(for plan: TerminalSessionPlan?) -> String? {
        guard let plan, plan.hasActiveProgress else {
            return nil
        }
        let pointList = plan.points.map { point in
            "- \(point.id) [\(point.status.rawValue)]: \(point.text)"
        }.joined(separator: "\n")
        return """
            \(activePlanProgressHeader)
            Goal: \(plan.originalGoal)
            \(pointList)

            The task graph is the authoritative control plane for this approved plan. Use this
            progress snapshot to choose and report the current plan work; the common task workflow
            policy in the session context governs graph operations and delegation.
            """
    }

    /// The progress section last sent as a turn instruction, recorded once its
    /// request returned. Forgotten when the plan loses its progress, a new
    /// session starts, or a saved session loads, so the next one is always sent.
    var sentActivePlanProgress: String? {
        get { stateStore.withLock { $0.sentActivePlanProgress } }
        set { stateStore.withLock { $0.sentActivePlanProgress = newValue } }
    }

    /// Records `section` as sent, unless the plan lost its progress meanwhile:
    /// the plan already forgot what was sent, and the next plan must be sent.
    func recordSentActivePlanProgress(_ section: String) {
        stateStore.withLock { state in
            guard state.commandState.activePlan?.hasActiveProgress == true else {
                return
            }
            state.sentActivePlanProgress = section
        }
    }

    /// The progress section the next request of a turn sends; `nil` without
    /// progress or when the model already reads it: it is the last one sent
    /// (``sentActivePlanProgress``) and went out earlier in this turn
    /// (`sentInTurn`) or is the last in the history; a compaction resends it.
    func activePlanProgressToSend(sentInTurn: String?) -> String? {
        guard let section = activePlanProgressSection() else {
            return nil
        }
        guard sentActivePlanProgress == section,
              sentInTurn == section || historyEndsWithActivePlanProgress(section) else {
            return section
        }
        return nil
    }

    /// Whether the latest prompt of the history carrying a progress carries
    /// `section` at the end of its turn addition: the progress the model reads last.
    func historyEndsWithActivePlanProgress(_ section: String) -> Bool {
        let latest = history.last { message in
            message.role == .user
                && message.turnAddition?.contains(Self.activePlanProgressHeader) == true
        }
        guard let addition = latest?.turnAddition else {
            return false
        }
        return addition == section || addition.hasSuffix("\n\n" + section)
    }

    /// The channel's instruction for a turn, then that of the request by voice
    /// the turn runs, which no saved session holds (``AgentSpokenContext``).
    nonisolated static func instruction(
        _ channelInstruction: String?,
        for spokenRequest: ChatSpokenRequest?
    ) -> String? {
        guard let spoken = spokenRequest?.turnInstruction.nilIfBlank else {
            return channelInstruction
        }
        return [channelInstruction?.nilIfBlank, AgentSpokenContext.marked(spoken)]
            .compactMap(\.self)
            .joined(separator: "\n\n")
    }

    /// The turn instruction of a request: the channel's, then the progress
    /// section, a blank line apart; either alone when the other is blank.
    nonisolated static func turnInstruction(
        channelInstruction: String?,
        activePlanProgress: String?
    ) -> String? {
        guard let activePlanProgress else {
            return channelInstruction
        }
        guard let channelInstruction = channelInstruction?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), !channelInstruction.isEmpty else {
            return activePlanProgress
        }
        return channelInstruction + "\n\n" + activePlanProgress
    }

    // MARK: - Model and thinking

    /// The model the session runs with: the explicit choice, the selected
    /// agent's default binding, or the configured selection, falling back to
    /// the model the launch resolved.
    package func currentEffectiveModelID() -> String? {
        let manifest = modelCatalog.resolutionManifest(
            selectedModelID: environment.launchModelID
        )
        let resolved = Self.effectiveModelID(
            selectedAgent: selection.agent,
            manualModelIDOverride: selection.modelIDOverride,
            manifest: manifest
        )
        return resolved ?? environment.launchModelID
    }

    nonisolated static func effectiveModelID(
        selectedAgent: AgentProfile?,
        manualModelIDOverride: String?,
        manifest: AgentSettingsManifest? = AgentSettingsManifestStore.load()
    ) -> String? {
        if let manualModelIDOverride = manualModelIDOverride?.nilIfBlank {
            return resolvedConfiguredModelID(
                matching: manualModelIDOverride,
                manifest: manifest,
                preservesUnknownReference: true
            )
        }

        if let defaultModelID = selectedAgent?.defaultModelBinding?.modelID {
            return resolvedConfiguredModelID(
                matching: defaultModelID,
                manifest: manifest,
                preservesUnknownReference: false
            )
        }

        return AgentSettingsStore.resolvedEffectiveModelID(
            explicitModelID: nil,
            agentModelID: nil,
            manifest: manifest
        )
    }

    /// Resolves a configured manifest identifier for a profile default or a
    /// manual selection. A manual reference is retained when it is external to
    /// the manifest, matching the command-line explicit-model behavior. A
    /// profile default instead falls through to the global selection when its
    /// binding no longer names a configured model.
    private nonisolated static func resolvedConfiguredModelID(
        matching modelID: String,
        manifest: AgentSettingsManifest?,
        preservesUnknownReference: Bool
    ) -> String? {
        guard let manifest else {
            return modelID
        }
        let references = ChatModelCatalog.modelReferences(for: modelID)
        for reference in references {
            if let model = manifest.models.first(where: { $0.matches(reference) }) {
                return model.id
            }
        }
        return preservesUnknownReference ? modelID : nil
    }

    /// What a status bar shows of the model before the runtime reports its
    /// context window: the model's name and the window the settings configure
    /// for it, with no tokens used yet.
    ///
    /// The model comes from the session's effective model. A hosted model
    /// names itself with its own provider id; otherwise the configured
    /// selection for the effective model supplies the provider's id
    /// (`claude-opus-5-5`, not the manifest's `claude:claude-opus-5-5`); with
    /// neither, the effective id itself is shown. The window is the model's
    /// configured limit, flagged approximate, and is `nil` when none is
    /// configured.
    public func statusModel() -> ChatStatusModel {
        let effectiveModelID = currentEffectiveModelID()
        if let hostedModel = hostedModelManifest(for: effectiveModelID) {
            return ChatStatusModel(
                modelID: hostedModel.modelID,
                contextWindow: Self.initialContextWindow(
                    modelID: hostedModel.modelID,
                    configuredLimit: hostedModel.configuredContextWindowLimit
                )
            )
        }

        guard let selection = AgentSettingsStore.defaultSelection(
            explicitModelID: effectiveModelID
        ) else {
            return ChatStatusModel(
                modelID: effectiveModelID,
                contextWindow: nil
            )
        }
        return ChatStatusModel(
            modelID: selection.modelID,
            contextWindow: Self.initialContextWindow(
                modelID: selection.modelID,
                configuredLimit: selection.configuredContextWindowLimit
            )
        )
    }

    private nonisolated static func initialContextWindow(
        modelID: String,
        configuredLimit: Int?
    ) -> DirectAgentContextWindowStatus? {
        guard let configuredLimit else {
            return nil
        }
        return DirectAgentContextWindowStatus(
            usedTokens: nil,
            maxTokens: configuredLimit,
            modelID: modelID,
            isApproximate: true
        )
    }

    package func currentAgentThinkingSelection() -> AgentThinkingSelection? {
        let effectiveModelID = currentEffectiveModelID()
        let selectedBinding: AgentModelBinding?
        if let model = modelCatalog.model(matching: effectiveModelID) {
            selectedBinding = selectedAgentModelBinding(for: model)
        } else {
            selectedBinding = selection.agent?.modelBinding(matching: effectiveModelID)
        }

        // The default binding informs a profile only when the user did not
        // explicitly choose another model. Its thinking setting must not leak
        // onto an independent `/models` choice.
        let effectiveBinding = selectedBinding
            ?? (selection.modelIDOverride == nil
                ? selection.agent?.defaultModelBinding
                : nil)
        return Self.effectiveThinkingSelection(
            manualThinkingSelectionOverride: selection.thinkingOverride,
            hostedModel: hostedModelManifest(for: effectiveModelID),
            explicitModelID: selection.modelIDOverride,
            agentModelID: effectiveBinding?.modelID,
            agentThinkingSelection: effectiveBinding?.thinkingSelection
        )
    }

    nonisolated static func effectiveThinkingSelection(
        manualThinkingSelectionOverride: AgentThinkingSelection?,
        hostedModel: AgentSettingsModelManifest?,
        explicitModelID: String?,
        agentModelID: String?,
        agentThinkingSelection: AgentThinkingSelection? = nil
    ) -> AgentThinkingSelection? {
        if let manualThinkingSelectionOverride {
            return manualThinkingSelectionOverride
        }
        if let hostedModel {
            return hostedModel.thinkingSelection(for: agentThinkingSelection)
        }
        return AgentSettingsStore.thinkingSelection(
            requestedSelection: nil,
            explicitModelID: explicitModelID,
            agentModelID: agentModelID,
            agentThinkingSelection: agentThinkingSelection,
            manifest: AgentSettingsManifestStore.load()
        )
    }

    package func hostedModelManifest(
        for modelID: String?
    ) -> AgentSettingsModelManifest? {
        modelCatalog.hostedModel(matching: modelID)
    }

    /// The selected agent's binding for `model`; `nil` without an agent or a
    /// matching binding.
    func selectedAgentModelBinding(
        for model: AgentSettingsModelManifest
    ) -> AgentModelBinding? {
        ChatModelCatalog.modelBinding(of: selection.agent, for: model)
    }
}

extension TerminalSessionPlan {
    /// Whether the plan has a progress to send the model: approved, not
    /// completed, and with points.
    var hasActiveProgress: Bool {
        isApproved && !isCompleted && !points.isEmpty
    }
}
