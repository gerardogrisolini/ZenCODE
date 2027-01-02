//
//  LiveCallSessionObserver.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//
//  What happens in a chat session, as the live call about it is told.
//

import Foundation
import ToolCore

/// Reports what happens in a chat session, whoever asked for it and whatever
/// channel shows it, until it is stopped. An event is handed over at once: the
/// turns, the consents, and the chat never wait for the call.
@ChatSessionActor
final class LiveCallSessionObserver: ChatSessionObserver {
    typealias Report = @Sendable (LiveCallSessionEvent) -> Void

    /// The turn that runs, as far as it was seen.
    private struct Turn {
        /// What the model wrote after the last block that was told.
        var text = ""
        var hasToldBlock = false
        /// The final response came, which only a turn that succeeds has.
        var hasSucceeded = false
        var outcome: DirectAgentTurnOutcome?
    }

    static let unknownFailureReason = "The turn ended with an error. The chat shows what is known about it."

    private let report: Report
    private weak var session: ChatSessionController?
    private var consents: (authorizer: ChatToolConsentAuthorizer, observerID: UUID)?
    private var turn: Turn?

    nonisolated init(report: @escaping Report) {
        self.report = report
    }

    // MARK: - Lifetime

    /// In one step, so that no event is missed or told twice. The session is not
    /// retained. A turn that is running is told too.
    func start(on session: ChatSessionController) {
        self.session = session
        session.addObserver(self)
        observeConsents(of: session.sessionID, on: session.authorizer)
        if session.runningTurn?.isPresented == true {
            turn = Turn()
            report(.turnStarted(requestID: nil))
        }
    }

    /// Returns once the task that calls it is cancelled and nothing more is
    /// reported.
    func stopWhenCancelled() async {
        // It gives nothing, and ends with the task.
        var silence = AsyncStream<Never> { _ in }.makeAsyncIterator()
        _ = await silence.next()
        session?.removeObserver(self)
        stopObservingConsents()
    }

    /// Consents are told from where they are asked for, by the name of the tool.
    private func observeConsents(of sessionID: String, on authorizer: ChatToolConsentAuthorizer) {
        stopObservingConsents()
        let observerID = authorizer.addConsentObserver(sessionID: sessionID) { [report] toolName in
            report(.consentPending(toolName: toolName))
        }
        consents = (authorizer, observerID)
    }

    private func stopObservingConsents() {
        if let consents {
            consents.authorizer.removeConsentObserver(consents.observerID)
        }
        consents = nil
    }

    // MARK: - Turn

    func turnWillStart(_ request: ChatTurnRequest) async {
        // A live model speaks by itself. A turn that was joined started already.
        guard !request.isLiveVoice, turn == nil else { return }
        turn = Turn()
        report(.turnStarted(requestID: request.spokenRequest?.id))
    }

    func presentAssistantContent(_ content: String) async {
        turn?.text += content
    }

    func presentToolCallStarted(_ toolCall: DirectAgentToolCall) async {
        endBlock()
        reportMessage(of: toolCall)
    }

    func turnWillContinueAutomatically() async {
        endBlock()
    }

    func presentTurnEnded(_ outcome: DirectAgentTurnOutcome) async {
        turn?.outcome = outcome
    }

    func spokenRequestWasNotRead(_ request: ChatSpokenRequest, outcome: ChatSpokenRequestOutcome) async {
        report(.requestReturned(requestID: request.id, outcome: outcome))
    }

    func presentFinalResponse(_ response: DirectAgentResponse) async {
        guard let turn else { return }
        self.turn?.hasSucceeded = true
        // The response repeats the blocks before the last one. When none was told,
        // it has more than what was seen: the plan of a turn that plans, and the
        // beginning of a turn that was joined.
        let response = turn.hasToldBlock ? nil : response.text.nilIfBlank
        if let answer = response ?? turn.text.nilIfBlank {
            report(.finalAnswer(answer))
        }
    }

    func turnWillFinish() async {
        guard let turn else { return }
        // The task that runs the turn is the one that the user cancels.
        endTurn(end(of: turn, isCancelled: Task.isCancelled))
    }

    /// The controller runs another session from now on.
    func sessionDidChange(sessionID: String) async {
        endTurn(.stoppedByUser)
        if let consents {
            observeConsents(of: sessionID, on: consents.authorizer)
        }
    }

    /// What the model wrote before it goes on working.
    private func endBlock() {
        guard let text = turn?.text.nilIfBlank else { return }
        turn?.text = ""
        turn?.hasToldBlock = true
        report(.textBlock(text))
    }

    private func endTurn(_ end: LiveCallSessionEvent.TurnEnd) {
        guard turn != nil else { return }
        turn = nil
        report(.turnEnded(end))
    }

    private func end(of turn: Turn, isCancelled: Bool) -> LiveCallSessionEvent.TurnEnd {
        if turn.hasSucceeded {
            return .completed
        }
        if isCancelled || turn.outcome?.status == .cancelled {
            return .stoppedByUser
        }
        let message = turn.outcome?.status == .failed ? turn.outcome?.message : nil
        return .failed(reason: message ?? Self.unknownFailureReason)
    }

    // MARK: - Messages

    /// A sub-agent writes to the user also while no turn runs.
    func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async {
        if case .started = event.lifecycle {
            reportMessage(of: event.toolCall)
        }
    }

    /// Told when the call starts: one that waits for the reply of the user ends
    /// only with it.
    private func reportMessage(of toolCall: DirectAgentToolCall) {
        if let text = DirectSubAgentRuntime.messageToOperator(toolCall)?.nilIfBlank {
            report(.operatorMessage(text))
        }
    }
}
