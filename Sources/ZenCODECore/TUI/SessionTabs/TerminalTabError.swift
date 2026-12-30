//
//  TerminalTabError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//

import Foundation

/// Why a session could not be opened in a tab, or its tab shown.
enum TerminalTabError: LocalizedError {
    case unsupportedTerminal(overSSH: Bool)
    case unsafeArgument
    case executableUnavailable
    case kittyRemoteControl(detail: String?)
    case failed(command: String, detail: String)
    case timedOut(command: String)
    case automationDenied(application: String)
    case closed
    /// A program still runs in the tab, which was to be closed.
    case busy
    /// The tab is open, but its `zen` did not connect.
    case notLinked(tab: TerminalTab, reason: String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedTerminal(overSSH):
            let supported = "Supported terminals: tmux, WezTerm, kitty with remote control, "
                + "and on macOS iTerm2 and Terminal.app."
            return overSSH
                ? "A tab cannot be opened over SSH without tmux: run zen inside tmux. \(supported)"
                : "A tab cannot be opened in this terminal. \(supported) Running zen inside tmux works everywhere."
        case .unsafeArgument:
            return "A folder, agent, or model name has a line break or another control character, "
                + "which cannot be typed into a shell."
        case .executableUnavailable:
            return "The path of the running zen is unknown, or no executable is there any more."
        case let .kittyRemoteControl(detail):
            let advice = "kitty needs remote control through a socket: set `allow_remote_control yes` "
                + "(or `socket-only`) and `listen_on unix:/tmp/kitty` in kitty.conf, then restart kitty."
            return detail.map { "\(advice) \($0)" } ?? advice
        case let .failed(command, detail):
            return "\(command) failed. \(detail)"
        case let .timedOut(command):
            return "\(command) did not finish in time."
        case let .automationDenied(application):
            return "macOS does not let the terminal control \(application). Allow it in "
                + "System Settings > Privacy & Security > Automation."
        case .closed:
            return "The tab was closed."
        case .busy:
            return "A program still runs in it."
        case let .notLinked(_, reason):
            return "The tab is open, but the session in it did not connect: look at it. \(reason)"
        }
    }
}
