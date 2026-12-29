//
//  TerminalTabProcess.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The programs that drive a terminal: its command-line tool, or `osascript`.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Runs a command of the terminal with `environment`, and returns what it
/// printed.
struct TerminalTabProcess: Sendable {
    private static let timeout: TimeInterval = 20

    let environment: [String: String]

    func tmux(_ arguments: [String]) async throws -> String {
        try await run("tmux", ["tmux"] + arguments)
    }

    /// `wezterm cli`, of the running WezTerm when it says where it is: on macOS
    /// it does not add itself to the `PATH`.
    func wezTerm(_ arguments: [String]) async throws -> String {
        let bundled = environment["WEZTERM_EXECUTABLE_DIR"]?.nilIfBlank.map { $0 + "/wezterm" }
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled) {
            return try await run("wezterm cli", executable: bundled, ["cli"] + arguments)
        }
        return try await run("wezterm cli", ["wezterm", "cli"] + arguments)
    }

    func kitty(_ arguments: [String]) async throws -> String {
        try await run("kitty @", ["kitty", "@"] + arguments)
    }

    /// Runs `script`, AppleScript for iTerm2, whose `run` handler gets
    /// `arguments`.
    func iTerm2(_ script: String, _ arguments: [String]) async throws -> String {
        try await osascript("iTerm2", ["-e", script] + arguments)
    }

    /// Runs `script`, JavaScript for Automation for Terminal.app, whose `run`
    /// function gets `arguments`.
    func terminalApp(_ script: String, _ arguments: [String]) async throws -> String {
        try await osascript("Terminal", ["-l", "JavaScript", "-e", script] + arguments)
    }

    private func osascript(_ application: String, _ arguments: [String]) async throws -> String {
        do {
            return try await run("Controlling \(application)", executable: "/usr/bin/osascript", arguments)
        } catch let TerminalTabError.failed(_, detail) where detail.contains("(-1743)") {
            // errAEEventNotPermitted: the text around it is localized.
            throw TerminalTabError.automationDenied(application: application)
        }
    }

    /// Runs the program that `arguments` starts with, found on the `PATH`.
    private func run(_ name: String, _ arguments: [String]) async throws -> String {
        try await run(name, executable: "/usr/bin/env", arguments)
    }

    private func run(_ name: String, executable: String, _ arguments: [String]) async throws -> String {
        let result: AsyncProcessResult
        do {
            result = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: executable),
                arguments: arguments,
                environment: environment,
                timeout: Self.timeout
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TerminalTabError.failed(command: name, detail: error.localizedDescription)
        }
        guard !result.timedOut else {
            throw TerminalTabError.timedOut(command: name)
        }
        guard result.exitCode == 0 else {
            let message = result.stderr.nilIfBlank ?? result.stdout.nilIfBlank ?? ""
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines).suffix(500)
            throw TerminalTabError.failed(
                command: name,
                detail: "Exit code \(result.exitCode). \(SharedChatMentionParser.terminalSafeText(String(detail)))"
            )
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
