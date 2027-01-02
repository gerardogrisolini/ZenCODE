//
//  ChatRunningTurn.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//

import Foundation

/// The turn that ``ChatSessionController/runTurn(_:)`` runs, from its start to
/// its end.
@ChatSessionActor
final class ChatRunningTurn {
    /// A request by voice that the turn was handed while it ran.
    struct ForwardedRequest: Sendable {
        let request: ChatSpokenRequest
        /// Puts the request in the queue of the channel that made it, also once
        /// the live call it comes from is over.
        let enqueue: ChatSessionController.SpokenRequestQueue
    }

    let token: UUID
    let sessionID: String
    /// What the turn is presented on, and a delegated tool event while the turn
    /// is current (see ``ChatSessionController/presentSubAgentToolEvent(_:)``).
    let presenter: any ChatSessionPresenter
    /// Whether the presenters were told that the turn started, and not yet that
    /// it will finish.
    var isPresented = false
    /// Whether the model may still read what it is handed: it does so beside the
    /// result of a tool.
    private(set) var readsMessages = true
    private var forwardedRequests: [ForwardedRequest] = []
    /// Whether the user stopped the turn; known once it reads no more messages.
    private(set) var wasStopped = false

    init(token: UUID, sessionID: String, presenter: any ChatSessionPresenter) {
        self.token = token
        self.sessionID = sessionID
        self.presenter = presenter
    }

    func add(_ request: ForwardedRequest) {
        forwardedRequests.append(request)
    }

    /// From now on the turn reads nothing more. Returns what it was handed,
    /// which it may not have read.
    func stopReading(wasStopped: Bool) -> [ForwardedRequest] {
        guard readsMessages else { return [] }
        readsMessages = false
        self.wasStopped = wasStopped
        defer { forwardedRequests = [] }
        return forwardedRequests
    }
}
