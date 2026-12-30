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
    /// Only the user can decide it, in the session itself.
    public let needsUser: Bool
    /// A call of the controller started what this is about.
    public let isWorkOfController: Bool

    public init(
        kind: Kind,
        title: String? = nil,
        label: String,
        text: String,
        request: String? = nil,
        needsUser: Bool = false,
        isWorkOfController: Bool = false
    ) {
        self.kind = kind
        self.title = title
        self.label = label
        self.text = text
        self.request = request
        self.needsUser = needsUser
        self.isWorkOfController = isWorkOfController
    }

    /// Whether the controller tells of it: it is about work that it started, and
    /// not only the end of a request.
    public var isNotice: Bool {
        isWorkOfController && kind != .requestEnded
    }

    /// Whether it starts a turn of the controller. A request that only the user
    /// can decide waits for a notice that does, as the user sees it on screen.
    public var startsTurn: Bool {
        isNotice && !needsUser
    }
}
