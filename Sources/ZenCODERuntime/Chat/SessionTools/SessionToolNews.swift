//
//  SessionToolNews.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What a guided session tells the one that guides it, the controller, as it
//  happens, and whether the controller started it.
//

import Foundation

/// Turns what happens in a guided session into the events (``SessionToolEvent``)
/// its controller reads. The host of the session keeps one for it, tells it what
/// happens there, and delivers what the methods return, in order.
///
/// It reads the published snapshots of the session. The end of a turn that the
/// channel of the host runs, from ``turnWillStart(isWorkOfController:)``, is
/// told once the channel closed that turn, when the session said everything it
/// had to say about it.
public struct SessionToolNews: Sendable {
    /// What a snapshot brought.
    public typealias Update = (events: [SessionToolEvent], folderAccessRequests: [ChatPendingRequest])

    /// A line of the controller, from when the session takes it to when it ends.
    private struct Line {
        var replies: [String] = []
        var hasFailed = false
        /// The answers of the controller that its requests took.
        var answers = 0
        var isStopped = false
    }

    private let surface: SessionToolSurface
    private var watch: SessionToolWatch
    /// The questions of the startup are news too: the controller opened the
    /// session.
    private var isStarting: Bool

    /// Whether the controller started the turn that the channel runs or ran
    /// last. Only then is a question the session waits for work of the
    /// controller, so that a plain line of it may answer it.
    public private(set) var isTurnOfController = false
    private var isTurnRunning = false
    private var isTurnStopped = false
    /// The end of the running turn, until the channel closes it.
    private var turnEnd: SessionToolTurnEnd?
    private var line: Line?
    /// The requests told, each with whether it is work of the controller.
    private var requests: [UUID: Bool] = [:]
    /// The messages that the controller wrote in the shared chat.
    private var controllerMessageIDs: Set<UUID> = []
    /// The agents whose last message from this side is one of those.
    private var controllerAgentIDs: Set<String> = []

    /// - Parameters:
    ///   - surface: Where the session is for its user.
    ///   - snapshot: `nil`, the default, for a session the controller has just
    ///     opened: every turn of it is news, and what it asks until
    ///     ``startupDidEnd()`` is work of the controller. For a session that was
    ///     already open, its state now: only what follows is news.
    public init(surface: SessionToolSurface, snapshot: ChatSessionSnapshot? = nil) {
        self.surface = surface
        watch = SessionToolWatch(snapshot)
        isStarting = snapshot == nil
    }

    // MARK: - Session

    /// The host runs another session in the same place from now on: the turn and
    /// the messages of the controller were of the one before.
    public mutating func followNewSession() {
        isTurnOfController = false
        controllerMessageIDs = []
        controllerAgentIDs = []
    }

    public mutating func startupDidEnd() {
        isStarting = false
    }

    /// What is news in `snapshot`, the session as it is now.
    ///
    /// A request for access to its folder is not among the events: the host may
    /// grant it by itself, at once. Tell each of those a moment later with
    /// ``event(forWaiting:in:userOnlyRequestIDs:)``.
    ///
    /// - Parameter userOnlyRequestIDs: The requests that only the user can answer.
    public mutating func update(from snapshot: ChatSessionSnapshot, userOnlyRequestIDs: Set<UUID>) -> Update {
        if snapshot.turn.isGenerating, !isTurnRunning {
            // Of the live voice, or of Telegram.
            isTurnOfController = false
        }
        var update: Update = ([], [])
        for news in watch.news(in: snapshot) {
            switch news {
            case let .turnEnded(end) where isTurnRunning: turnEnd = end
            case let .turnEnded(end): update.events.append(event(of: end, failure: nil, in: snapshot))
            case let .request(request):
                if case .workspaceAccess = request.kind {
                    update.folderAccessRequests.append(request)
                } else if let event = event(
                    forWaiting: request,
                    in: snapshot,
                    userOnlyRequestIDs: userOnlyRequestIDs
                ) {
                    update.events.append(event)
                }
            case .message: break
            }
        }
        let waiting = Set(snapshot.pendingRequests.map(\.id))
        for (id, isWorkOfController) in requests where !waiting.contains(id) {
            requests[id] = nil
            update.events.append(event(
                .requestEnded,
                title: snapshot.summary.title,
                label: "waits no more",
                text: "",
                request: id,
                isWorkOfController: isWorkOfController
            ))
        }
        return update
    }

    // MARK: - Turns

    /// The channel is about to run a turn.
    public mutating func turnWillStart(isWorkOfController: Bool) {
        isTurnRunning = true
        isTurnStopped = false
        isTurnOfController = isWorkOfController
        turnEnd = nil
    }

    /// The channel closed its turn, with `failure` when it saw it fail or stop.
    /// What is news in `snapshot`, read now, comes first: no call of
    /// ``update(from:userOnlyRequestIDs:)`` is needed before.
    public mutating func turnDidEnd(
        failure: (message: String, isCancellation: Bool)?,
        in snapshot: ChatSessionSnapshot?,
        userOnlyRequestIDs: Set<UUID>
    ) -> Update {
        var update: Update = snapshot.map {
            self.update(from: $0, userOnlyRequestIDs: userOnlyRequestIDs)
        } ?? ([], [])
        isTurnRunning = false
        guard let end = turnEnd, let snapshot else { return update }
        turnEnd = nil
        // The controller knows of the turn it stopped, not of one that ended first.
        guard failure == nil || !isTurnStopped else { return update }
        update.events.append(event(of: end, failure: failure, in: snapshot))
        return update
    }

    private func event(
        of end: SessionToolTurnEnd,
        failure: (message: String, isCancellation: Bool)?,
        in snapshot: ChatSessionSnapshot
    ) -> SessionToolEvent {
        let isStopped = failure?.isCancellation ?? (end.outcome?.status == .cancelled)
        let hasFailed = !isStopped && (failure != nil || end.outcome?.status == .failed)
        var notes = SessionToolFacts.notes(in: snapshot.log)
        if hasFailed, end.outcome?.status != .failed, let failure {
            // The channel alone wrote why.
            notes.append(SessionToolQuote.line(failure.message, limit: 300))
        }
        return event(
            .turnEnded,
            title: snapshot.summary.title,
            label: isStopped ? "was stopped" : hasFailed ? "failed" : "finished its turn",
            text: SessionToolNoticeText.turnEnded(end, showsStoppedTurn: isStopped, notes: notes),
            isWorkOfController: isTurnOfController
        )
    }

    // MARK: - Lines

    /// The session took a line of the controller.
    public mutating func lineWillStart() {
        line = Line()
    }

    /// The running line was answered with `texts`; nothing for a line of the user.
    public mutating func lineDidReply(_ texts: [String], isFailure: Bool) {
        line?.replies += texts
        if isFailure {
            line?.hasFailed = true
        }
    }

    /// The running line, a mention, went to the shared chat, or did not for the
    /// reason `failure`.
    public mutating func lineDidMention(failure: String?) {
        lineDidReply([failure ?? "The message reached the shared chat."], isFailure: failure != nil)
    }

    /// The line `text` of the controller ended without a turn.
    public mutating func lineDidEndWithoutTurn(_ text: String, title: String?) -> SessionToolEvent? {
        guard let line else { return nil }
        self.line = nil
        guard !line.isStopped else { return nil }
        // The controller knows of the menu it answered.
        guard line.answers == 0 || line.hasFailed || !SessionToolPrompt.menuCommands.contains(text) else { return nil }
        return event(
            .lineEnded,
            title: title,
            label: "ended \(SessionToolQuote.line(text, limit: 40)) without a turn",
            text: SessionToolNoticeText.lineEnded(text, replies: line.replies),
            isWorkOfController: true
        )
    }

    /// The session is done with the line it took.
    public mutating func lineDidEnd() {
        line = nil
    }

    /// The user took the queued line `text` of the controller out of the queue:
    /// it never runs. The running line is another one, and stays as it is.
    public func lineWasRemoved(_ text: String, title: String?) -> SessionToolEvent {
        event(
            .lineEnded,
            title: title,
            label: "will not run \(SessionToolQuote.line(text, limit: 40)): the user removed it from the queue",
            text: SessionToolNoticeText.lineRemoved(text),
            isWorkOfController: true
        )
    }

    // MARK: - Requests

    /// The controller answered a request, of its line when no turn runs.
    public mutating func controllerDidAnswer() {
        guard !isTurnRunning else { return }
        line?.answers += 1
    }

    /// The request did not take the last answer: someone answered it first.
    /// The answers taken before still count.
    public mutating func controllerAnsweredNothing() {
        guard !isTurnRunning else { return }
        line?.answers -= 1
    }

    /// The event of `request`, or `nil` when it does not wait in `snapshot`.
    public mutating func event(
        forWaiting request: ChatPendingRequest,
        in snapshot: ChatSessionSnapshot,
        userOnlyRequestIDs: Set<UUID>
    ) -> SessionToolEvent? {
        guard snapshot.pendingRequests.contains(where: { $0.id == request.id }) else { return nil }
        let isUserOnly = userOnlyRequestIDs.contains(request.id)
        let isWorkOfController = isWorkOfController(request, isUserOnly: isUserOnly)
        requests[request.id] = isWorkOfController
        let title = Self.title(of: request.kind)
        return event(
            .request,
            title: snapshot.summary.title,
            label: isUserOnly ? "waits for you: \(title)" : "asks a question: \(title)",
            text: SessionToolNoticeText.request(request, isUserOnly: isUserOnly, surface: surface),
            request: request.id,
            needsUser: isUserOnly,
            isWorkOfController: isWorkOfController,
            userRequest: isUserOnly && isWorkOfController ? SessionToolUserRequest(request) : nil
        )
    }

    private func isWorkOfController(_ request: ChatPendingRequest, isUserOnly: Bool) -> Bool {
        guard !isStarting else { return true }
        // Only a turn asks a consent, or a sub-agent that one left at work.
        if case .toolConsent = request.kind { return isTurnOfController }
        // A menu that only the user can answer is of a command of the user.
        return !isUserOnly && (isTurnRunning ? isTurnOfController : line != nil)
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
    public mutating func controllerStops() {
        isTurnStopped = isTurnRunning
        line?.isStopped = true
    }

    /// There was nothing to stop: what runs goes on.
    public mutating func controllerStoppedNothing() {
        isTurnStopped = false
        line?.isStopped = false
    }

    /// The user is about to stop the turn that `snapshot` shows.
    public mutating func userStopsTurn(of snapshot: ChatSessionSnapshot?) {
        watch.userStopsTurn(of: snapshot)
    }

    // MARK: - Shared chat

    /// The controller is about to write the message `id`.
    public mutating func controllerWrites(_ id: UUID) {
        controllerMessageIDs.insert(id)
    }

    /// Whether the turn that `messages` open is work of the controller: it is
    /// when the controller wrote one of them, and else as the work that the
    /// agents tell of.
    public func isWorkOfController(turnFor messages: [AgentSharedChat.Message]) -> Bool {
        if messages.contains(where: { controllerMessageIDs.contains($0.id) }) { return true }
        return messages.contains { $0.sender.kind == .operator } ? false : isTurnOfController
    }

    /// `messages` are new in the shared chat, whose participants are
    /// `participants`, keyed by identifier. Each one not told yet is an event.
    public mutating func sharedChatDidGrow(
        _ messages: [AgentSharedChat.Message],
        participants: [String: AgentSharedChat.Participant],
        title: String?
    ) -> [SessionToolEvent] {
        var events: [SessionToolEvent] = []
        for message in messages {
            if message.sender.kind == .operator {
                if controllerMessageIDs.contains(message.id) {
                    controllerAgentIDs.formUnion(message.recipientIDs)
                } else {
                    controllerAgentIDs.subtract(message.recipientIDs)
                }
            }
            for case let .message(message) in watch.news(in: [message]) {
                events.append(event(of: message, participants: participants, title: title))
            }
        }
        return events
    }

    private func event(
        of message: AgentSharedChat.Message,
        participants: [String: AgentSharedChat.Participant],
        title: String?
    ) -> SessionToolEvent {
        let chat = SessionToolChatMessage(
            message: message,
            route: SharedChatMessageLabel.route(for: message, participantMap: participants)
        )
        let name = SessionToolQuote.line(AgentSharedChat.displayName(for: message.sender), limit: 60)
        let isToUser = message.sender.kind != .operator
            && message.recipientIDs.contains(where: AgentSharedChat.isOperatorIdentifier)
        guard isToUser else {
            return event(
                .chat,
                title: title,
                label: "has a chat message from \(name)",
                text: SessionToolNoticeText.chat(message, route: chat.route),
                // The model knows what the controller wrote.
                isWorkOfController: isTurnOfController && !controllerMessageIDs.contains(message.id),
                chat: chat
            )
        }
        let isAnswer = message.sender.kind == .agent && controllerAgentIDs.contains(message.sender.id)
        return event(
            .message,
            title: title,
            label: "has a message from \(name)",
            text: SessionToolNoticeText.message(message),
            isWorkOfController: isAnswer || isTurnOfController,
            chat: chat
        )
    }

    // MARK: - Events

    private func event(
        _ kind: SessionToolEvent.Kind,
        title: String?,
        label: String,
        text: String,
        request: UUID? = nil,
        needsUser: Bool = false,
        isWorkOfController: Bool,
        chat: SessionToolChatMessage? = nil,
        userRequest: SessionToolUserRequest? = nil
    ) -> SessionToolEvent {
        SessionToolEvent(
            kind: kind,
            title: title,
            label: label,
            text: text,
            request: request?.uuidString.lowercased(),
            needsUser: needsUser,
            isWorkOfController: isWorkOfController,
            chat: chat,
            userRequest: userRequest
        )
    }
}
