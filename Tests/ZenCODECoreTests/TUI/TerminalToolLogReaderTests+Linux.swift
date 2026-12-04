//
//  TerminalToolLogReaderTests+Linux.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The Linux and WSL sources of the reader, run on any host over fakes.
extension TerminalToolLogReaderTests {
    static let journalctl = Reader.journalctlPaths[0]

    @Test
    func journalKeepsOnlyToolRecordsAmongTheEntriesOfTheSharedTag() async throws {
        let recorder = Fixture.Recorder()
        let cut = Fixture.cut(Fixture.message(summary: String(repeating: "x", count: 3_000)), bytes: 300)
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl],
            recorder: recorder
        ) { _ in
            // `journalctl -r` prints the newest entry first.
            Fixture.result([
                Fixture.journalLine(message: Fixture.message(tool: "newest"), microseconds: "1796383845000000"),
                Fixture.journalLine(message: "[MemoryService][ERROR] boom"),
                Fixture.journalLine(message: #"{"status":"completed","error":null,"summary":"not ours"}"#),
                Fixture.journalLine(message: #"{"event":"other_event","tool":"x"}"#),
                Fixture.journalBytesLine(message: Fixture.message(tool: "from.bytes")),
                Fixture.journalLine(message: nil),
                Fixture.journalLine(message: cut),
                Fixture.journalLine(message: "plain text"),
                "not json"
            ])
        }

        let records = try await Reader.recent(in: environment)

        #expect(records.count == 3)
        #expect(records[0].title == "● 2026-12-04 11:30:45 · newest · Docs/security.md · 235 ms")
        #expect(records[0].detail.hasPrefix("Time: 2026-12-04 11:30:45\nSource: systemd journal (tag zen)\n\n{"))
        #expect(records[1].title.contains("· from.bytes ·"))
        #expect(records[2].title == "2026-12-04 11:30:45 · incomplete record")
        #expect(recorder.calls == [
            Fixture.Call(
                executable: Self.journalctl,
                arguments: ["-t", "zen", "-o", "json", "-a", "--no-pager", "-r", "-n", "1000"]
            )
        ])
    }

    @Test(arguments: ["-1", "abc", "99999999999999999999", "253402300800000000"])
    func aJournalTimeThatIsNotARealisticDateIsLeftOut(_ microseconds: String) async throws {
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl]
        ) { _ in
            Fixture.result([Fixture.journalLine(message: Fixture.message(), microseconds: microseconds)])
        }

        let records = try await Reader.recent(in: environment)

        #expect(records.map(\.title) == ["● local.read · Docs/security.md · 235 ms"])
        #expect(records.first?.detail.hasPrefix("Source: systemd journal (tag zen)\n\n{") == true)
    }

    @Test
    func theSyslogFilesAnswerWhenThereIsNoJournal() async throws {
        let user = [
            Fixture.syslogLine(message: Fixture.message(tool: "old")),
            Fixture.syslogLine(message: "[Diagnostics][INFO] not a tool record"),
            Fixture.syslogLine(tag: "zenith[7]", message: Fixture.message(tool: "other.tag")),
            Fixture.syslogLine(tag: "sudo", message: Fixture.message(tool: "other.program")),
            Fixture.syslogLine(
                time: "2026-12-04T11:31:00.123456+01:00",
                tag: "zen",
                message: Fixture.message(tool: "new")
            ),
            "garbage without a tag"
        ].joined(separator: "\n")
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/user.log": .tail(user)],
            recorder: recorder
        )

        let records = try await Reader.recent(in: environment)

        #expect(records.map(\.title) == [
            "● 2026-12-04T11:31:00.123456+01:00 · new · Docs/security.md · 235 ms",
            "● Dec 4 11:30:45 · old · Docs/security.md · 235 ms"
        ])
        #expect(records[1].detail.hasPrefix("Time: Dec 4 11:30:45\nSource: /var/log/user.log\n\n{"))
        #expect(recorder.calls.isEmpty)
    }

    @Test
    func aSyslogFileWithoutToolRecordsLeavesTheNextOneToAnswer() async throws {
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            files: [
                "/var/log/user.log": .tail(Fixture.syslogLine(message: "[Diagnostics][INFO] hello")),
                "/var/log/syslog": .tail(Fixture.syslogLine(message: Fixture.message(tool: "from.syslog")))
            ]
        )

        let records = try await Reader.recent(in: environment)

        #expect(records.count == 1)
        #expect(records.first?.detail.contains("Source: /var/log/syslog\n") == true)
    }

    @Test
    func aJournalWithoutPermissionLeavesTheSyslogFilesToAnswer() async throws {
        let hint = "Hint: You are currently not seeing messages from other users and the system.\n"
            + "No journal files were opened due to insufficient permissions."
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl],
            files: ["/var/log/syslog": .tail(Fixture.syslogLine(message: Fixture.message(tool: "from.syslog")))]
        ) { _ in Fixture.result(stderr: hint) }

        let records = try await Reader.recent(in: environment)

        #expect(records.map { $0.title.contains("· from.syslog ·") } == [true])
    }

    @Test
    func aJournalWithoutPermissionAndNoOtherSourceIsAnError() async {
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl]
        ) { _ in Fixture.result(stderr: "No journal files were opened due to insufficient permissions.") }

        let error = await #expect(throws: TerminalToolLogError.self) {
            try await Reader.recent(in: environment)
        }
        #expect(error?.errorDescription?.contains("insufficient permissions") == true)
    }

    @Test
    func logsThatCanBeReadWithoutToolRecordsAreAnEmptyAnswerNotAnError() async throws {
        let journal = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl]
        ) { _ in Fixture.result() }
        let files = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/syslog": .tail(Fixture.syslogLine(message: "[Diagnostics][INFO] hello"))]
        )
        // One source unreadable does not hide that another was read and is empty.
        let mixed = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/user.log": .failing, "/var/log/syslog": .tail("")]
        )

        #expect(try await Reader.recent(in: journal).isEmpty)
        #expect(try await Reader.recent(in: files).isEmpty)
        #expect(try await Reader.recent(in: mixed).isEmpty)
    }

    @Test
    func aMachineWithNoJournalAndNoSyslogFileIsUnavailable() async {
        await #expect(throws: TerminalToolLogError.unavailable(
            "/usr/bin/journalctl, /var/log/user.log, /var/log/syslog, /var/log/messages"
        )) {
            try await Reader.recent(in: Fixture.environment(backend: .journalAndSyslog))
        }
    }

    @Test
    func anUnreadableLogIsAnErrorThatNamesTheFile() async {
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/syslog": .failing]
        )

        await #expect(throws: TerminalToolLogError.failed("/var/log/syslog: permission denied")) {
            try await Reader.recent(in: environment)
        }
    }

    // MARK: - Reading a file

    @Test
    func theTailOfAFileStartsAtALineAndIsBounded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-tool-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let large = directory.appendingPathComponent("large.log")
        let line = String(repeating: "x", count: 99) + "\n"
        try String(repeating: line, count: 22_000).write(to: large, atomically: true, encoding: .utf8)
        let small = directory.appendingPathComponent("small.log")
        try "first\nsecond\n".write(to: small, atomically: true, encoding: .utf8)
        let link = directory.appendingPathComponent("link.log")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: small)

        let tail = try #require(try Reader.readFileTail(atPath: large.path))
        #expect(tail.count <= Reader.maximumFileBytes)
        #expect(tail.count > Reader.maximumFileBytes - 200)
        #expect(String(decoding: tail, as: UTF8.self).hasPrefix("x"))
        #expect(tail.count % 100 == 0)
        #expect(try Reader.readFileTail(atPath: small.path) == Data("first\nsecond\n".utf8))
        #expect(try Reader.readFileTail(atPath: link.path) == Data("first\nsecond\n".utf8))
        #expect(try Reader.readFileTail(atPath: directory.appendingPathComponent("missing.log").path) == nil)
        #expect(try Reader.readFileTail(atPath: directory.path) == nil)

        // No line ends in the tail: the one that starts mid-line is not returned.
        let oneLine = directory.appendingPathComponent("oneline.log")
        try String(repeating: "x", count: Reader.maximumFileBytes + 10).write(to: oneLine, atomically: true, encoding: .utf8)
        #expect(try Reader.readFileTail(atPath: oneLine.path) == Data())
    }
}
