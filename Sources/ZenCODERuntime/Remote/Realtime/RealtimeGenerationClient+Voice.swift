//
//  RealtimeGenerationClient+Voice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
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
        /// Awaited before each voice tool runs, as text turns await it on
        /// `toolCallStarted`.
        let onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)?
        fileprivate let input: VoiceInput
        fileprivate var readyGeneration: UInt64?
        fileprivate var turn = VoiceTurn()
        // Presentation carries input arriving after the first response event
        // into the next server turn. History still records input as received
        // within each server turn.
        fileprivate var pendingInput = ""
        /// The bytes of audio delivered on the link: the positions of a
        /// ``RealtimeVoicePlaybackCut``.
        fileprivate var deliveredAudioBytes = 0
        /// The output item the latest audio belongs to.
        fileprivate var audioItem: DeliveredAudioItem?
        /// Audio was delivered and the link has not ended its turn yet.
        fileprivate var isPlaybackTurnOpen = false
        /// The microphone streams to the provider: audio was sent and its
        /// stream did not end since (a pause, or a device without echo
        /// cancellation while an answer plays, ends it).
        fileprivate(set) var isStreamingAudio = false

        var hasActiveTurn: Bool { turn.hasStarted || !turn.tools.pendingCalls.isEmpty }

        fileprivate init(
            link: RealtimeVoiceLink,
            input: VoiceInput,
            onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)?
        ) {
            self.link = link
            self.input = input
            self.onToolWillExecute = onToolWillExecute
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
        /// The interaction spoke some text, in any of its utterances.
        var hasSpokenText = false
        /// The next utterance of an interaction still in progress starts a
        /// paragraph of its own.
        var separatesNextUtterance = false

        var hasStarted: Bool {
            didReachResponse || !input.isEmpty || !output.isEmpty
        }
    }

    /// An output item whose audio reached the link, from its first byte.
    fileprivate struct DeliveredAudioItem {
        let item: RealtimeAudioItem
        let connectionGeneration: UInt64
        /// The position of its first byte among the delivered audio.
        let start: Int
        var isTruncated = false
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
    /// `onToolWillExecute` is awaited with the local call before each voice
    /// tool runs, like the hook of a text turn on `toolCallStarted`.
    public func attachVoice(
        sessionID: String,
        authorizationTurnID: UUID,
        onToolWillExecute: (@Sendable (DirectAgentToolCall) async -> Void)? = nil
    ) throws -> RealtimeVoiceLink {
        guard let lease = sessionLease(for: sessionID) else { throw RealtimeGenerationClientError.missingSession }
        finishVoiceLink(sessionID: sessionID, reason: .detached)

        let input = VoiceInput()
        let link = RealtimeVoiceLink(
            id: authorizationTurnID,
            providerDisplayName: providerDisplayName,
            modelDisplayName: modelID,
            sendAudio: { input.enqueue(.audio($0)) },
            endAudioStream: { input.enqueue(.end) },
            playbackCut: { input.enqueue(.playbackCut($0)) }
        )
        let attachment = VoiceAttachment(link: link, input: input, onToolWillExecute: onToolWillExecute)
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

    /// The connection is retiring. A turn it was playing never completes on
    /// it: the link ends it, so the audio already queued plays to its end and
    /// the voice turn keeps what was said.
    func resetVoiceConnection(sessionID: String) {
        guard let attachment = voiceLinks[sessionID] else { return }
        attachment.readyGeneration = nil
        attachment.input.setReadyGeneration(nil)
        attachment.audioItem = nil
        if attachment.isPlaybackTurnOpen {
            attachment.isPlaybackTurnOpen = false
            attachment.link.yield(.turnComplete)
        }
        if attachment.turn.hasStarted, let lease = sessionLease(for: sessionID) {
            endVoiceTurn(attachment, lease: lease)
        }
        // Its tool calls cannot be answered on another connection.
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
            attachment.isStreamingAudio = true
            await live.connection.sendAudio(data)
        case .end:
            attachment.isStreamingAudio = false
            if let end = dialect.audioStreamEnd() {
                // The pump handles socket failures, including queue overflow.
                try? await live.connection.send(end)
            }
        case let .playbackCut(cut):
            await cutVoicePlayback(cut, attachment: attachment, live: live, sessionID: lease.id)
        }
    }

    /// The playback was cut short. `Esc` cancels the voice response still
    /// being generated, and the answer is truncated where it stopped being
    /// heard, so that the model does not remember saying the rest.
    private func cutVoicePlayback(
        _ cut: RealtimeVoicePlaybackCut, attachment: VoiceAttachment, live: LiveConnection, sessionID: String
    ) async {
        var messages: [String] = []
        // A text turn, also a cancelled one, owns its response.
        let isTextResponse = live.drainDeadline != nil || textTurns[sessionID].map {
            $0.connectionGeneration == live.generation && $0.terminal == nil
        } == true
        if cut.cancelsResponse, live.responseActive, !isTextResponse,
           let cancel = dialect.cancelResponse(), let text = try? RealtimeWireJSON.encode(cancel) {
            messages.append(text)
        }
        if var delivered = attachment.audioItem, delivered.connectionGeneration == live.generation,
           !delivered.isTruncated {
            let itemBytes = attachment.deliveredAudioBytes - delivered.start
            let heardBytes = min(max(cut.heardAudioBytes - delivered.start, 0), itemBytes)
            let heardMilliseconds = heardBytes / 2 * 1_000 / max(1, match.entry.sampleRate)
            // Only whole samples count: a dangling byte was never audio.
            if heardBytes / 2 < itemBytes / 2,
               let truncation = dialect.truncation(delivered.item, audioEndMilliseconds: heardMilliseconds),
               let text = try? RealtimeWireJSON.encode(truncation) {
                delivered.isTruncated = true
                attachment.audioItem = delivered
                messages.append(text)
            }
        }
        // The cancellation goes first, so the item stops growing before it
        // is cut. The pump handles socket failures.
        for text in messages {
            try? await live.connection.send(encoded: text)
        }
    }

    /// Audio playback boundaries are shared by text and voice turns.
    func forwardVoicePlayback(_ event: RealtimeServerEvent, sessionID: String, live: LiveConnection) {
        guard let attachment = voiceLinks[sessionID] else { return }
        switch event {
        case let .audioItem(item):
            attachment.audioItem = DeliveredAudioItem(
                item: item, connectionGeneration: live.generation, start: attachment.deliveredAudioBytes
            )
        case let .audio(data):
            attachment.deliveredAudioBytes += data.count
            attachment.isPlaybackTurnOpen = true
            attachment.link.yield(.audio(data))
        case .interrupted:
            attachment.isPlaybackTurnOpen = false
            attachment.link.yield(.interrupted)
        case .turnComplete, .utteranceComplete:
            // The end of an utterance is a playback boundary too: the audio
            // queued plays to its end while the model goes on reasoning.
            attachment.isPlaybackTurnOpen = false
            attachment.link.yield(.turnComplete)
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
        case var .outputTranscription(delta):
            attachment.presentPendingInputAtResponseStart()
            turn.output += delta
            if !delta.isEmpty {
                turn.hasSpokenText = true
                // Only the conversation separates the utterances: the history
                // records each one apart.
                if turn.separatesNextUtterance {
                    turn.separatesNextUtterance = false
                    delta = "\n\n" + delta
                }
                attachment.link.yieldConversation(.assistantTranscript(delta))
            }
        case let .thought(delta):
            attachment.presentPendingInputAtResponseStart()
            if !delta.isEmpty { attachment.link.yieldConversation(.assistantThought(delta)) }
        case .audio:
            attachment.presentPendingInputAtResponseStart()
        case .userSpeechStarted: attachment.link.yield(.userSpoke)
        case .turnComplete, .interrupted:
            endVoiceTurn(attachment, lease: lease)
        case .utteranceComplete:
            endVoiceTurn(attachment, lease: lease, interactionContinues: true)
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

    /// Ends the server voice turn: its transcript joins the history and the
    /// conversation learns that the response ended. `interactionContinues`
    /// ends only an utterance of an interaction still in progress (the model
    /// reasons in the background or runs tools, and speaks again): the turn
    /// stays open as it does for pending tools.
    private func endVoiceTurn(_ attachment: VoiceAttachment, lease: SessionLease, interactionContinues: Bool = false) {
        attachment.presentPendingInputAtResponseStart()
        let turn = attachment.turn
        let input = turn.input.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = turn.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let staysOpen = interactionContinues || !turn.tools.pendingCalls.isEmpty
        // A server turn can end while its tool calls still run: Gemini Live
        // completes the turn right after a toolCall, and a barge-in
        // interrupts it. The calls stay answerable until they finish or the
        // server cancels them, so only the transcript starts over.
        if !staysOpen {
            attachment.turn = VoiceTurn()
        } else {
            turn.input = ""
            turn.output = ""
            turn.didReachResponse = false
            // Only an interaction still in progress carries its spoken text
            // over to the next utterance.
            if !interactionContinues { turn.hasSpokenText = false }
            turn.separatesNextUtterance = turn.hasSpokenText
        }
        if !input.isEmpty || !output.isEmpty {
            _ = mutateSession(for: lease) { session in
                if !input.isEmpty { session.history.append(AgentRuntimeMessage(role: .user, content: input)) }
                if !output.isEmpty { session.history.append(AgentRuntimeMessage(role: .assistant, content: output)) }
            }
        }
        attachment.link.yieldConversation(.responseEnded(toolsPending: staysOpen))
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
                try await continueAfterToolRound(sessionID: lease.id, live: live)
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
        var session = session
        if let onToolWillExecute = attachment.onToolWillExecute {
            // Before the tool runs, including its authorization, as in a text
            // turn. The start is presented first: the hook may wait for it.
            await onToolWillExecute(local)
            guard canSendVoiceTool(attachment, turn: turn, live: live, lease: lease),
                  let current = currentSession(for: lease) else {
                let message = RemoteToolBatchDispatcher.cancelledBeforeDispatchMessage
                attachment.link.yieldConversation(.toolCompleted(
                    local, DirectAgentToolResult(output: message, summary: message, status: .failed)
                ))
                return
            }
            session = current
        }
        let result = await AgentToolAuthorizationContext.$turnID.withValue(attachment.link.id) {
            await executeRealtimeTool(call, local: local, session: session)
        }
        attachment.link.yieldConversation(.toolCompleted(local, result))
        guard canSendVoiceTool(attachment, turn: turn, live: live, lease: lease) else { return }
        turn.tools.pendingCalls[call.id] = nil
        try await sendExecutedToolResult(call, local: local, result: result, sessionID: lease.id, live: live)
    }
}

/// Bounded microphone backlog. End markers and playback cuts share the FIFO
/// but do not use its audio budget, and no input is accepted without a ready
/// socket generation.
fileprivate final class VoiceInput: Sendable {
    enum Payload: Sendable {
        case audio(Data)
        case end
        case playbackCut(RealtimeVoicePlaybackCut)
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
