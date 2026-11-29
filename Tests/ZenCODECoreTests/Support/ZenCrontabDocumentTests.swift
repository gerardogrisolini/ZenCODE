//
//  ZenCrontabDocumentTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Crontab document")
struct ZenCrontabDocumentTests {
    static let begin = "# >>> ZenCODE cron >>>"
    static let end = "# <<< ZenCODE cron <<<"
    private static let defaultPath = "/usr/local/bin:/usr/bin:/bin"
    /// The `PATH=` line every rendered block starts with.
    static let pathLine = "PATH=/usr/local/bin:/usr/bin:/bin"

    let firstID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    let secondID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    /// 2026-09-10T12:00:00Z
    let createdAt = Date(timeIntervalSince1970: 1_789_041_600)

    func makeJob(
        outputFormat: ZenCronJobCommand.OutputFormat = .text,
        promptFile: String? = nil,
        prompt: String? = "summarize the repo"
    ) -> ZenCronJobCommand {
        ZenCronJobCommand(
            executable: "zen",
            supportDirectory: nil,
            agentName: nil,
            workingDirectory: "/Users/me/project",
            outputFormat: outputFormat,
            promptFile: promptFile,
            prompt: prompt
        )
    }

    func schedule(_ text: String) throws -> ZenCronSchedule {
        try ZenCronSchedule(parsing: text)
    }

    func entries(of document: ZenCrontabDocument) -> [ZenCronEntry] {
        (document.block?.items ?? []).compactMap { item in
            if case let .entry(entry) = item { return entry }
            return nil
        }
    }

    private func expectRoundTrip(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let parsed = try ZenCrontabDocument.parse(text)
        let reparsed = try ZenCrontabDocument.parse(parsed.render())
        #expect(reparsed == parsed, sourceLocation: sourceLocation)
        #expect(reparsed.render() == parsed.render(), sourceLocation: sourceLocation)
    }

    var sampleBlockLines: [String] {
        [
            Self.begin,
            Self.pathLine,
            "MAILTO=ops@example.com",
            "# zencode-cron id=11111111-1111-1111-1111-111111111111 created=2026-09-10T12:00:00Z",
            "0 9 * * 1-5 zen --working-directory '/w' --jsonl -p 'daily report'",
            "# zencode-cron id=22222222-2222-2222-2222-222222222222 created=2026-09-11T08:30:00Z",
            "@hourly '/usr/local/bin/zen' --agent 'ops' --working-directory '/w' --jsonl -p 'status'",
            Self.end
        ]
    }

    /// A block whose `PATH=` was edited by hand, with `MAILTO=` before the entries.
    private var customPathBlockLines: [String] {
        [
            Self.begin,
            "PATH=/opt/zen/bin:/usr/local/bin:/usr/bin:/bin",
            "MAILTO=ops@example.com",
            "# zencode-cron id=11111111-1111-1111-1111-111111111111 created=2026-09-10T12:00:00Z",
            "0 9 * * 1-5 zen --working-directory '/w' --jsonl -p 'daily report'",
            Self.end
        ]
    }

    // MARK: - parse: block contents

    @Test
    func parsesMailToAndEntries() throws {
        let text = (["0 1 * * * /bin/true"] + [""] + sampleBlockLines).joined(separator: "\n") + "\n"
        let document = try ZenCrontabDocument.parse(text)

        #expect(document.foreignLines == ["0 1 * * * /bin/true"])
        let block = try #require(document.block)
        #expect(block.path == nil)
        #expect(block.mailTo == "ops@example.com")
        #expect(block.items.count == 2)

        let found = entries(of: document)
        #expect(found.count == 2)

        #expect(found[0].id == firstID)
        #expect(found[0].createdAt == createdAt)
        #expect(found[0].schedule == "0 9 * * 1-5")
        #expect(found[0].cronCommand == "zen --working-directory '/w' --jsonl -p 'daily report'")
        #expect(found[0].job?.executable == "zen")
        #expect(found[0].job?.prompt == "daily report")
        #expect(found[0].job?.agentName == nil)
        // Lines written before the text format existed carry `--jsonl`.
        #expect(found[0].job?.outputFormat == .jsonl)

        #expect(found[1].id == secondID)
        #expect(found[1].schedule == "@hourly")
        // A line written with a full path (older ZenCODE, or by hand) still decodes.
        #expect(found[1].job?.executable == "/usr/local/bin/zen")
        #expect(found[1].job?.agentName == "ops")
        #expect(found[1].job?.outputFormat == .jsonl)
        #expect(found[1].markerLine == sampleBlockLines[5])
        #expect(found[1].cronLine == sampleBlockLines[6])
    }

    @Test
    func entryWithPercentEscapesDecodesItsJob() throws {
        let job = makeJob(prompt: "100% done, 5%% more")
        var document = ZenCrontabDocument()
        try document.appendEntry(schedule: schedule("0 0 * * *"), job: job, id: firstID, createdAt: createdAt)

        let parsed = try ZenCrontabDocument.parse(document.render())
        let entry = try #require(entries(of: parsed).first)
        #expect(entry.cronCommand.contains("\\%"))
        #expect(!entry.cronCommand.replacingOccurrences(of: "\\%", with: "").contains("%"))
        #expect(entry.job == job)
    }

    // MARK: - PATH

    private let entryMarker = "# zencode-cron id=11111111-1111-1111-1111-111111111111 created=2026-09-10T12:00:00Z"
    private let entryCron = "@daily zen --working-directory '/w' --jsonl -p 'x'"

    @Test
    func aBlockWithoutAPathLineHasTheDefaultPathAndGainsTheLineWhenRendered() throws {
        let legacy = [
            Self.begin,
            "MAILTO=ops@example.com",
            entryMarker,
            "@daily '/usr/local/bin/zen' --working-directory '/w' --jsonl -p 'x'",
            Self.end
        ]
        let document = try ZenCrontabDocument.parse(legacy.joined(separator: "\n") + "\n")
        #expect(document.block?.path == nil)
        #expect(document.block?.mailTo == "ops@example.com")
        #expect(document.effectivePath == Self.defaultPath)

        let rendered = [legacy[0], Self.pathLine] + legacy.dropFirst()
        #expect(document.render() == rendered.joined(separator: "\n") + "\n")
    }

    @Test
    func removingTheLastItemWithoutMailToDropsTheBlockAndRestoresTheOriginalTextByteForByte() throws {
        let original = "# jobs\nSHELL=/bin/zsh\n  0 3 * * *\t/usr/bin/backup --full   \n\n0 1 * * * /bin/true\n"
        let defaultBlock = [Self.begin, Self.pathLine, entryMarker, entryCron, Self.end]
        let customBlock = [Self.begin, "PATH=/opt/bin:/usr/bin", entryMarker, entryCron, Self.end]

        for block in [defaultBlock, customBlock] {
            let text = original + "\n" + block.joined(separator: "\n") + "\n"
            var document = try ZenCrontabDocument.parse(text)
            #expect(document.render() == text)

            try document.removeItem(number: 1)
            #expect(document.block == nil)
            #expect(document.render() == original)
            #expect(Array(document.render().utf8) == Array(original.utf8))
        }
    }

    @Test
    func parseRenderParseIsStableForRealisticBlocks() throws {
        let variants: [[String]] = [
            sampleBlockLines,
            ["x", "y"] + sampleBlockLines,
            ["x", ""] + sampleBlockLines + ["", "y", ""],
            sampleBlockLines + ["after"],
            [Self.begin, "# zencode-cron id=broken", "0 9 * * * cmd", "junk line", Self.end, "tail"],
            customPathBlockLines,
            ["x", ""] + customPathBlockLines + ["", "y"],
            [Self.begin, "MAILTO=ops@example.com", "PATH=/opt/bin:/usr/bin"] + sampleBlockLines.dropFirst(3)
        ]
        for lines in variants {
            try expectRoundTrip(lines.joined(separator: "\n") + "\n")
        }
    }

    // MARK: - errors
}
