//
//  ZenCrontabDocumentTests+RenderAndMutation.swift
//  ZenCODE
//
//  Block error, render and mutation tests of the crontab document, split from
//  ZenCrontabDocumentTests.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ZenCrontabDocumentTests {
    // MARK: - Block errors

    @Test(arguments: [
        // A block without its end marker.
        "0 1 * * * /bin/true\n# >>> ZenCODE cron >>>\nMAILTO=\"\"\n",
        // Two begin markers without an end marker between them.
        "# >>> ZenCODE cron >>>\nMAILTO=\"\"\n# >>> ZenCODE cron >>>\n# <<< ZenCODE cron <<<\n",
        // Two complete blocks.
        "# >>> ZenCODE cron >>>\n# <<< ZenCODE cron <<<\n# >>> ZenCODE cron >>>\n# <<< ZenCODE cron <<<\n"
    ])
    func unbalancedOrRepeatedBlockMarkersAreMalformed(_ text: String) {
        do {
            _ = try ZenCrontabDocument.parse(text)
            Issue.record("Expected malformedBlock")
        } catch ZenCrontabError.malformedBlock {
            // expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    // MARK: - render

    @Test
    func blockInTheMiddleIsMovedToTheTailAndForeignLinesStayByteIdentical() throws {
        let before = ["# head", "SHELL=/bin/zsh", "  0 3 * * *\t/usr/bin/backup --full   ", ""]
        let after = ["", "@reboot echo started", "# tail comment", "5 5 * * * /bin/other 'x'"]
        let text = (before + sampleBlockLines + after).joined(separator: "\n") + "\n"

        let document = try ZenCrontabDocument.parse(text)
        #expect(document.foreignLines == before + after)

        let rendered = document.render()
        let expected = (before + after + [""] + sampleBlockLines).joined(separator: "\n") + "\n"
        #expect(rendered == expected)
        #expect(rendered.hasSuffix("\(Self.end)\n"))

        // Foreign lines survive in order, with the block as the last lines.
        let renderedLines = rendered.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(Array(renderedLines.prefix(before.count + after.count)) == before + after)
    }

    @Test
    func appendEntryWritesThePromptFileBeforeTheOptionalPromptAndReadsItBack() throws {
        var document = ZenCrontabDocument()
        let fileOnly = makeJob(promptFile: "/Users/me/My Prompts/daily 100%.md", prompt: nil)
        let fileAndPrompt = makeJob(
            outputFormat: .jsonl,
            promptFile: "/Users/me/prompts/it's.md",
            prompt: "summarize it"
        )
        document.appendEntry(schedule: try schedule("@daily"), job: fileOnly, id: firstID, createdAt: createdAt)
        document.appendEntry(schedule: try schedule("@hourly"), job: fileAndPrompt, id: secondID, createdAt: createdAt)

        let found = entries(of: try ZenCrontabDocument.parse(document.render()))
        #expect(found.count == 2)
        #expect(
            found[0].cronLine
                == "@daily zen --working-directory '/Users/me/project' -f '/Users/me/My Prompts/daily 100\\%.md'"
        )
        #expect(found[0].job == fileOnly)
        #expect(found[0].job?.prompt == nil)
        #expect(
            found[1].cronLine
                == "@hourly zen --working-directory '/Users/me/project' --jsonl "
                + "-f '/Users/me/prompts/it'\\''s.md' -p 'summarize it'"
        )
        #expect(found[1].job == fileAndPrompt)
    }
}
