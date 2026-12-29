//
//  TerminalTabCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The command of a new tab. Folder, agent and model names are data: each
//  terminal gets them so that none of them can become a command.
//

import Foundation
import ToolCore
import ZenCODERuntime

enum TerminalTabCommand {
    /// The command that starts the invited `zen`.
    ///
    /// Of `environment` only the support directory is passed on: the tab does
    /// not get the environment of this process, and no key or secret may end up
    /// in its command line.
    static func zen(
        executable: String,
        workingDirectory: String,
        sessionLinkPath: String,
        agentName: String?,
        modelID: String?,
        environment: [String: String]
    ) -> [String] {
        var command: [String] = []
        let key = AppStorageDirectory.supportDirectoryEnvironmentKey
        if let supportDirectory = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank {
            // Absolute, as this process reads it: the tab starts elsewhere.
            let path = URL(fileURLWithPath: supportDirectory, isDirectory: true).standardizedFileURL.path
            command = ["/usr/bin/env", "\(key)=\(path)"]
        }
        command += [executable, "--working-directory", workingDirectory, "--session-link", sessionLinkPath]
        if let agentName = agentName?.nilIfBlank {
            command += ["--agent", agentName]
        }
        if let modelID = modelID?.nilIfBlank {
            command += ["--model", modelID]
        }
        return command
    }

    /// The line typed into the shell of the user, zsh, bash or fish, that runs
    /// `command` after clearing the screen. The leading space keeps it out of
    /// the history of the shells set up to ignore such lines.
    ///
    /// - Throws: ``TerminalTabError/unsafeArgument`` for a line break or another
    ///   control character, which the terminal would take as a key.
    static func shellLine(_ command: [String]) throws -> String {
        let isControl = { (scalar: Unicode.Scalar) in scalar.properties.generalCategory == .control }
        guard !command.contains(where: { $0.unicodeScalars.contains(where: isControl) }) else {
            throw TerminalTabError.unsafeArgument
        }
        return " clear; " + command.map(shellQuoted).joined(separator: " ")
    }

    /// `value` in single quotes. A quote goes outside them, and so does a
    /// backslash, which fish, unlike sh, reads inside them too.
    private static func shellQuoted(_ value: String) -> String {
        var quoted = "'"
        for scalar in value.unicodeScalars {
            switch scalar {
            case "'": quoted += #"'\''"#
            case "\\": quoted += #"'\\'"#
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }

    /// `argument` as tmux reads it from its command line, where one that ends
    /// with `;` ends the command: the `;` is escaped.
    static func tmuxArgument(_ argument: String) -> String {
        guard argument.unicodeScalars.last == ";" else { return argument }
        var escaped = argument.unicodeScalars
        escaped.insert("\\", at: escaped.index(before: escaped.endIndex))
        return String(escaped)
    }

    /// `directory` as the value of `new-window -c`, which tmux expands as a
    /// format, where `#(…)` runs a shell command: every `#` is doubled, except
    /// those before a `[`, which tmux already takes as they are.
    static func tmuxDirectory(_ directory: String) -> String {
        var escaped = ""
        var hashes = 0
        for character in directory.unicodeScalars {
            if character == "#" {
                hashes += 1
                continue
            }
            escaped += String(repeating: "#", count: character == "[" ? hashes : hashes * 2)
            hashes = 0
            escaped.unicodeScalars.append(character)
        }
        escaped += String(repeating: "#", count: hashes * 2)
        return tmuxArgument(escaped)
    }
}
