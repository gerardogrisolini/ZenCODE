//
//  DirectToolExecutor+ScreenShare.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The host side of a tool that shares the screen with the model: who owns the
//  share, which calls are refused before the feature is invoked, and when the
//  share is released. The frames are kept by ``SwiftFeatureScreenShare``; this
//  file decides who may open the share and closes it. The host knows no such
//  tool by name: it is one whose contract, read from the feature that serves the
//  call, declares it a source of live frames (`ToolHostContract.liveFrames`). It
//  goes through the same admission as any other tool of the session.
//
//  The order of a `start`, which the dispatch chain of
//  `executeThrowingResult` follows:
//
//  1. The checks that need only what the feature declares
//     (``screenShareStartRefusal(sessionID:executorID:delivery:source:active:)``:
//     a model that takes no frames, a call with no session, the open share of
//     another owner or of another tool) run as soon as the consent gate knows
//     the declaration, before the feature or the user is asked anything, and
//     only for a session that has the tool: any other gets the ordinary answer
//     of a tool it does not have.
//  2. Immediately before the feature is invoked, the share is opened for the
//     owner (`begin`): the feature may send the first frame before it answers
//     `start`, and a frame that arrives while no share is open is dropped.
//  3. The feature is invoked. A start that fails, throws, or does not answer
//     `"streaming": true` closes the share (`end`). A start that does answer it
//     but finds the share closed by now (a child that died while starting, the
//     `screen.ended` of that capture, the deadline) stops the capture and
//     fails: nothing is shared, and the model is told so.
//
//  A `stop` of the owner, and a `status` that says the share is not streaming,
//  close it too. A `stop` while another owner has the share of that tool never
//  reaches the feature: it has a single capture, and ending it would close the
//  share of the owner. Nor does a `status`: the feature would answer that it is
//  streaming, and this session receives no frame, so the host answers by itself
//  that the screen is shared by another session (`streaming: false`).
//
//  The session that closes (``removeToolProviders(sessionID:)``) and the
//  executor that shuts down (``shutdown()``) release the share they own,
//  stopping the capture, which is also what a change of model or of agent does:
//  it replaces the backend, whose executor shuts down. The backends leave this
//  release to the executor and do not forget the share beforehand, or the
//  executor would find no share to stop. What decides that a release stops the
//  capture is the closing itself (``SwiftFeatureScreenShare/end(owner:matching:)`` and
//  ``SwiftFeatureScreenShare/forget(executorID:)`` say whether they closed the
//  share), not a check made before it.
//
//  A call that may change the screen, as its feature answered in the preflight
//  (`FeatureLiveFrameUse`), marks the confirmed share of its owner when it ends,
//  whatever its outcome
//  (``SwiftFeatureScreenShare/markFrameChangingCall(for:by:at:)``): the next request
//  of a turn-based model waits briefly for a frame newer than the action.
//

import FeatureKit
import Foundation
import ToolCore

extension DirectToolHostGate {
    /// Whether the call is about live frames: its tool shares them, or the
    /// feature said how the call depends on them. Only such a call tells the
    /// feature that the host takes its events.
    var involvesLiveFrames: Bool {
        declaration?.contract?.liveFrames != nil || preflight?.liveFrames != nil
    }
}

extension DirectToolExecutor {
    /// What the model reads when a `start` finds, once the feature answered, that
    /// its share was closed meanwhile.
    static let screenShareInterruptedMessage =
        "Screen sharing was interrupted while starting; nothing is shared. Try again."

    /// What the model reads when it asks to `stop` a share that belongs to
    /// another session.
    static let screenShareStopRefusalMessage =
        "The screen is shared by another session; only that session can stop it."

    /// What the model reads, as the `summary` of the answer, when it asks for the
    /// `status` of a share that belongs to another session.
    static let screenShareElsewhereStatusMessage =
        "The screen is shared by another session, so this session receives no frames. A start here is refused until that share ends."

    /// What the model reads when a `start` reaches a feature that the catalog
    /// knows to share the screen but that does not declare how. When the host read
    /// its tools (`isListingComplete`), the feature was built before the
    /// declaration existed; otherwise nothing says that an update would help.
    static func undeclaredScreenShareSourceMessage(featureID: String, isListingComplete: Bool) -> String {
        guard isListingComplete else {
            return "Nothing was shared: ZenCODE could not read the tools of the installed feature '\(featureID)', so it "
                + "does not know how the feature shares the screen. Try again, or check that the feature works."
        }
        return "Nothing was shared: the installed feature '\(featureID)' does not tell this version of ZenCODE how it "
            + "shares the screen. Update it with `zen --setup`, then try again."
    }

    /// What the model reads when a call that refers to the shared frames finds
    /// none it can refer to.
    static let screenShareRequiredMessage =
        "This call refers to the shared screen, so it requires an active screen share of the same feature, with an "
        + "image, in this session. It was not run. Use a call that does not depend on the shared screen when possible."

    /// The actions of a tool that shares the screen.
    enum ScreenShareAction: String, Sendable {
        case start
        case status
        case stop
    }

    /// Why a `start` is refused before the feature is invoked.
    enum ScreenShareStartRefusal: Sendable, Equatable {
        /// The model behind this executor takes no frames. `hint` is what the
        /// feature suggests instead.
        case unsupportedModel(hint: String?)
        /// The call has no session to own the share.
        case noSession
        /// Another owner has a share open.
        case anotherShareActive
        /// The owner has a share open through another tool.
        case anotherToolActive(toolName: String)

        /// What the model reads back.
        var message: String {
            switch self {
            case let .unsupportedModel(hint):
                return "The selected model cannot receive the shared screen, so nothing was shared. Do not retry `start` with this model"
                    + (hint.map { "; \($0)" } ?? ".")
            case .noSession:
                return "Screen sharing needs a session to belong to, and this call has none, so nothing was shared."
            case .anotherShareActive:
                return "The screen is already shared with another session, so nothing was shared. Try again when that share ends or is stopped."
            case let .anotherToolActive(toolName):
                return "This session already shares the screen through \(toolName), so nothing was shared. Stop that share first."
            }
        }
    }

    // MARK: - Action and refusal

    /// The share the tool of `toolCall` opens, from what the feature that serves
    /// the call declares; `nil` for a tool that is no source of live frames.
    static func screenShareSource(
        of toolCall: DirectAgentToolCall,
        declaration: SwiftFeatureToolDeclaration?
    ) -> SwiftFeatureScreenShare.Source? {
        guard let declaration, let liveFrames = declaration.contract?.liveFrames else {
            return nil
        }
        return SwiftFeatureScreenShare.Source(
            featureID: declaration.feature.id,
            toolName: toolCall.name,
            declaration: liveFrames
        )
    }

    /// The action `toolCall` asks for, as a tool that shares the screen reads it,
    /// or `nil` when it is missing or unknown. It reads the action trimmed and in
    /// lowercase, so a variant is tracked too. Whether the tool is such a one is
    /// not said here.
    static func screenShareAction(of toolCall: DirectAgentToolCall) -> ScreenShareAction? {
        (toolCall.argumentsObject["action"] as? String).flatMap {
            ScreenShareAction(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    /// Why a `start` of `source` for `sessionID` must be refused, or `nil` when it
    /// may go on to the feature. `delivery` is what the executor `executorID`
    /// declared for its model, and `active` the open share, if any. The owner of
    /// the same pair is not another one: it restarts its own share. Without a
    /// `source`, for a feature that does not declare how it shares the screen,
    /// only the model and the session are checked: no update changes those.
    static func screenShareStartRefusal(
        sessionID: String?,
        executorID: UUID,
        delivery: SwiftFeatureScreenShare.Delivery,
        source: SwiftFeatureScreenShare.Source?,
        active: SwiftFeatureScreenShare.Capture?
    ) -> ScreenShareStartRefusal? {
        guard delivery != .unsupported else {
            return .unsupportedModel(hint: source?.unsupportedModelHint)
        }
        guard let sessionID, sessionID.nilIfBlank != nil else {
            return .noSession
        }
        guard let source, let active else {
            return nil
        }
        guard active.owner == SwiftFeatureScreenShare.Owner(executorID: executorID, sessionID: sessionID) else {
            return .anotherShareActive
        }
        return active.source.isSameTool(as: source) ? nil : .anotherToolActive(toolName: active.source.toolName)
    }

    /// Throws the refusal of a `start` of the screen share that the host can
    /// decide without asking the feature. Called by the consent gate with the
    /// `declaration` it has just read, which it reads only for a session that has
    /// the tool: a refused start never reaches the feature nor the user, and a
    /// session without the tool is not told about sharing.
    func refuseScreenShareStartIfNeeded(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        declaration: SwiftFeatureToolDeclaration?
    ) throws {
        guard let declaration, Self.screenShareAction(of: toolCall) == .start else {
            return
        }
        let source = Self.screenShareSource(of: toolCall, declaration: declaration)
        guard source != nil || declaration.feature.host?.liveFrameTools.contains(toolCall.name) == true else {
            return
        }
        let screenShare = swiftFeatureRuntime.screenShare
        if let refusal = Self.screenShareStartRefusal(
            sessionID: sessionID,
            executorID: screenShareOwnerID,
            delivery: screenShare.delivery(executorID: screenShareOwnerID),
            source: source,
            active: screenShare.activeCapture()
        ) {
            throw DirectToolError.toolFailed(refusal.message)
        }
        guard source != nil else {
            throw DirectToolError.toolFailed(Self.undeclaredScreenShareSourceMessage(
                featureID: declaration.feature.id,
                isListingComplete: declaration.isListingComplete
            ))
        }
    }

    // MARK: - Ownership around the invocation

    /// The owner of the share this executor opens for `sessionID`, or `nil`
    /// when the call has no session.
    func screenShareOwner(sessionID: String?) -> SwiftFeatureScreenShare.Owner? {
        guard let sessionID, sessionID.nilIfBlank != nil else {
            return nil
        }
        return SwiftFeatureScreenShare.Owner(executorID: screenShareOwnerID, sessionID: sessionID)
    }

    /// Invokes a call that opens no share. One whose frames `use` requires an
    /// active capture is bound to the capture of its owner, or fails without
    /// invoking; one that may change the frames marks the confirmed share of its
    /// owner when it ends, returning or throwing.
    private func invoking(
        _ toolCall: DirectAgentToolCall,
        sessionID: String?,
        gate: DirectToolHostGate,
        invoke: @Sendable (UUID?) async throws -> SwiftFeatureInvocationResult?
    ) async throws -> SwiftFeatureInvocationResult? {
        let use = gate.preflight?.liveFrames
        let screenShare = swiftFeatureRuntime.screenShare
        let owner = screenShareOwner(sessionID: sessionID)
        var captureID: UUID?
        if use?.requiresActiveCapture == true {
            guard let owner, let featureID = gate.declaration?.feature.id,
                  let id = screenShare.pointerCaptureID(for: owner, featureID: featureID) else {
                throw DirectToolError.toolFailed(Self.screenShareRequiredMessage)
            }
            captureID = id
        }
        defer {
            if use?.mayChangeFrames == true, let owner {
                screenShare.markFrameChangingCall(for: owner, by: toolCall.name)
            }
        }
        return try await invoke(captureID)
    }

    /// Runs `invoke` around a call of a feature, with the ID of the capture the
    /// call is about, if any: a call of a tool that shares the screen follows its
    /// action, and any other one what its preflight said about the frames (see
    /// ``invoking(_:sessionID:gate:invoke:)``).
    ///
    /// `start` opens the share for the owner immediately before `invoke`, and
    /// closes it when `invoke` throws, returns nothing, or does not answer
    /// `"streaming": true`; when it does answer it but the share is no longer the
    /// owner's, the capture is stopped and the call fails. `stop` closes the
    /// owner's share whatever `invoke` does, and is refused, without invoking,
    /// while another owner has the share. `status` is answered by the host,
    /// without invoking, while another owner has the share
    /// (``screenShareElsewhereStatus()``), and otherwise closes the owner's share
    /// when the feature says it is not streaming. Only the owner's share is ever
    /// closed here, and only through the tool that opened it: to a `stop` or a
    /// `status` of another tool that share does not exist.
    func trackingScreenShare(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        gate: DirectToolHostGate,
        invoke: @Sendable (UUID?) async throws -> SwiftFeatureInvocationResult?
    ) async throws -> SwiftFeatureInvocationResult? {
        guard let source = Self.screenShareSource(of: toolCall, declaration: gate.declaration),
              let action = Self.screenShareAction(of: toolCall) else {
            return try await invoking(toolCall, sessionID: sessionID, gate: gate, invoke: invoke)
        }
        let screenShare = swiftFeatureRuntime.screenShare
        let owner = screenShareOwner(sessionID: sessionID)

        switch action {
        case .start:
            guard let owner else {
                throw DirectToolError.toolFailed(ScreenShareStartRefusal.noSession.message)
            }
            // The first frame can reach the host before the answer to `start`:
            // the share is open before the feature is asked to capture.
            guard let capture = screenShare.begin(owner: owner, source: source, awaitingStart: true) else {
                let active = screenShare.activeCapture()
                let refusal: ScreenShareStartRefusal = active.map(\.owner) == owner
                    ? .anotherToolActive(toolName: active?.source.toolName ?? toolCall.name)
                    : .anotherShareActive
                throw DirectToolError.toolFailed(refusal.message)
            }
            let result: SwiftFeatureInvocationResult?
            do {
                result = try await invoke(capture.id)
            } catch {
                // The feature may have started to capture before it failed.
                closeScreenShare(of: owner, matching: capture.id)
                throw error
            }
            guard let result, Self.screenShareIsStreaming(in: result.output) == true else {
                screenShare.end(owner: owner, matching: capture.id)
                return result
            }
            if !screenShare.confirmStart(capture) {
                // The share was closed while the feature was starting (a child
                // that died, the `screen.ended` of that capture, the
                // deadline, the session that closed): nobody reads the frames it
                // now sends, and the model must not think it is sharing.
                requestScreenCaptureStop(capture)
                throw DirectToolError.toolFailed(Self.screenShareInterruptedMessage)
            }
            return result

        case .stop:
            let capture = screenShare.activeCapture(of: source)
            if let capture, capture.owner != owner {
                throw DirectToolError.toolFailed(Self.screenShareStopRefusalMessage)
            }
            defer {
                if let capture {
                    screenShare.end(owner: capture.owner, matching: capture.id)
                }
            }
            return try await invoke(capture?.id)

        case .status:
            let capture = screenShare.activeCapture(of: source)
            if let capture, capture.owner != owner {
                return Self.screenShareElsewhereStatus()
            }
            let result = try await invoke(capture?.id)
            if let capture, let result, Self.screenShareIsStreaming(in: result.output) == false {
                screenShare.end(owner: capture.owner, matching: capture.id)
            }
            return result
        }
    }

    /// The answer of the host to a `status` while another owner has the share:
    /// the shape of the answer of the feature, with `"streaming": false` and
    /// the reason in its `summary`.
    static func screenShareElsewhereStatus() -> SwiftFeatureInvocationResult {
        struct Reply: Encodable {
            let ok = true
            let action = ScreenShareAction.status.rawValue
            let summary = DirectToolExecutor.screenShareElsewhereStatusMessage
            let streaming = false
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let output = (try? encoder.encode(Reply()))
            .flatMap { String(data: $0, encoding: .utf8) }
            ?? #"{"streaming": false}"#
        return SwiftFeatureInvocationResult(output: output, attachments: [])
    }

    /// Whether the output of a tool that shares the screen says it is streaming:
    /// `true` or `false` from its `streaming` field, `nil` when the output is
    /// not a JSON object that has one.
    static func screenShareIsStreaming(in output: String) -> Bool? {
        struct Reply: Decodable {
            let streaming: Bool?
        }
        guard let data = output.data(using: .utf8),
              let reply = try? JSONDecoder().decode(Reply.self, from: data)
        else {
            return nil
        }
        return reply.streaming
    }

    // MARK: - Release

    /// Closes the share of `owner` and, when that closed it, asks the feature to
    /// stop capturing. Whether it was the open one is decided by the closing
    /// itself (``SwiftFeatureScreenShare/end(owner:matching:)``), so a share that another
    /// owner opened in between is never stopped.
    func closeScreenShare(of owner: SwiftFeatureScreenShare.Owner, matching id: UUID? = nil) {
        if let closed = swiftFeatureRuntime.screenShare.end(owner: owner, matching: id) {
            requestScreenCaptureStop(closed)
        }
    }

    /// Releases the share `sessionID` owns here, if any: it is closed at once
    /// and the capture is stopped. For a session that closes.
    func releaseScreenShare(sessionID: String) {
        guard let owner = screenShareOwner(sessionID: sessionID) else {
            return
        }
        closeScreenShare(of: owner)
    }

    /// Releases every share this executor owns, whatever its session, and
    /// forgets the executor in the share state. For an executor that shuts
    /// down, which is also where a change of model or of agent ends: the
    /// backend it served is replaced. Forgetting closes the share the executor
    /// owns, if any, and says so, which is when the capture is stopped.
    func releaseAllScreenShares() {
        // Also what the mark of a model that takes no images leaves behind.
        if let closed = swiftFeatureRuntime.screenShare.forget(executorID: screenShareOwnerID) {
            requestScreenCaptureStop(closed)
        }
    }

    /// Asks the feature to stop capturing, without waiting: the share state is
    /// already closed. Never starts the feature
    /// (``SwiftFeatureRuntime/stopScreenCaptureIfRunning(_:)``).
    private nonisolated func requestScreenCaptureStop(_ capture: SwiftFeatureScreenShare.Capture) {
        let runtime = swiftFeatureRuntime
        Task(name: "Stop the screen capture") {
            await runtime.stopScreenCaptureIfRunning(capture)
        }
    }
}
