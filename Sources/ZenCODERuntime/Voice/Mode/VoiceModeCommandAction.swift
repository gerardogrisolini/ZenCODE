//
//  VoiceModeCommandAction.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 23/10/26.
//

import Foundation

/// A `/voice` subcommand. Live voice runs with any agent and belongs to the
/// current session only: it is never persisted.
package enum VoiceModeCommandAction: Sendable, Equatable {
    /// Bare `/voice`: pauses a listening live voice, resumes a paused one.
    case togglePause
    case turnOn
    case turnOff
    case pause
    case resume
    case usage

    static let usageMessage = "Usage: /voice [on|off|pause|resume]\n"

    init(argument: String) {
        switch argument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "":
            self = .togglePause
        case "on":
            self = .turnOn
        case "off":
            self = .turnOff
        case "pause":
            self = .pause
        case "resume":
            self = .resume
        default:
            self = .usage
        }
    }
}
