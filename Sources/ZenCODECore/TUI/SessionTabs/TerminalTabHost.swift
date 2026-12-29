//
//  TerminalTabHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The terminals in which `zen` can open a tab, and how it opens one in each.
//

import Foundation
import ToolCore

/// The terminal `zen` runs in, when it can open tabs there.
enum TerminalTabHost: Sendable, Equatable {
    case tmux
    case wezTerm(paneID: String)
    case kitty
    case iTerm2
    case terminalApp

    /// Recognizes the terminal from `environment`.
    ///
    /// tmux comes first: the tab is then a tmux window, wherever tmux runs.
    /// Without it nothing is supported over SSH, where the variables of the
    /// terminal, if any arrived, are of another machine.
    ///
    /// - Throws: ``TerminalTabError/unsupportedTerminal(overSSH:)``.
    init(environment: [String: String]) throws {
        func value(_ name: String) -> String? {
            environment[name]?.nilIfBlank
        }
        if value("TMUX") != nil {
            self = .tmux
            return
        }
        guard value("SSH_CONNECTION") == nil, value("SSH_TTY") == nil else {
            throw TerminalTabError.unsupportedTerminal(overSSH: true)
        }
        if let paneID = value("WEZTERM_PANE") {
            self = .wezTerm(paneID: paneID)
            return
        }
        if value("KITTY_WINDOW_ID") != nil {
            self = .kitty
            return
        }
        #if os(macOS)
        switch value("TERM_PROGRAM") {
        case "iTerm.app":
            self = .iTerm2
            return
        case "Apple_Terminal":
            self = .terminalApp
            return
        default:
            break
        }
        #endif
        throw TerminalTabError.unsupportedTerminal(overSSH: false)
    }

    /// Opens a tab that runs `command` in `directory`, and leaves the user on
    /// the tab they are on.
    ///
    /// `command` reaches the new process as these arguments: tmux, WezTerm and
    /// kitty run it without a shell, while iTerm2 and Terminal.app get it typed
    /// into the shell of the tab, quoted (``TerminalTabCommand/shellLine(_:)``).
    ///
    /// - Parameter environment: The environment of this `zen`, which the
    ///   commands of the terminal run with.
    func open(
        _ command: [String],
        in directory: String,
        environment: [String: String]
    ) async throws -> TerminalTab {
        let terminal = TerminalTabProcess(environment: environment)
        let id: String
        switch self {
        case .tmux:
            id = try await terminal.tmux(
                ["new-window", "-d", "-P", "-F", "#{window_id}"]
                    + ["-c", TerminalTabCommand.tmuxDirectory(directory), "--"]
                    + command.map(TerminalTabCommand.tmuxArgument)
            )
        case let .wezTerm(paneID):
            id = try await terminal.wezTerm(["spawn", "--cwd", directory, "--"] + command)
            // `spawn` switched to the new tab: go back. The tab is open, so
            // a failure here only leaves the user on it.
            _ = try? await terminal.wezTerm(["activate-pane", "--pane-id", paneID])
        case .kitty:
            // Without a socket `kitty @` talks through the terminal, whose
            // input `zen` is reading.
            guard environment["KITTY_LISTEN_ON"]?.nilIfBlank != nil else {
                throw TerminalTabError.kittyRemoteControl(detail: nil)
            }
            do {
                id = try await terminal.kitty(
                    ["launch", "--type=tab", "--keep-focus", "--cwd", directory] + command
                )
            } catch let TerminalTabError.failed(_, detail) {
                // Most likely remote control is off, or not allowed.
                throw TerminalTabError.kittyRemoteControl(detail: detail)
            }
        case .iTerm2:
            let line = try TerminalTabCommand.shellLine(command)
            id = try await terminal.iTerm2(TerminalTabScripts.iTerm2Open, [line])
        case .terminalApp:
            let line = try TerminalTabCommand.shellLine(command)
            id = try await terminal.terminalApp(TerminalTabScripts.terminalOpen, [directory, line])
        }
        // kitty answers 0 when it created no window.
        guard !id.isEmpty, id != "0" else {
            throw TerminalTabError.failed(command: "Opening a tab", detail: "The terminal returned no tab.")
        }
        return TerminalTab(host: self, id: id)
    }
}
