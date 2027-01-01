//
//  RealtimeGenerationClient+Connection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Live connection setup, resumption and event routing.
//

import Foundation
import ToolCore

extension RealtimeGenerationClient {
    struct ConnectionFingerprint: Equatable {
        let instructions: String
        let tools: [RealtimeToolDeclaration]
        /// The dialect's wire thinking level: a change opens a new session.
        let thinkingLevel: String?
        /// Gemini cannot delete a tool response or change its setup in place.
        /// Never reuse its context or resumption handle for another capture.
        var videoCaptureID: UUID?
    }

    struct Resumption {
        let handle: String
        let fingerprint: ConnectionFingerprint
    }

    // Actor-isolated. The slot is installed before opening so lifecycle calls
    // can close it even while the handshake is in flight.
    final class LiveConnection {
        let generation: UInt64
        let connection: RealtimeConnection
        var fingerprint: ConnectionFingerprint
        let catalog: RemoteToolWireCatalog
        var pump: Task<Void, Never>?
        var responseActive = false
        var goAway = false
        var retiring = false
        var drainDeadline: Task<Void, Never>?
        /// The generation, sequence and capture time of the screen frame last
        /// queued on this connection. Sequences restart with each capture.
        var lastScreenCaptureID: UUID?
        var lastScreenFrameSequence: UInt64?
        var lastScreenFrameCapturedAt: Date?
        /// When the last screen frame was queued, for the one-second spacing.
        var lastScreenFrameSentAt: ContinuousClock.Instant?
        /// The conversation item of the screen image this connection keeps in
        /// the context (OpenAI Realtime), removed by the next frame or when
        /// the share ends.
        var screenFrameItemID: String?
        /// The provider refused a screen image: no frame is sent any more.
        var screenFramesRejected = false
        /// A screen frame, or its removal, is being queued.
        var isSendingScreenFrame = false

        init(
            generation: UInt64,
            connection: RealtimeConnection,
            fingerprint: ConnectionFingerprint,
            catalog: RemoteToolWireCatalog
        ) {
            self.generation = generation
            self.connection = connection
            self.fingerprint = fingerprint
            self.catalog = catalog
        }
    }

    static let voiceStyleInstruction = """
    Speak in short sentences. Do not use Markdown or read out code or URLs. \
    Follow the requested response language.
    """

    /// Keeps a live model from ending its turn on an announcement: it tends to
    /// say what it is about to do and stop there without calling the tool, and
    /// nothing makes it go on until the next prompt.
    static let liveToolUseInstruction = """
    Tools in a live conversation: saying that you will do something does not do it, and when your turn ends \
    nothing more happens until you are spoken to again. When a request needs a tool and you have what it takes \
    to call it, call it in this same turn, before you speak or right after one short phrase, and go on until \
    the request is done. Never end your turn with only an announcement such as "I'll check now". If the action \
    needs the user's consent or a missing detail, ask for it instead of announcing the action.
    """

    /// Tells a live model that can delegate that its sub-agents need a text
    /// model.
    static let liveDelegationInstruction = """
    Delegation from a live model: sub-agents cannot run on a live model, so every agent you create needs a \
    profile with a text-model binding; a profile without bindings inherits this live model and is refused.
    """

    private static let historyBudget = 24_000
    private static let recoveryAttempts = 3
    static let statePollInterval: Duration = .milliseconds(20)

    /// Returns the ready slot after aligning its instructions and tool declarations.
    func ensureConnection(for lease: SessionLease) async throws -> LiveConnection {
        while connectionTransitions[lease.id] != nil {
            guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
            try await Task.sleep(for: Self.statePollInterval)
        }
        try Task.checkCancellation()
        guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
        let transition = beginConnectionTransition(sessionID: lease.id)
        defer { endConnectionTransition(sessionID: lease.id, transition: transition) }
        do {
            let setup = try await connectionSetup(for: lease)
            let replacing = liveConnections[lease.id] != nil
            if let live = liveConnections[lease.id] {
                if live.fingerprint == setup.fingerprint, !live.retiring {
                    voiceConnectionBecameReady(live, sessionID: lease.id)
                    return live
                }
                if live.fingerprint != setup.fingerprint { resumptionHandles[lease.id] = nil }
                if let turn = textTurns[lease.id], turn.connectionGeneration == live.generation {
                    endTextTurn(turn, lease: lease, terminal: .closed(RealtimeFailure(.disconnected)))
                }
                await closeConnection(live, sessionID: lease.id)
                guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
            }
            let recovering = replacing && hasOpenVoiceLink(sessionID: lease.id)
            return try await openConnection(for: lease, setup: setup, recovering: recovering)
        } catch {
            if !(error is CancellationError) { failVoiceConnection(error, lease: lease) }
            throw error
        }
    }

    private struct ConnectionSetup {
        let fingerprint: ConnectionFingerprint
        let catalog: RemoteToolWireCatalog
    }

    private func connectionSetup(for lease: SessionLease) async throws -> ConnectionSetup {
        while let session = currentSession(for: lease) {
            try Task.checkCancellation()
            let descriptors = await activeToolDescriptors(sessionID: lease.id)
            guard let current = currentSession(for: lease) else { break }
            // Discovery can suspend while the session's tool filter changes.
            guard current.allowedToolNames == session.allowedToolNames else { continue }
            let catalog = RemoteToolWireCatalog.cached(descriptors: descriptors)
            let instructions = Self.instructions(
                systemPrompt: current.systemPrompt,
                dynamicContext: current.dynamicContext,
                descriptors: descriptors
            )
            return ConnectionSetup(
                fingerprint: ConnectionFingerprint(
                    instructions: instructions,
                    tools: catalog.bindings.map { RealtimeToolDeclaration(binding: $0) },
                    thinkingLevel: dialect.thinkingLevel(for: current.thinkingSelection),
                    videoCaptureID: videoCapture(sessionID: lease.id)?.id
                ),
                catalog: catalog
            )
        }
        throw RealtimeGenerationClientError.missingSession
    }

    /// The connection instructions: the system prompt, the dynamic context, the
    /// live tool use instruction only when the session has active tools, the
    /// live delegation instruction only when they include `agent.create` (the
    /// canonical name, not the wire name), and the voice style.
    static func instructions(
        systemPrompt: String?,
        dynamicContext: String?,
        descriptors: [DirectToolDescriptor]
    ) -> String {
        let canDelegate = descriptors.contains { $0.name == "agent.create" }
        return [
            systemPrompt,
            dynamicContext,
            descriptors.isEmpty ? nil : Self.liveToolUseInstruction,
            canDelegate ? Self.liveDelegationInstruction : nil,
            Self.voiceStyleInstruction
        ]
        .compactMap { $0?.nilIfBlank }
        .joined(separator: "\n\n")
    }

    private static func historySummary(_ history: [AgentRuntimeMessage]) -> String? {
        let heading = "Conversation so far, oldest first:"
        var remaining = historyBudget - heading.count
        var lines: [String] = []
        for message in history.reversed() {
            let role: String
            switch message.role {
            case .user: role = "User"
            case .assistant: role = "Assistant"
            case .system, .tool: continue
            }
            guard let content = message.content.nilIfBlank else { continue }
            let line = "\(role): \(content)"
            let cost = line.count + 1
            guard cost <= remaining else { break }
            remaining -= cost
            lines.append(line)
        }
        return lines.isEmpty ? nil : ([heading] + lines.reversed()).joined(separator: "\n")
    }

    private func openConnection(
        for lease: SessionLease,
        setup: ConnectionSetup,
        recovering: Bool
    ) async throws -> LiveConnection {
        let attemptLimit = recovering ? Self.recoveryAttempts : 2
        for attempt in 1...attemptLimit {
            try Task.checkCancellation()
            guard let session = currentSession(for: lease) else { throw RealtimeGenerationClientError.missingSession }
            // Closing the previous socket or retrying setup can outlive a capture.
            var fingerprint = setup.fingerprint
            let videoCapture = videoCapture(sessionID: lease.id)
            fingerprint.videoCaptureID = videoCapture?.id
            var handle: String?
            if dialect.supportsResumption, resumptionHandles[lease.id]?.fingerprint == fingerprint {
                handle = resumptionHandles[lease.id]?.handle
            } else {
                resumptionHandles[lease.id] = nil
            }
            let summary = handle == nil ? Self.historySummary(session.history) : nil
            let guidance = videoCapture.map { RemoteGenerationClient.screenGuidance(from: $0.source) }
            let configuration = RealtimeSessionConfiguration(
                modelID: modelID,
                instructions: [fingerprint.instructions, guidance, summary].compactMap { $0 }.joined(separator: "\n\n"),
                tools: fingerprint.tools,
                voice: match.entry.voice,
                inputTranscriptionModel: match.entry.inputTranscriptionModel,
                sampleRate: match.entry.sampleRate,
                resumptionHandle: handle,
                thinkingLevel: fingerprint.thinkingLevel,
                silenceDurationMilliseconds: match.entry.silenceDurationMilliseconds
            )
            nextConnectionGeneration += 1
            let live = LiveConnection(
                generation: nextConnectionGeneration,
                connection: RealtimeConnection(dialect: dialect, socketFactory: socketFactory, readyTimeout: timing.readyTimeout),
                fingerprint: fingerprint,
                catalog: setup.catalog
            )
            liveConnections[lease.id] = live
            do {
                try await live.connection.open(configuration: configuration)
                try Task.checkCancellation()
                guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
                guard fingerprint.videoCaptureID == self.videoCapture(sessionID: lease.id)?.id else {
                    // The handshake raced stop, expiry or a new capture. No
                    // microphone input or prompt may enter the stale context.
                    await closeConnection(live, sessionID: lease.id)
                    continue
                }
                // The connection consumes `ready`; a successful open resets the
                // consecutive-failure budget by ending this retry loop.
                voiceConnectionBecameReady(live, sessionID: lease.id)
                startPump(for: live, lease: lease)
                startScreenFramesIfNeeded()
                return live
            } catch {
                await closeConnection(live, sessionID: lease.id)
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                guard currentSession(for: lease) != nil else { throw RealtimeGenerationClientError.missingSession }
                let failure = attributedFailure(error)
                let rejectedHandle = handle != nil && !failure.isRecoverableDrop && failure.cause != .offline
                if rejectedHandle { resumptionHandles[lease.id] = nil }
                guard attempt < attemptLimit, rejectedHandle || (recovering && failure.isRecoverableDrop) else {
                    throw failure
                }
            }
        }
        throw attributedFailure(RealtimeFailure(.disconnected))
    }

    private func beginConnectionTransition(sessionID: String) -> UInt64 {
        nextConnectionGeneration += 1
        connectionTransitions[sessionID] = nextConnectionGeneration
        return nextConnectionGeneration
    }

    private func endConnectionTransition(sessionID: String, transition: UInt64) {
        if connectionTransitions[sessionID] == transition { connectionTransitions[sessionID] = nil }
    }

    func removeConnection(sessionID: String) -> RealtimeConnection? {
        guard let live = liveConnections.removeValue(forKey: sessionID) else { return nil }
        live.pump?.cancel()
        live.drainDeadline?.cancel()
        return live.connection
    }

    private func closeConnection(_ live: LiveConnection, sessionID: String) async {
        markConnectionRetiring(live, sessionID: sessionID)
        await live.connection.close()
        if liveConnections[sessionID] === live {
            _ = removeConnection(sessionID: sessionID)
        }
    }

    private func markConnectionRetiring(_ live: LiveConnection, sessionID: String) {
        guard !live.retiring else { return }
        live.retiring = true
        if liveConnections[sessionID] === live { resetVoiceConnection(sessionID: sessionID) }
    }

    /// Reserves the transition synchronously before closing so no new prompt
    /// can claim the socket or race recovery with a second handshake.
    func retireConnection(
        _ live: LiveConnection, lease: SessionLease, reopen: Bool, voiceFailure: RealtimeFailure? = nil
    ) {
        guard liveConnections[lease.id] === live, !live.retiring else { return }
        markConnectionRetiring(live, sessionID: lease.id)
        if let voiceFailure { failVoiceConnection(voiceFailure, lease: lease) }
        // A foreground setup can be discovering tools on an existing live
        // connection. It will see the retiring slot and finish the transition.
        guard connectionTransitions[lease.id] == nil else { return }
        let transition = beginConnectionTransition(sessionID: lease.id)
        Task(name: "Retire live connection") {
            defer { self.endConnectionTransition(sessionID: lease.id, transition: transition) }
            await self.closeConnection(live, sessionID: lease.id)
            guard self.currentSession(for: lease) != nil,
                  reopen || self.hasOpenVoiceLink(sessionID: lease.id) else { return }
            do {
                let setup = try await self.connectionSetup(for: lease)
                _ = try await self.openConnection(for: lease, setup: setup, recovering: true)
            } catch {
                self.failVoiceConnection(error, lease: lease)
            }
        }
    }

    private func startPump(for live: LiveConnection, lease: SessionLease) {
        let events = live.connection.events
        let generation = live.generation
        live.pump = Task(name: "Live connection events") { [weak self] in
            for await event in events {
                await self?.handleConnectionEvent(event, lease: lease, generation: generation)
            }
        }
    }

    /// Recover eagerly while a voice link or text turn is using the socket.
    func shouldReopenEagerly(sessionID: String) -> Bool {
        if hasOpenVoiceLink(sessionID: sessionID) { return true }
        guard let live = liveConnections[sessionID], let turn = textTurns[sessionID] else { return false }
        return turn.connectionGeneration == live.generation && turn.terminal == nil && live.drainDeadline == nil
    }

    private func handleConnectionEvent(
        _ event: RealtimeConnectionEvent,
        lease: SessionLease,
        generation: UInt64
    ) async {
        guard let live = liveConnections[lease.id], live.generation == generation, !live.retiring else { return }
        if case .event(.screenFrameRejected) = event {
            // Neither a turn nor the voice sees it, and the session goes on.
            screenFramesWereRejected(on: live, sessionID: lease.id)
            return
        }
        let eager = shouldReopenEagerly(sessionID: lease.id)
        let turn = textTurns[lease.id].flatMap {
            $0.connectionGeneration == generation && $0.terminal == nil ? $0 : nil
        }
        switch event {
        case let .closed(reason):
            if let turn { endTextTurn(turn, lease: lease, terminal: event) }
            let failure = reason ?? RealtimeFailure(.disconnected)
            let hasVoice = hasOpenVoiceLink(sessionID: lease.id)
            retireConnection(
                live, lease: lease,
                reopen: eager && (hasVoice ? failure.isRecoverableDrop : live.goAway || reason?.isRecoverableDrop == true),
                voiceFailure: failure.isRecoverableDrop ? nil : failure
            )
            return
        case let .event(serverEvent):
            switch serverEvent {
            case .responseStarted: live.responseActive = true
            case .turnComplete, .interrupted: live.responseActive = false
            case .utteranceComplete:
                // The interaction goes on in the background: its response
                // stays active, so a written prompt waits for it and a goAway
                // retires the socket only once the interaction ends.
                break
            case .toolRoundComplete:
                // A voice response continues through its serial tool queue.
                live.responseActive = turn == nil && live.drainDeadline == nil && hasOpenVoiceLink(sessionID: lease.id)
            case let .resumptionHandle(handle):
                resumptionHandles[lease.id] = Resumption(handle: handle, fingerprint: live.fingerprint)
            case .goAway: live.goAway = true
            default: break
            }
            if live.drainDeadline != nil {
                await handleCancelledTurnEvent(serverEvent, live: live)
            } else if let turn {
                routeTextEvent(serverEvent, turn: turn, lease: lease, live: live)
            } else {
                await handleEventOutsideTextTurn(event, lease: lease, live: live)
            }
            // A voice response flushes its pending user transcript before the
            // first audio chunk is made available for playback.
            forwardVoicePlayback(serverEvent, sessionID: lease.id, live: live)
            if case let .failure(failure) = serverEvent, live.drainDeadline == nil {
                let hasVoice = hasOpenVoiceLink(sessionID: lease.id)
                if turn != nil || hasVoice {
                    retireConnection(
                        live, lease: lease, reopen: hasVoice && failure.isRecoverableDrop,
                        voiceFailure: failure.isRecoverableDrop ? nil : failure
                    )
                    return
                }
            }
        }

        if live.goAway, !live.responseActive, liveConnections[lease.id] === live, !live.retiring {
            if let turn, turn.terminal == nil {
                endTextTurn(turn, lease: lease, terminal: .closed(RealtimeFailure(.disconnected)))
            }
            retireConnection(live, lease: lease, reopen: eager)
        }
    }

    /// The one routing destination for events not claimed by a text turn.
    func handleEventOutsideTextTurn(
        _ event: RealtimeConnectionEvent,
        lease: SessionLease,
        live: LiveConnection
    ) async {
        guard case let .event(serverEvent) = event else { return }
        if routeVoiceEvent(serverEvent, lease: lease, live: live) { return }
        guard case let .toolCalls(calls) = serverEvent else { return }
        for call in calls {
            guard liveConnections[lease.id] === live, !live.retiring else { return }
            try? await sendToolResult(call, output: "No active turn.", to: live.connection)
        }
    }

    func sendToolResult(_ call: RealtimeToolCall, output: String, to connection: RealtimeConnection) async throws {
        try await connection.send(dialect.toolResult(callID: call.id, wireName: call.wireName, output: output))
    }
}
