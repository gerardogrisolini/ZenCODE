//
//  SessionToolPrompt.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What `sessions.send` and `sessions.open` may send to a session: text, and a
//  few slash commands.
//

import Foundation

/// The prompts the `sessions.*` tools send to a session.
public enum SessionToolPrompt {
    /// The slash commands every prompt may be: those that start a turn, and
    /// those that open a menu.
    private static let commands = workCommands + menuCommands
    public static let workCommands = ["/plan", "/goal", "/review"]
    public static let menuCommands = ["/models", "/think"]
    /// The command that ends the session it is sent to, for a host that
    /// accepts it there (``line(for:acceptsExit:)``).
    public static let exitCommand = "/exit"

    /// The line a prompt runs as; throws for a slash command that is not one
    /// of ``workCommands`` or ``menuCommands``, and for a `/plan` that removes
    /// plans, which only the user may run.
    public static func line(for prompt: String) throws -> String {
        try line(for: prompt, acceptsExit: false)
    }

    /// As ``line(for:)``, and with `acceptsExit` also ``exitCommand``, without
    /// arguments: for a prompt that may end the session it is sent to.
    public static func line(for prompt: String, acceptsExit: Bool) throws -> String {
        guard prompt.hasPrefix("/") else { return prompt }
        let command = ChatCommandRegistry.commandToken(from: prompt) ?? prompt
        let accepted = acceptsExit ? commands + [exitCommand] : commands
        guard accepted.contains(command) else {
            throw SessionToolError(
                "The command \(SessionToolQuote.line(command, limit: 40)) is not accepted here. "
                    + "The only ones are \(accepted.joined(separator: ", "))."
            )
        }
        guard !menuCommands.contains(command) || prompt == command else {
            throw SessionToolError("\(command) takes no arguments: it opens a menu.")
        }
        guard command != exitCommand || prompt == command else {
            throw SessionToolError("\(command) takes no arguments: it closes the session.")
        }
        if command == "/plan", let action = planRemoval(in: prompt.dropFirst(command.count)) {
            throw SessionToolError(
                "The command \(SessionToolQuote.line("/plan \(action)")) is not accepted here: "
                    + "only the user can run it, in the session."
            )
        }
        return prompt
    }

    /// The action of `/plan` that removes plans, when `arguments` ask for one:
    /// `delete`, with or without more text, or a bare `clear`; `nil` for
    /// anything else, such as the goal “clear up the parser”. The case does not
    /// count, nor do more spaces and line breaks: this is stricter than
    /// ``CoordinatorCommandParser``, which reads as a goal a `delete` that a
    /// tab or a line break follows. The text is trimmed as the parser trims it,
    /// which also drops what `isWhitespace` does not count, such as a
    /// zero-width space.
    private static func planRemoval(in arguments: Substring) -> String? {
        let arguments = arguments.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if arguments.split(whereSeparator: \.isWhitespace).first == "delete" {
            return "delete"
        }
        return arguments == "clear" ? "clear" : nil
    }
}
