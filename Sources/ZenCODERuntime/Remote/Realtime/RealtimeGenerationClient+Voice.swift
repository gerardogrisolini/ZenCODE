//
//  RealtimeGenerationClient+Voice.swift
//  ZenCODE
//
//  Voice attachment, audio input, and turns not claimed by a text prompt.
//

import Foundation
import Synchronization

extension RealtimeGenerationClient {
    // These slots are actor-isolated. The input mailbox alone is shared with
    // the audio producer, which need not hop onto the client actor.
    final class VoiceAttachment {
        let token = UUID()
        let link: RealtimeVoiceLink
        fileprivate let input: VoiceInput
        fileprivate var readyGeneration: UInt64?
        fileprivate var turn = VoiceTurn()
        // Presentation carries input arriving after the first response event
        // into the next server turn. History still records input as received
        // within each server turn.
        fileprivate var pendingInput = ""

        fileprivate init(link: RealtimeVoiceLink, input: VoiceInput) {
            self.link = link
            self.input = input
        }

        fileprivate func presentPendingInputAtResponseStart() {
            guard !turn.didReachResponse else { return }
            turn.didReachResponse = true
            let input = pendingInput.trimmingCharacters(in: .whitespacesAndNewlines)
            pendingInput = ""
            if !input.isEmpty { link.yieldConversation(.userTranscript(input)) }
        }

        fileprivate func resetTurn() {
            turn = VoiceTurn()
            pendingInput = ""
        }
    }

    fileprivate final class VoiceTurn {
        let id = UUID()
        let tools = TurnTools()
        var input = ""
        var output = ""
        var didReachResponse = false
    }

    final class VoiceToolQueue {
        fileprivate enum Work: Sendable {
            case calls([RealtimeToolCall])
            case roundComplete
        }

        fileprivate struct Job: Sendable {
            let attachment: UUID
            let connectionGeneration: UInt64
            let turnID: UUID
            let work: Work
        }

        fileprivate let continuation: AsyncStream<Job>.Continuation
        fileprivate let task: Task<Void, Never>

        fileprivate init(continuation: AsyncStream<Job>.Continuation, task: Task<Void, Never>) {
            self.continuation = continuation
            self.task = task
        }

        func stop() {
            continuation.finish()
            task.cancel()
        }
    }

    /// Adds voice input and events to an existing live session.
    public func attachVoice(sessionID: String, authorizationTurnID: UUID) throws -> RealtimeVoiceLink {
        guard let lease = sessionLease(for: sessionID) else { throw RealtimeGenerationClientError.missingSession }
        finishVoiceLink(sessionID: sessionID, reason: .detached)

        let input = VoiceInput()
        let link = RealtimeVoiceLink(
            id: authorizationTurnID,
            providerDisplayName: providerDisplayName,
            modelDisplayName: modelID,
            sendAudio: { input.enqueue(.audio($0)) },
            endAudioStream: { input.enqueue(.end) }
        )
        let attachment = VoiceAttachment(link: link, input: input)
        let token = attachment.token
        voiceLinks[sessionID] = attachment
        if voiceToolQueues[sessionID] == nil { startVoiceToolQueue(lease: lease) }

        let audioTask = Task(name: "Live voice audio input") { [weak self] in
            for await message in input.messages {
                input.didTake(message)
                await self?.sendVoiceInput(message, lease: lease, token: token)
            }
        }
        link.onClose { [weak self] _ in
            input.finish()
            audioTask.cancel()
            Task { await self?.detachVoiceLink(sessionID: sessionID, token: token) }
        }
        alignVoiceConnection(lease: lease)
        return link
    }

    func hasOpenVoiceLink(sessionID: String) -> Bool {
        voiceLinks[sessionID]?.link.isOpen == true
    }

    func finishVoiceLink(sessionID: String, reason: RealtimeVoiceCloseReason) {
        voiceLinks.removeValue(forKey: sessionID)?.link.finish(reason)
    }

    private func detachVoiceLink(sessionID: String, token: UUID) {
        guard voiceLinks[sessionID]?.token == token else { return }
        voiceLinks[sessionID] = nil
    }

    func alignVoiceConnection(lease: SessionLease) {
        Task(name: "Align live voice connection") { [weak self] in
            await self?.alignVoiceConnectionNow(lease: lease)
        }
    }

    private func alignVoiceConnectionNow(lease: SessionLease) async {
        guard currentSession(for: lease) != nil, hasOpenVoiceLink(sessionID: lease.id) else { return }
        // ensureConnection reports failures and readiness for text and voice.
        _ = try? await ensureConnection(for: lease)
    }

    func voiceConnectionBecameReady(_ live: LiveConnection, sessionID: String) {
        guard let attachment = voiceLinks[sessionID], attachment.link.isOpen,
              attachment.readyGeneration != live.generation else { return }
        attachment.readyGeneration = live.generation
        attachment.input.setReadyGeneration(live.generation)
        attachment.link.yield(.ready)
    }

    func resetVoiceConnection(sessionID: String) {
        guard let attachment = voiceLinks[sessionID] else { return }
        attachment.readyGeneration = nil
        attachment.input.setReadyGeneration(nil)
        attachment.resetTurn()
    }

    func failVoiceConnection(_ error: any Error, lease: SessionLease) {
        guard currentSession(for: lease) != nil else { return }
        finishVoiceLink(sessionID: lease.id, reason: .failed(attributedFailure(error).localizedDescription))
    }

    private func sendVoiceInput(_ message: VoiceInput.Message, lease: SessionLease, token: UUID) async {
        guard let attachment = voiceLinks[lease.id], attachment.token == token, attachment.link.isOpen,
              let live = liveConnections[lease.id], !live.retiring, live.generation == message.generation else { return }
        switch message.payload {
        case let .audio(data):
            await live.connection.sendAudio(data)
        case .end:
            if let end = dialect.audioStreamEnd() {
                // The pump handles socket failures, including queue overflow.
                try? await live.connection.send(end)
            }
        }
    }

    /// Audio playback boundaries are shared by text and voice turns.
    func forwardVoicePlayback(_ event: RealtimeServerEvent, sessionID: String) {
        guard let link = voiceLinks[sessionID]?.link else { return }
        switch event {
        case let .audio(data): link.yield(.audio(data))
        case .interrupted: link.yield(.interrupted)
        case .turnComplete: link.yield(.turnComplete)
        default: break
        }
    }

    func resetVoiceTurn(sessionID: String) {
        voiceLinks[sessionID]?.resetTurn()
    }

    func routeVoiceEvent(_ event: RealtimeServerEvent, lease: SessionLease, live: LiveConnection) -> Bool {
        guard let attachment = voiceLinks[lease.id], attachment.link.isOpen else { return false }
        let turn = attachment.turn
        switch event {
        case let .inputTranscription(delta):
            turn.input += delta
            attachment.pendingInput += delta
        case let .outputTranscription(delta):
            attachment.presentPendingInputAtResponseStart()
            turn.output += delta
            if !delta.isEmpty { attachment.link.yieldConversation(.assistantTranscript(delta)) }
        case .audio:
            attachment.presentPendingInputAtResponseStart()
        case .userSpeechStarted: attachment.link.yield(.userSpoke)
        case .turnComplete, .interrupted:
            attachment.presentPendingInputAtResponseStart()
            let input = turn.input.trimmingCharacters(in: .whitespacesAndNewlines)
            let output = turn.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let toolsPending = !turn.tools.pendingCalls.isEmpty
            // A server turn can end while its tool calls still run: Gemini Live
            // completes the turn right after a toolCall, and a barge-in
            // interrupts it. The calls stay answerable until they finish or the
            // server cancels them, so only the transcript starts over.
            if !toolsPending {
                attachment.turn = VoiceTurn()
            } else {
                turn.input = ""
                turn.output = ""
                turn.didReachResponse = false
            }
            if !input.isEmpty || !output.isEmpty {
                _ = mutateSession(for: lease) { session in
                    if !input.isEmpty { session.history.append(AgentRuntimeMessage(role: .user, content: input)) }
                    if !output.isEmpty { session.history.append(AgentRuntimeMessage(role: .assistant, content: output)) }
                }
            }
            attachment.link.yieldConversation(.responseEnded(toolsPending: toolsPending))
        case let .toolCalls(calls):
            attachment.presentPendingInputAtResponseStart()
            turn.tools.enqueue(calls)
            queueVoiceTools(.calls(calls), attachment: attachment, live: live, sessionID: lease.id)
        case let .toolCallCancellation(ids):
            turn.tools.cancel(ids)
        case .toolRoundComplete:
            queueVoiceTools(.roundComplete, attachment: attachment, live: live, sessionID: lease.id)
        default: break
        }
        return true
    }

    private func queueVoiceTools(
        _ work: VoiceToolQueue.Work, attachment: VoiceAttachment, live: LiveConnection, sessionID: String
    ) {
        voiceToolQueues[sessionID]?.continuation.yield(VoiceToolQueue.Job(
            attachment: attachment.token, connectionGeneration: live.generation, turnID: attachment.turn.id, work: work
        ))
    }

    private func startVoiceToolQueue(lease: SessionLease) {
        let (jobs, continuation) = AsyncStream<VoiceToolQueue.Job>.makeStream()
        // One consumer per session, including across link and socket replacements.
        let task = Task(name: "Live voice tools") { [weak self] in
            for await job in jobs { await self?.handleVoiceToolJob(job, lease: lease) }
        }
        voiceToolQueues[lease.id] = VoiceToolQueue(continuation: continuation, task: task)
    }

    private func handleVoiceToolJob(_ job: VoiceToolQueue.Job, lease: SessionLease) async {
        guard let attachment = voiceLinks[lease.id], attachment.token == job.attachment,
              let live = liveConnections[lease.id], live.generation == job.connectionGeneration else { return }
        let turn = attachment.turn
        guard turn.id == job.turnID, canSendVoiceTool(attachment, turn: turn, live: live, lease: lease) else { return }
        do {
            switch job.work {
            case let .calls(calls):
                for call in calls {
                    guard canSendVoiceTool(attachment, turn: turn, live: live, lease: lease),
                          let session = currentSession(for: lease) else { return }
                    guard turn.tools.isNotCancelled(call) else { continue }
                    if !turn.tools.claimBudget(for: call) {
                        try await sendToolResult(call, output: Self.toolLimitMessage, to: live.connection)
                        continue
                    }
                    try await executeVoiceTool(call, session: session, attachment: attachment, turn: turn, live: live, lease: lease)
                }
            case .roundComplete:
                try await continueAfterToolRound(on: live.connection)
            }
        } catch {
            // A failed control send closes the connection; the pump owns recovery.
        }
    }

    private func canSendVoiceTool(
        _ attachment: VoiceAttachment, turn: VoiceTurn, live: LiveConnection, lease: SessionLease
    ) -> Bool {
        !Task.isCancelled && attachment.link.isOpen && voiceLinks[lease.id] === attachment && attachment.turn === turn
            && liveConnections[lease.id] === live && !live.retiring
    }

    private func executeVoiceTool(
        _ call: RealtimeToolCall, session: Session, attachment: VoiceAttachment, turn: VoiceTurn,
        live: LiveConnection, lease: SessionLease
    ) async throws {
        let local = live.catalog.localToolCall(from: call.directToolCall)
        turn.tools.inFlightCallID = call.id
        defer { turn.tools.inFlightCallID = nil }
        attachment.link.yieldConversation(.toolStarted(local))
        let result = await AgentToolAuthorizationContext.$turnID.withValue(attachment.link.id) {
            await executeRealtimeTool(call, local: local, session: session)
        }
        attachment.link.yieldConversation(.toolCompleted(local, result))
        guard canSendVoiceTool(attachment, turn: turn, live: live, lease: lease) else { return }
        turn.tools.pendingCalls[call.id] = nil
        try await sendToolResult(call, output: result.modelOutput, to: live.connection)
    }
}

/// Bounded microphone backlog. End markers share the FIFO but do not use its
/// audio budget, and no input is accepted without a ready socket generation.
fileprivate final class VoiceInput: Sendable {
    enum Payload: Sendable {
        case audio(Data)
        case end
    }

    struct Message: Sendable {
        let generation: UInt64
        let payload: Payload
    }

    let messages: AsyncStream<Message>
    private let continuation: AsyncStream<Message>.Continuation
    private let state = Mutex((generation: UInt64?.none, pendingAudio: 0))

    init() {
        (messages, continuation) = AsyncStream.makeStream()
    }

    func setReadyGeneration(_ generation: UInt64?) {
        state.withLock { $0.generation = generation }
    }

    func enqueue(_ payload: Payload) {
        state.withLock { state in
            guard let generation = state.generation else { return }
            if case .audio = payload {
                guard state.pendingAudio < 64 else { return }
                state.pendingAudio += 1
            }
            continuation.yield(Message(generation: generation, payload: payload))
        }
    }

    func didTake(_ message: Message) {
        if case .audio = message.payload { state.withLock { $0.pendingAudio -= 1 } }
    }

    func finish() {
        setReadyGeneration(nil)
        continuation.finish()
    }
}
