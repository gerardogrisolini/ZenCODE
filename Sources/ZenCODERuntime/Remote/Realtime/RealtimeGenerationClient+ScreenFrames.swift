//
//  RealtimeGenerationClient+ScreenFrames.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The frames of the screen share on the live connections: the timer that
//  looks for a new frame, the conditions to send it, the removal of the last
//  screen image when the share ends, and the provider's refusal of images.
//

import Foundation

extension RealtimeGenerationClient {
    /// The screen share of the feature runtime this client's tools run on.
    var screenShare: SwiftFeatureScreenShare {
        toolExecutor.swiftFeatureRuntime.screenShare
    }

    /// The owner of a share opened by this client's tools for `sessionID`:
    /// the session ID is the one the tools run with.
    func screenFrameOwner(sessionID: String) -> SwiftFeatureScreenShare.Owner {
        SwiftFeatureScreenShare.Owner(executorID: toolExecutor.screenShareOwnerID, sessionID: sessionID)
    }

    /// Whether the provider takes frames at all.
    private var deliversScreenFrames: Bool {
        match.entry.screenFrameDelivery != .unsupported
    }

    // MARK: - Guidance

    /// Only a confirmed video stream owned by this session needs instructions
    /// on the connection itself. OpenAI keeps them in the removable image item.
    func videoCapture(sessionID: String) -> SwiftFeatureScreenShare.Capture? {
        guard match.entry.screenFrameDelivery == .videoStream else { return nil }
        return screenShare.streamingCapture(for: screenFrameOwner(sessionID: sessionID))?.capture
    }

    /// On an already open Gemini socket the result of `start` is the only
    /// opportunity to supply guidance without interrupting the turn or asking
    /// for a new one. Only the outgoing copy changes, not the recorded result.
    /// The share itself says whether `local` is the call that opened it: the
    /// executor recorded the tool there, from what the feature declares.
    ///
    /// The live chat messages that arrived during the call follow the result
    /// as a user message. A provider on which any text input asks for a new
    /// answer (Gemini Live) reads them at the end of the result instead.
    func sendExecutedToolResult(
        _ call: RealtimeToolCall, local: DirectAgentToolCall, result: DirectAgentToolResult,
        sessionID: String, live: LiveConnection
    ) async throws {
        let liveChatMessage = result.liveChatPrompt.flatMap(dialect.userMessage)
        let modelOutput = liveChatMessage == nil
            ? [result.modelOutput, result.liveChatPrompt].compactMap(\.self).joined(separator: "\n\n")
            : result.modelOutput
        guard let capture = screenShare.streamingCapture(for: screenFrameOwner(sessionID: sessionID))?.capture,
              capture.source.toolName == local.name, DirectToolExecutor.screenShareAction(of: local) == .start,
              result.status == .completed, DirectToolExecutor.screenShareIsStreaming(in: result.output) == true else {
            try await sendToolResult(call, output: modelOutput, to: live.connection)
            if let liveChatMessage { try await live.connection.send(liveChatMessage) }
            return
        }

        // Don't wait for the next timer tick if the first frame is ready.
        await updateScreenFrame(sessionID: sessionID, live: live)
        var output = modelOutput
        if videoCapture(sessionID: sessionID) == capture, live.fingerprint.videoCaptureID != capture.id {
            let guidance = RemoteGenerationClient.screenGuidance(from: capture.source)
            if var reply = try? RealtimeWireJSON.decodeObject(output) {
                reply["screen_guidance"] = guidance
                output = try RealtimeWireJSON.encode(reply)
            } else {
                output = guidance + "\n\n" + output
            }
            live.fingerprint.videoCaptureID = capture.id
            resumptionHandles[sessionID] = nil
        }
        try await sendToolResult(call, output: output, to: live.connection)
        if let liveChatMessage { try await live.connection.send(liveChatMessage) }
    }

    // MARK: - Timer

    /// Starts the timer at the first connection, when the provider takes
    /// frames. It runs until ``stopScreenFrames()``.
    func startScreenFramesIfNeeded() {
        guard deliversScreenFrames, screenFrameTimer == nil, !didShutDown else { return }
        let interval = timing.screenFrameInterval
        screenFrameTimer = Task(name: "Live screen frames") { [weak self] in
            while (try? await Task.sleep(for: interval)) != nil {
                guard let self else { return }
                await self.deliverScreenFrames()
            }
        }
    }

    /// Stops the timer. The share this client's tools own is not touched here:
    /// the executor releases it (stopping the capture) and forgets this client's
    /// delivery and marks when it shuts down (``DirectToolExecutor/shutdown()``).
    /// Forgetting it first would leave the executor no share to stop.
    func stopScreenFrames() {
        screenFrameTimer?.cancel()
        screenFrameTimer = nil
    }

    /// One tick of the timer: brings the screen image of every connection up
    /// to date.
    private func deliverScreenFrames() async {
        screenFrameTicks += 1
        for (sessionID, live) in liveConnections {
            // A Gemini setup or tool result cannot be retracted. On stop or
            // expiry, retire that context between turns, never mid-answer.
            // `ensureConnection` also checks the capture before each prompt.
            if live.pump != nil, let id = live.fingerprint.videoCaptureID, videoCapture(sessionID: sessionID)?.id != id,
               !live.responseActive, textTurns[sessionID] == nil, voiceLinks[sessionID]?.hasActiveTurn != true,
               let lease = sessionLease(for: sessionID) {
                retireConnection(live, lease: lease, reopen: false)
                continue
            }
            await updateScreenFrame(sessionID: sessionID, live: live)
        }
    }

    // MARK: - Frames

    /// Brings the screen image of `live` up to date, best effort.
    ///
    /// When the share of the session is over (closed, expired, or owned by
    /// someone else), the last screen image the connection keeps is removed.
    /// Otherwise the latest frame is queued when the provider still takes
    /// images, the frame is new for this connection, the connection is in use
    /// (see ``isUsingConnectionForScreenFrames(_:sessionID:)``), and a whole
    /// ``RealtimeClientTiming/screenFrameInterval`` passed since the previous
    /// frame. A frame the connection cannot queue now is dropped and the
    /// next call tries again with the latest one.
    func updateScreenFrame(sessionID: String, live: LiveConnection) async {
        guard deliversScreenFrames, liveConnections[sessionID] === live, !live.retiring,
              !live.isSendingScreenFrame else { return }
        let owner = screenFrameOwner(sessionID: sessionID)
        guard let (capture, frame) = screenShare.currentFrame(for: owner) else {
            try? await screenShareEnded(on: live, beforeResponse: false)
            return
        }
        guard takesScreenFrame(frame, captureID: capture.id, live: live, owner: owner),
              isUsingConnectionForScreenFrames(live, sessionID: sessionID),
              screenFrameSpacing(on: live) == nil else { return }

        let itemID = RealtimeScreenFrameItemID.make()
        let messages = dialect.screenFrameMessages(
            jpeg: frame.jpeg,
            guidance: RemoteGenerationClient.screenGuidance(from: capture.source),
            itemID: itemID,
            replacing: live.screenFrameItemID
        )
        live.isSendingScreenFrame = true
        let queued = await live.connection.sendScreenFrame(messages)
        live.isSendingScreenFrame = false
        guard queued else { return }
        live.lastScreenCaptureID = capture.id
        live.lastScreenFrameSequence = frame.sequence
        live.lastScreenFrameCapturedAt = frame.capturedAt
        live.lastScreenFrameSentAt = .now
        // A refusal that arrived meanwhile left no image in the context.
        if match.entry.screenFrameDelivery == .imageItems, !live.screenFramesRejected {
            live.screenFrameItemID = itemID
        }
    }

    /// Queues the latest frame right before a written prompt, so that the
    /// model sees the screen as it is when the prompt arrives. When a new
    /// frame waits and the previous one went out less than an interval ago,
    /// the prompt waits for the rest of the interval (one second at most):
    /// the frames stay one second apart.
    func updateScreenFrameBeforePrompt(sessionID: String, live: LiveConnection) async throws {
        guard deliversScreenFrames, liveConnections[sessionID] === live else { return }
        let owner = screenFrameOwner(sessionID: sessionID)
        if let (capture, frame) = screenShare.currentFrame(for: owner),
           takesScreenFrame(frame, captureID: capture.id, live: live, owner: owner),
           let wait = screenFrameSpacing(on: live) {
            try await Task.sleep(for: wait)
        }
        try await removeEndedScreenImageBeforeResponse(sessionID: sessionID, live: live)
        await updateScreenFrame(sessionID: sessionID, live: live)
    }

    /// The timer can be midway through queueing a frame or its deletion. Wait
    /// for its item ID to settle, then check the capture again before the next
    /// prompt or tool continuation. A new capture cannot inherit the old item.
    func removeEndedScreenImageBeforeResponse(sessionID: String, live: LiveConnection) async throws {
        while live.isSendingScreenFrame {
            try await Task.sleep(for: Self.statePollInterval)
        }
        guard liveConnections[sessionID] === live, !live.retiring,
              live.screenFrameItemID != nil,
              live.lastScreenCaptureID != screenShare.activeCapture()?.id else { return }
        try await screenShareEnded(on: live, beforeResponse: true)
    }

    /// Whether `frame` may go out on `live`: the provider still takes images
    /// and the connection did not send this frame yet.
    private func takesScreenFrame(
        _ frame: SwiftFeatureScreenShare.Frame,
        captureID: UUID,
        live: LiveConnection,
        owner: SwiftFeatureScreenShare.Owner
    ) -> Bool {
        !live.screenFramesRejected && !screenShare.imagesUnsupported(owner)
            && (captureID != live.lastScreenCaptureID || frame.sequence != live.lastScreenFrameSequence
                || frame.capturedAt != live.lastScreenFrameCapturedAt)
    }

    /// How long `live` must still wait before its next frame, or `nil` when
    /// it may send one now.
    private func screenFrameSpacing(on live: LiveConnection) -> Duration? {
        guard let sentAt = live.lastScreenFrameSentAt else { return nil }
        let wait = sentAt + timing.screenFrameInterval - ContinuousClock.now
        return wait > .zero ? wait : nil
    }

    /// The share is over: the connection forgets its last frame, so the
    /// first frame of a later share is new, and removes the screen image it
    /// keeps in the context, whether or not the connection is in use, so that
    /// no later turn sees a screen that is gone. A removal that cannot be
    /// queued now is tried again at the next call.
    private func screenShareEnded(on live: LiveConnection, beforeResponse: Bool) async throws {
        live.lastScreenFrameSequence = nil
        live.lastScreenFrameCapturedAt = nil
        guard let itemID = live.screenFrameItemID else { return }
        guard let removal = dialect.screenFrameRemoval(itemID: itemID) else {
            live.screenFrameItemID = nil
            return
        }
        live.isSendingScreenFrame = true
        defer { live.isSendingScreenFrame = false }
        if beforeResponse {
            // Use control capacity: never let response.create pass a dropped delete.
            try await live.connection.send(removal)
        } else if !(await live.connection.sendScreenFrame([removal])) {
            return
        }
        if live.screenFrameItemID == itemID {
            live.screenFrameItemID = nil
            live.lastScreenCaptureID = nil
        }
    }

    /// Whether the connection is in use, so that a frame neither keeps alive
    /// a connection nobody uses (Gemini Live closes one after 120 seconds
    /// without client messages) nor pays for images nobody looks at: a written
    /// turn runs on it, or an open voice link streams the microphone or hears
    /// a response. A paused voice streams nothing.
    func isUsingConnectionForScreenFrames(_ live: LiveConnection, sessionID: String) -> Bool {
        if let turn = textTurns[sessionID], turn.connectionGeneration == live.generation, turn.terminal == nil {
            return true
        }
        guard let attachment = voiceLinks[sessionID], attachment.link.isOpen else { return false }
        return attachment.isStreamingAudio || live.responseActive
    }

    // MARK: - Refusal

    /// The provider refused a screen image: its model takes no images. The
    /// connection sends no frame any more and keeps no image (the refused one
    /// was never added, and the previous one was removed with it), and the
    /// screen share learns that the model takes no images. The session and
    /// its voice go on.
    func screenFramesWereRejected(on live: LiveConnection, sessionID: String) {
        live.screenFramesRejected = true
        live.screenFrameItemID = nil
        screenShare.markImagesUnsupported(screenFrameOwner(sessionID: sessionID))
    }
}
