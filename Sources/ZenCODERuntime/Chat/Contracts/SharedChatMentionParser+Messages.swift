//
//  SharedChatMentionParser+Messages.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The wording of live `@mentions`, shared by every channel that lets the
//  operator address a participant.
//

extension SharedChatMentionParser {
    /// The answer to a valid live mention that carries no message. Without a
    /// line ending: each channel adds its own.
    public static let missingTextMessage = "ZenCODE message: add a message after the live mention."

    /// The answer to a mention of an agent that left the room. Without a line
    /// ending: each channel adds its own.
    public static let inactiveAgentMessage = "ZenCODE message: selected agent is no longer active."

    /// The answer to a mention the room did not take, for the failure
    /// `description` (an error's `localizedDescription`), made inert and put on
    /// one line (``inlineTerminalSafeText(_:)``). Without a line ending: each
    /// channel adds its own.
    public static func failureMessage(description: String) -> String {
        "ZenCODE message: \(inlineTerminalSafeText(description))"
    }
}

extension SharedChatMentionParser.Suggestion {
    /// The second column of the mention's row in a command menu.
    ///
    /// An agent's name is made inline-safe
    /// (``SharedChatMentionParser/inlineTerminalSafeText(_:)``) so the row
    /// never spans lines; `fitAgentName` then fits that name to the room the
    /// front end has for it (the terminal cuts it to 48 columns, the app keeps
    /// it whole).
    public func summary(fittingAgentName fitAgentName: (String) -> String = { $0 }) -> String {
        switch target {
        case .coordinator:
            "message the live coordinator"
        case .all:
            "message the coordinator and all active agent instances"
        case let .agent(name):
            "message active agent: \(fitAgentName(SharedChatMentionParser.inlineTerminalSafeText(name)))"
        }
    }
}
