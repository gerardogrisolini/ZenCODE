//
//  SessionToolEvent.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The news of a guided session for the one that guides it, which waits for no
//  answer. What it says is composed by ``SessionToolNews``, and what the guiding
//  session is told of it by ``SessionToolNotices``.
//

/// A message of the shared chat of a guided session, as its operator reads it
/// there.
public struct SessionToolChatMessage: Codable, Sendable, Equatable {
    public let message: AgentSharedChat.Message
    /// Who wrote it, when, and to whom
    /// (``SharedChatMessageLabel/route(for:participantMap:timeZone:)``), made in
    /// the guided session: only it knows the names of the participants.
    public let route: String

    public init(message: AgentSharedChat.Message, route: String) {
        self.message = message
        self.route = route
    }
}

/// Something that happened in a guided session. A terminal sends it to the `zen`
/// that opened it on their link, so its keys and raw values are a wire format.
public struct SessionToolEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// A turn ended.
        case turnEnded
        /// A line that the controller sent ended without a turn.
        case lineEnded
        /// A request now waits for an answer.
        case request
        /// The request ``SessionToolEvent/request`` no longer waits.
        case requestEnded
        /// A message to the user in the shared chat.
        case message
        /// A message of the shared chat that is not to the user.
        case chat
    }

    public let kind: Kind
    /// The title of the session, once it has one.
    public let title: String?
    /// The news in a few words, for the line the controller shows.
    public let label: String
    /// The news as the model of the controller reads it.
    public let text: String
    /// The id of the request, for ``Kind/request`` and ``Kind/requestEnded``.
    public let request: String?
    /// Only the user can decide it: in the session itself, or what ``userRequest``
    /// holds in the Telegram chat of the controller too.
    public let needsUser: Bool
    /// A call of the controller started what this is about.
    public let isWorkOfController: Bool
    /// The message of the shared chat, for ``Kind/message`` and ``Kind/chat``.
    public let chat: SessionToolChatMessage?
    /// What the user is asked, for a ``Kind/request`` that only they can decide
    /// and that is work of the controller: a controller driven by Telegram asks
    /// it there (``ChatSessionHost/addGuidedRequest(_:of:named:in:answer:)``).
    /// `nil` when it can be decided only in the session.
    public let userRequest: SessionToolUserRequest?

    public init(
        kind: Kind,
        title: String? = nil,
        label: String,
        text: String,
        request: String? = nil,
        needsUser: Bool = false,
        isWorkOfController: Bool = false,
        chat: SessionToolChatMessage? = nil,
        userRequest: SessionToolUserRequest? = nil
    ) {
        self.kind = kind
        self.title = title
        self.label = label
        self.text = text
        self.request = request
        self.needsUser = needsUser
        self.isWorkOfController = isWorkOfController
        self.chat = chat
        self.userRequest = userRequest
    }

    /// Whether the model of the controller is told of it: it is about work that
    /// the controller started, and not only the end of a request.
    public var isToldToModel: Bool {
        isWorkOfController && kind != .requestEnded
    }

    /// Whether the controller tells of it at once, on a row and in a turn. One
    /// that only the user can decide gets the turn only when its host asks for
    /// it (``SessionToolNotices/receive(_:from:headline:startsTurnForUser:)``).
    /// A ``Kind/chat`` message is not such news: the model is told of it with
    /// the next one that is.
    public var isNotice: Bool {
        isToldToModel && kind != .chat
    }

    /// Whether it starts a turn of the controller by itself. A request that
    /// only the user can decide waits for a notice that does, as the user sees
    /// it on screen.
    public var startsTurn: Bool {
        isNotice && !needsUser
    }
}
