//
//  SessionLinkEvent.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The news a `zen` sends its controller about the session it runs, which
//  waits for no answer.
//

/// Something that happened in the session of the invited `zen`, sent with
/// ``SessionLinkClient/send(_:)`` and read from ``SessionLinkPeer/events``.
package struct SessionLinkEvent: Codable, Sendable, Equatable {
    package enum Kind: String, Codable, Sendable {
        /// A turn ended.
        case turnEnded
        /// A line that the controller sent ended without a turn.
        case lineEnded
        /// A request now waits for an answer.
        case request
        /// The request ``SessionLinkEvent/request`` no longer waits.
        case requestEnded
        /// A message to the user in the shared chat.
        case message
    }

    package let kind: Kind
    /// The title of the session, once it has one.
    package let title: String?
    /// The news in a few words, for the line the controller shows.
    package let label: String
    /// The news as the model of the controller reads it.
    package let text: String
    /// The id of the request, for ``Kind/request`` and ``Kind/requestEnded``.
    package let request: String?
    /// Only the user can decide it, in the session itself.
    package let needsUser: Bool
    /// A call of the controller started what this is about.
    package let isWorkOfController: Bool

    package init(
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
}
