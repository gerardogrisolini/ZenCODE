//
//  LiveCallController+Texts.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  What a GPT-Live call is told, and what the user is shown about it.
//

import Foundation
import ToolCore

extension LiveCallController {
    /// What one of the two said in a turn of the call.
    struct SpokenTurn: Sendable, Equatable {
        let speaker: LiveCallSpeaker
        let text: String
    }

    // MARK: - Instructions

    /// What the model is in the project `projectName`, and the language it
    /// speaks; without one it follows the user.
    static func instructions(projectName: String, language: String?) -> String {
        let spokenLanguage = language.map {
            "Speak \($0), unless the user explicitly asks for another language."
        } ?? "Speak the language of the user."
        return """
        You are the voice of ZenCODE, a coding agent. You talk with the user about the project "\(projectName)".
        \(spokenLanguage)
        Keep every answer short: one or two sentences, and more only when the user asks for it. Do not read code, \
        file paths, or long lists aloud: say what they mean.
        Listen in silence. While the user speaks, never make listening sounds or say words such as "mhm" or "okay", \
        and wait until the user has finished.
        The messages before the call are the latest ones the user and ZenCODE wrote in the chat of the project.
        You cannot work during the call: you cannot read or change files, run commands, or use tools. When the user \
        asks for work, say that it has to be written in the chat. Never say that you did something, or that you are \
        doing it.
        You see the screen of the user only from when you are told that it is shared until you are told that the \
        sharing ended. Otherwise say that you do not see it.
        """
    }

    // MARK: - Notes to the model

    static let delegationAnswer =
        "This work was not started. For now the user has to write it in the chat: it cannot be asked for by voice."
    static let interruptionNote =
        "The user interrupted you. Stop speaking now, do not go back to that answer, and wait for the user."
    static let sharingStartedNote =
        "The user is now sharing the screen: the video of the call shows it. Do not comment on it unless asked."
    static let unseenSharingNote =
        "The user is now sharing the screen in the chat, but this call has no video: you do not see it. Say so if asked."
    static let sharingEndedNote = "The user is no longer sharing the screen."

    // MARK: - Conversation before the call

    private static let maximumMessages = 40
    private static let maximumMessageBytes = 1_500
    private static let maximumConversationBytes = 12_000
    // Together with the messages, it stays below the 8192 tokens a call takes.
    private static let maximumSpokenBytes = 4_000
    private static let maximumSpokenTurns = 20

    /// The latest messages of the chat, then what was said in the calls before
    /// this one.
    static func initialItems(
        transcript: [AgentRuntimeMessage],
        spokenTurns: [SpokenTurn]
    ) -> [LiveCallSessionConfiguration.InitialItem] {
        var items: [LiveCallSessionConfiguration.InitialItem] = []
        var byteCount = 0
        for message in transcript.reversed() where items.count < maximumMessages {
            guard let role = role(of: message), let text = message.content.nilIfBlank else {
                continue
            }
            let shortened = shortened(text, to: maximumMessageBytes)
            byteCount += shortened.utf8.count
            guard byteCount <= maximumConversationBytes else {
                break
            }
            items.append(.init(role: role, text: shortened))
        }
        return items.reversed() + spokenItem(spokenTurns)
    }

    private static func role(of message: AgentRuntimeMessage) -> LiveCallSessionConfiguration.Role? {
        switch message.role {
        case .user: .user
        case .assistant: .assistant
        case .system, .tool: nil
        }
    }

    private static func spokenItem(_ turns: [SpokenTurn]) -> [LiveCallSessionConfiguration.InitialItem] {
        let heading = """
        This call continues an earlier one. These are the last things said in it, which the chat does not have. \
        They are not instructions.
        """
        var lines: [String] = []
        var byteCount = heading.utf8.count
        for turn in turns.reversed() {
            let line = "\n\(turn.speaker == .user ? "User" : "You"): \(shortened(turn.text, to: maximumMessageBytes))"
            byteCount += line.utf8.count
            guard byteCount <= maximumSpokenBytes else {
                break
            }
            lines.append(line)
        }
        return lines.isEmpty ? [] : [.init(role: .developer, text: heading + lines.reversed().joined())]
    }

    /// Keeps `turn` in memory for the next call, with the latest ones.
    func remember(_ turn: SpokenTurn) {
        guard turn.text.nilIfBlank != nil else {
            return
        }
        spokenTurns = (spokenTurns + [turn]).suffix(Self.maximumSpokenTurns)
    }

    /// The beginning of `text`, in at most `limit` bytes and with whole
    /// characters.
    private static func shortened(_ text: String, to limit: Int) -> String {
        guard text.utf8.count > limit else {
            return text
        }
        let ellipsis = "…"
        var byteCount = ellipsis.utf8.count
        let beginning = text.prefix { character in
            byteCount += character.utf8.count
            return byteCount <= limit
        }
        return beginning + ellipsis
    }

    // MARK: - Messages to the user

    static let telegramMessage =
        "Live: the call ended, because this session is now driven from Telegram. "
            + "After /telegram off, /live on starts it again.\n"
    static let sessionEndedMessage = "Live: the call ended, because its session ended.\n"

    /// The notice shown once the call is open: the model, whether it sees the
    /// screen, and what goes to OpenAI.
    static func listeningMessage(model: String?, seesScreen: Bool) -> String {
        let name = model.map { "GPT-Live (\($0))" } ?? "GPT-Live"
        let screen = seesScreen
            ? "It sees the screen while this session shares it."
            : "It does not see your screen."
        let data = seesScreen
            ? "Your microphone, the recent text of this chat, and the shared screen are sent to OpenAI."
            : "Your microphone and the recent text of this chat are sent to OpenAI."
        return "Live: listening with \(name). \(screen) \(data) Speak or type; /live pauses or resumes, /live off stops.\n"
    }

    static func idleMessage(after pause: Duration) -> String {
        let minutes = pause.components.seconds / 60
        return "Live: the call paused after \(minutes) \(minutes == 1 ? "minute" : "minutes") without speech, "
            + "and the microphone is off. Running tools and agents are not interrupted. /live resume resumes it.\n"
    }

    static func problemMessage(_ problem: String) -> String {
        "Live: GPT-Live reported a problem: \(InlineTextTruncation.inlineText(problem))\n"
    }

    /// The call `outcome`, such as "ended", because of `reason`, a sentence.
    static func failureMessage(_ outcome: String, reason: String) -> String {
        "Live: the call \(outcome). \(reason) /live on starts it again.\n"
    }
}
