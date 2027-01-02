//
//  VoiceModeCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 23/10/26.
//

import Foundation

/// A line of `/voice` or `/live`, which ``VoiceModeSession/handleCommand(_:)``
/// runs. Both run with any agent and are never persisted.
public struct VoiceModeCommand: Sendable, Equatable {
    /// What uses the microphone and the speaker: one at a time.
    public enum Mode: String, Sendable, Equatable {
        /// `/voice`: the voice of a live model, or local text-to-speech on the
        /// other models.
        case voice
        /// `/live`: a call with GPT-Live about the chat session.
        case live

        /// The command with its slash.
        public var command: String { "/\(rawValue)" }
        /// What its notices start with.
        var label: String { rawValue.capitalized }
    }

    /// What the line asks.
    public enum Action: Sendable, Equatable {
        /// The command alone: it pauses what is on and resumes what is paused.
        /// While it is off, `/live` turns on and `/voice` says so.
        case toggle
        case turnOn
        case turnOff
        case pause
        case resume
        /// An argument the command does not have: it answers with its usage.
        case usage
    }

    public let mode: Mode
    public let action: Action

    /// `nil` when `line` names neither command.
    public init?(line: String) {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = ChatCommandRegistry.commandToken(from: line),
              let mode = Mode(rawValue: String(token.dropFirst())) else {
            return nil
        }
        self.mode = mode
        switch ChatCommandRegistry.arguments(from: line, commandPrefix: token).lowercased() {
        case "":
            action = .toggle
        case "on":
            action = .turnOn
        case "off":
            action = .turnOff
        case "pause":
            action = .pause
        case "resume":
            action = .resume
        default:
            action = .usage
        }
    }
}
