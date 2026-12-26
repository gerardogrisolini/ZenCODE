//
//  ZenCrontabSafetyTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// `/cron` rewrites the user's whole crontab: what it did not write must come
/// back as it was. No test reads or writes the real one.
struct ZenCrontabSafetyTests {
    private let begin = "# >>> ZenCODE cron >>>"
    private let end = "# <<< ZenCODE cron <<<"

    @Test
    func addingAndRemovingPromptsKeepsEveryOtherLine() throws {
        let before = ["# jobs", "SHELL=/bin/zsh", "  0 3 * * *\t/usr/bin/backup --full   ", "", "0 1 * * * /bin/true"]
        let after = ["@reboot echo 'started'"]
        // Written before ZenCRON existed, with a PATH edited by hand.
        let block = [
            begin,
            "PATH=/opt/zen/bin:/usr/bin:/bin",
            "MAILTO=ops@example.com",
            "# zencode-cron id=11111111-1111-1111-1111-111111111111 created=2026-09-10T12:00:00Z",
            "0 9 * * 1-5   zen --working-directory '/w' --jsonl -p 'daily report'"
        ]
        var document = try ZenCrontabDocument.parse(text(before + block + [end] + after))
        let job = ZenCronJobCommand(
            executable: "/Users/me/.zencode/bin/ZenCRON",
            workingDirectory: "/Users/me/it's here",
            outputFormat: .text,
            prompt: "100% done, don't stop"
        )
        document.appendEntry(schedule: try ZenCronSchedule(parsing: "@daily"), job: job)

        let rendered = document.render()
        #expect(rendered.hasPrefix(text(before + after + [""] + block)))
        #expect(rendered.hasSuffix("\n\(end)\n"))

        var reread = try ZenCrontabDocument.parse(rendered)
        #expect(reread == document)
        let jobs = (reread.block?.items ?? []).map { item -> ZenCronJobCommand? in
            guard case let .entry(entry) = item else { return nil }
            return entry.job
        }
        #expect(jobs.count == 2)
        #expect(jobs.first??.prompt == "daily report")
        #expect(jobs.last == job)

        try reread.removeItem(number: 2)
        try reread.removeItem(number: 1)
        reread.setMailTo(nil)
        #expect(reread.render() == text(before + after))
    }

    /// Without a readable block nothing says which lines are ZenCODE's.
    @Test(arguments: [
        ["0 1 * * * /bin/true", "# >>> ZenCODE cron >>>", "MAILTO=ops@example.com"],
        ["# >>> ZenCODE cron >>>", "# >>> ZenCODE cron >>>", "# <<< ZenCODE cron <<<"],
        ["# >>> ZenCODE cron >>>", "# <<< ZenCODE cron <<<", "# >>> ZenCODE cron >>>", "# <<< ZenCODE cron <<<"]
    ])
    func anUnbalancedOrRepeatedBlockIsRefused(_ lines: [String]) {
        #expect {
            try ZenCrontabDocument.parse(text(lines))
        } throws: { error in
            if case ZenCrontabError.malformedBlock = error { return true }
            return false
        }
    }

    /// Read as an empty crontab, a failure would replace the user's own.
    @Test
    func aFailedReadIsNotAnEmptyCrontab() throws {
        #expect(try SystemCrontabClient.classifyRead(status: 1, stdout: "", stderr: "crontab: no crontab for me") == "")
        #expect(throws: ZenCrontabError.self) {
            try SystemCrontabClient.classifyRead(status: 1, stdout: "", stderr: "crontab: Operation not permitted")
        }
    }

    private func text(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }
}
