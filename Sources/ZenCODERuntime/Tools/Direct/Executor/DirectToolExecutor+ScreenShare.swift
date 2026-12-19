//
//  DirectToolExecutor+ScreenShare.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The host side of `macos.screen`: who owns the share, which calls are refused
//  before the feature is invoked, and when the share is released. The frames
//  are kept by ``SwiftFeatureScreenShare``; this file decides who may open the
//  share and closes it. The tool needs no authorization of its own: it goes
//  through the same admission as any other tool of the session.
//
//  The order of a `start`, which the dispatch chain of
//  `executeThrowingResult` follows:
//
//  1. The checks that need nothing from the feature
//     (``screenShareStartRefusal(sessionID:executorID:delivery:activeOwner:)``:
//     a model that takes no frames, a call with no session, the open share of
//     another owner) run before any dispatch step, and only for a session that
//     has the tool: any other gets the ordinary answer of a tool it does not
//     have.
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
//  close it too. A `stop` while another owner has the share never reaches the
//  feature: it has a single capture, and ending it would close the share of
//  the owner. Nor does a `status`: the feature would answer that it is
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
//  A `macos.run` call that may change the screen
//  (``desktopActionMayChangeScreen(arguments:)``) marks the confirmed share of
//  its owner when it ends, whatever its outcome
//  (``SwiftFeatureScreenShare/markDesktopAction(for:at:)``): the next request
//  of a turn-based model waits briefly for a frame newer than the action.
//

import Foundation
import ToolCore

extension DirectToolExecutor {
    /// The tool that shares the screen with the model.
    static let screenShareToolName = "macos.screen"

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

    /// The actions of `macos.screen`.
    enum ScreenShareAction: String, Sendable {
        case start
        case status
        case stop
    }

    /// Why a `start` is refused before the feature is invoked.
    enum ScreenShareStartRefusal: Sendable, Equatable {
        /// The model behind this executor takes no frames.
        case unsupportedModel
        /// The call has no session to own the share.
        case noSession
        /// Another owner has a share open.
        case anotherShareActive

        /// What the model reads back.
        var message: String {
            switch self {
            case .unsupportedModel:
                return "The selected model cannot receive the shared screen, so nothing was shared. Do not retry `start` with this model; use macos.run with action=screenshot to see the screen instead."
            case .noSession:
                return "Screen sharing needs a session to belong to, and this call has none, so nothing was shared."
            case .anotherShareActive:
                return "The screen is already shared with another session, so nothing was shared. Try again when that share ends (at most five minutes) or is stopped."
            }
        }
    }

    // MARK: - Action and refusal

    /// The action of a `macos.screen` call, or `nil` for any other tool or an
    /// action that is missing or unknown. It reads the action trimmed and in
    /// lowercase, so a variant is tracked too.
    static func screenShareAction(of toolCall: DirectAgentToolCall) -> ScreenShareAction? {
        guard toolCall.name == screenShareToolName,
              let action = (toolCall.argumentsObject["action"] as? String)?
                  .trimmingCharacters(in: .whitespacesAndNewlines)
                  .lowercased()
        else {
            return nil
        }
        return ScreenShareAction(rawValue: action)
    }

    /// Why a `start` for `sessionID` must be refused, or `nil` when it may go on
    /// to the feature. `delivery` is what the executor `executorID` declared for
    /// its model, and `activeOwner` the owner of the open share, if any. The
    /// owner of the same pair is not another one: it restarts its own share.
    static func screenShareStartRefusal(
        sessionID: String?,
        executorID: UUID,
        delivery: SwiftFeatureScreenShare.Delivery,
        activeOwner: SwiftFeatureScreenShare.Owner?
    ) -> ScreenShareStartRefusal? {
        guard delivery != .unsupported else {
            return .unsupportedModel
        }
        guard let sessionID, sessionID.nilIfBlank != nil else {
            return .noSession
        }
        if let activeOwner,
           activeOwner != SwiftFeatureScreenShare.Owner(executorID: executorID, sessionID: sessionID) {
            return .anotherShareActive
        }
        return nil
    }

    /// Throws the refusal of a `macos.screen` `start` that the host can decide
    /// without the feature. Called by `executeThrowingResult` before any
    /// dispatch step, and only for a session that has the tool (the feature is
    /// allowed to it), so a refused start never reaches the feature and a
    /// session without the tool is not told about sharing.
    func refuseScreenShareStartIfNeeded(
        sessionID: String?,
        toolCall: DirectAgentToolCall
    ) throws {
        guard Self.screenShareAction(of: toolCall) == .start else {
            return
        }
        let screenShare = swiftFeatureRuntime.screenShare
        if let refusal = Self.screenShareStartRefusal(
            sessionID: sessionID,
            executorID: screenShareOwnerID,
            delivery: screenShare.delivery(executorID: screenShareOwnerID),
            activeOwner: screenShare.activeOwner()
        ) {
            throw DirectToolError.toolFailed(refusal.message)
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

    /// A batch specifies the coordinate space on each step, not the batch.
    private static func usesSharedScreenCoordinates(_ call: DirectAgentToolCall) -> Bool {
        guard call.name == desktopRunToolName else { return false }
        let arguments = call.argumentsObject
        if arguments["coordinate_space"] as? String == "screen_normalized" { return true }
        let steps = arguments["steps"] as? [[String: Any]]
        return steps?.contains { $0["coordinate_space"] as? String == "screen_normalized" } == true
    }

    // MARK: - Desktop actions

    /// The tool that acts on the desktop.
    static let desktopRunToolName = "macos.run"

    /// The `macos.run` actions that only read, wait, or use the clipboard:
    /// they never change what the screen shows, so they leave no mark.
    static let readOnlyDesktopActions: Set<String> = [
        "permissions", "system_info", "list_apps", "list_windows", "list_elements",
        "read_text", "screenshot", "zoom", "read_clipboard", "write_clipboard",
        "wait", "wait_for"
    ]

    /// Whether a `macos.run` call with `arguments` may change what the screen
    /// shows. The action is read trimmed and in lowercase. A `batch` may when
    /// one of its `steps` may (a step that is not an object, or a batch with no
    /// `steps` array, counts as one that may); a missing or unknown action may
    /// too, the conservative answer.
    static func desktopActionMayChangeScreen(arguments: [String: Any]) -> Bool {
        guard let action = (arguments["action"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        else {
            return true
        }
        guard action == "batch" else {
            return !readOnlyDesktopActions.contains(action)
        }
        guard let steps = arguments["steps"] as? [Any] else {
            return true
        }
        return steps.contains { step in
            guard let step = step as? [String: Any] else {
                return true
            }
            return desktopActionMayChangeScreen(arguments: step)
        }
    }

    /// Records on the confirmed share of the owner of `sessionID` that a
    /// `macos.run` call that may change the screen ended
    /// (``SwiftFeatureScreenShare/markDesktopAction(for:at:)``). Nothing for
    /// another tool, an action that only reads, or a call with no session.
    private func markDesktopActionIfNeeded(sessionID: String?, toolCall: DirectAgentToolCall) {
        guard toolCall.name == Self.desktopRunToolName,
              Self.desktopActionMayChangeScreen(arguments: toolCall.argumentsObject),
              let owner = screenShareOwner(sessionID: sessionID)
        else {
            return
        }
        swiftFeatureRuntime.screenShare.markDesktopAction(for: owner)
    }

    /// Invokes a call that is not a `macos.screen` one and, when it ends
    /// (returning or throwing), marks the share for a desktop action
    /// (``markDesktopActionIfNeeded(sessionID:toolCall:)``).
    private func invokingMarkingDesktopAction(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        eventStreamID: UUID?,
        invoke: @Sendable (UUID?) async throws -> SwiftFeatureInvocationResult?
    ) async throws -> SwiftFeatureInvocationResult? {
        defer { markDesktopActionIfNeeded(sessionID: sessionID, toolCall: toolCall) }
        return try await invoke(eventStreamID)
    }

    /// Runs `invoke` around a `macos.screen` call or binds a normalized
    /// `macos.run` call to its owner's capture. Other calls are unchanged.
    /// A `macos.run` call that may change the screen marks the owner's
    /// confirmed share once it ends, whether it succeeded or failed.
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
    /// closed here.
    func trackingScreenShare(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        invoke: @Sendable (UUID?) async throws -> SwiftFeatureInvocationResult?
    ) async throws -> SwiftFeatureInvocationResult? {
        if Self.usesSharedScreenCoordinates(toolCall) {
            guard let owner = screenShareOwner(sessionID: sessionID),
                  let id = swiftFeatureRuntime.screenShare.pointerCaptureID(for: owner) else {
                throw DirectToolError.toolFailed(
                    "screen_normalized requires an active macos.screen share with an image in this session. Use Accessibility elements when possible."
                )
            }
            return try await invokingMarkingDesktopAction(
                sessionID: sessionID, toolCall: toolCall, eventStreamID: id, invoke: invoke
            )
        }
        guard let action = Self.screenShareAction(of: toolCall) else {
            return try await invokingMarkingDesktopAction(
                sessionID: sessionID, toolCall: toolCall, eventStreamID: nil, invoke: invoke
            )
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
            guard let capture = screenShare.begin(owner: owner, awaitingStart: true) else {
                throw DirectToolError.toolFailed(ScreenShareStartRefusal.anotherShareActive.message)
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
                requestScreenCaptureStop(capture.id)
                throw DirectToolError.toolFailed(Self.screenShareInterruptedMessage)
            }
            return result

        case .stop:
            let capture = screenShare.activeCapture()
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
            let capture = screenShare.activeCapture()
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

    /// Whether the output of `macos.screen` says the share is streaming:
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
        if let closedID = swiftFeatureRuntime.screenShare.end(owner: owner, matching: id) {
            requestScreenCaptureStop(closedID)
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
        if let closedID = swiftFeatureRuntime.screenShare.forget(executorID: screenShareOwnerID) {
            requestScreenCaptureStop(closedID)
        }
    }

    /// Asks the feature to stop capturing, without waiting: the share state is
    /// already closed. Never starts the feature
    /// (``SwiftFeatureRuntime/stopScreenCaptureIfRunning(_:)``).
    private nonisolated func requestScreenCaptureStop(_ captureID: UUID) {
        let runtime = swiftFeatureRuntime
        Task(name: "Stop the screen capture") {
            await runtime.stopScreenCaptureIfRunning(captureID)
        }
    }
}
