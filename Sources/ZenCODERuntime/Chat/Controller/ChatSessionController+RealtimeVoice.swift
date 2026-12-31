//
//  ChatSessionController+RealtimeVoice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live voice attachment of the session: whether the selected model runs
//  live, and the link a channel keeps open beside its text turns. Each voice
//  turn ends like a typed turn: its transcript, its file artifacts and their
//  summary, its plan progress, and the runtime history the live client wrote.
//

import Foundation

/// One live voice turn: a user utterance and the provider's answer, with the
/// tool calls in between, from its first conversation event to its end.
@ChatSessionActor
final class ChatRealtimeVoiceTurn {
    let modelID: String
    /// The file changes of the turn, as a typed turn tracks them.
    let fileChanges: TurnFileChangeCoordinator
    /// The artifact history the turn records in.
    let artifactHistory: SessionFileArtifactHistory
    /// The turn as the shared tool-call bookkeeping sees it (transcript,
    /// artifacts, plan progress). It has no turn token.
    let context: ChatTurnContext
    var finalAssistantBlock = ""

    var sessionID: String { context.sessionID }
    var transcript: ChatTranscriptTurn { context.transcript }
    var artifactTurn: ChatFileArtifactTurn? { context.artifactTurn }

    init(
        modelID: String,
        fileChanges: TurnFileChangeCoordinator,
        artifactHistory: SessionFileArtifactHistory,
        context: ChatTurnContext
    ) {
        self.modelID = modelID
        self.fileChanges = fileChanges
        self.artifactHistory = artifactHistory
        self.context = context
    }
}

/// Holds each tool call of a live voice link until the controller processed
/// its `.toolStarted`: the baseline of the files it touches is then taken in
/// the voice turn the call belongs to, before the call runs.
///
/// The live client publishes `.toolStarted` and then awaits the link's
/// `onToolWillExecute` hook, which waits here; the conversation stream is
/// consumed asynchronously, so only the processed event tells which turn the
/// call is in. The gate opens every waiting call once it is closed (link
/// closed, detached, or replaced), so a call is never held forever.
@ChatSessionActor
final class ChatRealtimeVoiceToolGate {
    /// Calls processed before their hook arrived.
    private var processedCallIDs: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var isClosed = false

    /// Returns once the `.toolStarted` of `callID` was processed, or the gate
    /// is closed.
    func waitUntilProcessed(_ callID: String) async {
        guard !isClosed else { return }
        if processedCallIDs.remove(callID) != nil { return }
        await withCheckedContinuation { continuation in
            waiters[callID, default: []].append(continuation)
        }
    }

    /// The `.toolStarted` of `callID` was processed (presented or dropped).
    func markProcessed(_ callID: String) {
        guard !isClosed else { return }
        guard let pending = waiters.removeValue(forKey: callID), !pending.isEmpty else {
            processedCallIDs.insert(callID)
            return
        }
        for continuation in pending { continuation.resume() }
    }

    /// Opens every waiting call and lets every later one through.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        processedCallIDs.removeAll()
        let pending = waiters.values.flatMap { $0 }
        waiters.removeAll()
        for continuation in pending { continuation.resume() }
    }
}

extension ChatSessionController {
    /// Whether the selected model runs the conversation live.
    public func usesRealtimeVoiceModel() async -> Bool {
        guard let managementRuntime else {
            return false
        }
        let configuration = await composedSessionConfiguration(discoverExternalTools: false)
        return await managementRuntime.supportsRealtimeVoice(configuration: configuration)
    }

    /// Whether a live voice turn is open: from its first conversation event to
    /// its end, tool calls included.
    package var isRealtimeVoiceTurnOpen: Bool { realtimeVoiceTurn != nil }

    /// Attaches a live voice link to the running session, or returns `nil` when
    /// the selected model is not live.
    ///
    /// The link outlives the call and is closed by the channel that keeps it.
    /// Its gated tool calls ask the session's consent policy, exactly as the
    /// calls of a text turn do, and each of its tool calls waits until the
    /// controller took the baseline of the files it touches.
    public func attachRealtimeVoice() async throws -> RealtimeVoiceLink? {
        guard let managementRuntime else {
            return nil
        }
        if let binding = hostBinding, binding.host?.incarnation(in: binding.slotID)?.controller !== self {
            return nil
        }
        let token = UUID()
        realtimeVoiceAttachToken = token
        let configuration = await composedSessionConfiguration(discoverExternalTools: false)
        guard realtimeVoiceAttachToken == token else { return nil }
        let authorizer = self.authorizer
        let gate = ChatRealtimeVoiceToolGate()
        guard let link = try await managementRuntime.attachRealtimeVoice(
            configuration: configuration,
            authorizeTool: { request in await authorizer.authorize(request) },
            onToolWillExecute: { call in await gate.waitUntilProcessed(call.id) }
        ) else {
            gate.close()
            return nil
        }
        // A closed link runs no more calls: none may stay held.
        link.onClose { _ in
            Task { @ChatSessionActor in gate.close() }
        }
        guard realtimeVoiceAttachToken == token else {
            gate.close()
            if realtimeVoiceLink !== link { await link.close() }
            return nil
        }
        if realtimeVoiceLink === link {
            gate.close()
            return link
        }

        realtimeVoiceConversationTask?.cancel()
        realtimeVoiceToolGate?.close()
        realtimeVoiceLink?.finish(.detached)
        realtimeVoiceLink = link
        realtimeVoiceToolGate = gate
        let finishPrevious = enqueueRealtimeVoicePresentation { await $0.finishRealtimeVoiceTurn() }
        realtimeVoiceConversationTask = Task(name: "ZenCODE.live-voice-conversation") { [weak self] in
            // However the conversation ends, no call stays held.
            defer { gate.close() }
            for await event in link.conversation {
                guard !Task.isCancelled, let self else { return }
                let step = self.enqueueRealtimeVoicePresentation { controller in
                    await controller.handleRealtimeVoiceEvent(
                        event, link: link, gate: gate, configuration: configuration
                    )
                }
                await step.value
            }
            guard !Task.isCancelled, let self, self.realtimeVoiceLink === link else { return }
            self.realtimeVoiceLink = nil
            self.realtimeVoiceConversationTask = nil
            if self.realtimeVoiceToolGate === gate { self.realtimeVoiceToolGate = nil }
            let finish = self.enqueueRealtimeVoicePresentation { await $0.finishRealtimeVoiceTurn() }
            await finish.value
        }
        await finishPrevious.value
        // A provider can close immediately after attach. Return that link so
        // the audio controller can still read its final status event.
        if realtimeVoiceLink === link || (realtimeVoiceLink == nil && realtimeVoiceAttachToken == token) {
            return link
        }
        return nil
    }

    /// A session reset drops the old presentation; the channel/reducer reset
    /// their turn state with the rest of the session. Do not finish it into the
    /// new session's presenter (the host's slot presenter may be shared).
    /// The dropped turn writes nothing back: no transcript, history, or
    /// file-change summary of it reaches the new session.
    func invalidateRealtimeVoicePresentation() {
        realtimeVoiceAttachToken = nil
        realtimeVoiceConversationTask?.cancel()
        realtimeVoiceConversationTask = nil
        realtimeVoiceToolGate?.close()
        realtimeVoiceToolGate = nil
        realtimeVoiceLink?.finish(.sessionEnded)
        realtimeVoiceLink = nil
        if let artifactTurn = realtimeVoiceTurn?.artifactTurn {
            artifactTurn.acceptsPublications = false
            if activeFileArtifactTurn?.id == artifactTurn.id { activeFileArtifactTurn = nil }
        }
        realtimeVoiceTurn = nil
    }

    func finishRealtimeVoiceTurnBeforeText() async {
        guard realtimeVoicePresentationStep != nil else { return }
        let finish = enqueueRealtimeVoicePresentation { await $0.finishRealtimeVoiceTurn() }
        await finish.value
    }

    /// The stream is serial, but presenter calls suspend. Use the same queue
    /// for lifecycle boundaries so a text turn can't start halfway through a
    /// voice presentation call, or before the voice turn is fully finished.
    private func enqueueRealtimeVoicePresentation(
        _ operation: @escaping @Sendable @ChatSessionActor (ChatSessionController) async -> Void
    ) -> Task<Void, Never> {
        let previous = realtimeVoicePresentationStep
        let step = Task { [weak self] in
            await previous?.value
            if let self { await operation(self) }
        }
        realtimeVoicePresentationStep = step
        return step
    }

    /// One conversation event of `link`: presented while `link` is the
    /// session's and no text turn runs, dropped otherwise.
    private func handleRealtimeVoiceEvent(
        _ event: RealtimeVoiceConversationEvent,
        link: RealtimeVoiceLink,
        gate: ChatRealtimeVoiceToolGate,
        configuration: AgentCoreSessionConfiguration
    ) async {
        // A started call runs once its start is presented, as a typed turn's
        // call runs after its `toolCallStarted` event; a dropped one at once.
        defer {
            if case let .toolStarted(call) = event { gate.markProcessed(call.id) }
        }
        guard realtimeVoiceLink === link, runningTurnPresenter == nil else { return }
        await presentRealtimeVoiceEvent(event, link: link, configuration: configuration)
    }

    private func presentRealtimeVoiceEvent(
        _ event: RealtimeVoiceConversationEvent,
        link: RealtimeVoiceLink,
        configuration: AgentCoreSessionConfiguration
    ) async {
        let presenter = effectivePresenter(for: nil)
        switch event {
        case let .userTranscript(text):
            await finishRealtimeVoiceTurn()
            _ = await openRealtimeVoiceTurn(prompt: text, link: link, configuration: configuration)
        case let .assistantTranscript(delta):
            guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
            turn.finalAssistantBlock += delta
            await turn.transcript.appendAssistantContent(delta)
            await presenter.presentAssistantContent(delta)
        case let .assistantThought(text):
            // Shown and saved as the thinking of a typed turn; it is not part
            // of the answer.
            guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
            await turn.transcript.appendThought(text)
            await presenter.presentThought(text)
        case let .toolStarted(call):
            await presentRealtimeVoiceToolStarted(call, link: link, configuration: configuration)
        case let .toolCompleted(call, result):
            guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
            // The same bookkeeping as a typed turn's completed call: the
            // transcript, the live artifacts, and the plan progress.
            await turn.transcript.appendToolCallCompleted(call, result: result)
            await presenter.presentToolCallCompleted(call, result: result)
            guard realtimeVoiceTurn === turn, realtimeVoiceLink === link else { return }
            await publishLiveFileArtifacts(
                result, callID: call.id, toolName: call.name,
                context: turn.artifactTurn
            )
            await recordPlanProgress(toolCall: call, result: result, turn: turn.context)
            guard realtimeVoiceTurn === turn, realtimeVoiceLink === link else { return }
            await presenter.presentToolCallSettled(call, result: result)
        case let .responseEnded(toolsPending):
            if !toolsPending { await finishRealtimeVoiceTurn() }
        }
    }

    /// A voice tool call starts: as a typed turn does in its
    /// `onToolWillExecute` hook and `toolCallStarted` event, the baseline of
    /// the files it touches, then the transcript and the presentation.
    private func presentRealtimeVoiceToolStarted(
        _ call: DirectAgentToolCall,
        link: RealtimeVoiceLink,
        configuration: AgentCoreSessionConfiguration
    ) async {
        guard let turn = await openRealtimeVoiceTurn(link: link, configuration: configuration) else { return }
        turn.finalAssistantBlock = ""
        await turn.fileChanges.captureBaselineIfNeeded(forAgentToolCall: call)
        guard realtimeVoiceTurn === turn, realtimeVoiceLink === link else { return }
        await turn.transcript.appendToolCallStarted(call)
        await effectivePresenter(for: nil).presentToolCallStarted(call)
    }

    /// The open voice turn, or a new one started as a typed turn starts: the
    /// worktree baseline, the artifact recording, and the transcript with
    /// `prompt` (none when it is blank). `nil` while `link` is not the
    /// session's or a text turn runs.
    private func openRealtimeVoiceTurn(
        prompt: String = "", link: RealtimeVoiceLink, configuration: AgentCoreSessionConfiguration
    ) async -> ChatRealtimeVoiceTurn? {
        guard realtimeVoiceLink === link else { return nil }
        if let realtimeVoiceTurn { return realtimeVoiceTurn }
        guard runningTurnPresenter == nil else { return nil }
        let turnSessionID = sessionID
        let presenter = effectivePresenter(for: nil)
        let artifactHistory = fileArtifactHistory
        let fileChanges = TurnFileChangeCoordinator(baseDirectoryURL: workingDirectory)
        await fileChanges.prepareForTurn()
        guard admitsRealtimeVoiceTurn(link: link, sessionID: turnSessionID) else { return nil }
        let artifactTurn = await beginFileArtifactTurn(coordinator: fileChanges, presenter: presenter)
        guard admitsRealtimeVoiceTurn(link: link, sessionID: turnSessionID) else {
            await discardRealtimeVoiceArtifactTurn(artifactTurn)
            return nil
        }
        let turn = ChatRealtimeVoiceTurn(
            modelID: link.modelDisplayName,
            fileChanges: fileChanges,
            artifactHistory: artifactHistory,
            context: ChatTurnContext(
                token: nil,
                sessionID: turnSessionID,
                purpose: .normal,
                transcript: ChatTranscriptTurn(prompt: prompt, attachments: [], omitsBlankPrompt: true),
                collector: PlanningPointCollector(),
                artifactTurn: artifactTurn,
                presenter: presenter
            )
        )
        realtimeVoiceTurn = turn
        await presenter.turnWillStart(ChatTurnRequest(
            prompt: prompt, sessionConfiguration: configuration, isLiveVoice: true
        ))
        return realtimeVoiceTurn === turn && realtimeVoiceLink === link ? turn : nil
    }

    /// `true` while a voice turn of `link` may still open in `turnSessionID`.
    private func admitsRealtimeVoiceTurn(link: RealtimeVoiceLink, sessionID turnSessionID: String) -> Bool {
        realtimeVoiceLink === link && realtimeVoiceTurn == nil
            && runningTurnPresenter == nil && sessionID == turnSessionID
    }

    /// Drops the artifact recording of a voice turn that did not open.
    private func discardRealtimeVoiceArtifactTurn(_ context: ChatFileArtifactTurn?) async {
        guard let context else { return }
        context.acceptsPublications = false
        if activeFileArtifactTurn?.id == context.id { activeFileArtifactTurn = nil }
        _ = await context.history.finishTurn(
            context.id, matchingLivePaths: [], workingDirectory: workingDirectory
        )
    }

    /// Ends the open voice turn as a typed turn ends (see `finishTurn` in
    /// `ChatSessionController+Turn.swift`): the outcome, the plan the turn
    /// completed and the final response, then the transcript, the runtime
    /// history, the sealed artifacts with the file-change summary, and the end
    /// of the turn.
    ///
    /// A typed turn hands its summary and its completed plan to the channel
    /// in its result (``ChatTurnResult``). A voice turn has none: they reach
    /// the presenter in the order a typed turn's channel writes them, the plan
    /// before the final response and the summary after the turn is finished.
    private func finishRealtimeVoiceTurn() async {
        guard let turn = realtimeVoiceTurn else { return }
        let presenter = effectivePresenter(for: nil)
        // The text runtime emits the outcome before returning the final response.
        await presenter.presentTurnEnded(.completed)
        guard realtimeVoiceTurn === turn else { return }
        await presenter.modelTurnDidReturn()
        guard realtimeVoiceTurn === turn else { return }
        if let completedPlan = await turn.context.collector.automaticallyCompletedPlan() {
            await presenter.presentLiveVoiceCompletedPlan(completedPlan)
            guard realtimeVoiceTurn === turn else { return }
        }
        await presenter.presentFinalResponse(DirectAgentResponse(
            text: turn.finalAssistantBlock, stopReason: "stop", modelID: turn.modelID
        ))
        guard realtimeVoiceTurn === turn else { return }
        let messages = await turn.transcript.messages()
        guard realtimeVoiceTurn === turn, sessionID == turn.sessionID else { return }
        if retainsTranscript {
            appendTranscript(contentsOf: messages)
        }
        await synchronizeHistoryAfterRealtimeVoiceTurn(sessionID: turn.sessionID)
        let fileChangeSummary = await collectFileChangeSummaryIfNeeded(
            from: turn.fileChanges, sessionID: turn.sessionID,
            history: turn.artifactHistory, turnID: turn.artifactTurn?.id,
            presenter: presenter
        )
        guard realtimeVoiceTurn === turn else { return }
        await presenter.turnWillFinish()
        // A session reset that landed meanwhile dropped the turn: its summary
        // is not presented in the new session.
        guard realtimeVoiceTurn === turn else { return }
        realtimeVoiceTurn = nil
        if let fileChangeSummary {
            await presenter.presentFileChangeSummary(fileChangeSummary)
            await presenter.presentLiveVoiceFileChangeSummary(fileChangeSummary)
        }
    }

    /// The live client writes a voice turn into the runtime history itself,
    /// so no `.sessionSnapshot` brings it here as it does after a typed turn.
    /// Read it back: a session recreated from ``history`` (an agent or model
    /// switch) keeps the voice turns.
    private func synchronizeHistoryAfterRealtimeVoiceTurn(sessionID turnSessionID: String) async {
        guard let snapshot = await runtime.snapshotSession(id: turnSessionID),
              sessionID == turnSessionID else { return }
        if let snapshotCacheKey = snapshot.cacheKey {
            cacheKey = snapshotCacheKey
        }
        history = snapshot.history
    }
}
