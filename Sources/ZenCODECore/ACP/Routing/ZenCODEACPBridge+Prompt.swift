//
//  ZenCODEACPBridge+Prompt.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The identity of one `session/prompt` turn: the request it answers, the
/// session incarnation it runs on, and the prompt reservation it holds
/// there.
struct ACPPromptTurn: Sendable {
    let requestID: JSONValue?
    let sessionID: String
    let epoch: UInt64
    let promptID: UUID
}

/// The request of a prompt turn, parsed.
private struct ACPPreparedPrompt {
    let attachments: [AgentRuntimeAttachment]
    /// The eligible operator input, without a resolved agent mention.
    let operatorLine: String?
    /// The rendered prompt for an ordinary turn, with all of its context.
    let normalPrompt: String
    /// The text the turn gives the session as its title, when it is the
    /// first prompt of the conversation. It is never echoed back to the
    /// client as a message.
    let visiblePromptText: String
    /// The coordinator line with context appended as a free-form argument,
    /// when the operator explicitly started such a command.
    let coordinatorLine: String?
    /// The agent the prompt's leading mention routes the session to, applied
    /// only once the slot admits the line (see ``routeACPCommandTurn``).
    let agentMention: AgentProfile?
    /// Context not already included in a coordinator command's argument.
    let editorContext: String?
    /// The context blocks Xcode sent, as the rendered prompt holds them (see
    /// ``ZenCODEACPBridge/xcodeContextBlocks(in:)``): a saved session presents
    /// the turn's prompt without them.
    let xcodeContextBlocks: [String]
}

/// What a prompt turn does once routed.
private enum ACPPromptTurnRoute {
    /// The turn ends, answering `stopReason`.
    case finished(stopReason: String)
    /// The turn generates `prompt` for `purpose` on the live `session`.
    case generate(prompt: String, purpose: ACPCommandPromptPurpose, session: ZenCODEACPBridge.SessionState)
}

/// How a prompt turn whose task ran ends.
enum ACPPromptTurnOutcome {
    /// The turn answers `stopReason`.
    case stopped(stopReason: String)
    /// The turn fails: the error is the request's answer.
    case failed(Error)
}

extension ZenCODEACPBridge {
    public func prompt(id: JSONValue?, params: [String: Any]) async throws {
        // Check the fence *before* looking the session up. `shutdown()` empties
        // `sessions`, so the reverse order would report "unknown session" and
        // the message dispatch would turn that into a JSON-RPC error response on a
        // transport that is already closed. A post-shutdown prompt must be
        // abandoned silently instead. `ensureConfigured()` keeps that order and
        // additionally answers `auth_required` while ZenCODE is not set up.
        try ensureConfigured()
        guard let sessionID = Self.sessionID(from: params),
              let knownSession = sessions[sessionID] else {
            throw ACPError.invalidParams("Unknown or missing sessionId.")
        }
        // Track the ACP wrapper handler itself, not only the backend turn, and
        // from before its first suspension: `close`/`shutdown` must be able to
        // wait for this handler's unwind (update flush, snapshot refresh,
        // final reply) before answering, a close landing during the hop to
        // the host below included.
        let promptHandlerToken = enterPromptHandler(sessionID: sessionID)
        defer { leavePromptHandler(sessionID: sessionID, token: promptHandlerToken) }

        do {
            try await handlePrompt(id: id, params: params, session: knownSession, token: promptHandlerToken)
        } catch is CancellationError {
            await sendStopReason(id: id, "cancelled")
        }
    }

    private func handlePrompt(
        id: JSONValue?, params: [String: Any], session knownSession: SessionState, token: UUID
    ) async throws {
        let sessionID = knownSession.id
        // A new session may still be offering the task graphs earlier
        // sessions left incomplete: the prompt waits for the operator's
        // answer, so it runs on the graph resumed. A close that cancelled the
        // offer meanwhile, or a `session/cancel` of this prompt, ends it as
        // the close ends a prompt already running, `cancelled` (silently
        // after a shutdown).
        guard try await waitForResumableTaskGraphOffer(
            sessionID: sessionID,
            epoch: knownSession.epoch,
            promptHandlerToken: token
        ) else {
            throw CancellationError()
        }

        // Reserve the session in the host, which checks and reserves in one
        // step: a second `session/prompt` dispatched concurrently finds the
        // reservation taken, whichever of the two the host serves first. A
        // session busy with a turn from Telegram says so (see
        // `promptBusyMessage(slotID:)`).
        let reservation: ChatPromptReservation
        do {
            reservation = try await host.reservePrompt(in: knownSession.slotID)
        } catch ChatSessionHostError.sessionBusy {
            throw acpError(
                for: .sessionBusy,
                busyMessage: await promptBusyMessage(slotID: knownSession.slotID)
            )
        } catch {
            try ensureNotShutDown()
            let response = acpError(for: error, busyMessage: "A prompt is already running for this session.")
            // A close may retire the slot before the host serves the reserve.
            // No turn was reserved: keep the unknown-session error, but write
            // it while the close is still waiting for this handler to drain.
            if liveSession(id: sessionID, epoch: knownSession.epoch) == nil,
               let response = response as? ACPError {
                await writer.sendErrorIfRequest(id: id, code: response.code, message: response.message)
                return
            }
            throw response
        }
        let promptID = reservation.promptID
        let epoch = reservation.epoch
        // The hop to the host is the first suspension: a close or a shutdown
        // that landed after the host reserved removed the entry. The
        // reservation it left in the host is released again, and the prompt
        // ends as the close ends a prompt already running, `cancelled`
        // (silently after a shutdown).
        guard let session = liveSession(id: sessionID, epoch: epoch) else {
            await host.releasePrompt(reservation)
            throw CancellationError()
        }
        var didReleaseReservation = false
        /// Releases the reservation only when it is still ours and the session
        /// is still the same incarnation: the bridge's own prompt state first,
        /// so no reconfiguration finds the host idle while the prompt task is
        /// still registered, then the host's reservation.
        func releaseReservation() async {
            guard !didReleaseReservation else {
                return
            }
            didReleaseReservation = true
            updateLiveSession(id: sessionID, epoch: epoch) { session in
                if session.activePromptTaskID == promptID {
                    session.activePromptTask = nil
                    session.activePromptTaskID = nil
                }
                if session.activeWorkflowPromptID == promptID {
                    session.activeWorkflowPromptID = nil
                }
            }
            await host.releasePrompt(reservation)
        }

        do {
            try await runPrompt(
                id: id,
                params: params,
                sessionID: sessionID,
                session: session,
                promptID: promptID,
                epoch: epoch,
                releaseReservation: releaseReservation
            )
        } catch {
            await releaseReservation()
            // A turn that ends by cancellation has no final publication: the
            // graph it changed still reaches the client, now that no prompt
            // owns the presentation.
            await publishTaskGraphPlan(sessionID: sessionID, epoch: epoch)
            throw error
        }
        await releaseReservation()
    }

    private func sendStopReason(id: JSONValue?, _ reason: String) async {
        guard !isShutDown else { return }
        await writer.sendResultIfRequest(id: id, result: JSONValue.acpValue(from: ["stopReason": reason]))
    }

    /// Runs one `session/prompt` turn that holds its reservation, in phases:
    /// prepare (the request's blocks, attachments, and agent mention), route
    /// (the title of the session and the command the prompt carries), execute (the
    /// turn's task on the model and its presentation), and settle.
    ///
    /// A completed turn answers before releasing its reservation. An error or
    /// an early cancellation unwinds through `handlePrompt` first, releasing
    /// the reservation. Either kind of cancellation answers in `prompt`,
    /// before its drain token is released.
    private func runPrompt(
        id: JSONValue?,
        params: [String: Any],
        sessionID: String,
        session: SessionState,
        promptID: UUID,
        epoch: UInt64,
        releaseReservation: () async -> Void
    ) async throws {
        let turn = ACPPromptTurn(requestID: id, sessionID: sessionID, epoch: epoch, promptID: promptID)
        func finish(stopReason: String) async {
            // Whatever the turn changed of the session's graph reaches the
            // client before its reply: an update the client receives after the
            // stop reason, or after a `cancelled` one, is one ACP expects the
            // agent to have sent before answering.
            await publishTaskGraphPlan(sessionID: turn.sessionID, epoch: turn.epoch)
            await sendStopReason(id: turn.requestID, stopReason)
            await releaseReservation()
        }

        let prepared = try await preparePromptTurn(
            params: params,
            session: session
        )
        switch try await routePromptTurn(turn, prepared) {
        case let .finished(stopReason):
            await finish(stopReason: stopReason)
        case let .generate(prompt, purpose, routedSession):
            let outcome = try await executePromptTurn(
                turn,
                prompt: prompt,
                purpose: purpose,
                attachments: prepared.attachments,
                session: routedSession
            )
            switch outcome {
            case let .stopped(stopReason):
                await finish(stopReason: stopReason)
            case let .failed(error):
                await releaseReservation()
                throw error
            }
        }
    }

    /// Parses the turn's request: its content blocks and attachments, the
    /// agent mention it may start with, and the command it carries. The
    /// mention is only resolved here: the session is routed to its agent once
    /// the slot admits the line (see ``routeACPCommandTurn``).
    private func preparePromptTurn(
        params: [String: Any],
        session: SessionState
    ) async throws -> ACPPreparedPrompt {
        let promptBlocks = promptBlocks(from: params)
        let rawPromptText = PromptContentFormatter.renderPromptText(from: promptBlocks)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let attachmentPlan = Self.attachmentPlan(
            from: promptBlocks,
            renderedPromptText: rawPromptText,
            cwd: session.cwd
        )
        let attachments = await Self.readAttachments(of: attachmentPlan)
        // The rendered prompt is model input, never a fallback command line.
        let source = Self.commandSource(from: promptBlocks)
        let mention = try source.flatMap { try resolveLeadingACPAgentMention(in: $0.text) }
        let operatorLine = mention?.prompt ?? source?.text
        let coordinatorCommand = operatorLine.flatMap(CoordinatorCommandParser.parse)
        var editorContext = source.flatMap { Self.editorContext(around: $0, in: promptBlocks) }
        var coordinatorLine: String?
        let takesArgumentContext = switch coordinatorCommand {
        case let .goal(goal): !goal.isEmpty
        case .review, .plan(.start): true
        default: false
        }
        if takesArgumentContext, source?.followsXcodeContext == false, let operatorLine, let editorContextText = editorContext {
            // Preserve explicit scopes/goals accompanied by a resource.
            // Never append context to a subcommand or use it to select one.
            coordinatorLine = operatorLine + "\n\n" + editorContextText
            editorContext = nil
        }

        var normalPrompt = rawPromptText
        if let source, let mention {
            var modelBlocks = promptBlocks
            modelBlocks[source.blockIndex] = mention.prompt
            normalPrompt = PromptContentFormatter.renderPromptText(from: modelBlocks)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let xcodeContextBlocks = Self.xcodeContextBlocks(in: promptBlocks)
        guard !normalPrompt.isEmpty || !attachments.isEmpty else {
            throw ACPError.invalidParams("session/prompt requires prompt text or attachments.")
        }

        // Commands remain visible exactly as the client sent them (including an
        // optional leading agent mention for coordinator commands). Xcode's
        // context is what the model reads, not what the session title shows.
        let visibleSource: String
        if let source, coordinatorCommand != nil {
            visibleSource = source.followsXcodeContext ? source.text : rawPromptText
        } else if let operatorLine,
                  let token = ChatCommandRegistry.commandToken(from: operatorLine),
                  token == Self.tasksCommandToken || token == Self.telegramCommandToken
                    || Self.isWorkspaceCommand(operatorLine) {
            visibleSource = operatorLine
        } else {
            visibleSource = normalPrompt
        }
        let displayedSource = Self.promptDisplayText(
            of: visibleSource,
            removingXcodeContext: xcodeContextBlocks
        ) ?? visibleSource
        let visiblePromptText = displayedSource.isEmpty
            ? "Analyze the attached media."
            : displayedSource
        return ACPPreparedPrompt(
            attachments: attachments,
            operatorLine: operatorLine,
            normalPrompt: normalPrompt,
            visiblePromptText: visiblePromptText,
            coordinatorLine: coordinatorLine,
            agentMention: mention?.agent,
            editorContext: editorContext,
            xcodeContextBlocks: xcodeContextBlocks
        )
    }

    /// Names the session after the prompt, when it has no title yet, then
    /// chooses what the turn does with the prompt: a command answered at once,
    /// or a generation. The prompt itself is not echoed: the client already
    /// shows the message it sent (the history replay of `session/load` is the
    /// only place a `user_message_chunk` is written).
    private func routePromptTurn(
        _ turn: ACPPromptTurn,
        _ prepared: ACPPreparedPrompt
    ) async throws -> ACPPromptTurnRoute {
        await presentSessionTitleIfNeeded(
            fromPrompt: prepared.visiblePromptText,
            sessionID: turn.sessionID,
            epoch: turn.epoch
        )

        let commandRoute = try await routeACPCommandTurn(
            operatorLine: prepared.operatorLine,
            normalPrompt: prepared.normalPrompt,
            coordinatorLine: prepared.coordinatorLine,
            editorContext: prepared.editorContext,
            agentMention: prepared.agentMention,
            turn: turn
        )
        guard await reservedPromptSession(sessionID: turn.sessionID, epoch: turn.epoch, promptID: turn.promptID) != nil else {
            throw CancellationError()
        }
        switch commandRoute {
        case let .immediate(message), let .immediateTasks(message):
            await writer.sendSessionUpdate(
                sessionID: turn.sessionID,
                update: Self.textChunkJSONUpdate(
                    kind: "agent_message_chunk",
                    text: message,
                    messageID: Self.newMessageID()
                )
            )
            if case .immediateTasks = commandRoute {
                // `/tasks` presents the graph it answers with after its text,
                // even when the section already shows it; a prompt the session
                // no longer holds once the plan is written ends `cancelled`.
                await publishTaskGraphPlan(sessionID: turn.sessionID, epoch: turn.epoch, force: true)
                guard await reservedPromptSession(sessionID: turn.sessionID, epoch: turn.epoch, promptID: turn.promptID) != nil else {
                    throw CancellationError()
                }
            }
            return .finished(stopReason: "end_turn")
        case let .generate(modelPrompt, purpose, prelude):
            // The prompt the model gets and the history records. A session saved
            // by itself presents it without the context Xcode sent (see
            // `ZenCODEACPBridge+SessionPersistence.swift`).
            let displayText = Self.promptDisplayText(
                of: modelPrompt,
                removingXcodeContext: prepared.xcodeContextBlocks
            )
            _ = await updateReservedPromptSession(sessionID: turn.sessionID, epoch: turn.epoch, promptID: turn.promptID) { live in
                if case .workflow = purpose {
                    live.activeWorkflowPromptID = turn.promptID
                } else {
                    live.activeWorkflowPromptID = nil
                }
                if let displayText {
                    live.promptDisplayTexts[modelPrompt.trimmingCharacters(in: .whitespacesAndNewlines)] = displayText
                }
            }
            if let prelude {
                await writer.sendSessionUpdate(
                    sessionID: turn.sessionID,
                    update: Self.textChunkJSONUpdate(
                        kind: "agent_message_chunk",
                        text: prelude,
                        messageID: Self.newMessageID()
                    )
                )
            }
            guard let liveCommandSession = await reservedPromptSession(
                sessionID: turn.sessionID,
                epoch: turn.epoch,
                promptID: turn.promptID
            ) else {
                throw CancellationError()
            }
            return .generate(
                prompt: modelPrompt,
                purpose: purpose,
                session: liveCommandSession
            )
        }
    }

    /// The shared chat purpose of an ACP command turn.
    static func chatTurnPurpose(
        for purpose: ACPCommandPromptPurpose,
        session: SessionState
    ) -> ChatTurnPurpose {
        switch purpose {
        case .normal, .implementation:
            return .normal
        case let .workflow(graphID):
            let workflow = session.controller.commandState.activeWorkflow
            return .workflow(
                originalGoal: workflow?.graphID == graphID ? workflow?.goal ?? "" : "",
                graphID: graphID
            )
        case .review:
            return .review
        case .planning:
            return .plan(originalGoal: session.controller.commandState.planBrainstorming?.goal ?? "")
        }
    }

    /// Planner failures keep their established ACP messages on the wire.
    static func acpPromptError(for error: Error) -> Error {
        guard let planningError = error as? ChatPlanGenerationError else {
            return error
        }
        switch planningError {
        case .plannerOutputUnavailable:
            return ACPPlanningCommandError.plannerOutputUnavailable
        case .sessionHistoryUnavailable:
            return ACPPlanningCommandError.sessionHistoryUnavailable
        }
    }

    public static func acpStopReason(_ value: String?) -> String {
        switch value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() {
        case "end_turn", "endturn":
            return "end_turn"
        case "max_tokens", "max_output_tokens", "length":
            return "max_tokens"
        case "max_turn_requests", "tool_round_limit", "too_many_tool_rounds":
            return "max_turn_requests"
        case "refusal", "content_filter", "safety":
            return "refusal"
        case "cancelled", "canceled", "cancel":
            return "cancelled"
        default:
            return "end_turn"
        }
    }
}
