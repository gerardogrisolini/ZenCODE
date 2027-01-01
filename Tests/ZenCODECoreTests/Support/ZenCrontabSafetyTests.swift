//
//  ZenCrontabSafetyTests.swift
//  ZenCODE
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Stands in for the crontab of the user.
final class InMemoryCrontab: CrontabClient {
    private let state: Mutex<(text: String, writes: Int)>

    init(_ text: String = "") {
        state = Mutex((text, 0))
    }

    var writes: Int { state.withLock { $0.writes } }

    func readCrontab() -> String { state.withLock { $0.text } }

    func writeCrontab(_ text: String) {
        state.withLock { $0 = (text, $0.writes + 1) }
    }
}

/// `/cron` rewrites the user's whole crontab: what it did not write must come
/// back as it was. No test reads or writes the real one.
struct ZenCrontabSafetyTests {
    private let begin = "# >>> ZenCODE cron >>>"
    private let end = "# <<< ZenCODE cron <<<"

    @Test
    func addingAndRemovingPromptsKeepsEveryOtherLine() throws {
        let before = ["# jobs", "SHELL=/bin/zsh", "  0 3 * * *\t/usr/bin/backup --full   ", "", "0 1 * * * /bin/true"]
        let after = ["@reboot echo 'started'"]
        // With a PATH edited by hand.
        let block = [
            begin,
            "PATH=/opt/zen/bin:/usr/bin:/bin",
            "MAILTO=ops@example.com",
            "# zencode-cron id=11111111-1111-1111-1111-111111111111 created=2026-09-10T12:00:00Z",
            "0 9 * * 1-5   zen --working-directory '/w' --jsonl -p 'daily report'"
        ]
        var document = try ZenCrontabDocument.parse(text(before + block + [end] + after))
        let job = ZenCronJobCommand(
            executable: ZenCronJobCommand.zenExecutable,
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

    /// The folder of the session is written on the job's line: a line break in
    /// its name would add lines to the crontab.
    @Test
    func aWorkingDirectoryWithALineBreakIsNeverWritten() async throws {
        try await ChatFixture.run { fixture in
            let folder = fixture.workspace.appendingPathComponent("a\n* * * * * id")
            let controller = try ChatFixture(support: fixture.support, workspace: folder).makeController()
            let crontab = InMemoryCrontab()
            let command = ChannelCronCommand(
                crontabClient: crontab,
                jobRunner: SystemCronJobRunner(),
                zenLocator: { _ in "/usr/local/bin/zen" },
                zenWarning: { _ in nil }
            )
            let (outputs, sink) = AsyncStream.makeStream(of: ChannelCommandOutput.self)

            await command.run("/cron add @daily hello", controller: controller) { sink.yield($0) }
            sink.finish()

            var received: [ChannelCommandOutput] = []
            for await output in outputs {
                received.append(output)
            }
            let refusal = ZenCrontabError.invalidDirectory(reason: "its path contains a line break")
            #expect(received == [.failure("ZenCODE: \(refusal.localizedDescription)")])
            #expect(crontab.writes == 0)
        }
    }

    /// Earlier versions wrote lines that run ZenCRON: only that word of them
    /// changes, and only where ZenCODE wrote the line. The block stays where it
    /// is: its `PATH` and `MAILTO` reach the lines of the user that follow it.
    @Test
    func linesThatRunZenCRONRunZenAndNothingElseChanges() throws {
        let zenCRON = "'/Users/it'\\''s me/.zencode/bin/ZenCRON'"
        let own = "15 4 * * * '/Users/me/.zencode/bin/ZenCRON' -p 'mine, outside the block'"
        let marker = "# zencode-cron id=11111111-1111-1111-1111-11111111111"
        // After the block: a line that needs its `PATH` and `MAILTO`, an exact
        // copy of the second entry, and no newline at the end.
        let after = [
            "",
            "30 5 * * * report.sh \r",
            "\(marker)2 created=2026-10-02T12:00:00Z",
            "@daily ZENCODE_SUPPORT_DIRECTORY='/s p' \(zenCRON) --working-directory '/w' --jsonl -f '/a b.md'\r"
        ].joined(separator: "\n")
        func crontab(executable: String, userLines: [String]) -> String {
            text(userLines + [
                "",
                begin,
                "PATH=/opt/zen/bin:/usr/bin:/bin",
                "MAILTO=ops@example.com",
                "\(marker)1 created=2026-10-01T12:00:00Z",
                "0  9 * * 1-5\t \(executable) --agent 'È lei' --working-directory '/w' -p '100\\% di '\\''ZenCRON'\\'' e \(zenCRON.dropFirst())  ",
                "\(marker)2 created=2026-10-02T12:00:00Z",
                "@daily ZENCODE_SUPPORT_DIRECTORY='/s p' \(executable) --working-directory '/w' --jsonl -f '/a b.md'\r",
                "# a note of the user",
                "\(marker)3 created=2026-10-03T12:00:00Z",
                "0 1 * * * zen --working-directory '/w' -p 'already zen'",
                "\(marker)4 created=2026-10-04T12:00:00Z",
                "0 2 * * * \(zenCRON) --working-directory /edited -p 'by hand' | tee /tmp/log",
                "\(marker)5 created=2026-10-05T12:00:00Z",
                "0 3 * * * '/opt/other/zen' --working-directory '/w' -p 'another zen'",
                end
            ]) + after
        }
        let client = InMemoryCrontab(crontab(executable: zenCRON, userLines: ["SHELL=/bin/zsh", own]))

        let (document, notice) = try ZenCrontabDocument.readConvertingZenCRON(from: client)

        let expected = crontab(executable: "zen", userLines: ["SHELL=/bin/zsh", own])
        #expect(Data(client.readCrontab().utf8) == Data(expected.utf8))
        #expect(try ZenCrontabDocument.parse(client.readCrontab()) == document)
        #expect(notice?.contains("2 scheduled prompts") == true)
        // Once is enough.
        #expect(try ZenCrontabDocument.readConvertingZenCRON(from: client).notice == nil)
        #expect(client.writes == 1)

        // Its files stay while a line needs them; a prompt that names it does not.
        #expect(RetiredZenCRON.reasonToKeepFiles(crontab: client) != nil)
        let ours = try #require(client.readCrontab().components(separatedBy: "\(marker)3").first)
        #expect(RetiredZenCRON.reasonToKeepFiles(crontab: InMemoryCrontab(ours + end + "\n")) != nil)
        let onlyPrompts = ours.replacingOccurrences(of: own + "\n", with: "# ZenCRON was here\n")
        #expect(RetiredZenCRON.reasonToKeepFiles(crontab: InMemoryCrontab(onlyPrompts + end + "\n")) == nil)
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
