//
//  RealtimeGenerationClient+Turns.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Text turns and serial tool dispatch in the prompt task.
//

import Foundation

extension RealtimeGenerationClient {
    // The pump owns routing state; sendPrompt owns event delivery and tool
    // dispatch. Both access this mailbox on the client actor.
    final class TextTurn {
        let id = UUID()
        let events: AsyncStream<RealtimeConnectionEvent>
        let continuation: AsyncStream<RealtimeConnectionEvent>.Continuation
        var connectionGeneration: UInt64?
        var lastEventAt = ContinuousClock.now
        var terminal: RealtimeConnectionEvent?
        var didRecordHistory = false
        /// The model wrote some text, in any round of the turn.
        var hasText = false
        /// The next utterance of an interaction still in progress starts a
        /// paragraph of its own.
        var separatesNextUtterance = false
        /// The server finished a round of tools and sends nothing more for the
        /// turn until it is asked to continue.
        var awaitsContinuation = false
        let tools = TurnTools()

        /// The turn as the history records it, in the shape of
        /// `AgentCorePromptTurnRecorder`: the prompt, then for each round of
        /// tools an assistant message with its text and its calls and one
        /// message per result. The reasoning joins none of them.
        fileprivate var messages: [AgentRuntimeMessage]
        /// The deltas of the text that follows the last round. The pump adds
        /// them and can be ahead of sendPrompt: a call sendPrompt runs takes
        /// only the text sendPrompt already delivered.
        fileprivate var pendingText: [String] = []
        private var deliveredTextCount = 0
        /// Index in `messages` of the assistant message the next call joins;
        /// `nil` once its round ends or the model writes or reasons again.
        private var openRoundIndex: Int?
        /// Index in the session's history of the first of `messages`, once
        /// the turn was recorded there.
        fileprivate var historyIndex: Int?

        init(userMessage: AgentRuntimeMessage) {
            messages = [userMessage]
            (events, continuation) = AsyncStream.makeStream()
        }

        /// sendPrompt delivered the next delta of the text.
        fileprivate func didDeliverText() {
            deliveredTextCount += 1
            openRoundIndex = nil
        }

        /// sendPrompt delivered some reasoning.
        fileprivate func didDeliverThought() {
            openRoundIndex = nil
        }

        /// The calls of a round of tools are over: the next call starts a
        /// round of its own.
        fileprivate func didEndToolRound() {
            openRoundIndex = nil
        }

        /// Adds a call that starts, answered as one that did not run until
        /// its result replaces that answer: a text model used later refuses a
        /// history with an unanswered call. Returns the index of the answer.
        fileprivate func addToolCall(_ toolCall: DirectAgentToolCall) -> Int {
            let runtimeToolCall = AgentRuntimeToolCall(toolCall)
            if let openRoundIndex {
                let round = messages[openRoundIndex]
                messages[openRoundIndex] = round.replacing(toolCalls: round.toolCalls + [runtimeToolCall])
            } else {
                openRoundIndex = messages.count
                messages.append(AgentRuntimeMessage(
                    role: .assistant,
                    content: pendingText.prefix(deliveredTextCount).joined(),
                    toolCalls: [runtimeToolCall]
                ))
                pendingText.removeFirst(deliveredTextCount)
                deliveredTextCount = 0
            }
            let message = RemoteToolBatchDispatcher.cancelledBeforeDispatchMessage
            messages.append(AgentRuntimeMessage(
                result: DirectAgentToolResult(output: message, summary: message, status: .failed), of: toolCall
            ))
            return messages.count - 1
        }
    }

    // Both turn consumers apply the same dispatch budget and server cancellation.
    final class TurnTools {
        private static let maximumCalls = 64
        private var count = 0
        private var cancelledCallIDs: Set<String> = []
        var pendingCalls: [String: RealtimeToolCall] = [:]
        var inFlightCallID: String?

        func enqueue(_ calls: [RealtimeToolCall]) {
            for call in calls where isNotCancelled(call) { pendingCalls[call.id] = call }
        }

        func cancel(_ ids: [String]) {
            for id in ids where id != inFlightCallID {
                cancelledCallIDs.insert(id)
                pendingCalls[id] = nil
            }
        }

        func isNotCancelled(_ call: RealtimeToolCall) -> Bool {
            !cancelledCallIDs.contains(call.id)
        }

        func claimBudget(for call: RealtimeToolCall) -> Bool {
            guard count < Self.maximumCalls else {
                pendingCalls[call.id] = nil
                return false
            }
            count += 1
            return true
        }
    }

    private static let invalidArgumentsMessage = "Tool arguments must be a JSON object."
    static let toolLimitMessage = "Tool call limit reached for this turn."

    /// Submits one text turn. Concurrent text prompts for the same session fail
    /// rather than queueing behind the turn that already reserved the session.
    public func sendPrompt(
        sessionID: String,
        prompt: String,
        attachments: [AgentRuntimeAttachment],
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        guard attachments.isEmpty else { throw RealtimeGenerationClientError.attachmentsUnsupported }
        if sessions[sessionID] == nil {
            guard !MemoryConsolidationContext.isIsolated else { throw CancellationError() }
            createSession(id: sessionID, cwd: configuration.workingDirectory.path)
        }
        guard let lease = sessionLease(for: sessionID) else { throw RealtimeGenerationClientError.missingSession }
        guard textTurns[sessionID] == nil else { throw RealtimeGenerationClientError.turnAlreadyInProgress }

        let addition = AgentRuntimeMessage.turnAddition(
            memoryBlock: MemoryTurnContext.currentTurnMemoryBlock,
            instruction: AgentTurnInstructionContext.currentTurnInstruction
        )
        let userMessage = AgentRuntimeMessage(role: .user, content: prompt, turnAddition: addition)
        let turn = TextTurn(userMessage: userMessage)
        let turnID = turn.id
        textTurns[sessionID] = turn
        defer {
            recordTextTurn(turn, lease: lease, finished: false)
            if textTurns[sessionID] === turn { textTurns[sessionID] = nil }
            turn.continuation.finish()
        }

        let text = addition.map { prompt + "\n\n" + $0 } ?? prompt
        return try await withTaskCancellationHandler {
            do {
                _ = try await preloadModel(onEvent: onEvent)
                let live = try await startTextTurn(turn, lease: lease)
                let watchdog = startTurnWatchdog(turnID: turnID, lease: lease)
                defer { watchdog.cancel() }
                // The model sees the screen as it is when the prompt arrives.
                try await updateScreenFrameBeforePrompt(sessionID: lease.id, live: live)
                for message in dialect.textInput(text) {
                    try Task.checkCancellation()
                    try await live.connection.send(encoded: RealtimeWireJSON.encode(message))
                }
                return try await consumeTextTurn(turn, lease: lease, live: live, onEvent: onEvent)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    await cancelTextTurn(turnID: turnID, lease: lease)
                    throw CancellationError()
                }
                if let failure = textTurnFailure(turn) { throw failure }
                if let live = liveConnections[lease.id], turn.connectionGeneration == live.generation,
                   turn.terminal == nil {
                    // A send may notice a peer drop before the pump delivers
                    // .closed. Let the pump retain its cause and restart policy.
                    if (error as? RealtimeFailure)?.cause == .disconnected {
                        for await _ in turn.events {}
                        if let failure = textTurnFailure(turn) { throw failure }
                    } else {
                        retireConnection(live, lease: lease, reopen: false)
                    }
                }
                if let local = error as? RealtimeGenerationClientError { throw local }
                throw attributedFailure(error)
            }
        } onCancel: { [weak self] in
            Task { await self?.cancelTextTurn(turnID: turnID, lease: lease) }
        }
    }

    private func startTextTurn(_ turn: TextTurn, lease: SessionLease) async throws -> LiveConnection {
        var live = try await ensureConnection(for: lease)
        let deadline = ContinuousClock.now + timing.activeResponseTimeout
        while true {
            try Task.checkCancellation()
            guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
            if liveConnections[lease.id] !== live || live.retiring {
                live = try await ensureConnection(for: lease)
                continue
            }
            if live.drainDeadline == nil, !live.responseActive {
                resetVoiceTurn(sessionID: lease.id)
                turn.connectionGeneration = live.generation
                turn.lastEventAt = .now
                return live
            }
            if live.drainDeadline == nil, ContinuousClock.now >= deadline {
                // The response still running belongs to the voice: its
                // transcript and its end would land in this turn, and the
                // provider may refuse a second response.
                if hasOpenVoiceLink(sessionID: lease.id) {
                    // The prompt was never submitted: it is sent again later.
                    turn.didRecordHistory = true
                    throw RealtimeGenerationClientError.voiceResponseInProgress
                }
                // Nobody hears that response any more, e.g. a voice link that
                // closed during a tool round: start over on a fresh socket.
                resumptionHandles[lease.id] = nil
                retireConnection(live, lease: lease, reopen: false)
                live = try await ensureConnection(for: lease)
                continue
            }
            if live.drainDeadline != nil, ContinuousClock.now >= deadline {
                // A cancelled server turn must never leak into a new text
                // turn, even if it never acknowledges cancellation.
                resumptionHandles[lease.id] = nil
                retireConnection(live, lease: lease, reopen: false)
                live = try await ensureConnection(for: lease)
                continue
            }
            try await Task.sleep(for: Self.statePollInterval)
        }
    }

    private func consumeTextTurn(
        _ turn: TextTurn,
        lease: SessionLease,
        live: LiveConnection,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        var text = ""
        for await event in turn.events {
            try Task.checkCancellation()
            guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
            switch event {
            case let .event(.outputTranscription(delta)):
                text += delta
                turn.didDeliverText()
                await onEvent(.content(delta))
            case let .event(.thought(delta)):
                // Reasoning is shown as thinking: it joins neither the answer
                // nor the history.
                turn.didDeliverThought()
                await onEvent(.thought(delta))
            case let .event(.toolCalls(calls)):
                // A dialect that never signals the end of a round sends each
                // round as one event.
                if !dialect.continuesAfterToolResults { turn.didEndToolRound() }
                for call in calls {
                    try Task.checkCancellation()
                    if let failure = textTurnFailure(turn) { throw failure }
                    // The pump can mark calls cancelled while another call is
                    // executing, before this consumer reaches the cancel event.
                    guard turn.tools.isNotCancelled(call) else { continue }
                    guard currentSession(for: lease) != nil else {
                        throw RealtimeGenerationClientError.missingSession
                    }
                    if turn.terminal != nil { break }
                    if !turn.tools.claimBudget(for: call) {
                        try await sendToolResult(call, output: Self.toolLimitMessage, to: live.connection)
                        continue
                    }
                    try await executeTextTool(call, turn: turn, lease: lease, live: live, onEvent: onEvent)
                }
            case .event(.toolRoundComplete):
                // FIFO delivery means all preceding calls have either queued
                // their results or been cancelled by the server.
                turn.didEndToolRound()
                if turn.terminal == nil {
                    turn.awaitsContinuation = false
                    try await continueAfterToolRound(sessionID: lease.id, live: live)
                }
            case .event(.turnComplete), .event(.interrupted):
                return DirectAgentResponse(
                    text: text,
                    stopReason: event == .event(.interrupted) ? "interrupted" : "stop",
                    modelID: modelID
                )
            case .closed, .event(.failure):
                throw textTurnFailure(turn) ?? attributedFailure(RealtimeFailure(.disconnected))
            default:
                break
            }
        }
        try Task.checkCancellation()
        guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
        throw textTurnFailure(turn) ?? attributedFailure(RealtimeFailure(.disconnected))
    }

    private func executeTextTool(
        _ call: RealtimeToolCall,
        turn: TextTurn,
        lease: SessionLease,
        live: LiveConnection,
        onEvent: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws {
        let local = live.catalog.localToolCall(from: call.directToolCall)
        turn.tools.inFlightCallID = call.id
        defer { turn.tools.inFlightCallID = nil }
        let resultIndex = turn.addToolCall(local)
        await onEvent(.toolCallStarted(local))
        try Task.checkCancellation()
        guard let session = currentSession(for: lease) else { throw RealtimeGenerationClientError.missingSession }
        if let failure = textTurnFailure(turn) { throw failure }
        guard turn.terminal == nil else { return }

        let result = await executeRealtimeTool(call, local: local, session: session)
        recordToolResult(AgentRuntimeMessage(result: result, of: local), at: resultIndex, turn: turn, lease: lease)
        await onEvent(.toolCallCompleted(local, result))
        try Task.checkCancellation()
        guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
        if let failure = textTurnFailure(turn) { throw failure }
        guard turn.terminal == nil else { return }
        turn.tools.pendingCalls[call.id] = nil
        try await sendExecutedToolResult(call, local: local, result: result, sessionID: lease.id, live: live)
    }

    func executeRealtimeTool(
        _ call: RealtimeToolCall, local: DirectAgentToolCall, session: Session
    ) async -> DirectAgentToolResult {
        guard call.argumentsAreValid else {
            return DirectAgentToolResult(
                output: Self.invalidArgumentsMessage, summary: Self.invalidArgumentsMessage, status: .failed
            )
        }
        return await toolExecutor.execute(
            sessionID: session.id, toolCall: local, workingDirectory: session.cwd, allowedToolNames: session.allowedToolNames
        )
    }

    func continueAfterToolRound(sessionID: String, live: LiveConnection) async throws {
        if dialect.continuesAfterToolResults, let continuation = dialect.continuation() {
            // A stop can complete between timer ticks. Queue the deletion on
            // this same connection before asking the model for another answer.
            try await removeEndedScreenImageBeforeResponse(sessionID: sessionID, live: live)
            guard liveConnections[sessionID] === live, !live.retiring else { return }
            try await live.connection.send(continuation)
        }
    }

    func routeTextEvent(_ event: RealtimeServerEvent, turn: TextTurn, lease: SessionLease, live: LiveConnection) {
        turn.lastEventAt = .now
        switch event {
        case var .outputTranscription(delta):
            // The consumer receives the separated delta, so the answer and the
            // history hold the same text.
            if turn.separatesNextUtterance, !delta.isEmpty {
                turn.separatesNextUtterance = false
                delta = "\n\n" + delta
            }
            if !delta.isEmpty { turn.hasText = true }
            turn.pendingText.append(delta)
            turn.continuation.yield(.event(.outputTranscription(delta)))
        case .thought:
            turn.continuation.yield(.event(event))
        case let .toolCalls(calls):
            turn.tools.enqueue(calls)
            turn.continuation.yield(.event(event))
        case let .toolCallCancellation(ids):
            turn.tools.cancel(ids)
        case .toolRoundComplete:
            turn.awaitsContinuation = true
            turn.continuation.yield(.event(event))
        case .utteranceComplete:
            // The interaction goes on: the turn ends only with turnComplete
            // or an interruption, and the next utterance is a new paragraph.
            turn.separatesNextUtterance = turn.hasText
        case .turnComplete, .interrupted:
            endTextTurn(turn, lease: lease, terminal: .event(event))
        case .failure:
            endTextTurn(turn, lease: lease, terminal: .event(event))
        default:
            break
        }
    }

    func endTextTurn(_ turn: TextTurn, lease: SessionLease, terminal: RealtimeConnectionEvent) {
        guard turn.terminal == nil else { return }
        turn.terminal = terminal
        // Recovery can start before sendPrompt has delivered all its events.
        // Seal the history first so a fresh connection gets the partial turn.
        recordTextTurn(turn, lease: lease, finished: terminal == .event(.turnComplete) || terminal == .event(.interrupted))
        turn.continuation.yield(terminal)
        turn.continuation.finish()
    }

    private func recordTextTurn(_ turn: TextTurn, lease: SessionLease, finished: Bool) {
        guard !turn.didRecordHistory else { return }
        turn.didRecordHistory = true
        let text = turn.pendingText.joined()
        // A finished turn without tools records its answer even when empty.
        if !text.isEmpty || (finished && turn.messages.count == 1) {
            turn.messages.append(AgentRuntimeMessage(role: .assistant, content: text))
        }
        _ = mutateSession(for: lease) { session in
            turn.historyIndex = session.history.count
            session.history += turn.messages
        }
    }

    /// Records the result of a tool, also in the history when the turn was
    /// recorded while the tool was running.
    private func recordToolResult(
        _ message: AgentRuntimeMessage, at index: Int, turn: TextTurn, lease: SessionLease
    ) {
        turn.messages[index] = message
        guard let historyIndex = turn.historyIndex else { return }
        // The history of a session only grows, so the index still holds.
        _ = mutateSession(for: lease) { $0.history[historyIndex + index] = message }
    }

    private func textTurnFailure(_ turn: TextTurn) -> RealtimeFailure? {
        switch turn.terminal {
        case let .closed(reason): attributedFailure(reason ?? RealtimeFailure(.disconnected))
        case let .event(.failure(failure)): attributedFailure(failure)
        default: nil
        }
    }

    private func startTurnWatchdog(turnID: UUID, lease: SessionLease) -> Task<Void, Never> {
        Task(name: "Live text turn inactivity") { [weak self] in
            while let deadline = await self?.turnIdleDeadline(turnID: turnID, lease: lease) {
                guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
                if await self?.expireTextTurn(turnID: turnID, lease: lease) != false { return }
            }
        }
    }

    private func turnIdleDeadline(turnID: UUID, lease: SessionLease) -> ContinuousClock.Instant? {
        guard let turn = textTurns[lease.id], turn.id == turnID, turn.terminal == nil else { return nil }
        return turn.lastEventAt + timing.turnIdleTimeout
    }

    private func expireTextTurn(turnID: UUID, lease: SessionLease) -> Bool {
        guard let deadline = turnIdleDeadline(turnID: turnID, lease: lease),
              let turn = textTurns[lease.id], let live = liveConnections[lease.id],
              turn.connectionGeneration == live.generation else { return true }
        guard ContinuousClock.now >= deadline else { return false }
        endTextTurn(turn, lease: lease, terminal: .closed(RealtimeFailure(.timeout)))
        retireConnection(live, lease: lease, reopen: false)
        return true
    }

    private func cancelTextTurn(turnID: UUID, lease: SessionLease) async {
        guard let turn = textTurns[lease.id], turn.id == turnID, turn.terminal == nil,
              let live = liveConnections[lease.id], turn.connectionGeneration == live.generation,
              !live.retiring else { return }
        endTextTurn(turn, lease: lease, terminal: .closed(nil))
        // A round that waits for its results is never continued now: the server
        // has nothing left to finish, and the voice or the next prompt need not
        // wait for it.
        let drains = !turn.awaitsContinuation
        if drains {
            let generation = live.generation
            let timeout = timing.turnIdleTimeout
            live.drainDeadline = Task(name: "Cancelled live turn deadline") { [weak self] in
                guard (try? await Task.sleep(for: timeout)) != nil else { return }
                await self?.expireCancelledTurn(lease: lease, generation: generation)
            }
            await cancelResponseIfActive(live)
        }
        for id in turn.tools.pendingCalls.keys.sorted() {
            guard liveConnections[lease.id] === live, !drains || live.drainDeadline != nil, !live.retiring,
                  let call = turn.tools.pendingCalls.removeValue(forKey: id) else { continue }
            try? await sendToolResult(call, output: RemoteToolBatchDispatcher.cancelledBeforeDispatchMessage, to: live.connection)
        }
    }

    func handleCancelledTurnEvent(_ event: RealtimeServerEvent, live: LiveConnection) async {
        switch event {
        case .turnComplete, .interrupted, .toolRoundComplete:
            // A round of tools that ended before the cancellation reached the
            // server is not continued: the turn is over there too.
            live.drainDeadline?.cancel()
            live.drainDeadline = nil
        case .responseStarted:
            await cancelResponseIfActive(live)
        case let .toolCalls(calls):
            for call in calls {
                try? await sendToolResult(call, output: RemoteToolBatchDispatcher.cancelledBeforeDispatchMessage, to: live.connection)
            }
        default:
            // No transcript, tools, continuation, or provider error escapes a
            // cancelled turn while we wait for the server to finish it. An
            // utterance of an interaction still in progress does not finish it.
            break
        }
    }

    private func cancelResponseIfActive(_ live: LiveConnection) async {
        if live.responseActive, let message = dialect.cancelResponse() {
            try? await live.connection.send(message)
        }
    }

    private func expireCancelledTurn(lease: SessionLease, generation: UInt64) {
        guard let live = liveConnections[lease.id], live.generation == generation, live.drainDeadline != nil else { return }
        resumptionHandles[lease.id] = nil
        retireConnection(live, lease: lease, reopen: false)
    }
}
