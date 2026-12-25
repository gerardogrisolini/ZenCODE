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
        let hint = "The turn goes on until you choose · Esc continues"
        return LocalExecPermissionAuthorizer.renderConsentBox(
            title: "Stop",
            innerLines: [
                marker + workingSubAgentsText,
                colored ? "\(TerminalStyle.Permission.metadata)\(hint)\(TerminalStyle.reset)" : hint
            ],
            footer: Self.choices(colored: colored),
            colored: colored,
            terminalColumns: columns
        )
    }

    static func terminalRetryPrompt() -> String {
        LocalExecPermissionAuthorizer.colorChoiceLine("Please choose \(choices(colored: false))")
    }

    private var workingSubAgentsText: String {
        workingSubAgentCount == 1
            ? "1 sub-agent is working"
            : "\(workingSubAgentCount) sub-agents are working"
    }

    /// The three choices, their keys in the accent of the consent card's.
    private static func choices(colored: Bool) -> String {
        let choices = [("O", "nly the coordinator"), ("S", "ub-agents too"), ("C", "ontinue")]
        guard colored else {
            return choices.map { "[\($0)]\($1)" }.joined(separator: " / ")
        }
        return choices.map { key, rest in
            "\(TerminalStyle.Permission.choice)[\(key)]\(TerminalStyle.Permission.metadata)\(rest)"
        }.joined(separator: " / ") + TerminalStyle.reset
    }
}
