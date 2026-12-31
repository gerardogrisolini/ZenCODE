//
//  SessionToolUserRequest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  A request of a guided session that only the user can decide, and what the
//  user decided, for a controller whose user is on Telegram: it is asked in that
//  chat too. No call of the `sessions.*` tools makes a ``SessionToolUserAnswer``:
//  it comes only from what the user does in the chat.
//

import Foundation

/// A request that only the user can decide, as the controller needs it to ask
/// it. A terminal sends it with its ``SessionToolEvent`` on the link, so its keys
/// are a wire format.
public struct SessionToolUserRequest: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: Codable, Sendable, Equatable {
        /// The consent to a tool: what the user reads of the call.
        case toolConsent(toolName: String, title: String, kind: String, command: String, workingDirectory: String)
        /// The access to the folder at `path`, for the tools named `toolTitles`.
        case workspaceAccess(path: String, toolTitles: [String])
        case chooseOne(title: String, items: [ChatChoiceItem], selectedID: String?)
        case chooseMany(title: String, items: [ChatChoiceItem], selectedIDs: Set<String>)
    }

    /// The most bytes of JSON of a request: half a frame of the link, which
    /// also carries the event.
    static let maximumBytes = 512 * 1024

    /// The id of the ``ChatPendingRequest``.
    public let id: UUID
    public let kind: Kind

    /// `nil` for a kind that is not asked away from its session (words, files, a
    /// menu with focus), and for a request over ``maximumBytes``: it is never cut,
    /// as the user would decide on something else.
    public init?(_ request: ChatPendingRequest) {
        id = request.id
        switch request.kind {
        case let .toolConsent(consent):
            kind = .toolConsent(
                toolName: consent.toolName,
                title: consent.title,
                kind: consent.kind,
                command: consent.command,
                workingDirectory: consent.workingDirectory
            )
        case let .workspaceAccess(access):
            kind = .workspaceAccess(path: access.workspaceURL.path, toolTitles: access.toolTitles)
        case let .chooseOne(title, items, selectedID):
            kind = .chooseOne(title: title, items: items, selectedID: selectedID)
        case let .chooseMany(title, items, selectedIDs):
            kind = .chooseMany(title: title, items: items, selectedIDs: selectedIDs)
        case .chooseManyWithFocus, .readLine, .pickAttachment, .pickAttachments:
            return nil
        }
        guard let json = try? JSONEncoder().encode(self), json.count <= Self.maximumBytes else { return nil }
    }
}

/// What the user decided about a ``SessionToolUserRequest``. Its keys are a wire
/// format, as those of the request.
public enum SessionToolUserAnswer: Codable, Sendable, Equatable {
    /// The tool may run this time.
    case allowOnce
    /// The tool may run now and later: the guided session remembers it.
    case allowAlways
    /// The tool may not run this time.
    case deny
    case workspaceAccess(granted: Bool)
    case choice(id: String)
    case choices(ids: Set<String>)
    /// The user closed the menu without a choice.
    case cancelled

    /// The answer that the guided session resolves its request with
    /// (``ChatPendingRequestHost/resolve(_:answer:)``); `nil` refuses it.
    public var requestAnswer: ChatPendingRequest.Answer? {
        switch self {
        case .allowOnce: .consent(.allowOnce)
        case .allowAlways: .consent(.allowAlways)
        case .deny: .consent(.denyOnce)
        case let .workspaceAccess(granted): .workspaceAccess(granted: granted)
        case let .choice(id): .choice(id)
        case let .choices(ids): .choices(ids)
        case .cancelled: nil
        }
    }
}
