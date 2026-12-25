//
//  AgentCoreSessionRunner+PromptTurn.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore


extension AgentCoreSessionRunner {
    /// Runs one prompt turn on the session of `configuration` and returns its
    /// response.
    ///
    /// - Parameter borrowedSubAgentToolExecutor: The parent's agent-runtime
    ///   executor, installed on the session's tool executor at every turn and
    ///   meant for the session of a sub-agent only. A non-`nil` value makes
    ///   that executor delegated: it neither offers nor runs the tools reserved
    ///   to the root session (`agent.create`, `agent.wait`, `agent.close`,
    ///   `tasks.create`, `tasks.retry`, `tasks.cancel`) and, with no task, not
    ///   even the `tasks.*` reporting tools. Leave it `nil` for a root session.
    public func sendPrompt(
        configuration: AgentCoreSessionConfiguration,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        authorizeTool: AgentToolAuthorizationHandler? = nil,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)? = nil,
        borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor? = nil,
        toolProviders: [AgentToolProvider] = [],
        turnInstruction: String? = nil,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        try await sessionTurnLease.withLease(sessionID: configuration.sessionID) { [self] in
            try await self.sendPromptUsingLease(
                configuration: configuration,
                prompt: prompt,
                attachments: attachments,
                authorizeTool: authorizeTool,
                onToolWillExecute: onToolWillExecute,
                borrowedSubAgentToolExecutor: borrowedSubAgentToolExecutor,
                toolProviders: toolProviders,
                turnInstruction: turnInstruction,
                onEvent: onEvent
            )
        }
    }

    private func sendPromptUsingLease(
        configuration: AgentCoreSessionConfiguration,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        authorizeTool: AgentToolAuthorizationHandler? = nil,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)? = nil,
        borrowedSubAgentToolExecutor: AgentBorrowedToolExecutor? = nil,
        toolProviders: [AgentToolProvider] = [],
        turnInstruction: String? = nil,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        // The consolidation the previous turn of this session left running
        // finishes first: a turn and a consolidation never overlap on one
        // session, and this turn's recall sees what it may have written.
        // Cancelling the turn during the wait cancels the consolidation and
        // ends the wait; the turn then returns before it starts the recall or
        // anything else.
        await waitForMemoryConsolidation(sessionID: configuration.sessionID)
        try Task.checkCancellation()

        // The recall depends only on the session, its graph, the prompt, and
        // the profile, so it starts now and runs while the backend and the
        // session are prepared. Bounded and best-effort: it returns nil on
        // timeout, failure, or an empty graph, and the turn then proceeds with
        // a request that is byte-identical to one sent with memory switched
        // off. A turn that ends before it uses the block cancels the recall,
        // so the engine records no maintenance for it.
        let recall = Task(name: "Automatic memory recall") { [
            sessionID = configuration.sessionID,
            graphTarget = configuration.memoryGraphTarget,
            author = configuration.agentName,
            registry = memoryGraphStoreRegistry
        ] in
            await MemoryTurnCoordinator.shared.memoryBlock(
                sessionID: sessionID,
                graphTarget: graphTarget,
                prompt: prompt,
                author: author,
                registry: registry
            )
        }
        var recallDelivered = false
        defer {
            if !recallDelivered {
                recall.cancel()
            }
        }

        let promptID = UUID()
        if let authorizationHandler = authorizeTool ?? defaultToolAuthorizationHandler {
            authorizationRouter.register(
                promptID: promptID,
                sessionID: configuration.sessionID,
                handler: authorizationHandler
            )
        }
        defer {
            authorizationRouter.clear(promptID: promptID)
        }

        let backend = try await ensureBackend(configuration: configuration)
        let generation = backendGeneration
        await backend.updateBorrowedSubAgentToolExecutor(
            borrowedSubAgentToolExecutor
        )
        try verifyBackendGeneration(generation)
        await backend.updateSubAgentToolEventHandler(
            subAgentToolEventHandler
        )
        try verifyBackendGeneration(generation)
        await backend.updateSubAgentStreamEventHandler(
            subAgentStreamEventHandler
        )
        try verifyBackendGeneration(generation)
        let ownedSkillProvider = promptSkillProvidersBySessionID[configuration.sessionID]?.asToolProvider()
        let nonSkillProviders = toolProviders.filter { provider in
            !provider.tools.contains { PromptSkillToolProvider.toolNames.contains($0.name) }
        }
        let effectiveToolProviders = (ownedSkillProvider.map { [$0] } ?? []) + nonSkillProviders
        await backend.updateToolProviders(
            effectiveToolProviders,
            sessionID: configuration.sessionID
        )
        try verifyBackendGeneration(generation)
        try await ensureSession(
            configuration: configuration,
            backend: backend,
            backendGeneration: generation
        )
        try verifyBackendGeneration(generation)
        // Capture the session incarnation only after the session exists: a later
        // close/reset/rebuild drops this generation and fences the turn's
        // snapshot cache and backend restore.
        let sessionGeneration = currentSessionGeneration(for: configuration.sessionID)
        let learningPermit = memoryLearningPermits[configuration.sessionID] ?? MemoryLearningPermit()
        memoryLearningPermits[configuration.sessionID] = learningPermit
        // Only a workspace graph learns automatically. Evidence for the global
        // graph would be discarded by `consolidateMemory`, so it is not recorded.
        let learnsFromTurn: Bool
        if case .workspace = configuration.memoryGraphTarget {
            learnsFromTurn = true
        } else {
            learnsFromTurn = false
        }
        let learningLedger = MemoryLearningLedger(workspace: configuration.workingDirectory, prompt: prompt)
        let initialSnapshot = await backend.snapshotSession(id: configuration.sessionID)
            ?? AgentRuntimeSessionSnapshot(configuration: configuration)
        try verifyBackendGeneration(generation)
        // Every turn — operator, replayed, or synthetic — marks the room busy
        // for the Core auto-trigger, so a shared-chat message can never open a
        // second concurrent prompt behind a consumer's back. The prompt is
        // handed over as well: it is what binds a synthetic turn to the claim
        // it consumes, so no unrelated turn can release that claim when it ends.
        let chatCoordinator = sharedChatCoordinator()
        let chatTurn = await chatCoordinator.noteTurnStarted(
            roomID: configuration.sessionID,
            prompt: prompt
        )

        // The recall started with the turn. Cancelling the turn while it is
        // awaited cancels the recall too, instead of waiting for its bound.
        let memoryBlock = await withTaskCancellationHandler {
            await recall.value
        } onCancel: {
            recall.cancel()
        }
        recallDelivered = true
        // Headless runs write the maintenance this recall recorded while the
        // model is awaited, so the close and the shutdown find nothing left
        // to rewrite.
        if flushesRecallMaintenanceAfterRecall {
            startRecallMaintenanceFlush()
        }
        let turnRecorder = AgentCorePromptTurnRecorder(
            initialSnapshot: initialSnapshot,
            prompt: prompt,
            attachments: attachments,
            turnAddition: AgentRuntimeMessage.turnAddition(
                memoryBlock: memoryBlock,
                instruction: turnInstruction
            )
        )

        do {
            let response = try await AgentToolAuthorizationContext.$turnID.withValue(promptID) {
                // Nested inside the existing turn-scoped binding, and around
                // the same call, so the block reaches request assembly through
                // the actor hop exactly the way `turnID` already reaches tool
                // executors. It is scoped to this one `sendPrompt`, so nothing
                // that outlives the turn can observe it.
                try await MemoryTurnContext.$currentTurnMemoryBlock.withValue(memoryBlock) {
                    // The caller's per-turn instruction travels the same way,
                    // around this one call: `consolidateMemory` and the rest of
                    // the turn below never see it.
                    try await AgentTurnInstructionContext.$currentTurnInstruction
                        .withValue(turnInstruction) {
                            try await backend.sendPrompt(
                                sessionID: configuration.sessionID,
                                prompt: prompt,
                                attachments: attachments,
                                onEvent: { event in
                                    await turnRecorder.record(event)
                                    if learnsFromTurn {
                                        await learningLedger.record(event)
                                    }
                                    if case let .toolCallStarted(toolCall) = event {
                                        await onToolWillExecute?(toolCall)
                                    }
                                    await onEvent(event)
                                }
                            )
                        }
                }
            }
            try verifyBackendGeneration(generation)
            let grants: Set<String>? = configuration.appMode ? (configuration.allowedToolNames ?? []) : configuration.allowedToolNames
            let mayWriteMemory = DirectToolExecutor.isAllowed("memory.write", allowedToolNames: grants)
                || DirectToolExecutor.isAllowed("memory.update", allowedToolNames: grants)
            await finalizeTurn(
                outcome: .completed,
                backend: backend,
                configuration: configuration,
                recorder: turnRecorder,
                sessionGeneration: sessionGeneration,
                backendGeneration: generation,
                onEvent: onEvent
            )
            await chatCoordinator.noteTurnEnded(chatTurn)
            // The consolidation runs after the turn has ended and its response
            // has returned, as background work tracked for the session, with
            // the ledger, permit, and evidence of this turn. It is best effort:
            // errors are only logged and the response is never altered.
            if mayWriteMemory && learnsFromTurn && !Task.isCancelled {
                let authorize = authorizeTool ?? defaultToolAuthorizationHandler
                startMemoryConsolidation(sessionID: configuration.sessionID) { [self] in
                    await self.consolidateMemory(ledger: learningLedger, permit: learningPermit, event: promptID,
                        configuration: configuration, backend: backend, generation: generation,
                        sessionGeneration: sessionGeneration, authorize: authorize)
                }
            }
            return response
        } catch is CancellationError {
            await finalizeTurn(
                outcome: .cancelled,
                backend: backend,
                configuration: configuration,
                recorder: turnRecorder,
                sessionGeneration: sessionGeneration,
                backendGeneration: generation,
                onEvent: onEvent
            )
            // A cancelled synthetic turn must still release the room, otherwise
            // later shared-chat messages would never start a turn again.
            await chatCoordinator.noteTurnEnded(chatTurn)
            throw CancellationError()
        } catch {
            await finalizeTurn(
                outcome: .failed(message: error.localizedDescription),
                backend: backend,
                configuration: configuration,
                recorder: turnRecorder,
                sessionGeneration: sessionGeneration,
                backendGeneration: generation,
                onEvent: onEvent
            )
            await chatCoordinator.noteTurnEnded(chatTurn)
            throw error
        }
    }

    /// Shared turn-finalization: snapshot, restore, and turn-ended event.
    private func finalizeTurn(
        outcome: DirectAgentTurnOutcome,
        backend: AgentCoreBackend,
        configuration: AgentCoreSessionConfiguration,
        recorder: AgentCorePromptTurnRecorder,
        sessionGeneration: SessionGeneration?,
        backendGeneration: UInt64,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async {
        guard isCurrentBackendGeneration(backendGeneration) else {
            return
        }
        let recovery = await recoveredSessionSnapshot(
            backend: backend,
            configuration: configuration,
            recorder: recorder,
            sessionGeneration: sessionGeneration
        )
        guard isCurrentBackendGeneration(backendGeneration) else {
            return
        }
        await restoreSessionIfNeeded(
            recovery,
            backend: backend,
            baseConfiguration: configuration,
            sessionGeneration: sessionGeneration
        )
        guard isCurrentBackendGeneration(backendGeneration) else {
            return
        }
        await onEvent(.sessionSnapshot(recovery.snapshot))
        await onEvent(.turnEnded(outcome))
    }

}
