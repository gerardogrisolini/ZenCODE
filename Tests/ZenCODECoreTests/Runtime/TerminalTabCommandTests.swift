//
//  TerminalTabCommandTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The command of a new tab: the line typed into a shell, and the terminal
//  recognized from the environment.
//

import Foundation
import Testing
@testable import ZenCODECore
import ZenCODERuntime

@Suite
struct TerminalTabCommandTests {
    @Test
    func shellLineDeliversNamesAsTheyAreAndRunsNoneOfThem() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("terminal tab \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A `zen` that writes the arguments it gets, each ended by a NUL.
        let executable = root.appendingPathComponent("zen").path
        try Data("#!/bin/sh\nprintf '%s\\0' \"$@\" > \"$0.arguments\"\n".utf8)
            .write(to: URL(fileURLWithPath: executable))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable)
        // Every `touch` would leave a file in the folder of the shell.
        let command = TerminalTabCommand.zen(
            executable: executable,
            workingDirectory: #"/p/a b it's "c" $(touch one); touch two `touch three` \"#,
            sessionLinkPath: "/tmp/zen-link-1-a/s",
            agentName: "'; touch four; '",
            modelID: #"\'$(touch five)"#,
            environment: [:]
        )

        let result = try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", try TerminalTabCommand.shellLine(command)],
            workingDirectory: root,
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: 20
        )

        #expect(result.exitCode == 0)
        let received = try String(contentsOfFile: executable + ".arguments", encoding: .utf8)
            .split(separator: "\0", omittingEmptySubsequences: false)
            .dropLast()
            .map(String.init)
        #expect(received == Array(command.dropFirst()))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["zen", "zen.arguments"])
        #expect(throws: TerminalTabError.self) {
            try TerminalTabCommand.shellLine([executable, "a\nb"])
        }
    }

    @Test
    func tmuxComesFirstAndSSHWithoutItIsNotSupported() throws {
        let terminal = ["WEZTERM_PANE": "0", "KITTY_WINDOW_ID": "1", "TERM_PROGRAM": "Apple_Terminal"]
        let tmux = terminal.merging(["TMUX": "/tmp/tmux-1000/default,1,0", "SSH_TTY": "/dev/pts/0"]) { $1 }
        #expect(try TerminalTabHost(environment: tmux) == .tmux)
        for name in ["SSH_CONNECTION", "SSH_TTY"] {
            #expect(throws: TerminalTabError.self) {
                try TerminalTabHost(environment: terminal.merging([name: "remote"]) { $1 })
            }
        }
    }
}
