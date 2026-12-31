//
//  ZenCloseQuestion.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  The question `/exit` asks in a session that opened others which are still
//  open or opening: what it says, and what each button answers.
//

import Foundation

/// What closes with a session that opened others.
public enum ZenCloseChoice: CaseIterable, Sendable {
    /// The session and those it opened.
    case openedToo
    /// The session alone: those it opened go on.
    case sessionAlone
    /// Nothing.
    case cancel
}

/// The question a session asks before `/exit` closes it.
public struct ZenCloseQuestion: Identifiable, Equatable, Sendable {
    public static let title = "Close the sessions it opened too?"

    public let id = UUID()
    /// The sessions it opened that were open or opening when it was asked, as
    /// `[project · title]`; one still opening has no title.
    public let names: [String]

    public var message: String {
        let open = names.count == 1
            ? "1 session that this one opened is still open"
            : "\(names.count) sessions that this one opened are still open"
        return "\(open): \(names.joined(separator: ", ")). Closing \(them) stops their work, and conversations "
            + "not saved with /sessions save are lost."
    }

    /// The button title of `choice`.
    public func title(of choice: ZenCloseChoice) -> String {
        switch choice {
        case .openedToo: "Close \(them.capitalized) Too"
        case .sessionAlone: "Keep \(them.capitalized) Open"
        case .cancel: "Cancel"
        }
    }

    private var them: String {
        names.count == 1 ? "it" : "them"
    }
}
