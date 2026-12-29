//
//  TerminalSessionNews.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What a linked session (``TerminalSessionLink``) tells the one that opened
//  it, as it happens, and whether that one started it.
//

import Foundation
import ZenCODERuntime

/// Turns what happens in the session of `chat` into events of its link.
///
/// It reads the published snapshots of the session the terminal runs now, one
/// `/sessions new` or `/sessions load` after the other. The end of a turn of the
/// panel loop is told once the loop closed that turn, when the session said
/// everything it had to say about it.
@ChatSessionActor
final class TerminalSessionNews {
    /// A line of the controller, from when the loop takes it to when it ends.
    private struct Line {
        var replies: [String] = []
        var hasFailed = false
        var isAnswered = false
        var isStopped = false
    }

    private weak var chat: TerminalChat?
    private let client: SessionLinkClient
    /// Every turn is news: the terminal has run none yet.
    private var watch = SessionToolWatch(nil)
    private var snapshots: Task<Void, Never>?
    /// The questions of the startup are news too: the controller opened the
    /// session.
    private var isStarting = true

    /// Who started the turn that the loop runs or ran last.
    private var turnOrigin = TerminalPromptOrigin.local
    private var isTurnRunning = false
    private var isTurnStopped = false
    /// The end of the running turn, until the loop closes it.
    private var turnEnd: SessionToolTurnEnd?
    private var line: Line?
    /// The requests told, each with whether it is work of the controller.
    private var requests: [UUID: Bool] = [:]
    /// The messages that the controller wrote in the shared chat.
    private var controllerMessageIDs: Set<UUID> = []
    /// The agents whose last message from this side is one of those.
    private var controllerAgentIDs: Set<String> = []

    init(chat: TerminalChat, client: SessionLinkClient) {
        self.chat = chat
        self.client = client
    }

    // MARK: - Session

    /// Follows the session the terminal runs now.
    func follow() {
        snapshots?.cancel()
        turnOrigin = .local
        controllerMessageIDs = []
        controllerAgentIDs = []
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
        isStarting = false
    }

    func stop() {
        snapshots?.cancel()
        snapshots = nil
    }

    /// Reads the snapshot as it is now: the stream may bring an older one.
    private func update() {
        guard let incarnation = chat?.currentIncarnation, let snapshot = incarnation.reducer?.snapshot else { return }
        if snapshot.turn.isGenerating, !isTurnRunning {
            // Of the live voice, or of Telegram.
            turnOrigin = .local
        }
        for news in watch.news(in: snapshot) {
            switch news {
            case let .turnEnded(end) where isTurnRunning: turnEnd = end
            case let .turnEnded(end): tell(end, closedBy: nil, in: snapshot)
            case let .request(request): tell(request)
            case .message: break
            }
        }
        let waiting = Set(snapshot.pendingRequests.map(\.id))
        for (id, isWorkOfController) in requests where !waiting.contains(id) {
            requests[id] = nil
            send(.requestEnded, label: "waits no more", text: "", request: id, isWorkOfController: isWorkOfController)
        }
    }

    // MARK: - Turns

    /// The loop is about to run a turn that `origin` started.
    func turnWillStart(from origin: TerminalPromptOrigin) {
        isTurnRunning = true
        isTurnStopped = false
        turnOrigin = origin
        turnEnd = nil
    }

    /// The loop closed the turn with `result`.
    func turnDidEnd(_ result: TerminalChatGenerationResult) {
        update()
        isTurnRunning = false
        guard let end = turnEnd, let snapshot = chat?.currentIncarnation.reducer?.snapshot else { return }
        turnEnd = nil
        let failure: TerminalChatGenerationFailure? = if case let .failure(failure) = result { failure } else { nil }
        // The controller knows of the turn it stopped, not of one that ended first.
        guard failure == nil || !isTurnStopped else { return }
        tell(end, closedBy: failure, in: snapshot)
    }

    private func tell(
        _ end: SessionToolTurnEnd,
        closedBy failure: TerminalChatGenerationFailure?,
        in snapshot: ChatSessionSnapshot
    ) {
        let isStopped = failure?.isCancellation ?? (end.outcome?.status == .cancelled)
        let hasFailed = !isStopped && (failure != nil || end.outcome?.status == .failed)
        var notes = TerminalSessionLink.notes(in: snapshot.log)
        if hasFailed, end.outcome?.status != .failed, let failure {
            // The terminal alone wrote why.
            notes.append(SessionToolQuote.line(failure.message, limit: 300))
        }
        send(
            .turnEnded,
            label: isStopped ? "was stopped" : hasFailed ? "failed" : "finished its turn",
            text: SessionToolNoticeText.turnEnded(end, showsStoppedTurn: isStopped, notes: notes),
            isWorkOfController: turnOrigin == .link
        )
    }

    // MARK: - Lines

    /// The loop took a line of the controller.
    func lineWillStart() {
        line = Line()
    }

    /// The running line answered `notices`; nothing for a line of the user.
    func lineDidAnswer(_ notices: [ChatSessionNotice]) {
        line?.replies += notices.map(ChatSessionNoticeText.text(for:))
        if notices.contains(where: { $0.channel == .failure }) {
            line?.hasFailed = true
        }
    }

    /// The running line, a mention, went to the shared chat, or did not for the
    /// reason `failure`.
    func lineDidMention(failure: String?) {
        line?.replies.append(failure ?? "The message reached the shared chat.")
        line?.hasFailed = failure != nil
    }

    /// The line `text` of the controller ended without a turn.
    func lineDidEndWithoutTurn(_ text: String) {
        guard let line else { return }
        self.line = nil
        guard !line.isStopped else { return }
        // The controller knows of the menu it answered.
        guard !line.isAnswered || line.hasFailed || !SessionToolPrompt.menuCommands.contains(text) else { return }
        send(
            .lineEnded,
            label: "ended \(SessionToolQuote.line(text, limit: 40)) without a turn",
            text: SessionToolNoticeText.lineEnded(text, replies: line.replies),
            isWorkOfController: true
        )
    }

    /// The loop is done with the line it took.
    func lineDidEnd() {
        line = nil
    }

    // MARK: - Requests

    /// The controller answered a request, of its line when no turn runs.
    func controllerDidAnswer() {
        guard !isTurnRunning else { return }
        line?.isAnswered = true
    }

    private func tell(_ request: ChatPendingRequest) {
        guard case .workspaceAccess = request.kind else {
            tellWaiting(request)
            return
        }
        // The terminal may give this one by itself, at once.
        Task(name: "ZenCODE.TUI.session-link-folder-access") { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.tellWaiting(request)
        }
    }

    private func tellWaiting(_ request: ChatPendingRequest) {
        guard let requestHost = chat?.currentIncarnation.pendingRequestHost,
              requestHost.reducer.snapshot.pendingRequests.contains(where: { $0.id == request.id }) else { return }
        let isUserOnly = requestHost.userOnlyRequestIDs.contains(request.id)
        let isWorkOfController = isWorkOfController(request, isUserOnly: isUserOnly)
        requests[request.id] = isWorkOfController
        let title = Self.title(of: request.kind)
        send(
            .request,
            label: isUserOnly ? "waits for you: \(title)" : "asks a question: \(title)",
            text: SessionToolNoticeText.request(request, isUserOnly: isUserOnly, surface: .terminal),
            request: request.id,
            needsUser: isUserOnly,
            isWorkOfController: isWorkOfController
        )
    }

    private func isWorkOfController(_ request: ChatPendingRequest, isUserOnly: Bool) -> Bool {
        guard !isStarting else { return true }
        // Only a turn asks a consent, or a sub-agent that one left at work.
        if case .toolConsent = request.kind { return turnOrigin == .link }
        // A menu that only the user can answer is of a command of the user.
        return !isUserOnly && (isTurnRunning ? turnOrigin == .link : line != nil)
    }

    /// What `kind` asks, in a few words: in quotes when the session wrote them.
    private static func title(of kind: ChatPendingRequest.Kind) -> String {
        switch kind {
        case let .chooseOne(title, _, _), let .chooseMany(title, _, _), let .chooseManyWithFocus(title, _, _, _, _, _):
            SessionToolQuote.line(title, limit: 60)
        case let .readLine(prompt): SessionToolQuote.line(prompt, limit: 60)
        case let .toolConsent(consent): "permission to use \(consent.toolName)"
        case .workspaceAccess: "access to its folder"
        case .pickAttachment, .pickAttachments: "a file to attach"
        }
    }

    // MARK: - Stops

    /// The controller is about to stop what runs.
    func controllerStops() {
        isTurnStopped = isTurnRunning
        line?.isStopped = true
    }

    /// There was nothing to stop: what runs goes on.
    func controllerStoppedNothing() {
        isTurnStopped = false
        line?.isStopped = false
    }

    /// The user is about to stop the turn.
    func userStops() {
        watch.userStopsTurn(of: chat?.currentIncarnation.reducer?.snapshot)
    }

    // MARK: - Shared chat

    /// The controller is about to write the message `id`.
    func controllerWrites(_ id: UUID) {
        controllerMessageIDs.insert(id)
    }

    /// Who starts the turn that `messages` open: the controller when it wrote
    /// one of them, else who started the work that the agents tell of.
    func origin(ofTurnFor messages: [AgentSharedChat.Message]) -> TerminalPromptOrigin {
        if messages.contains(where: { controllerMessageIDs.contains($0.id) }) { return .link }
        return messages.contains { $0.sender.kind == .operator } ? .local : turnOrigin
    }

    /// `messages` are new in the shared chat.
    func sharedChatDidGrow(_ messages: [AgentSharedChat.Message]) {
        for message in messages {
            if message.sender.kind == .operator {
                if controllerMessageIDs.contains(message.id) {
                    controllerAgentIDs.formUnion(message.recipientIDs)
                } else {
                    controllerAgentIDs.subtract(message.recipientIDs)
                }
            }
            for case let .message(message) in watch.news(in: [message]) {
                let isAnswer = message.sender.kind == .agent && controllerAgentIDs.contains(message.sender.id)
                let name = AgentSharedChat.displayName(for: message.sender)
                send(
                    .message,
                    label: "has a message from \(SessionToolQuote.line(name, limit: 60))",
                    text: SessionToolNoticeText.message(message),
                    isWorkOfController: isAnswer || turnOrigin == .link
                )
            }
        }
    }

    // MARK: - Sending

    private func send(
        _ kind: SessionLinkEvent.Kind,
        label: String,
        text: String,
        request: UUID? = nil,
        needsUser: Bool = false,
        isWorkOfController: Bool
    ) {
        // The texts are cut to be read: none is too long for a message.
        try? client.send(SessionLinkEvent(
            kind: kind,
            title: chat?.currentIncarnation.reducer?.snapshot.summary.title,
            label: label,
            text: text,
            request: request?.uuidString.lowercased(),
            needsUser: needsUser,
            isWorkOfController: isWorkOfController
        ))
    }
}
