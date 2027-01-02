//
//  ZenRunningLines.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  Who sent the lines that run in a session, and so who opened the requests
//  that wait: what the session that guides it may answer depends on it.
//

import Foundation
import ZenCODECore

/// Who sent a line.
enum ZenLineOrigin: Hashable, Sendable {
    case user
    /// The session that guides this one (``ZenWindowSession/guidedBy``).
    case guide
    /// The app itself, such as the startup offer of the open tasks.
    case app
    /// The user, by voice in a live call: the line is the text of the request,
    /// which was heard and not typed, so it never runs as a command.
    case live(ChatSpokenRequest)

    /// The request of a line that was said in a live call; `nil` otherwise.
    var spokenRequest: ChatSpokenRequest? {
        if case let .live(request) = self { request } else { nil }
    }

    /// The user sent the line, typed or by voice.
    var isOfUser: Bool {
        switch self {
        case .user, .live: true
        case .guide, .app: false
        }
    }
}

/// The lines a session runs now, and the origin of each request that waits.
///
/// A request does not say which line asked it, but that line runs for as long
/// as the request waits. So its origin is decided once, when it first shows,
/// among the lines that run then.
struct ZenRunningLines {
    struct Line {
        let id = UUID()
        var origin: ZenLineOrigin
        /// `nil` for work that is no submitted line.
        let text: String?
    }

    private struct Source {
        var origin: ZenLineOrigin
        /// The line that asked, when only one can have; `nil` during a turn.
        let lineID: UUID?
        /// A consent of a turn or of a sub-agent, which any guide may answer.
        var isOfTurn = false
    }

    /// The line of the executor; `nil` when none runs.
    var exclusive: Line?
    /// The commands that run beside it.
    var beside: [Line] = []
    private var sources: [UUID: Source] = [:]

    /// `requests` are all that wait now; `runsTurn` says whether the line of
    /// the executor is in a turn.
    mutating func update(with requests: [ChatPendingRequest], runsTurn: Bool) {
        guard !requests.isEmpty || !sources.isEmpty else { return }
        let waiting = Set(requests.map(\.id))
        sources = sources.filter { waiting.contains($0.key) }
        for request in requests where sources[request.id] == nil {
            sources[request.id] = source(of: request, runsTurn: runsTurn)
        }
    }

    private func source(of request: ChatPendingRequest, runsTurn: Bool) -> Source {
        if case let .toolConsent(consent) = request.kind, runsTurn || consent.delegatedIdentity != nil {
            return Source(origin: .guide, lineID: nil, isOfTurn: true)
        }
        // A command asks one thing at a time: one that waits asked no other.
        let waiting = Set(sources.values.compactMap(\.lineID))
        let commands = (runsTurn ? beside : beside + [exclusive].compactMap(\.self)).filter { !waiting.contains($0.id) }
        let origins = Set(commands.map { $0.origin.isOfUser ? .user : $0.origin } + (runsTurn ? [.guide] : []))
        // In doubt it is the user's.
        let origin = origins.count == 1 ? origins.first : origins.contains(.user) ? .user : .app
        return Source(origin: origin ?? .app, lineID: runsTurn || commands.count != 1 ? nil : commands[0].id)
    }

    /// The guide left: the lines it sent are nobody's from now on, and what
    /// they ask, or may have asked, is the user's to answer.
    mutating func guideDidLeave() {
        if exclusive?.origin == .guide {
            exclusive?.origin = .app
        }
        for index in beside.indices where beside[index].origin == .guide {
            beside[index].origin = .app
        }
        for (id, source) in sources where source.origin == .guide && !source.isOfTurn {
            sources[id]?.origin = .app
        }
    }

    /// Who opened the request `id`: the guide also when a turn did, whoever
    /// started it, or a sub-agent.
    func origin(ofRequest id: UUID) -> ZenLineOrigin? {
        sources[id]?.origin
    }

    /// The requests that the line of the executor, and no other, waits for.
    var exclusiveRequestIDs: [UUID] {
        sources.filter { $0.value.lineID != nil && $0.value.lineID == exclusive?.id }.map(\.key)
    }
}

/// What a line that started no turn answered.
struct ZenLineReply {
    let texts: [String]
    let isFailure: Bool

    init(_ text: String? = nil, isFailure: Bool = false) {
        texts = [text].compactMap(\.self)
        self.isFailure = isFailure
    }

    init(_ notices: [ChatSessionNotice]) {
        texts = notices.map(ChatSessionNoticeText.text(for:))
        isFailure = notices.contains { $0.channel == .failure }
    }
}
