//
//  ZenCODEACPBridge+SessionRestoration.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// A session a restore has just made live.
struct ACPRestoredSession {
    let epoch: UInt64
    let title: String?
    /// The MCP servers of the request the session goes on without.
    let failedServerNames: [String]
}

extension ZenCODEACPBridge {
    /// `session/load` (with `replayHistory`) and `session/resume` of ACP v1.
    public func restoreSession(
        id: JSONValue?,
        params: [String: Any],
        replayHistory: Bool
    ) async throws {
        try ensureConfigured()
        // `sessionId` is required, the client's history notwithstanding: a
        // restore without one names no session, and none is made up for it.
        // Refused before anything is claimed or created.
        guard let sessionID = Self.sessionID(from: params) else {
            throw ACPError.invalidParams(
                "\(replayHistory ? "session/load" : "session/resume") requires params.sessionId."
            )
        }
        // Read first, as `session/new` reads it: a malformed `systemPrompt` or
        // `additionalDirectories` is refused before anything is claimed, loaded,
        // or created.
        let setup = try ACPSessionSetup(v1: params)
        // Same claim-before-first-await rule as `newSession`: `session/load`
        // and `session/resume` also create sessions and backends.
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }

        if let session = sessions[sessionID] {
            // Bind before the first suspension: a concurrent close must fence
            // the MCP servers' reconfiguration, the Planner teardown, and the
            // subsequent replay/reply.
            bindLifecycleOperation(operation, sessionID: sessionID, epoch: session.epoch)
            _ = try await reconcileLiveSession(
                with: setup,
                sessionID: sessionID,
                epoch: session.epoch,
                operation: operation
            )
            // ACP load/resume is a restore boundary even when the client reuses
            // an already-live id. Never infer an unfinished Planner exchange
            // from replayed chat history.
            await clearACPPlanBrainstorming(sessionID: sessionID, epoch: session.epoch)
            // The approval handshake is the controller's transient state: it
            // is cleared under the controller's lock, inside the fenced step.
            _ = updateLiveSession(id: sessionID, epoch: session.epoch) { live in
                live.controller.commitCommandState(ifToken: nil) { $0.pendingPlanApprovalPlanID = nil }
            }
            try ensureLifecycleOperationLive(operation)
            // The remaining replay belongs to the same fenced incarnation.
            if replayHistory,
               let snapshot = await sessionRunner.snapshotSession(id: sessionID) {
                try ensureLifecycleOperationLive(operation)
                await replaySessionHistory(snapshot)
            }
            try ensureLifecycleOperationLive(operation)
            await writer.sendResultIfRequest(
                id: id,
                result: JSONValue.acpValue(from: sessionLifecycleResult(
                    sessionID: sessionID,
                    includeSessionID: false
                ))
            )
            // The reply is written, so a close or shutdown that lands now owes
            // it nothing: a second response for the same id is never written,
            // and neither is an update for a session that is gone.
            guard isLifecycleOperationLive(operation) else {
                return
            }
            // The title the session already has, once more for this restore;
            // a session without one is titled by its next prompt.
            if let title = liveSession(id: sessionID, epoch: session.epoch)?.sessionTitle {
                await sendSessionInfoUpdate(sessionID: sessionID, title: title)
            }
            // A restore of a live id is a new presentation boundary: the plan
            // the client shows again is the graph's, whatever this incarnation
            // had presented before.
            await publishTaskGraphPlan(sessionID: sessionID, epoch: session.epoch, force: true)
            return
        }

        // The id is claimed here, in the same synchronous step that found it not
        // live: a second `session/load` or `session/resume` of the same id while
        // this one opens it would open a second incarnation, whose host slot,
        // MCP servers, and task-graph observer would be orphaned by the entry
        // the last one publishes. The claim is released by the `defer` on every
        // exit — success, error, close, shutdown — and a close or a delete of
        // the id invalidates the operation, so this restore answers with an
        // error after cleaning its own incarnation up.
        guard reserveSessionRestore(sessionID, operation: operation) else {
            throw ACPError.invalidParams(Self.sessionRestoreBusyMessage(sessionID))
        }
        defer { releaseSessionRestore(sessionID, operation: operation) }
        let restored = try await openRestoredSession(
            sessionID: sessionID,
            setup: setup,
            operation: operation
        ) { [self] _, configuration in
            if replayHistory {
                await replaySessionHistory(AgentRuntimeSessionSnapshot(configuration: configuration))
                try ensureLifecycleOperationLive(operation)
            }
        }
        try ensureLifecycleOperationLive(operation)

        await writer.sendResultIfRequest(
            id: id,
            result: JSONValue.acpValue(from: sessionLifecycleResult(
                sessionID: sessionID,
                includeSessionID: false
            ))
        )
        // The reply is written: as in the restore of a live id, a close or
        // shutdown that lands now writes no second response for this request
        // and no update for a session that is gone.
        guard isLifecycleOperationLive(operation) else {
            return
        }
        if let title = restored.title {
            await sendSessionInfoUpdate(sessionID: sessionID, title: title)
        }
        await publishAvailableCommands(sessionID: sessionID, epoch: restored.epoch)
        // Started after the reply, as in `session/new`: the session exists for
        // the client before its first `plan`, and a graph restored with the
        // session is published as the observer's first section.
        await startTaskGraphObserverIfNeeded(sessionID: sessionID, epoch: restored.epoch)
    }

    /// Gives the live incarnation `epoch` of `sessionID` what `setup`, a restore
    /// of it, asks for: the MCP servers, the appended system prompt, and the
    /// workspace roots. Returns the names of the servers that could not be
    /// started or connected.
    func reconcileLiveSession(
        with setup: ACPSessionSetup,
        sessionID: String,
        epoch: UInt64,
        operation: UInt64
    ) async throws -> [String] {
        // The MCP servers the request provides replace the session's, as
        // a reconfiguration of this incarnation, before anything else of
        // the restore happens: a request refused there (a prompt is
        // running) changes nothing. An unchanged list reserves nothing.
        let failedServerNames = try await reconcileLiveSessionMCPServers(
            from: setup.params,
            sessionID: sessionID,
            epoch: epoch,
            operation: operation
        )
        try ensureLifecycleOperationLive(operation)
        // The text the request appends to the system prompt replaces the
        // incarnation's, again as a reconfiguration of it; a request
        // without one keeps it.
        try await reconcileLiveSessionClientSystemPrompt(
            setup.clientSystemPrompt,
            sessionID: sessionID,
            epoch: epoch,
            operation: operation
        )
        try ensureLifecycleOperationLive(operation)
        // The workspace roots the request carries are the complete list: they
        // replace the incarnation's, and an omission removes them, as a
        // reconfiguration of this incarnation too.
        try await reconcileLiveSessionAdditionalDirectories(
            setup.additionalDirectories,
            sessionID: sessionID,
            epoch: epoch,
            operation: operation
        )
        try ensureLifecycleOperationLive(operation)
        return failedServerNames
    }

    /// Makes live the session `sessionID`, which the process does not hold and
    /// `operation` has claimed, as `setup` asks: from the client's history, or
    /// from the saved session of the id. `present` gives the client what it has
    /// to receive before the answer; when it throws, or the session ends
    /// meanwhile, nothing of the session stays behind.
    func openRestoredSession(
        sessionID: String,
        setup: ACPSessionSetup,
        operation: UInt64,
        present: (_ epoch: UInt64, _ configuration: AgentCoreSessionConfiguration) async throws -> Void
    ) async throws -> ACPRestoredSession {
        let rawCwd = Self.workingDirectory(from: setup.params)
            ?? configuration.workingDirectory.path
        let workingDirectory = AgentConfiguration.resolvedWorkingDirectory(
            rawValue: rawCwd,
            applyLaunchDirectoryFallback: false
        )
        try ensureLifecycleOperationLive(operation)
        // The session's roots: the ones the request sent, never the saved ones;
        // `cwd` stays the main directory.
        let additionalDirectories = Self.additionalDirectories(
            setup.additionalDirectories,
            excluding: workingDirectory
        )
        // The saved session of this id, unless the client sends its own
        // history, which wins. Read before the agent is resolved: the agent
        // decides the session's tool grant. The read does not suspend.
        let clientHistory = Self.runtimeHistory(from: setup.params["history"])
        let savedSession = clientHistory.isEmpty
            ? savedACPSession(id: sessionID, workingDirectory: workingDirectory)
            : nil
        // An id the process does not hold, with no saved session and no
        // history of the client's (an empty one is none), names no session:
        // ACP `resource_not_found`, before an agent is resolved or anything
        // of a session (slot, MCP servers, runner session) is created.
        guard !clientHistory.isEmpty || savedSession != nil else {
            throw ACPError.sessionNotFound(sessionID)
        }
        // Resolved before the incarnation opens, as `session/new` does: an
        // agent that cannot be resolved fails the restore before any MCP
        // server is installed.
        let selectedAgent = try resolvedACPAgentProfile(
            from: setup.params,
            workingDirectory: workingDirectory,
            savedAgentID: savedSession?.agentID,
            savedAgentName: savedSession?.agentName
        )
        try ensureLifecycleOperationLive(operation)
        return try await withNewIncarnation(
            sessionID: sessionID,
            cwd: workingDirectory.path,
            params: setup.params,
            operation: operation
        ) { incarnation, acpMCPServers in
            let restored = await restoredACPClientSessionConfiguration(
                sessionID: sessionID,
                params: setup.params,
                workingDirectory: workingDirectory,
                acpMCPServers: acpMCPServers,
                selectedAgent: selectedAgent,
                savedSession: savedSession,
                clientSystemPrompt: setup.clientSystemPrompt,
                additionalDirectories: additionalDirectories
            )
            let configuration = applyingInitialValues(setup.initialValues, to: restored.configuration)
            try ensureLifecycleOperationLive(operation)
            // The title the restored session keeps: its saved name, else the
            // one its first prompt gives. Set with the entry, so a prompt sent
            // right after the reply never renames the session.
            let promptDisplayTexts = savedSession.map(Self.promptDisplayTexts(restoring:)) ?? [:]
            let title = Self.restoredSessionTitle(
                savedName: savedSession?.name,
                history: configuration.history,
                displayTexts: promptDisplayTexts
            )
            // Past the last fence the session entry, the runner session, the
            // history replay and the reply become observable. The saved
            // session the incarnation was restored from is the one its saves
            // update.
            try publishNewIncarnation(
                incarnation,
                sessionID: sessionID,
                configuration: configuration,
                selectedAgent: selectedAgent,
                baseAllowedToolNames: restored.baseAllowedToolNames,
                requestedAllowedToolNames: restored.requestedAllowedToolNames,
                params: setup.params,
                clientSystemPrompt: Self.normalizedClientSystemPrompt(setup.clientSystemPrompt),
                additionalDirectories: additionalDirectories,
                savedSessionLink: savedSession.map {
                    ACPSavedSessionLink(
                        name: $0.name,
                        createdAt: $0.createdAt,
                        checkpointTree: $0.checkpointTree
                    )
                },
                promptDisplayTexts: promptDisplayTexts,
                sessionTitle: title,
                // The ids the client knows the saved messages by. Without a
                // record the ledger still tells the messages already there
                // from the ones a prompt will insert.
                userMessages: ACPUserMessageLedger(
                    restoring: savedSession?.userMessages,
                    conversation: AgentRuntimeDynamicContext.separating(from: configuration.history).history
                ),
                operation: operation
            )
            // The `/skills` selection the session was saved with, if it is not
            // the one its agent declares: a reloaded conversation keeps the
            // skills it ran with.
            if let restoredSkillOverride = restoredSkillOverride(
                savedSkillNames: savedSession?.selectedSkillNames ?? [],
                isExplicit: savedSession?.skillSelectionIsExplicit == true,
                selectedAgent: selectedAgent
            ) {
                _ = updateLiveSession(id: sessionID, epoch: incarnation.epoch) { live in
                    live.skillOverride = restoredSkillOverride
                }
            }
            try await sessionRunner.restoreSession(configuration: configuration)
            try await ensureLifecycleOperationLiveAfterSessionWrite(
                operation,
                sessionID: sessionID
            )
            try await present(incarnation.epoch, configuration)
            return ACPRestoredSession(
                epoch: incarnation.epoch,
                title: title,
                failedServerNames: acpMCPServers.failedServerNames
            )
        }
    }

    public static func sessionID(from params: [String: Any]) -> String? {
        for key in ["sessionId", "session_id", "id"] {
            if let value = (params[key] as? String)?.nilIfBlank {
                return value
            }
        }
        return nil
    }

    public static func modelID(from params: [String: Any]) -> String? {
        if let value = (params["modelId"] as? String)?.nilIfBlank
            ?? (params["modelID"] as? String)?.nilIfBlank
            ?? (params["model_id"] as? String)?.nilIfBlank
            ?? (params["currentModelId"] as? String)?.nilIfBlank
            ?? (params["current_model_id"] as? String)?.nilIfBlank
            ?? (params["model"] as? String)?.nilIfBlank {
            return value
        }
        if let config = params["config"] as? [String: Any],
           let value = (config["model"] as? String)?.nilIfBlank
               ?? (config["modelId"] as? String)?.nilIfBlank
               ?? (config["model_id"] as? String)?.nilIfBlank {
            return value
        }
        if let models = params["models"] as? [String: Any] {
            return (models["currentModelId"] as? String)?.nilIfBlank
                ?? (models["current_model_id"] as? String)?.nilIfBlank
        }
        return nil
    }

    /// The configuration of a restored session that is not live. Its history
    /// is the client's `history`, else the one of `savedSession`, the saved
    /// session of its id (`nil` when the client sent a history), without the
    /// dynamic context leading it. What the client asks for wins over the
    /// saved session, and the saved session over the defaults: the model is
    /// the client's `modelId`, else the saved one while the catalog still
    /// offers it, else the default; the thinking level is the client's, else
    /// the saved one when the chosen model offers it, else the resolved
    /// default; `preserveThinking` is the client's, else `false`. The system
    /// prompt, the dynamic context, the tool grant, and the cache key are
    /// composed as for any restore, never read from the file; the system prompt
    /// carries the text the client appended to it, `clientSystemPrompt`, which a
    /// saved session never records. The session's own grant before the MCP
    /// servers (`requestedAllowedToolNames`) is returned with it, for the
    /// restores of the live session that follow. The dynamic context names the
    /// workspace roots the client sent, `additionalDirectories`, which a saved
    /// session never records either.
    func restoredACPClientSessionConfiguration(
        sessionID: String,
        params: [String: Any],
        workingDirectory: URL,
        acpMCPServers: ACPProvidedMCPServers,
        selectedAgent: AgentProfile?,
        savedSession: TerminalSavedSession?,
        clientSystemPrompt: String? = nil,
        additionalDirectories: [URL] = []
    ) async -> (
        configuration: AgentCoreSessionConfiguration,
        baseAllowedToolNames: Set<String>?,
        requestedAllowedToolNames: Set<String>?
    ) {
        let requestedModelID = Self.modelID(from: params)
        let savedModelID = requestedModelID == nil
            ? savedSession?.modelID.flatMap { modelCatalog.containsModel(withID: $0) ? $0 : nil }
            : nil
        let modelID = requestedModelID
            ?? savedModelID
            ?? defaultSessionModelID(for: selectedAgent)
        let requestedAllowedToolNames = Self.allowedToolNames(from: params)
            ?? selectedAgent?.allowedToolNames()
        let resolvedRequestedAllowedToolNames = await resolvedAllowedToolNames(
            requestedAllowedToolNames,
            workingDirectory: workingDirectory
        )
        let baseAllowedToolNames = Self.sessionBaseAllowedToolNames(
            resolvedRequestedAllowedToolNames,
            adding: acpMCPServers
        )
        let allowedToolNames = Self.narrowedSessionAllowedToolNames(
            baseAllowedToolNames,
            selectedAgent: selectedAgent
        )
        let promptSections = composedPromptSections(
            cwd: workingDirectory.path,
            allowedToolNames: allowedToolNames,
            selectedAgent: selectedAgent,
            clientSystemPrompt: clientSystemPrompt,
            additionalDirectories: additionalDirectories
        )
        let requestedThinkingSelection = Self.thinkingSelection(from: params["thinkingSelection"])
        let savedThinkingSelection = requestedThinkingSelection == nil
            ? savedSession?.thinkingSelection.flatMap {
                modelCatalog.validatedThinkingSelection($0, forModelID: modelID)
            }
            : nil
        // A model restored from the saved session stands where the client's
        // model would: the default level is resolved for it.
        let thinkingSelection = savedThinkingSelection ?? modelCatalog.resolvedThinkingSelection(
            requested: requestedThinkingSelection,
            explicitModelID: requestedModelID ?? savedModelID ?? configuration.modelID,
            agentModelID: selectedAgent?.modelID,
            agentThinkingSelection: selectedAgent?.thinkingSelection,
            selectedModelID: modelID
        )
        let cacheKey = (params["sessionKey"] as? String)
            ?? (params["cacheKey"] as? String)
        let preserveThinking = (params["preserveThinking"] as? Bool)
            ?? (params["preserve_thinking"] as? Bool)
            ?? false
        let clientHistory = Self.runtimeHistory(from: params["history"])
        let history = clientHistory.isEmpty
            ? savedSession.map { AgentRuntimeDynamicContext.separating(from: $0.history).history } ?? []
            : clientHistory

        return (AgentCoreSessionConfiguration(
            sessionID: sessionID,
            modelID: modelID,
            agentID: selectedAgent?.id,
            agentName: selectedAgent?.name,
            agentRole: selectedAgent?.role,
            workingDirectory: workingDirectory,
            systemPrompt: promptSections.systemPrompt,
            dynamicContext: promptSections.dynamicContext,
            cacheKey: cacheKey,
            history: history,
            allowedToolNames: allowedToolNames,
            maxToolRounds: configuration.maxToolRounds,
            maxOutputTokens: configuration.maxOutputTokens,
            appMode: configuration.appMode,
            thinkingSelection: thinkingSelection,
            preserveThinking: preserveThinking
        ), baseAllowedToolNames, resolvedRequestedAllowedToolNames)
    }

    public func sessionLifecycleResult(
        sessionID: String,
        includeSessionID: Bool = true
    ) -> [String: Any] {
        let session = sessions[sessionID]
        let sessionConfiguration = session?.configuration
        let modelID = sessionConfiguration?.modelID
            ?? defaultSessionModelID()
        var meta: [String: Any] = [
            "models": modelState(for: modelID)
        ]
        if let selectedAgent = session?.selectedAgent {
            meta["agentId"] = selectedAgent.id
            meta["agentName"] = selectedAgent.name
        }
        var result: [String: Any] = [
            "modes": [
                "availableModes": [
                    [
                        "id": "default",
                        "name": "Default",
                        "description": "Use the configured ZenCODE agent runtime."
                    ],
                    [
                        "id": "chat",
                        "name": "Chat",
                        "description": "Alias for the default ZenCODE agent runtime."
                    ]
                ],
                "currentModeId": "default"
            ],
            "configOptions": configOptions(
                for: modelID,
                thinkingSelection: sessionConfiguration?.thinkingSelection
            ),
            "_meta": meta
        ]
        if includeSessionID {
            result["sessionId"] = sessionID
        }
        return result
    }
}
