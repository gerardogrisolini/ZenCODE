//
//  SessionToolNoticeText.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The words of a notice about a session that another one guides, as the model
//  of the guiding one reads them, and in a few words as its user does.
//

import Foundation
import ToolCore

/// The texts of the news of a guided session (``SessionToolWatch``).
public enum SessionToolNoticeText {
    /// The length of the options of a request, about.
    private static let optionsLength = 900

    // MARK: - Turns

    /// How the turn of `end` ended, and what it wrote last.
    ///
    /// - Parameters:
    ///   - showsStoppedTurn: The last message of the session says that a turn
    ///     was stopped.
    ///   - notes: What the session showed after the turn, each one quoted
    ///     (``SessionToolQuote``).
    public static func turnEnded(_ end: SessionToolTurnEnd, showsStoppedTurn: Bool, notes: [String]) -> String {
        var text: String
        var saysMore = false
        switch end.outcome?.status {
        case .cancelled:
            return end.isStoppedByUser ? "The user stopped its turn." : "Its turn was stopped."
        case .failed:
            text = "Its turn failed\(end.outcome?.message.map { ": \(SessionToolQuote.line($0, limit: 300))" } ?? "")."
        case .completed:
            text = "Its turn completed."
            saysMore = true
        case nil:
            guard !end.isStoppedByUser else { return "The user stopped its turn." }
            guard !showsStoppedTurn else { return "Its turn was stopped." }
            text = "Its turn ended early."
            saysMore = true
        }
        if saysMore {
            text += notes.map { " The session then said: \($0)" }.joined()
        }
        if let answer = end.answer?.nilIfBlank {
            text += " What it wrote last:\n\(SessionToolQuote.block(excerpt(of: answer)))"
        }
        return text
    }

    /// The end of a turn in a few words.
    public static func turnEndedLabel(_ end: SessionToolTurnEnd) -> String {
        switch end.outcome?.status {
        case .completed: "a turn completed"
        case .cancelled: "a turn was stopped"
        case .failed: "a turn failed"
        case nil: "a turn ended early"
        }
    }

    // MARK: - Lines

    /// The `line` that the guiding session sent and that ended without a turn,
    /// with what it answered in `replies`.
    public static func lineEnded(_ line: String, replies: [String]) -> String {
        let text = "The line \(SessionToolQuote.line(line, limit: 80)) that you sent started no turn, so no work goes on for it."
        guard let answer = replies.joined(separator: "\n").nilIfBlank else { return text }
        return "\(text) The session answered:\n\(SessionToolQuote.block(excerpt(of: answer)))"
    }

    // MARK: - Requests

    /// A request that waits, and its options; see
    /// ``SessionToolText/description(of:isUserOnly:length:surface:userOnly:)``.
    public static func request(
        _ request: ChatPendingRequest,
        isUserOnly: Bool,
        surface: SessionToolSurface,
        userOnly: String? = nil
    ) -> String {
        "It waits for the user. " + SessionToolText.description(
            of: request,
            isUserOnly: isUserOnly,
            length: optionsLength,
            surface: surface,
            userOnly: userOnly
        )
    }

    /// A request that waits in a few words.
    public static let requestLabel = "it waits for the user"

    // MARK: - Messages

    /// A message to the operator in the shared chat.
    public static func message(_ message: AgentSharedChat.Message) -> String {
        "\(SessionToolQuote.line(AgentSharedChat.displayName(for: message.sender), limit: 60)) wrote to the user "
            + "in its shared chat:\n\(SessionToolQuote.block(excerpt(of: message.text)))"
    }

    /// A message in a few words.
    public static func messageLabel(_ message: AgentSharedChat.Message) -> String {
        "a message from \(SessionToolQuote.line(AgentSharedChat.displayName(for: message.sender), limit: 60))"
    }

    /// The start and the end of a long text: an answer says first what it did,
    /// and last what it asks.
    private static func excerpt(of text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > 750 else { return text }
        return "\(text.prefix(350)) […] \(text.suffix(350))"
    }
}
