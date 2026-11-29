//
//  TerminalCronCommandTests+Parsing.swift
//  ZenCODECoreTests
//
//  Tests of the `/cron` command that parse its arguments and render its
//  output: the add operands, the prompt file and agent options, the list and
//  the run report.
//  Tests of this serialized suite run in file-name order: keep the name.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension TerminalCronCommandTests {

    @Test(arguments: [
        ("-agent Reviewer @daily go", "Reviewer", "@daily", "go", nil, false),
        ("-agent Reviewer 0 9 * * 1-5 go on", "Reviewer", "0 9 * * 1-5", "go on", nil, false),
        ("-json -agent Reviewer @daily go", "Reviewer", "@daily", "go", nil, true),
        ("-json -agent 'Night Shift' @daily -f /tmp/p.md go", "Night Shift", "@daily", "go", "/tmp/p.md", true),
        ("-agent \"Night Shift\" @daily go", "Night Shift", "@daily", "go", nil, false),
        ("-agent   Reviewer   @daily   go", "Reviewer", "@daily", "go", nil, false)
    ])
    func parseCronAddArgumentsReadsTheAgentBeforeTheSchedule(
        arguments: String,
        agentName: String,
        schedule: String,
        prompt: String,
        promptFile: String?,
        isJSONL: Bool
    ) {
        let parsed = TerminalChat.parseCronAddArguments(arguments)

        #expect(parsed?.agentName == agentName)
        #expect(parsed?.schedule == schedule)
        #expect(parsed?.prompt == prompt)
        #expect(parsed?.promptFile == promptFile)
        #expect(parsed?.outputFormat == (isJSONL ? .jsonl : .text))
    }

    // MARK: - add with a prompt file

    @Test
    func validatedCronPromptFileKeepsASingleLinePathAsGiven() throws {
        #expect(try TerminalChat.validatedCronPromptFile("/tmp/my prompts/it's 100%.md") == "/tmp/my prompts/it's 100%.md")
        for path in ["/tmp/a\nb", "/tmp/a\rb", "/tmp/a\r\nb", "\n", "/tmp/a\n"] {
            #expect(
                throws: ZenCrontabError.invalidPromptFile(reason: "its path contains a line break"),
                "path: \(path.debugDescription)"
            ) {
                try TerminalChat.validatedCronPromptFile(path)
            }
        }
    }
}
