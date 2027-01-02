//
//  ChatSessionController+Turn.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// Per-turn state shared by the runtime event callbacks of one turn.
@ChatSessionActor
final class ChatTurnContext {
    /// The turn token that fences the turn's write-backs; `nil` for a live
    /// voice turn, which takes no token (it would fence a running command
    /// or a typed turn) and is fenced by its session and its own identity.
    let token: UUID?
    let sessionID: String
    let purpose: ChatTurnPurpose
    let transcript: ChatTranscriptTurn
    let collector: PlanningPointCollector
    let artifactTurn: ChatFileArtifactTurn?
    let presenter: any ChatSessionPresenter
    /// History of the last session snapshot the runtime reported this turn.
    var observedHistory: [AgentRuntimeMessage]?

    init(
        token: UUID?,
        sessionID: String,
        purpose: ChatTurnPurpose,
        transcript: ChatTranscriptTurn,
        collector: PlanningPointCollector,
        artifactTurn: ChatFileArtifactTurn?,
        presenter: any ChatSessionPresenter
    ) {
        self.token = token
        self.sessionID = sessionID
        self.purpose = purpose
        self.transcript = transcript
        self.collector = collector
        self.artifactTurn = artifactTurn
        self.presenter = presenter
    }

    func isCurrent(in controller: ChatSessionController) -> Bool {
        controller.isCurrentTurn(token, sessionID: sessionID)
    }
}

extension ChatSessionController {
    /// Runs one chat turn: the model request (and, for `/goal`, its automatic
    /// continuations), the purpose-specific bookkeeping, the transcript, and
    /// the file-change summary. Throws ``ChatTurnFailure`` on failure or
    /// cancellation, carrying the file changes the turn still produced.
    public func runTurn(_ request: ChatTurnRequest) async throws -> ChatTurnResult {
        let purpose = request.purpose
        let presenter = effectivePresenter(for: request)
        let turnSessionID = sessionID
        let token = beginTurnToken()
        let runningTurn = ChatRunningTurn(token: token, sessionID: turnSessionID, presenter: presenter)
        self.runningTurn = runningTurn
        defer {
            endTurnToken(token)
            if self.runningTurn === runningTurn {
                self.runningTurn = nil
            }
        }
        // A voice turn still open ends first, with its transcript, artifacts
        // and file-change summary, before this turn takes its own baseline.
        await finishRealtimeVoiceTurnBeforeText()
        let turnArtifactHistory = fileArtifactHistory
        let fileChanges = TurnFileChangeCoordinator(baseDirectoryURL: workingDirectory)
        await fileChanges.prepareForTurn()
        let artifactTurn = await beginFileArtifactTurn(coordinator: fileChanges, presenter: presenter)
        let plannerTurnBaseline: PlannerTurnBaseline?
        let planningCollectionID: UUID?
        if case .plan = purpose {
            let snapshots = await runtime.subAgentSnapshots()
            plannerTurnBaseline = PlannerTurnBaseline(
                state: commandState.planBrainstorming,
                snapshots: snapshots,
                rootSessionID: turnSessionID
            )
            planningCollectionID = commandState.planBrainstorming?.collectionID
        } else {
            plannerTurnBaseline = nil
            planningCollectionID = nil
        }
        let transcriptTurn = ChatTranscriptTurn(
            prompt: request.prompt,
            attachments: request.attachments
        )
        let turn = ChatTurnContext(
            token: token,
            sessionID: turnSessionID,
            purpose: purpose,
            transcript: transcriptTurn,
            collector: PlanningPointCollector(),
            artifactTurn: artifactTurn,
            presenter: presenter
        )
        // The delegated agents' tool events reach the session through the
        // host's router, which the slot's runner hands to the backend before
        // the model request (see ``ChatSessionHost/installSubAgentToolEventRoutingIfNeeded(in:)``).
        if let binding = hostBinding {
            await binding.host?.installSubAgentToolEventRoutingIfNeeded(in: binding.slotID)
        }
        runningTurn.isPresented = true
        if let spokenRequest = request.spokenRequest {
            startedSpokenRequestID = spokenRequest.id
        }
        await presenter.turnWillStart(request)
        do {
            var generationPrompt = request.prompt
            var generationAttachments = request.attachments
            // It stays with the prompt of the first request, which the next ones resend.
            var spokenRequest = request.spokenRequest
            var response: DirectAgentResponse
            // Sent by an earlier request of this turn; the history holds it only after the runner's snapshot.
            var activePlanProgressSentInTurn: String?
            while true {
                // Evaluated for every request, so an instruction change while a
                // workflow continues turn by turn applies to the next one.
                let channelInstruction = await request.turnInstructionProvider?()
                let activePlanProgress = request.includesActivePlanProgress
                    && purpose.sendsActivePlanProgress
                    ? activePlanProgressToSend(sentInTurn: activePlanProgressSentInTurn)
                    : nil
                let turnInstruction = Self.turnInstruction(
                    channelInstruction: Self.instruction(channelInstruction, for: spokenRequest),
                    activePlanProgress: activePlanProgress
                )
                spokenRequest = nil
                response = try await runtime.sendPrompt(
                    configuration: request.sessionConfiguration,
                    prompt: generationPrompt,
                    attachments: generationAttachments,
                    authorizeTool: request.authorizeTool,
                    onToolWillExecute: { toolCall in
                        await fileChanges.captureBaselineIfNeeded(forAgentToolCall: toolCall)
                    },
                    toolProviders: [],
                    turnInstruction: turnInstruction,
                    onEvent: { @ChatSessionActor [self] event in
                        await self.handleTurnEvent(event, turn: turn)
                    }
                )
                // Marked sent only once the request returned: a failed one leaves it to the next.
                if let activePlanProgress {
                    activePlanProgressSentInTurn = activePlanProgress
                    if isCurrentTurn(token, sessionID: turnSessionID) {
                        recordSentActivePlanProgress(activePlanProgress)
                    }
                }
                await presenter.modelTurnDidReturn()
                if case let .workflow(originalGoal, graphID) = purpose {
                    let graph = try? await runtime.taskGraphSnapshot(
                        sessionID: turnSessionID,
                        graphID: graphID
                    )
                    let disposition = PlanningCommandKernel.workflowTurnDisposition(
                        graph: graph,
                        expectedGraphID: graphID,
                        coordinatorMessage: await transcriptTurn.lastAssistantContent()
                    )
                    if case .continueAutomatically = disposition, let graph {
                        await presenter.turnWillContinueAutomatically()
                        await transcriptTurn.flushAssistantMessage()
                        generationPrompt = PlanningCommandKernel.workflowAutomaticContinuationPrompt(
                            goal: originalGoal,
                            graph: graph
                        )
                        generationAttachments = []
                        continue
                    }
                }
                break
            }
            await finishReadingMessages(
                in: runningTurn,
                wasStopped: !isCurrentTurn(token, sessionID: turnSessionID)
            )
            if case let .plan(originalGoal) = purpose {
                response = try await finalizePlanningTurn(
                    parentResponse: response,
                    originalGoal: originalGoal,
                    baseline: plannerTurnBaseline,
                    collectionID: planningCollectionID,
                    transcriptTurn: transcriptTurn,
                    observedHistory: turn.observedHistory,
                    token: token,
                    turnSessionID: turnSessionID
                )
            }
            await presenter.presentFinalResponse(response)
            let messages = await transcriptTurn.messages(finalResponseText: response.text)
            let fileChangeSummary = await finishTurn(
                messages: messages,
                token: token,
                turnSessionID: turnSessionID,
                fileChanges: fileChanges,
                artifactHistory: turnArtifactHistory,
                artifactTurnID: artifactTurn?.id,
                runningTurn: runningTurn,
                beforeSummary: {
                    if case let .workflow(_, graphID) = purpose,
                       isCurrentTurn(token, sessionID: turnSessionID) {
                        await recordWorkflowTurnOutcome(
                            graphID: graphID,
                            coordinatorMessage: await transcriptTurn.lastAssistantContent(),
                            token: token,
                            turnSessionID: turnSessionID,
                            presenter: presenter
                        )
                    }
                }
            )
            return ChatTurnResult(
                response: response,
                finalAssistantBlock: await transcriptTurn.lastAssistantContent(),
                fileChangeSummary: fileChangeSummary,
                automaticallyCompletedPlan: await turn.collector.automaticallyCompletedPlan()
            )
        } catch {
            await finishReadingMessages(
                in: runningTurn,
                wasStopped: error is CancellationError || Task.isCancelled
                    || !isCurrentTurn(token, sessionID: turnSessionID)
            )
            if let planningCollectionID {
                await abandonPlanBrainstorming(expectedCollectionID: planningCollectionID)
            }
            if case let .workflow(_, graphID) = purpose,
               isCurrentTurn(token, sessionID: turnSessionID) {
                await handleFailedWorkflowTurn(
                    graphID: graphID,
                    reason: error is CancellationError
                        ? "the turn was cancelled"
                        : error.localizedDescription,
                    token: token,
                    turnSessionID: turnSessionID,
                    presenter: presenter
                )
            }
            let messages = await transcriptTurn.messages()
            let fileChangeSummary = await finishTurn(
                messages: messages,
                token: token,
                turnSessionID: turnSessionID,
                fileChanges: fileChanges,
                artifactHistory: turnArtifactHistory,
                artifactTurnID: artifactTurn?.id,
                runningTurn: runningTurn
            )
            throw ChatTurnFailure(underlying: error, fileChangeSummary: fileChangeSummary)
        }
    }

    /// The end every turn shares, on success and on failure: appends
    /// `messages` to the transcript while the turn is current, collects the
    /// file-change summary, tells the presenter the turn will finish, runs
    /// `beforeSummary`, and then presents the summary, which it returns.
    private func finishTurn(
        messages: [AgentRuntimeMessage],
        token: UUID,
        turnSessionID: String,
        fileChanges: TurnFileChangeCoordinator,
        artifactHistory: SessionFileArtifactHistory,
        artifactTurnID: UUID?,
        runningTurn: ChatRunningTurn,
        beforeSummary: () async -> Void = {}
    ) async -> TurnFileChangeSummary? {
        let presenter = runningTurn.presenter
        if retainsTranscript, isCurrentTurn(token, sessionID: turnSessionID) {
            appendTranscript(contentsOf: messages)
        }
        let fileChangeSummary = await collectFileChangeSummaryIfNeeded(
            from: fileChanges, sessionID: turnSessionID,
            history: artifactHistory, turnID: artifactTurnID,
            presenter: presenter
        )
        runningTurn.isPresented = false
        await presenter.turnWillFinish()
        await beforeSummary()
        if let fileChangeSummary {
            await presenter.presentFileChangeSummary(fileChangeSummary)
        }
        return fileChangeSummary
    }

    private func handleTurnEvent(_ event: DirectAgentEvent, turn: ChatTurnContext) async {
        switch event {
        case let .status(status):
            await turn.presenter.presentStatus(status)
        case let .diagnostic(diagnostic):
            await turn.presenter.presentDiagnostic(diagnostic)
        case let .thought(message):
            await turn.transcript.appendThought(message)
            await turn.presenter.presentThought(message)
        case let .modelLoaded(modelID):
            await turn.presenter.presentModelLoaded(modelID)
        case let .metrics(metrics):
            await turn.presenter.presentMetrics(metrics)
        case let .contextWindow(status):
            await turn.presenter.presentContextWindow(status)
        case let .contextCompacted(compaction):
            await turn.presenter.presentContextCompaction(compaction)
        case let .subscriptionUsage(status):
            await turn.presenter.presentSubscriptionUsage(status)
        case let .content(delta):
            guard !turn.purpose.suppressesCoordinatorContent else { break }
            await turn.transcript.appendAssistantContent(delta)
            await turn.presenter.presentAssistantContent(delta)
        case let .toolCallPreview(preview):
            await turn.presenter.presentToolCallPreview(preview)
        case let .toolCallStarted(toolCall):
            await turn.transcript.appendToolCallStarted(toolCall)
            await turn.presenter.presentToolCallStarted(toolCall)
        case let .toolCallCompleted(toolCall, result):
            await turn.transcript.appendToolCallCompleted(toolCall, result: result)
            await turn.presenter.presentToolCallCompleted(toolCall, result: result)
            await publishLiveFileArtifacts(
                result, callID: toolCall.id, toolName: toolCall.name,
                context: turn.artifactTurn
            )
            await recordPlanProgress(toolCall: toolCall, result: result, turn: turn)
            await turn.presenter.presentToolCallSettled(toolCall, result: result)
        case let .sessionSnapshot(snapshot):
            guard turn.isCurrent(in: self) else { break }
            cacheKey = snapshot.cacheKey
            history = snapshot.history
            turn.observedHistory = snapshot.history
        case let .turnEnded(outcome):
            await turn.presenter.presentTurnEnded(outcome)
        }
    }

    /// Whether the model wrote something, or called a tool, after the last
    /// prompt of the ``transcript``. Reasoning is no answer.
    package var didAnswerLastPrompt: Bool {
        transcript.reversed().prefix { $0.role != .user }.contains {
            !$0.content.isEmpty || !$0.toolCalls.isEmpty
        }
    }
}
