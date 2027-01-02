//
//  TerminalChat+Models.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

enum TerminalSubmittedLineAction {
    case continueChat
    case exitChat
    case runPrompt(String)
    case runHiddenPrompt(String, purpose: ChatTurnPurpose)
    case prefillPrompt(String)
}

struct TerminalPromptAttempt: Sendable {
    let prompt: String
    let attachments: [AgentRuntimeAttachment]
    let origin: TerminalPromptOrigin
    let locksResponseLanguage: Bool
    let purpose: ChatTurnPurpose
}

struct TerminalChatGenerationFailure: Sendable {
    let message: String
    let isCancellation: Bool
    let origin: TerminalPromptOrigin
    let fileChangeSummary: TurnFileChangeSummary?

    init(
        message: String,
        isCancellation: Bool,
        origin: TerminalPromptOrigin,
        fileChangeSummary: TurnFileChangeSummary?
    ) {
        self.message = message
        self.isCancellation = isCancellation
        self.origin = origin
        self.fileChangeSummary = fileChangeSummary
    }

    init(
        error: Error,
        origin: TerminalPromptOrigin
    ) {
        let runError = error as? TerminalChatGenerationRunError
        let underlying = runError?.underlying ?? error
        let isCancellation = underlying is CancellationError
        self.init(
            message: underlying.localizedDescription,
            isCancellation: isCancellation,
            origin: origin,
            fileChangeSummary: runError?.fileChangeSummary
        )
    }
}

struct TerminalChatGenerationSuccess: Sendable {
    let response: DirectAgentResponse
    let origin: TerminalPromptOrigin
    let fileChangeSummary: TurnFileChangeSummary?
    let automaticallyCompletedPlan: TerminalSessionPlan?
    /// The turn's answer: the text of its last assistant block, or the
    /// response's text when no content streamed.
    let finalAssistantContent: String
    /// Whether the terminal already shows the answer, streamed while it was
    /// generated or rendered by the catch-up of a turn it adopted (then
    /// `finalAssistantContent` is empty): the end of the turn does not write it
    /// again.
    let isFinalAssistantContentPresented: Bool
}

struct TerminalChatGenerationRunError: Error, Sendable {
    let underlying: Error
    let fileChangeSummary: TurnFileChangeSummary?
}

/// Where a prompt the terminal runs came from. A prompt from Telegram is not
/// one of them: it runs through the session host, by the slot's Telegram
/// channel, never through the terminal's loop.
enum TerminalPromptOrigin: Sendable, Equatable {
    case local
    /// The session that opened this one (``TerminalSessionLink``).
    case link
    /// The terminal itself, for what happened in the sessions this one opened
    /// (``TerminalSessionTools``). The prompt is hidden.
    case notice
    /// The user, by voice, through the model of a `/live` call. It was heard,
    /// not typed: it is never a command, and mentions nobody.
    case live(ChatSpokenRequest)

    /// The request of a ``live(_:)`` prompt.
    var spokenRequest: ChatSpokenRequest? {
        guard case let .live(request) = self else { return nil }
        return request
    }
}

enum TerminalChatGenerationResult: Sendable {
    case success(TerminalChatGenerationSuccess)
    case failure(TerminalChatGenerationFailure)

    var origin: TerminalPromptOrigin {
        switch self {
        case let .success(success): success.origin
        case let .failure(failure): failure.origin
        }
    }
}

enum TerminalChatRuntimeEvent: Sendable {
    case input(TerminalPromptInputEvent)
    case generationCompleted(TerminalChatGenerationResult)
    case startNextQueuedPrompt
    /// The live voice controller started (`true`) or stopped (`false`)
    /// speaking an answer.
    case voiceSpeakingChanged(Bool)
    /// The originating room remains attached while the event waits in the
    /// terminal queue. A session command can rebind the live observation before
    /// an already-enqueued event is consumed.
    case sharedChatMessages(roomID: String, messages: [AgentSharedChat.Message])
    case sharedChatParticipantsChanged(roomID: String)
    /// An observation ended without the TUI cancelling it. Its UUID prevents a
    /// late termination from a retired stream rebinding the current one.
    case sharedChatObservationEnded(roomID: String, observationID: UUID)
    /// The status-bar resize transaction closed the open reader, which the new
    /// geometry left without a payload row, before repainting. The runtime
    /// loop owns the matching input/read-buffer state.
    case sharedChatReaderCollapsed(observationID: UUID?)
    /// The Core coordinator authorised exactly one synthetic coordinator turn.
    case sharedChatAutoTrigger(AgentSharedChatAutoTrigger)
    /// Notices of the sessions this one opened are ready to be told
    /// (``TerminalSessionTools``): it only wakes the loop, which looks for them
    /// after every event.
    case sessionNoticesReady
    /// Messages of the shared chats of the sessions this one guides wait for
    /// the reader (``TerminalSessionTools``): it only wakes the loop, which
    /// takes them all. It belongs to no room of this session, so a new or
    /// loaded one keeps the later ones coming.
    case guidedSharedChatReady

    /// `nil` for ordinary terminal work. Shared-chat events must be compared
    /// against the currently observed room before rendering or starting work:
    /// cancellation of an old observation cannot retract events it already
    /// placed in the FIFO queue.
    var sharedChatRoomID: String? {
        switch self {
        case let .sharedChatMessages(roomID, _),
             let .sharedChatParticipantsChanged(roomID),
             let .sharedChatObservationEnded(roomID, _):
            roomID
        case let .sharedChatAutoTrigger(trigger):
            trigger.roomID
        case .input,
             .generationCompleted,
             .startNextQueuedPrompt,
             .voiceSpeakingChanged,
             .sharedChatReaderCollapsed,
             .sessionNoticesReady,
             .guidedSharedChatReady:
            nil
        }
    }

    /// An event is consumable only while both the observation and the terminal
    /// session still name its room. This deliberately makes a queued event from
    /// an observer that has not yet been rebound stale after `/new` or
    /// `/resume`.
    func belongsToActiveSharedChatRoom(
        observedRoomID: String,
        sessionID: String
    ) -> Bool {
        sharedChatRoomID == observedRoomID && observedRoomID == sessionID
    }
}
