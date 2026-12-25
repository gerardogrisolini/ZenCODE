//
//  ACPTurnReply.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// How the client is told of a `session/prompt` turn: the one difference
/// between the two versions of ACP. The turn itself — what is prepared, where
/// the prompt is routed, what is generated and presented — is the same.
enum ACPTurnReply: Sendable {
    /// ACP v1: the request `requestID` is answered when the turn ends, with its
    /// stop reason or with the error it failed with.
    case completion(requestID: JSONValue?)
    /// ACP v2: the request is answered when its message is inserted in the
    /// conversation, once the turn is prepared. From then on the turn is the
    /// session's foreground work, and its end is the session's idle state:
    /// never an error of the request, which was already answered.
    case insertion(queuedPromptID: UUID, messageID: String)

    /// Records the text the model receives for the inserted message, so a
    /// history that holds it knows its id.
    func recordModelPrompt(_ prompt: String, in userMessages: inout ACPUserMessageLedger) {
        guard case let .insertion(_, messageID) = self else { return }
        userMessages.setModelPrompt(prompt, forMessageID: messageID)
    }
}

extension ZenCODEACPBridge {
    /// Accepts a turn that is prepared: nothing refuses its prompt any more.
    ///
    /// In ACP v2 the message is inserted here, in one synchronous step with the
    /// end of its place in the queue and with the start of the foreground work.
    /// A `session/cancel` that comes before that step finds the prompt in the
    /// queue and drops it; one that comes after it finds foreground work to
    /// cancel, and the request still succeeds. Throws when the prompt was
    /// dropped, and then somebody else answered it.
    ///
    /// An ACP v1 client is told nothing here: the bridge only follows whom the
    /// turn waits for (``followForegroundWork(of:)``).
    func acceptPromptTurn(_ turn: ACPPromptTurn) async throws {
        guard case let .insertion(queuedPromptID, _) = turn.reply else {
            followForegroundWork(of: turn)
            return
        }
        // A turn from Telegram whose cancellation released the reservation may
        // still be winding down.
        await waitForForeground {
            !promptQueue.contains(queuedPromptID) || isForegroundFree(turn.sessionID)
        }
        guard let session = liveSession(id: turn.sessionID, epoch: turn.epoch),
              let prompt = promptQueue.take(queuedPromptID) else {
            throw CancellationError()
        }
        var activity = session.activity
        _ = activity.begin(turn.promptID)
        sessions[turn.sessionID]?.activity = activity
        sessions[turn.sessionID]?.userMessages.insert(
            messageID: prompt.messageID,
            idempotencyKey: prompt.idempotencyKey
        )
        await writeInsertion(of: prompt, states: [activity.update])
    }

    /// Writes the insertion of `prompt`, in its place among the states of the
    /// session: the answer of its requests, the message, and then `states`. The
    /// place is taken before the first suspension.
    func writeInsertion(of prompt: ACPPromptQueue.Prompt, states: [JSONValue]) async {
        let sessionID = prompt.session.sessionID
        await writeInActivityOrder(sessionID: sessionID, epoch: prompt.session.epoch) { writer in
            for requestID in prompt.requestIDs {
                await writer.sendResultIfRequest(id: requestID, result: Self.promptResult(messageID: prompt.messageID))
            }
            await writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("user_message"),
                "messageId": .string(prompt.messageID),
                "content": prompt.content,
            ]))
            for state in states {
                await writer.sendSessionUpdate(sessionID: sessionID, update: state)
            }
        }
    }

    /// Ends an accepted turn with its `outcome`, and releases its reservation.
    ///
    /// Whatever the turn changed of the session's graph reaches the client
    /// first: an update the client receives after the end of the turn, or after
    /// a `cancelled` one, is one ACP expects the agent to have sent before. So is
    /// the end of the agents that stop with the turn, whose tasks are in that
    /// graph.
    func endPromptTurn(_ turn: ACPPromptTurn, _ outcome: ACPPromptTurnOutcome) async throws {
        await waitForStoppedAgents(sessionID: turn.sessionID, epoch: turn.epoch)
        switch turn.reply {
        case let .completion(requestID):
            updateLiveSession(id: turn.sessionID, epoch: turn.epoch) { live in
                _ = live.activity.end(turn.promptID, Self.activityStop(for: outcome))
            }
            switch outcome {
            case let .stopped(stopReason):
                await publishTaskGraphPlan(sessionID: turn.sessionID, epoch: turn.epoch)
                await sendStopReason(id: requestID, stopReason)
                await releasePromptTurn(turn)
            case let .failed(error):
                // The caller answers it, once the reservation is released.
                await abandonPromptTurn(turn)
                throw error
            }
        case .insertion:
            await publishTaskGraphPlan(sessionID: turn.sessionID, epoch: turn.epoch)
            await endForegroundWork(
                turn.promptID,
                sessionID: turn.sessionID,
                epoch: turn.epoch,
                stop: Self.activityStop(for: outcome),
                toolCalls: turn.presentedToolCalls
            )
            await releasePromptTurn(turn)
        }
    }

    /// The result of an ACP v2 `session/prompt` whose message is `messageID`.
    static func promptResult(messageID: String) -> JSONValue {
        .object(["messageId": .string(messageID)])
    }

    /// Why the foreground work of a turn that ended with `outcome` stopped.
    static func activityStop(for outcome: ACPPromptTurnOutcome) -> ACPSessionActivity.Stop {
        switch outcome {
        case let .stopped(stopReason):
            .reason(stopReason)
        case let .failed(error as ACPError):
            .error(code: error.code, message: error.message, data: error.data)
        case .failed(is CancellationError):
            .cancelled
        case let .failed(error):
            .error(code: -32603, message: error.localizedDescription, data: nil)
        }
    }
}
