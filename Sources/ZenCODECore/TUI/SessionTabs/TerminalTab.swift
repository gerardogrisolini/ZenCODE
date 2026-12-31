//
//  TerminalTab.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  A tab that `zen` opened in its terminal.
//

import Foundation

/// A tab opened by ``TerminalTabHost``. It does not keep the environment, so
/// that printing it, as an error does, shows no key or secret.
struct TerminalTab: Sendable {
    let host: TerminalTabHost
    /// What the terminal calls the tab: the window of tmux, the pane of
    /// WezTerm, the window of kitty, the session of iTerm2, or the window of
    /// Terminal.app, where every tab has one of its own.
    let id: String

    /// Brings the tab to the front, and the terminal before the other apps
    /// where the terminal can do it: tmux and WezTerm only switch to the tab.
    ///
    /// - Parameter environment: The environment of this `zen`.
    /// - Throws: ``TerminalTabError``, ``TerminalTabError/closed`` when the tab
    ///   is known to be gone.
    func show(environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        let terminal = TerminalTabProcess(environment: environment)
        let outcome: String
        do {
            switch host {
            case .tmux:
                _ = try await terminal.tmux(["select-window", "-t", id])
                return
            case .wezTerm:
                _ = try await terminal.wezTerm(["activate-pane", "--pane-id", id])
                return
            case .kitty:
                _ = try await terminal.kitty(["focus-window", "--match", "id:\(id)"])
                return
            case .iTerm2:
                outcome = try await terminal.iTerm2(TerminalTabScripts.iTerm2Show, [id])
            case .terminalApp:
                outcome = try await terminal.terminalApp(TerminalTabScripts.terminalShow, [id])
            }
        } catch let TerminalTabError.failed(command, detail) {
            throw TerminalTabError.failed(
                command: command,
                detail: "The tab could not be shown; it may have been closed. \(detail)"
            )
        }
        guard outcome != TerminalTabScripts.closed else {
            throw TerminalTabError.closed
        }
    }

    /// Closes the tab of a `zen` that ended. tmux, WezTerm, and kitty ran it
    /// as the process of the tab, which closes with it; iTerm2 and Terminal.app
    /// typed it into a shell, whose tab a script closes.
    ///
    /// - Parameter environment: The environment of this `zen`.
    /// - Throws: ``TerminalTabError``, ``TerminalTabError/busy`` when a program
    ///   still runs in the tab, which then stays open.
    func closeAfterExit(environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        let terminal = TerminalTabProcess(environment: environment)
        let outcome: String
        switch host {
        case .tmux, .wezTerm, .kitty:
            return
        case .iTerm2:
            outcome = try await terminal.iTerm2(TerminalTabScripts.iTerm2Close, [id])
        case .terminalApp:
            outcome = try await terminal.terminalApp(TerminalTabScripts.terminalClose, [id])
        }
        guard outcome != TerminalTabScripts.busy else {
            throw TerminalTabError.busy
        }
    }
}
