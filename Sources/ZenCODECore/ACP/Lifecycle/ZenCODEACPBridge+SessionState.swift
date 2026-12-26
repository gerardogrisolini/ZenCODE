//
//  ZenCODEACPBridge+SessionState.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The models ACP sessions choose from: the host's models, or the user's
    /// configured catalog read on every use. Shared with the other channels.
    var modelCatalog: ChatModelCatalog {
        ChatModelCatalog(hostedModels: configuration.hostedModels)
    }

    /// The model a new session of `selectedAgent` (or, without one, of the
    /// launch agent) defaults to (see
    /// ``ChatModelCatalog/defaultModelID(explicitModelID:agentModelID:launchModelID:)``):
    /// with hosted models the launch-time model, otherwise `--model`, the
    /// agent's default binding, then the selected model, read from the
    /// settings now, so a model saved by `set_model` becomes the next default.
    /// A session resolves its own agent (the developer of its working
    /// directory, for one), so it passes that agent: its binding, not the
    /// launch agent's, is the session's default.
    func defaultSessionModelID(for selectedAgent: AgentProfile? = nil) -> String? {
        modelCatalog.defaultModelID(
            explicitModelID: configuration.modelID,
            agentModelID: (selectedAgent ?? configuration.selectedAgent)?.modelID,
            launchModelID: configuration.effectiveModelID
        )
    }

    public func configOptions(
        for modelID: String?,
        thinkingSelection: AgentThinkingSelection? = nil
    ) -> [[String: Any]] {
        let modelOptions = modelConfigOptions()
        guard !modelOptions.isEmpty else {
            return []
        }
        let selectedModelID = modelID?.nilIfBlank
            ?? defaultSessionModelID()?.nilIfBlank
            ?? (modelOptions.first?["value"] as? String)
            ?? ""
        var options: [[String: Any]] = [
            [
                "id": "model",
                "name": "Model",
                "category": "model",
                "type": "select",
                "currentValue": selectedModelID,
                "options": modelOptions
            ]
        ]

        if let model = modelManifest(for: selectedModelID), model.supportsThinking {
            let selectedThinking = model.thinkingSelection(for: thinkingSelection)
            options.append([
                "id": "thinking",
                "name": "Thinking",
                "category": "thought_level",
                "type": "select",
                "currentValue": selectedThinking?.rawValue ?? "",
                "options": thinkingConfigOptions(for: model)
            ])
        }
        return options
    }

    public func modelConfigOptions() -> [[String: Any]] {
        availableModelManifests().map { model in
            [
                "value": model.id,
                "name": model.displayTitle,
                "description": model.modelID
            ]
        }
    }

    public func thinkingConfigOptions(
        for model: AgentSettingsModelManifest
    ) -> [[String: Any]] {
        ChatModelCatalog.thinkingOptions(for: model).map { selection in
            [
                "value": selection.rawValue,
                "name": selection.displayTitle,
                "description": selection.menuTitle
            ]
        }
    }

    public func availableModelManifests() -> [AgentSettingsModelManifest] {
        modelCatalog.availableModels()
    }

    public func modelManifest(for modelID: String?) -> AgentSettingsModelManifest? {
        modelCatalog.model(matching: modelID)
    }

    public func modelState(for modelID: String?) -> [String: Any] {
        let modelOptions = modelConfigOptions()
        let selectedModelID = modelID?.nilIfBlank
            ?? defaultSessionModelID()?.nilIfBlank
            ?? (modelOptions.first?["value"] as? String)
            ?? ""
        return [
            "currentModelId": selectedModelID,
            "availableModels": modelOptions.map { option in
                [
                    "modelId": option["value"] as? String ?? "",
                    "name": option["name"] as? String ?? "",
                    "description": option["description"] as? String ?? ""
                ]
            }
        ]
    }

    /// The ACP state of a new incarnation the host runs: unannounced, with
    /// fresh presentation state and no prompt.
    func sessionState(
        configuration: AgentCoreSessionConfiguration,
        selectedAgent: AgentProfile? = nil,
        incarnation: ChatSessionIncarnation,
        baseAllowedToolNames: Set<String>? = nil
    ) -> SessionState {
        var session = SessionState(
            id: configuration.sessionID,
            cwd: configuration.workingDirectory.path,
            allowedToolNames: configuration.allowedToolNames,
            configuration: configuration,
            epoch: incarnation.epoch,
            slotID: incarnation.slotID,
            selectedAgent: selectedAgent,
            childSessions: ACPChildSessions(
                rootSessionID: configuration.sessionID, protocolVersion: protocolVersion
            ),
            controller: incarnation.controller
        )
        session.baseAllowedToolNames = baseAllowedToolNames
        return session
    }

    /// The ACP state of the live incarnation `live` with another
    /// configuration. All same-incarnation reconstruction paths (mention,
    /// refresh and reconfiguration) inherit the ACP presentation state, the
    /// incarnation binding (its slot, epoch, and controller with its command
    /// state) and the registered prompt task from the live entry. A new
    /// epoch, including load/resume, deliberately starts unannounced with a
    /// new controller (``sessionState(configuration:selectedAgent:incarnation:)``);
    /// the slot's Telegram channel, if any, belongs to the slot and follows
    /// it by itself.
    func sessionState(
        configuration: AgentCoreSessionConfiguration,
        selectedAgent: AgentProfile? = nil,
        inheriting live: SessionState
    ) -> SessionState {
        var session = SessionState(
            id: configuration.sessionID,
            cwd: configuration.workingDirectory.path,
            allowedToolNames: configuration.allowedToolNames,
            configuration: configuration,
            epoch: live.epoch,
            slotID: live.slotID,
            selectedAgent: selectedAgent,
            presentedCommands: live.presentedCommands,
            promptUpdatePipeline: live.promptUpdatePipeline,
            promptPresentedToolCalls: live.promptPresentedToolCalls,
            delegatedToolCalls: live.delegatedToolCalls,
            presentedSharedChatMessages: live.presentedSharedChatMessages,
            sharedChatPresentationStart: live.sharedChatPresentationStart,
            subAgentRows: live.subAgentRows,
            childSessions: live.childSessions,
            childPipelines: live.childPipelines,
            subAgentObserver: live.subAgentObserver,
            subAgentWriter: live.subAgentWriter,
            taskGraphObserver: live.taskGraphObserver,
            taskPresentation: live.taskPresentation,
            activeWorkflowPromptID: live.activeWorkflowPromptID,
            activePromptTask: live.activePromptTask,
            activePromptTaskID: live.activePromptTaskID,
            savedSessionLink: live.savedSessionLink,
            promptDisplayTexts: live.promptDisplayTexts,
            sessionTitle: live.sessionTitle,
            controller: live.controller
        )
        session.baseAllowedToolNames = live.baseAllowedToolNames
        // The `/skills` selection is the incarnation's, not the agent's: a
        // refresh or a model change keeps it.
        session.skillOverride = live.skillOverride
        // So is the text the client appended to the system prompt: every
        // recomposition of the prompt appends it again.
        session.clientSystemPrompt = live.clientSystemPrompt
        // And the workspace roots the client added: the incarnation's too.
        session.additionalDirectories = live.additionalDirectories
        // And what an ACP v2 client knows of the incarnation: its activity, the
        // messages it inserted, and the ones on their way to a sub-agent.
        session.promptedSharedChatMessageIDs = live.promptedSharedChatMessageIDs
        session.sharedChatMentionDelivery = live.sharedChatMentionDelivery
        session.activity = live.activity
        session.activityWriter = live.activityWriter
        session.terminals = live.terminals
        session.userMessages = live.userMessages
        return session
    }

    public static func allowedToolNames(
        _ allowedToolNames: Set<String>?,
        adding descriptors: [DirectToolDescriptor]
    ) -> Set<String>? {
        Self.allowedToolNames(
            allowedToolNames,
            adding: descriptors,
            replacingFeatureToolNames: []
        )
    }

    /// `allowedToolNames` with the names of `descriptors` (the tools of the MCP
    /// servers a session provided) and `replacingFeatureToolNames` (the tools
    /// of the features that replaced a server of the session instead) added.
    /// Both enter the grant the same way: when there are none, the grant is
    /// returned unchanged, so `nil` (no restriction) stays `nil`; otherwise
    /// `nil` becomes exactly those names.
    static func allowedToolNames(
        _ allowedToolNames: Set<String>?,
        adding descriptors: [DirectToolDescriptor],
        replacingFeatureToolNames: Set<String>
    ) -> Set<String>? {
        let addedNames = Set(descriptors.map(\.name))
            .union(replacingFeatureToolNames)
            .filter { !$0.isEmpty }
        guard !addedNames.isEmpty else {
            return allowedToolNames
        }
        var merged = allowedToolNames ?? []
        merged.formUnion(addedNames)
        return merged
    }

    public func refreshSessionStateIfAvailable(
        sessionID: String,
        preservingAllowedToolNames allowedToolNames: Set<String>? = nil,
        expectedEpoch: UInt64? = nil,
        expectedPromptID: UUID? = nil
    ) async {
        // Capture the incarnation before suspending so a close/shutdown that
        // lands during the snapshot read cannot be undone by this refresh.
        guard let existingSession = sessions[sessionID] else {
            return
        }
        if let expectedEpoch, existingSession.epoch != expectedEpoch {
            return
        }
        let epoch = existingSession.epoch
        // The prompt reservation is the host's: a refresh bound to a prompt
        // runs only while that prompt still holds its incarnation. On a v2
        // connection a cancelled turn is kept as any other, because the client
        // was given the id of its message: no prompt starts before the previous
        // one has ended for good, so none can hold the session meanwhile.
        let expectedPromptID = protocolVersion == .v1 ? expectedPromptID : nil
        if let expectedPromptID {
            guard await host.holdsPrompt(existingSession.promptReservation(expectedPromptID)) else {
                return
            }
        }
        guard let snapshot = await sessionRunner.snapshotSession(id: sessionID) else {
            return
        }
        guard let session = liveSession(id: sessionID, epoch: epoch) else {
            return
        }
        if let expectedPromptID {
            guard await host.holdsPrompt(session.promptReservation(expectedPromptID)) else {
                return
            }
        }
        // Rebuild from the entry as it is after the last hop. The model, like
        // the profile and the model settings, stays the session's own (see
        // `AgentCoreSessionConfiguration.replacingRuntimeState(with:)`): a
        // backend reports the id it speaks on the wire (`claude-fable-5-2`
        // for `claude:claude-fable-5-2`). Adopting it would make the next
        // prompt's configuration fail `matchesRuntime`, so the backend would
        // be built again (its features discovering their tools, and asking
        // for their consent, again) for an id that no longer names the
        // session's provider and may resolve to another provider's model.
        let didRefresh = updateLiveSession(id: sessionID, epoch: epoch) { live in
            live = sessionState(
                configuration: AgentCoreSessionConfiguration(
                    sessionID: snapshot.sessionID,
                    modelID: session.configuration.modelID,
                    agentID: session.configuration.agentID,
                    agentName: session.configuration.agentName,
                    agentRole: session.configuration.agentRole,
                    workingDirectory: snapshot.workingDirectoryPath,
                    systemPrompt: snapshot.systemPrompt,
                    dynamicContext: snapshot.dynamicContext,
                    cacheKey: snapshot.cacheKey,
                    sessionRevision: session.configuration.sessionRevision,
                    history: snapshot.history,
                    // The grant of the turn, not the one its purpose widened.
                    // On v2 it is the session's own as it is now: a resume can
                    // change it while a cancelled turn still winds down.
                    allowedToolNames: protocolVersion == .v1
                        ? allowedToolNames ?? snapshot.allowedToolNames
                        : session.configuration.allowedToolNames,
                    configuredContextWindowLimit: session.configuration.configuredContextWindowLimit,
                    generationParameterOverrides: session.configuration.generationParameterOverrides,
                    maxToolRounds: configuration.maxToolRounds,
                    maxOutputTokens: configuration.maxOutputTokens,
                    appMode: configuration.appMode,
                    // A v2 client can set the level while the turn runs, for
                    // the next one: the runner still holds the previous level.
                    thinkingSelection: protocolVersion == .v1
                        ? snapshot.thinkingSelection
                        : session.configuration.thinkingSelection,
                    preserveThinking: snapshot.preserveThinking
                ),
                selectedAgent: session.selectedAgent,
                inheriting: live
            )
        }
        // The live session now holds the turn's history: so does its saved
        // session, for `/sessions` and for a `session/load` after the process
        // restarted. Saved only when the refresh took place, for the same
        // incarnation.
        if didRefresh {
            // On v2 the end of the turn settles the ids of the user messages
            // (`settleUserMessages`). A v1 connection only carries over the ones
            // the session was restored with, and inserts none, so it can settle
            // them here, even when the turn goes on (`/plan load`).
            if protocolVersion == .v1 {
                settleUserMessages(sessionID: sessionID, epoch: epoch, snapshot: snapshot)
            }
            await saveSession(sessionID: sessionID, epoch: epoch, snapshot: snapshot)
        }
    }

    /// Replays `snapshot`'s history to the client, for `session/load` only
    /// (`session/resume` replays nothing), before the reply: the log entries
    /// rebuilt from it (``ChatTurnEntry/kinds(fromTranscript:)``, the one
    /// rebuild every channel shares), rendered as the editor received them
    /// live (``ACPHistoryReplay``). A prompt is a `user_message_chunk` of its
    /// text (a blank prompt with attachments says so) followed by one for
    /// each image the history holds, a block its `agent_thought_chunk` and
    /// `agent_message_chunk`, a tool call its `tool_call` and its result the
    /// completing `tool_call_update`; system messages and the session context
    /// are not replayed. A tool call without a result was interrupted, unless
    /// `isLastTurnRunning` and it belongs to the last turn.
    ///
    /// Every replayed entry is a message of its own, with the deterministic
    /// `messageId` ``replayMessageID(sessionID:index:)``, derived from the
    /// session id and the position of the entry, and a tool call keeps its
    /// id: replaying the same history again gives the client the same ids.
    /// The history does not keep a call's descriptor, so a replayed call takes
    /// the title and the presentation of the descriptor the runner already
    /// knows for its name
    /// (`AgentCoreSessionRunner.knownToolDescriptorLookup(sessionID:)`), which
    /// never starts a tool discovery or a backend. The updates are built and
    /// written one at a time, so an image is encoded only when it is written.
    public func replaySessionHistory(
        _ snapshot: AgentRuntimeSessionSnapshot,
        isLastTurnRunning: Bool = false
    ) async {
        let session = sessions[snapshot.sessionID]
        // The workspace a live turn resolves tool locations against.
        let workingDirectory = URL(fileURLWithPath: session?.cwd ?? snapshot.workingDirectoryPath)
        let entries = await replayEntries(
            history: snapshot.history,
            sessionID: snapshot.sessionID,
            displayTexts: session?.promptDisplayTexts ?? [:]
        )
        let interruptedToolCallIDs = ACPHistoryReplay.interruptedToolCallIDs(
            in: entries,
            isLastTurnRunning: isLastTurnRunning
        )
        for entry in entries {
            // Looking up descriptors and writing each update can suspend. Never
            // deliver this history to a replacement session with the same ID.
            guard !isShutDown, sessions[snapshot.sessionID]?.epoch == session?.epoch else { return }
            await writer.sendSessionUpdate(
                sessionID: snapshot.sessionID,
                update: ACPHistoryReplay.update(
                    for: entry,
                    workingDirectory: workingDirectory,
                    interruptedToolCallIDs: interruptedToolCallIDs
                )
            )
        }
    }

    /// The entries a replay of `history` gives the client of `sessionID`, in
    /// both versions of the protocol. A prompt with a display text — the
    /// operator's text without the context Xcode sent before it — is replayed
    /// with it, as the saved session presents it (see `promptDisplayTexts`).
    /// `userMessageIDs` are the ids of the messages the client knows by one, by
    /// position among the user messages.
    func replayEntries(
        history: [AgentRuntimeMessage],
        sessionID: String,
        displayTexts: [String: String],
        userMessageIDs: [Int: String] = [:]
    ) async -> [ACPHistoryReplay.Entry] {
        // The history stores a tool call without the descriptor metadata a
        // live one carries, so the replay presents it with the descriptor the
        // process already knows: the built-ins always, and the feature and MCP
        // tools already known without starting a discovery (`--list-tools`).
        // Only a history with tool calls asks for them.
        let hasToolCalls = history.contains {
            !$0.toolCalls.isEmpty || $0.role == .tool
        }
        let descriptorsByName = hasToolCalls
            ? await sessionRunner.knownToolDescriptorLookup(sessionID: sessionID)
            : [:]
        return ACPHistoryReplay.entries(
            history: history,
            sessionID: sessionID,
            displayTexts: displayTexts,
            descriptorsByName: descriptorsByName,
            userMessageIDs: userMessageIDs,
            protocolVersion: protocolVersion
        )
    }

    /// The title of a session restored with `history`: the name it was saved
    /// under (what `session/list` titles it with), else the title its first
    /// prompt gives (``sessionTitle(fromPrompt:)``), the text a replay shows
    /// for it; `nil` for a session without either, which is named by its
    /// first prompt. A restored session keeps this title for good.
    static func restoredSessionTitle(
        savedName: String?,
        history: [AgentRuntimeMessage],
        displayTexts: [String: String]
    ) -> String? {
        if let savedName = savedName?.nilIfBlank {
            return savedName
        }
        for kind in ChatTurnEntry.kinds(fromTranscript: history) {
            guard case let .userPrompt(text, attachments, _) = kind else { continue }
            let presented = displayTexts[text.trimmingCharacters(in: .whitespacesAndNewlines)] ?? text
            if let shown = ACPHistoryReplay.promptText(prompt: presented, attachments: attachments) {
                return sessionTitle(fromPrompt: shown)
            }
        }
        return nil
    }
}
