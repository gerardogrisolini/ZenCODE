//
//  ZenCODEACPBridge+Lifecycle.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    public func newSession(id: JSONValue?, params: [String: Any]) async throws {
        try ensureConfigured()
        // The text the client appends to the system prompt and the workspace
        // roots it adds are read before anything is claimed or created: a
        // malformed one is refused with nothing behind it.
        try await openNewSession(ACPSessionSetup(v1: params), id: id)
    }

    /// Creates a session as `setup` asks and answers the request `id`: a
    /// `session/new` of either version, already validated. Only the answer has
    /// the shape of the connection's version (``sessionSetupResult(sessionID:includeSessionID:)``).
    func openNewSession(_ setup: ACPSessionSetup, id: JSONValue?) async throws {
        let params = setup.params
        let clientSystemPrompt = Self.normalizedClientSystemPrompt(setup.clientSystemPrompt)
        // Claim the operation synchronously, before the first `await`: from now
        // on a concurrent `shutdown()` invalidates this token and every
        // re-check below aborts instead of creating a session or a backend.
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }
        let rawCwd = Self.workingDirectory(from: params)
            ?? configuration.workingDirectory.path
        let cwd = AgentConfiguration.resolvedWorkingDirectory(
            rawValue: rawCwd,
            applyLaunchDirectoryFallback: false
        ).path
        try ensureLifecycleOperationLive(operation)
        let workingDirectoryURL = URL(fileURLWithPath: cwd)
        // `cwd` stays the main directory: the session's roots are the others.
        let additionalDirectories = Self.additionalDirectories(
            setup.additionalDirectories,
            excluding: workingDirectoryURL
        )
        let selectedAgent = try resolvedACPAgentProfile(
            from: params,
            workingDirectory: workingDirectoryURL
        )
        // The session's agent is resolved first: without a client model, its
        // default binding is the session's model.
        let requestedModelID = Self.modelID(from: params)
        let modelID = requestedModelID
            ?? defaultSessionModelID(for: selectedAgent)
        let sessionID = "swift-agent-\(UUID().uuidString.lowercased())"
        // The session's own tool grant: the request's, else the agent's. The
        // tools of the MCP servers the client provides, or of the features that
        // replace them, are added to it once they are installed.
        let resolvedRequestedAllowedToolNames = await requestedSessionAllowedToolNames(
            from: params,
            selectedAgent: selectedAgent,
            workingDirectory: workingDirectoryURL
        )
        try ensureLifecycleOperationLive(operation)
        let (sessionEpoch, offersResumableTaskGraphs, failedServerNames) = try await withNewIncarnation(
            sessionID: sessionID,
            cwd: cwd,
            params: params,
            operation: operation
        ) { incarnation, acpMCPServers in
            let cacheKey = (params["sessionKey"] as? String)
                ?? (params["cacheKey"] as? String)
            let baseAllowedToolNames = Self.sessionBaseAllowedToolNames(
                resolvedRequestedAllowedToolNames,
                adding: acpMCPServers
            )
            let allowedToolNames = Self.narrowedSessionAllowedToolNames(
                baseAllowedToolNames,
                selectedAgent: selectedAgent
            )
            try ensureLifecycleOperationLive(operation)
            let promptSections = composedPromptSections(
                cwd: cwd,
                allowedToolNames: allowedToolNames,
                selectedAgent: selectedAgent,
                clientSystemPrompt: clientSystemPrompt,
                additionalDirectories: additionalDirectories
            )
            let requestedThinkingSelection = Self.thinkingSelection(from: params["thinkingSelection"])
            let thinkingSelection = modelCatalog.resolvedThinkingSelection(
                requested: requestedThinkingSelection,
                explicitModelID: requestedModelID ?? configuration.modelID,
                agentModelID: selectedAgent?.modelID,
                agentThinkingSelection: selectedAgent?.thinkingSelection,
                selectedModelID: modelID
            )
            let preserveThinking = (params["preserveThinking"] as? Bool) ?? false
            let runnerConfiguration = applyingInitialValues(setup.initialValues, to: AgentCoreSessionConfiguration(
                sessionID: sessionID,
                modelID: modelID,
                agentID: selectedAgent?.id,
                agentName: selectedAgent?.name,
                agentRole: selectedAgent?.role,
                workingDirectory: cwd,
                systemPrompt: promptSections.systemPrompt,
                dynamicContext: promptSections.dynamicContext,
                cacheKey: cacheKey,
                history: Self.runtimeHistory(from: params["history"]),
                allowedToolNames: allowedToolNames,
                maxToolRounds: self.configuration.maxToolRounds,
                maxOutputTokens: self.configuration.maxOutputTokens,
                appMode: self.configuration.appMode,
                thinkingSelection: thinkingSelection,
                preserveThinking: preserveThinking
            ))
            // Past the last fence the session entry, the runner session and
            // the JSON-RPC reply are published.
            try publishNewIncarnation(
                incarnation,
                sessionID: sessionID,
                configuration: runnerConfiguration,
                selectedAgent: selectedAgent,
                baseAllowedToolNames: baseAllowedToolNames,
                requestedAllowedToolNames: resolvedRequestedAllowedToolNames,
                params: params,
                clientSystemPrompt: clientSystemPrompt,
                additionalDirectories: additionalDirectories,
                operation: operation
            )
            // A runner session that cannot be created leaves no session
            // entry behind: the cleanup drops our own incarnation's entry.
            try await sessionRunner.createSession(configuration: runnerConfiguration)
            // Whether earlier sessions left task graphs to offer: only then
            // is the startup offer registered below.
            let offersResumableTaskGraphs: Bool
            if clientSupportsFormElicitation {
                offersResumableTaskGraphs = await hasOfferableResumableTaskGraphs(
                    sessionID: sessionID,
                    workingDirectory: workingDirectoryURL
                )
            } else {
                offersResumableTaskGraphs = false
            }
            // `createSession` and the scan suspend: if a shutdown or a
            // `session/close` landed during them, close the runner session we
            // just created instead of announcing it.
            try await ensureLifecycleOperationLiveAfterSessionWrite(
                operation,
                sessionID: sessionID
            )
            return (incarnation.epoch, offersResumableTaskGraphs, acpMCPServers.failedServerNames)
        }

        // The startup offer of the task graphs earlier sessions left
        // incomplete, when there are any, is registered before the reply, so
        // a prompt sent right after it waits for the offer, and asks only
        // once the session is announced (see
        // `ZenCODEACPBridge+ResumeTaskGraph.swift`).
        let resumableTaskGraphOfferGate = offersResumableTaskGraphs
            ? registerResumableTaskGraphOffer(sessionID: sessionID, epoch: sessionEpoch)
            : nil
        await writer.sendResultIfRequest(
            id: id,
            result: sessionSetupResult(sessionID: sessionID, includeSessionID: true)
        )
        await presentUnavailableMCPServers(failedServerNames, sessionID: sessionID)
        // No placeholder title: a new session is titled by its first prompt
        // (see `presentSessionTitleIfNeeded`).
        await publishAvailableCommands(sessionID: sessionID, epoch: sessionEpoch)
        // The incarnation's observer publishes the plan of every graph change
        // the prompts do not own (see `ACPTaskGraphObserver.swift`). It starts
        // after the session's reply, as its info and commands do, so the client
        // knows the session before its first `plan`.
        await startTaskGraphObserverIfNeeded(sessionID: sessionID, epoch: sessionEpoch)
        resumableTaskGraphOfferGate?.finish()
    }

    /// Opens, for the lifecycle `operation`, a new incarnation of the ACP
    /// session `sessionID` in `cwd`, installs the MCP servers `params`
    /// provide, and runs `body` with the incarnation and what those servers
    /// contribute to the session's grant: the shared part of `session/new` and
    /// of the restore of a session that is not live. A server that a loaded
    /// feature of the same name replaces is not installed, whatever the
    /// session's tool grant selects; the feature's tool names stand in its
    /// place in `acpMCPServers` (see `installACPProvidedMCPServers`).
    ///
    /// The incarnation is opened in the host before the MCP servers are
    /// installed: the ownership stamped on those registrations identifies
    /// exactly the incarnation the handler is about to publish, so a failed
    /// or fenced creation can release them again. Every `throw` after the
    /// opening, `body`'s included, means the incarnation never became (or did
    /// not stay) live: its session entry, if it is still ours, is dropped
    /// (a racing handler's newer incarnation is never touched), its host slot
    /// is closed (already, when the entry was dropped), and its MCP
    /// registrations are released before the error propagates. A successful
    /// exit keeps them bound to the live session.
    func withNewIncarnation<Value>(
        sessionID: String,
        cwd: String,
        params: [String: Any],
        operation: UInt64,
        _ body: (_ incarnation: ChatSessionIncarnation, _ acpMCPServers: ACPProvidedMCPServers) async throws -> Value
    ) async throws -> Value {
        let incarnation = try await openACPSession(sessionID: sessionID, cwd: cwd)
        do {
            try ensureLifecycleOperationLive(operation)
            let acpMCPServers = await installACPProvidedMCPServers(
                from: params,
                ownership: DirectMCPToolRuntime.MCPSessionOwnership(
                    sessionID: sessionID,
                    epoch: incarnation.epoch
                ),
                operation: operation
            )
            try ensureLifecycleOperationLive(operation)
            return try await body(incarnation, acpMCPServers)
        } catch {
            await discardSessionIfCurrent(id: sessionID, epoch: incarnation.epoch)
            await closeACPSlot(of: incarnation)
            await sessionRunner.releaseSessionMCPOwnership(
                sessionID: sessionID,
                epoch: incarnation.epoch
            )
            throw error
        }
    }

    /// Publishes the entry of the new `incarnation` of `sessionID` and binds
    /// the lifecycle `operation` to it, after the last fence before any
    /// observable effect: a shutdown that lands right before must abort
    /// rather than leave a live session and a backend behind a closed
    /// transport. From here the session exists, so a `session/close` for it
    /// invalidates the handler before it answers. What its MCP servers were
    /// composed from, `requestedAllowedToolNames` and the servers `params`
    /// provide, is recorded with the entry (see
    /// `ZenCODEACPBridge+LiveSessionMCPServers.swift`).
    func publishNewIncarnation(
        _ incarnation: ChatSessionIncarnation,
        sessionID: String,
        configuration: AgentCoreSessionConfiguration,
        selectedAgent: AgentProfile?,
        baseAllowedToolNames: Set<String>? = nil,
        requestedAllowedToolNames: Set<String>?,
        params: [String: Any],
        clientSystemPrompt: String? = nil,
        additionalDirectories: [URL] = [],
        savedSessionLink: ACPSavedSessionLink? = nil,
        promptDisplayTexts: [String: String] = [:],
        sessionTitle: String? = nil,
        userMessages: ACPUserMessageLedger = ACPUserMessageLedger(),
        operation: UInt64
    ) throws {
        try ensureLifecycleOperationLive(operation)
        var sessionEntry = sessionState(
            configuration: configuration,
            selectedAgent: selectedAgent,
            incarnation: incarnation,
            baseAllowedToolNames: baseAllowedToolNames
        )
        sessionEntry.savedSessionLink = savedSessionLink
        sessionEntry.promptDisplayTexts = promptDisplayTexts
        sessionEntry.sessionTitle = sessionTitle
        sessionEntry.userMessages = userMessages
        sessionEntry.clientSystemPrompt = clientSystemPrompt
        sessionEntry.additionalDirectories = additionalDirectories
        sessions[sessionID] = sessionEntry
        recordMCPComposition(
            sessionID: sessionID,
            epoch: incarnation.epoch,
            requestedAllowedToolNames: requestedAllowedToolNames,
            params: params
        )
        bindLifecycleOperation(operation, sessionID: sessionID, epoch: incarnation.epoch)
    }

    /// The session's own tool grant, before the selected agent narrows it: the
    /// resolved request, with the tools of the MCP servers the session provided
    /// (or, for a server a loaded feature of the same name replaced, the tools
    /// of that feature) and the prompt-skill tools. `nil` (no restriction)
    /// stays `nil` unless a server or a replacing feature adds names to it.
    static func sessionBaseAllowedToolNames(
        _ resolvedRequestedAllowedToolNames: Set<String>?,
        adding acpMCPServers: ACPProvidedMCPServers
    ) -> Set<String>? {
        var allowedToolNames = Self.allowedToolNames(
            resolvedRequestedAllowedToolNames,
            adding: acpMCPServers.descriptors,
            replacingFeatureToolNames: acpMCPServers.replacingFeatureToolNames
        )
        if var effectiveAllowedToolNames = allowedToolNames {
            effectiveAllowedToolNames.formUnion(PromptSkillToolProvider.toolNames)
            allowedToolNames = effectiveAllowedToolNames
        }
        return allowedToolNames
    }

    /// The session's own tool grant narrowed by `selectedAgent`'s policy: the
    /// recomposition an agent mention applies to a live session.
    static func narrowedSessionAllowedToolNames(
        _ baseAllowedToolNames: Set<String>?,
        selectedAgent: AgentProfile?
    ) -> Set<String>? {
        guard let selectedAgent, let effectiveAllowedToolNames = baseAllowedToolNames else {
            return baseAllowedToolNames
        }
        return selectedAgent.resolvedAllowedToolNames(effectiveAllowedToolNames)
    }

    public func resolvedAllowedToolNames(
        _ requestedAllowedToolNames: Set<String>?,
        workingDirectory: URL
    ) async -> Set<String>? {
        _ = workingDirectory
        return ExternalToolAvailability.resolvedAllowedToolNames(requestedAllowedToolNames)
    }

    /// The tools a new session asks for on its own, before the tools of the
    /// MCP servers it provides, or of the features that replace them, are
    /// added: the request's, else the selected agent's. `nil` is a request
    /// with no tool grant of its own.
    private func requestedSessionAllowedToolNames(
        from params: [String: Any],
        selectedAgent: AgentProfile?,
        workingDirectory: URL
    ) async -> Set<String>? {
        await resolvedAllowedToolNames(
            Self.allowedToolNames(from: params) ?? selectedAgent?.allowedToolNames(),
            workingDirectory: workingDirectory
        )
    }

    public func loadSession(id: JSONValue?, params: [String: Any]) async throws {
        try await restoreSession(id: id, params: params, replayHistory: true)
    }

    public func resumeSession(id: JSONValue?, params: [String: Any]) async throws {
        try await restoreSession(id: id, params: params, replayHistory: false)
    }
}
