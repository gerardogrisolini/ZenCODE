//
//  ZenCronJobCommandTests.swift
//  ZenCODE
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Cron job command")
struct ZenCronJobCommandTests {
    /// `outputFormat` defaults to `.jsonl`: most cases below pin the grammar of
    /// lines written before the text format existed, which must keep working.
    private func makeJob(
        executable: String = "zen",
        supportDirectory: String? = nil,
        agentName: String? = nil,
        workingDirectory: String = "/Users/me/project",
        outputFormat: ZenCronJobCommand.OutputFormat = .jsonl,
        promptFile: String? = nil,
        prompt: String? = "summarize the repo"
    ) -> ZenCronJobCommand {
        ZenCronJobCommand(
            executable: executable,
            supportDirectory: supportDirectory,
            agentName: agentName,
            workingDirectory: workingDirectory,
            outputFormat: outputFormat,
            promptFile: promptFile,
            prompt: prompt
        )
    }

    @Test
    func aZenCRONLineKeepsTheSupportDirectoryPrefixAndRoundTrips() {
        // The line `/cron add` writes: ZenCRON by quoted absolute path, with the
        // support directory prefix exactly as for a bare `zen`.
        let job = makeJob(
            executable: "/Users/me/.zencode/bin/ZenCRON",
            supportDirectory: "/Users/me/.zencode",
            agentName: "reviewer",
            outputFormat: .text,
            prompt: "hello"
        )
        let command = "ZENCODE_SUPPORT_DIRECTORY='/Users/me/.zencode' '/Users/me/.zencode/bin/ZenCRON' "
            + "--agent 'reviewer' --working-directory '/Users/me/project' -p 'hello'"
        #expect(job.encode() == command)
        #expect(ZenCronJobCommand.decode(command) == job)
    }

    @Test
    func roundTripsMinimalAndPathsWithSpacesAndQuotes() {
        let minimal = makeJob(
            executable: "/Applications/My Apps/zen's/zen",
            workingDirectory: "/Users/me/it's here/proj ect"
        )
        #expect(ZenCronJobCommand.decode(minimal.encode()) == minimal)

        let emptySupport = makeJob(supportDirectory: "")
        #expect(ZenCronJobCommand.decode(emptySupport.encode()) == emptySupport)
    }

    @Test
    func decodeReadsALineWithoutTheJSONLFlagAsText() {
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' -p 'x'")
                == makeJob(workingDirectory: "/w", outputFormat: .text, prompt: "x")
        )
        #expect(
            ZenCronJobCommand.decode(
                "ZENCODE_SUPPORT_DIRECTORY='/s' '/z' --agent 'a b' --working-directory '/w' -p 'it'\\''s'"
            ) == makeJob(
                executable: "/z",
                supportDirectory: "/s",
                agentName: "a b",
                workingDirectory: "/w",
                outputFormat: .text,
                prompt: "it's"
            )
        )
        // A prompt that merely looks like the flag stays prompt text.
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' -p '--jsonl -p x'")
                == makeJob(workingDirectory: "/w", outputFormat: .text, prompt: "--jsonl -p x")
        )
    }

    @Test
    func decodeAcceptsAPromptFileWithAndWithoutAPromptInEitherOutputFormat() {
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' -f '/p/a b.md'")
                == makeJob(workingDirectory: "/w", outputFormat: .text, promptFile: "/p/a b.md", prompt: nil)
        )
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' -f '/p/a.md' -p 'go'")
                == makeJob(workingDirectory: "/w", outputFormat: .text, promptFile: "/p/a.md", prompt: "go")
        )
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' --jsonl -f '/p/a.md'")
                == makeJob(workingDirectory: "/w", outputFormat: .jsonl, promptFile: "/p/a.md", prompt: nil)
        )
        #expect(
            ZenCronJobCommand.decode(
                "ZENCODE_SUPPORT_DIRECTORY='/s' '/z' --agent 'a' --working-directory '/w' --jsonl -f '/p/a.md' -p 'go'"
            ) == makeJob(
                executable: "/z",
                supportDirectory: "/s",
                agentName: "a",
                workingDirectory: "/w",
                outputFormat: .jsonl,
                promptFile: "/p/a.md",
                prompt: "go"
            )
        )
    }

    @Test
    func decodeKeepsEveryLineWrittenWithoutAPromptFileAsBefore() {
        let jsonl = ZenCronJobCommand.decode("zen --working-directory '/w' --jsonl -p 'x'")
        #expect(jsonl == makeJob(workingDirectory: "/w", prompt: "x"))
        #expect(jsonl?.promptFile == nil)

        let text = ZenCronJobCommand.decode("zen --working-directory '/w' -p 'x'")
        #expect(text == makeJob(workingDirectory: "/w", outputFormat: .text, prompt: "x"))
        #expect(text?.promptFile == nil)

        // An empty prompt was a valid quoted word before and still is.
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' -p ''")
                == makeJob(workingDirectory: "/w", outputFormat: .text, prompt: "")
        )
        // A prompt that merely looks like the option stays prompt text.
        #expect(
            ZenCronJobCommand.decode("zen --working-directory '/w' -p '-f /etc/passwd'")
                == makeJob(workingDirectory: "/w", outputFormat: .text, prompt: "-f /etc/passwd")
        )
    }

    @Test
    func cronUnescapeTreatsABackslashBeforeAnEscapedPercentAsLiteral() {
        // `x\\%y` is a literal backslash followed by an escaped percent, as cron itself reads it.
        #expect(ZenCronJobCommand.cronUnescape("x\\\\%y") == "x\\%y")
    }
}
