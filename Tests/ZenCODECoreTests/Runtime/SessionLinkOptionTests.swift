//
//  SessionLinkOptionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  `--session-link` is for the terminal chat alone.
//

import Testing
@testable import ZenCODERuntime

@Suite
struct SessionLinkOptionTests {
    private static let link = ["--session-link", "/tmp/link/s"]

    @Test(arguments: [["--acp"], ["--telegram"], ["-p", "hello"], ["-f", "/tmp/prompt"], ["--jsonl"]])
    func theOtherModesRefuseIt(_ mode: [String]) {
        for arguments in [mode + Self.link, Self.link + mode] {
            let error = #expect(throws: AgentConfigurationError.self) {
                try AgentConfiguration.validateArguments(["zen"] + arguments)
            }
            guard case .conflictingOptions("--session-link", _) = error else {
                Issue.record("\(arguments): \(String(describing: error))")
                continue
            }
        }
    }

    @Test
    func theTerminalChatTakesAnAbsolutePath() throws {
        try AgentConfiguration.validateArguments(["zen", "--tui", "--worktree", "feature"] + Self.link)
        for arguments in [["--session-link"], ["--session-link", "link/s"]] {
            #expect(throws: AgentConfigurationError.self) {
                try AgentConfiguration.validateArguments(["zen"] + arguments)
            }
        }
        #if os(macOS)
        #expect(throws: AgentConfigurationError.self) {
            try ZenAppLaunchCommand.forwardedArguments(from: ["zen", "--ui"] + Self.link)
        }
        #endif
    }
}
