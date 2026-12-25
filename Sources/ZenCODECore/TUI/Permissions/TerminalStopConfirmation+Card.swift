//
//  TerminalStopConfirmation+Card.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalStopConfirmation {
    /// The card for the terminal the consent card is drawn on, with the
    /// newlines the echo of the key needs around it.
    func terminalPrompt() -> String {
        let columns = TerminalWidth.current(
            descriptors: [AgentOutput.standardError.fileDescriptor],
            fallback: 100,
            forceRefresh: true
        )
        return "\n\(card(columns: columns, colored: AgentOutput.standardErrorIsTerminal))\n"
    }

    /// The question in the frame and the palette of the consent card.
    func card(columns: Int, colored: Bool) -> String {
        let marker = colored ? "\(TerminalStyle.Permission.marker)❯ \(TerminalStyle.reset)" : "❯ "
        let hint = "The turn goes on until you choose · Esc cancels"
        return LocalExecPermissionAuthorizer.renderConsentBox(
            title: "Stop",
            innerLines: [
                marker + questionText,
                colored ? "\(TerminalStyle.Permission.metadata)\(hint)\(TerminalStyle.reset)" : hint
            ],
            footer: choices(colored: colored),
            colored: colored,
            terminalColumns: columns
        )
    }

    func terminalRetryPrompt() -> String {
        LocalExecPermissionAuthorizer.colorChoiceLine("Please choose \(choices(colored: false))")
    }

    private var questionText: String {
        switch workingSubAgentCount {
        case 0: "Stop the turn?"
        case 1: "1 sub-agent is working"
        default: "\(workingSubAgentCount) sub-agents are working"
        }
    }

    /// The choices, their keys in the accent of the consent card's: three
    /// with sub-agents at work, two without.
    private func choices(colored: Bool) -> String {
        let choices = workingSubAgentCount > 0
            ? [("O", "nly the coordinator"), ("S", "ub-agents too"), ("C", "ancel")]
            : [("S", "top"), ("C", "ancel")]
        guard colored else {
            return choices.map { "[\($0)]\($1)" }.joined(separator: " / ")
        }
        return choices.map { key, rest in
            "\(TerminalStyle.Permission.choice)[\(key)]\(TerminalStyle.Permission.metadata)\(rest)"
        }.joined(separator: " / ") + TerminalStyle.reset
    }
}
