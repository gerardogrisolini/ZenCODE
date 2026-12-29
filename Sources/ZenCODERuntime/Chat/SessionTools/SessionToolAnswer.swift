//
//  SessionToolAnswer.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What the `sessions.*` tools can answer to a request of a session, and what
//  only the user can.
//

extension ChatPendingRequest.Kind {
    /// The `sessions.*` tools cannot answer it (``SessionToolAnswer``), whoever
    /// opened it.
    public var isUserOnly: Bool {
        switch self {
        case .chooseOne, .chooseMany, .readLine: false
        case .toolConsent, .workspaceAccess, .pickAttachment, .pickAttachments, .chooseManyWithFocus: true
        }
    }
}

/// What opened a request, for a host that keeps it with the request
/// (``ChatPendingRequestHost/userOnlyRequestIDs``).
package enum ChatRequestOrigin {
    /// Whether the `sessions.*` tools may answer the menus and questions of the
    /// work that runs now. Only a turn and a command that a call sent say so:
    /// those of the user's commands, or of the startup, are the user's.
    @TaskLocal package static var allowsSessionTools = false
}

/// An answer `sessions.answer` gives to a request of a session: an option,
/// options, or words. Consents, folder access, and attachments are not among
/// them, so no call of a tool can give one: only the user does, in the session.
public enum SessionToolAnswer: Sendable {
    case choice(ChatChoiceItem)
    case choices([ChatChoiceItem])
    case text(String)

    /// The answer to a request of `kind`. An option is named by its id or its
    /// title; one alone may come as `text`. Throws when `kind` is not one that
    /// the tools answer, or when the arguments do not answer it.
    public init(
        to kind: ChatPendingRequest.Kind,
        choices: [String],
        text: String?,
        surface: SessionToolSurface = .app
    ) throws {
        switch kind {
        case let .chooseOne(_, items, _):
            let chosen = try Self.options(choices, or: text, among: items, surface: surface)
            guard let option = chosen.first, chosen.count == 1 else {
                throw SessionToolError("This request takes one option only.")
            }
            self = .choice(option)
        case let .chooseMany(_, items, _):
            self = .choices(try Self.options(choices, or: text, among: items, surface: surface))
        case .readLine:
            guard let text else {
                throw SessionToolError("This request takes words: give them in “text”.")
            }
            self = .text(text.split(whereSeparator: \.isNewline).joined(separator: " "))
        case .toolConsent, .workspaceAccess, .pickAttachment, .pickAttachments, .chooseManyWithFocus:
            throw SessionToolError(surface.userOnlyText)
        }
    }

    public var requestAnswer: ChatPendingRequest.Answer {
        switch self {
        case let .choice(option): .choice(option.id)
        case let .choices(options): .choices(Set(options.map(\.id)))
        case let .text(text): .text(text)
        }
    }

    /// What was answered, for the model.
    public var summary: String {
        switch self {
        case let .choice(option): SessionToolQuote.line(option.title)
        case let .choices(options): options.map { SessionToolQuote.line($0.title) }.joined(separator: ", ")
        case let .text(text): SessionToolQuote.line(text)
        }
    }

    private static func options(
        _ choices: [String],
        or text: String?,
        among items: [ChatChoiceItem],
        surface: SessionToolSurface
    ) throws -> [ChatChoiceItem] {
        let names = choices.isEmpty ? [text].compactMap(\.self) : choices
        guard !names.isEmpty else {
            throw SessionToolError(
                "Give the chosen option in “choices”. \(SessionToolText.options(items, surface: surface))"
            )
        }
        return try names.map { name in
            if let item = items.first(where: { $0.id == name }) {
                return item
            }
            let named = SessionToolNames.matches(name, in: items) { [$0.id, SessionToolText.optionID($0), $0.title] }
            guard let item = named.first else {
                throw SessionToolError(
                    "\(SessionToolQuote.line(name)) is not an option of this request. "
                        + SessionToolText.options(items, surface: surface)
                )
            }
            guard named.count == 1 else {
                throw SessionToolError(
                    "\(SessionToolQuote.line(name)) names more than one option: give the id. "
                        + SessionToolText.options(named, surface: surface)
                )
            }
            return item
        }
    }
}
