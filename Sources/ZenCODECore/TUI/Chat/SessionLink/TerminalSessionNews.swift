//
//  TerminalSessionNews.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What a linked session (``TerminalSessionLink``) tells the one that opened
//  it: what ``SessionToolNews`` makes of the session the terminal runs.
//

import Foundation
import ZenCODERuntime

/// Sends what happens in the session of `chat` as events of its link.
///
/// It reads the published snapshots of the session the terminal runs now, one
/// `/sessions new` or `/sessions load` after the other. The panel loop tells it
/// about its turns and lines.
@ChatSessionActor
final class TerminalSessionNews {
    private weak var chat: TerminalChat?
    private let client: SessionLinkClient
    private var tracker = SessionToolNews(surface: .terminal)
    private var snapshots: Task<Void, Never>?

    init(chat: TerminalChat, client: SessionLinkClient) {
        self.chat = chat
        self.client = client
    }

    private var snapshot: ChatSessionSnapshot? {
        chat?.currentIncarnation.reducer?.snapshot
    }

    private var userOnlyRequestIDs: Set<UUID> {
        chat?.currentIncarnation.pendingRequestHost?.userOnlyRequestIDs ?? []
    }

    // MARK: - Session

    /// Follows the session the terminal runs now.
    func follow() {
        snapshots?.cancel()
        tracker.followNewSession()
        update()
        guard let reducer = chat?.currentIncarnation.reducer else { return }
        let stream = reducer.snapshots()
        snapshots = Task(name: "ZenCODE.TUI.session-link-news") { [weak self] in
            for await _ in stream {
                guard !Task.isCancelled, let self else { return }
                update()
            }
        }
    }

    func startupDidEnd() {
        tracker.startupDidEnd()
    }

    func stop() {
        snapshots?.cancel()
        snapshots = nil
    }

    /// Reads the snapshot as it is now: the stream may bring an older one.
    private func update() {
        guard let snapshot else { return }
        deliver(tracker.update(from: snapshot, userOnlyRequestIDs: userOnlyRequestIDs))
    }

    // MARK: - Turns

    /// Whether the controller started the last turn
    /// (``SessionToolNews/isTurnOfController``).
    var isTurnOfController: Bool {
        tracker.isTurnOfController
    }

    /// The loop is about to run a turn that `origin` started.
    func turnWillStart(from origin: TerminalPromptOrigin) {
        tracker.turnWillStart(isWorkOfController: origin == .link)
    }

    /// The loop closed the turn with `result`.
    func turnDidEnd(_ result: TerminalChatGenerationResult) {
        let failure: (message: String, isCancellation: Bool)? = if case let .failure(failure) = result {
            (failure.message, failure.isCancellation)
        } else {
            nil
        }
        deliver(tracker.turnDidEnd(failure: failure, in: snapshot, userOnlyRequestIDs: userOnlyRequestIDs))
    }

    // MARK: - Lines

    /// The loop took a line of the controller.
    func lineWillStart() {
        tracker.lineWillStart()
    }

    /// The running line answered `notices`; nothing for a line of the user.
    func lineDidAnswer(_ notices: [ChatSessionNotice]) {
        tracker.lineDidReply(
            notices.map(ChatSessionNoticeText.text(for:)),
            isFailure: notices.contains { $0.channel == .failure }
        )
    }

    /// The running line, a mention, went to the shared chat, or did not for the
    /// reason `failure`.
    func lineDidMention(failure: String?) {
        tracker.lineDidMention(failure: failure)
    }

    /// The running line was not taken, for the reason `failure`.
    func lineDidNotRun(_ failure: String) {
        tracker.lineDidReply([failure], isFailure: true)
    }

    /// The line `text` of the controller ended without a turn.
    func lineDidEndWithoutTurn(_ text: String) {
        send(tracker.lineDidEndWithoutTurn(text, title: snapshot?.summary.title))
    }

    /// The loop is done with the line it took.
    func lineDidEnd() {
        tracker.lineDidEnd()
    }

    // MARK: - Requests

    /// The controller answered a request.
    func controllerDidAnswer() {
        tracker.controllerDidAnswer()
    }

    private func tellWaiting(_ request: ChatPendingRequest) {
        guard let requestHost = chat?.currentIncarnation.pendingRequestHost else { return }
        send(tracker.event(
            forWaiting: request,
            in: requestHost.reducer.snapshot,
            userOnlyRequestIDs: requestHost.userOnlyRequestIDs
        ))
    }

    // MARK: - Stops

    /// The controller is about to stop what runs.
    func controllerStops() {
        tracker.controllerStops()
    }

    /// There was nothing to stop: what runs goes on.
    func controllerStoppedNothing() {
        tracker.controllerStoppedNothing()
    }

    /// The user is about to stop the turn.
    func userStops() {
        tracker.userStopsTurn(of: snapshot)
    }

    // MARK: - Shared chat

    /// The controller is about to write the message `id`.
    func controllerWrites(_ id: UUID) {
        tracker.controllerWrites(id)
    }

    /// Who starts the turn that `messages` open.
    func origin(ofTurnFor messages: [AgentSharedChat.Message]) -> TerminalPromptOrigin {
        tracker.isWorkOfController(turnFor: messages) ? .link : .local
    }

    /// `messages` are new in the shared chat.
    func sharedChatDidGrow(_ messages: [AgentSharedChat.Message]) async {
        guard let chat else { return }
        let participants = await chat.sessionRunner.sharedChatParticipants(rootSessionID: chat.sessionID)
        let events = tracker.sharedChatDidGrow(
            messages,
            participants: Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) }),
            title: snapshot?.summary.title
        )
        for event in events {
            send(event)
        }
    }

    // MARK: - Sending

    private func deliver(_ update: SessionToolNews.Update) {
        for event in update.events {
            send(event)
        }
        for request in update.folderAccessRequests {
            // The terminal may give this one by itself, at once.
            Task(name: "ZenCODE.TUI.session-link-folder-access") { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.tellWaiting(request)
            }
        }
    }

    private func send(_ event: SessionToolEvent?) {
        guard let event else { return }
        // The texts the model reads are cut, and a message of the shared chat,
        // whole, has at most 48,000 bytes: none is too long for a frame of the
        // link, which holds 1 MiB.
        try? client.send(event)
    }
}
