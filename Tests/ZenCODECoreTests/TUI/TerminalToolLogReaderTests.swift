//
//  TerminalToolLogReaderTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The reader of the tool logs, driven only by fakes: no test starts `log` or
/// `journalctl`, reads a system log file, or writes to the system log.
@Suite("TerminalToolLogReader")
struct TerminalToolLogReaderTests {
    typealias Fixture = ToolLogFixture
    typealias Reader = TerminalToolLogReader

    // MARK: - macOS: Unified Logging

    @Test
    func unifiedLogReturnsTheNewestRecordFirstWithATitleAndADetail() async throws {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: recorder
        ) { _ in
            // `log show` prints the oldest entry first.
            Fixture.result([
                Fixture.unifiedLine(
                    message: Fixture.message(tool: "local.read"),
                    timestamp: "2026-12-04 08:50:45.948999+0100"
                ),
                Fixture.unifiedLine(
                    message: Fixture.message(
                        tool: "search.locate",
                        status: "failed",
                        summary: "no matches",
                        durationMilliseconds: 1_500
                    ),
                    timestamp: "2026-12-04 08:51:02.000001+0100"
                )
            ])
        }

        let records = try await Reader.recent(in: environment)

        #expect(records.map(\.time) == ["2026-12-04 08:51:02", "2026-12-04 08:50:45"])
        #expect(records.map(\.title) == [
            "● 2026-12-04 08:51:02 · search.locate · Docs/security.md · 1500 ms",
            "● 2026-12-04 08:50:45 · local.read · Docs/security.md · 235 ms"
        ])
        let detail = try #require(records.first).detail
        #expect(detail.hasPrefix(
            "Time: 2026-12-04 08:51:02\n"
                + "Source: Unified Logging (com.zencode.zen / tool-execution)\n\n{\n"
        ))
        #expect(detail.contains("\"tool\" : \"search.locate\""))
        #expect(detail.contains("\"summary\" : \"no matches\""))
        #expect(detail.contains("\"agentName\" : \"Developer\""))
        #expect(detail.contains("\"path\" : \"Docs/security.md\""))
        #expect(recorder.calls.count == 1)
    }

    @Test
    func unifiedLogAsksForTheWritersSubsystemAndCategoryOfTheLastDay() async throws {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: recorder
        ) { _ in Fixture.result() }

        let records = try await Reader.recent(in: environment)

        #expect(records.isEmpty)
        #expect(recorder.calls == [
            Fixture.Call(
                executable: "/usr/bin/log",
                arguments: [
                    "show",
                    "--predicate", "subsystem == \"com.zencode.zen\" AND category == \"tool-execution\"",
                    "--style", "ndjson",
                    "--last", "1d"
                ]
            )
        ])
        #expect(ToolExecutionLog.subsystem == "com.zencode.zen")
        #expect(ToolExecutionLog.category == "tool-execution")
    }

    @Test
    func unifiedLogRetriesANarrowerWindowInsteadOfShowingTheHeadOfACutAnswer() async throws {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: recorder
        ) { call in
            switch call.arguments.last {
            case "1d", "1h":
                // The limit keeps the head: the oldest records of the window.
                Fixture.result(
                    [Fixture.unifiedLine(message: Fixture.message(tool: "oldest"))],
                    exitCode: 15,
                    truncated: true
                )
            default:
                Fixture.result([Fixture.unifiedLine(message: Fixture.message(tool: "latest"))])
            }
        }

        let records = try await Reader.recent(in: environment)

        #expect(recorder.calls.map(\.arguments.last) == ["1d", "1h", "5m"])
        #expect(records.count == 1)
        #expect(records.first?.title.contains("· latest ·") == true)
    }

    @Test
    func unifiedLogRetriesANarrowerWindowAfterATimeout() async throws {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: recorder
        ) { call in
            if call.arguments.last == "1d" { return Fixture.result(timedOut: true) }
            return Fixture.result([Fixture.unifiedLine(message: Fixture.message(tool: "found"))])
        }

        let records = try await Reader.recent(in: environment)

        #expect(recorder.calls.map(\.arguments.last) == ["1d", "1h"])
        #expect(recorder.calls.map(\.timeout) == [10, 6])
        #expect(records.count == 1)
        #expect(records.first?.title.contains("· found ·") == true)
    }

    @Test
    func unifiedLogReportsTimeoutAfterAllWindowsTimeOut() async {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: recorder
        ) { _ in Fixture.result(timedOut: true) }

        await #expect(throws: TerminalToolLogError.timedOut) {
            try await Reader.recent(in: environment)
        }
        #expect(recorder.calls.map(\.arguments.last) == ["1d", "1h", "5m"])
        #expect(recorder.calls.map(\.timeout) == [10, 6, 4])
    }

    @Test
    func unifiedLogDoesNotRetryAnExitFailure() async {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: recorder
        ) { _ in Fixture.result(stderr: "usage error", exitCode: 64) }

        await #expect(throws: TerminalToolLogError.failed("log exited with status 64: usage error")) {
            try await Reader.recent(in: environment)
        }
        #expect(recorder.calls.map(\.arguments.last) == ["1d"])
        #expect(recorder.calls.map(\.timeout) == [10])
    }

    @Test
    func unifiedLogFailsExplicitlyWhenEvenTheNarrowestWindowIsCut() async {
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result([Fixture.unifiedLine(message: Fixture.message())], exitCode: 15, truncated: true) }

        let error = await #expect(throws: TerminalToolLogError.self) {
            try await Reader.recent(in: environment)
        }
        #expect(error?.errorDescription?.contains("exceeds the size limit") == true)
    }

    @Test
    func unifiedLogReportsWhyItCouldNotBeRead() async {
        func environment(
            executables: Set<String> = [Reader.logPath],
            run: @escaping @Sendable (Fixture.Call) throws -> AsyncProcessResult
        ) -> Reader.Environment {
            Fixture.environment(backend: .unifiedLog, executables: executables, run: run)
        }

        await #expect(throws: TerminalToolLogError.unavailable("/usr/bin/log")) {
            try await Reader.recent(in: environment(executables: []) { _ in Fixture.result() })
        }
        await #expect(throws: TerminalToolLogError.timedOut) {
            try await Reader.recent(in: environment { _ in Fixture.result(timedOut: true) })
        }
        await #expect(throws: TerminalToolLogError.failed("log exited with status 64: usage error")) {
            try await Reader.recent(in: environment { _ in
                Fixture.result(stderr: "usage error\nmore", exitCode: 64)
            })
        }
        await #expect(throws: TerminalToolLogError.failed("spawn failed")) {
            try await Reader.recent(in: environment { _ in throw Fixture.FakeFailure(text: "spawn failed") })
        }
    }

    @Test
    func unifiedLogLeavesOutARecordTheLoggerCut() async throws {
        // Unified Logging keeps about 1 KB of a message, and the arguments come
        // before the tool in it, so a cut record has lost its tool. Even when the
        // text it kept still holds the session ID, a fragment has no certain
        // owner: nothing is deduced from it.
        let long = Fixture.message(summary: String(repeating: "x", count: 3_000))
        let cut = Fixture.cut(long, bytes: 1_020) + "<…>"
        #expect(cut.contains("\"sessionID\":\"terminal-1\""))
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in
            Fixture.result([
                Fixture.unifiedLine(message: cut),
                Fixture.unifiedLine(message: Fixture.message(tool: "whole"))
            ])
        }

        let records = try await Reader.recent(in: environment)

        #expect(records.map(\.tool) == ["whole"])
        #expect(records.allSatisfy { !$0.title.contains("incomplete record") })
    }

    @Test
    func unifiedLogSkipsLinesThatAreNotToolRecords() async throws {
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in
            Fixture.result([
                #"{"count":1,"finished":1}"#,
                "{not json",
                "plain text",
                Fixture.unifiedLine(message: Fixture.message(tool: "other.subsystem"), subsystem: "com.example"),
                Fixture.unifiedLine(message: Fixture.message(tool: "other.category"), category: "diagnostics"),
                Fixture.unifiedLine(message: Fixture.message(tool: "kept"))
            ])
        }

        let records = try await Reader.recent(in: environment)

        #expect(records.map { $0.title.contains("· kept ·") } == [true])
    }

    @Test
    func theRecordCountIsBounded() async throws {
        let lines = (0..<250).map { Fixture.unifiedLine(message: Fixture.message(tool: "tool.\($0)")) }
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result(lines) }

        let records = try await Reader.recent(in: environment)

        #expect(records.count == Reader.maximumRecords)
        #expect(records.first?.title.contains("· tool.249 ·") == true)
        #expect(records.last?.title.contains("· tool.150 ·") == true)
    }

    // MARK: - Platform

    @Test
    func aPlatformWithoutASystemLogReaderThrows() async {
        await #expect(throws: TerminalToolLogError.unsupportedPlatform) {
            try await Reader.recent(in: Fixture.environment(backend: nil))
        }
    }

    @Test
    func theLiveEnvironmentReadsThePlatformsOwnLog() {
        #if os(macOS)
        #expect(Reader.Environment.live(sessionID: "terminal-1").backend == .unifiedLog)
        #elseif os(Linux)
        #expect(Reader.Environment.live(sessionID: "terminal-1").backend == .journalAndSyslog)
        #endif
        #expect(Reader.Environment.live(sessionID: "terminal-1").sessionID == "terminal-1")
    }

    @Test
    func theReaderMatchesTheWriter() {
        let call = DirectAgentToolCall(
            id: "call_1",
            name: "local.read",
            argumentsObject: [:],
            argumentsJSON: "{}"
        )
        let entry = ToolExecutionLog.makeEntry(
            context: ToolExecutionContext(),
            sessionID: nil,
            toolCall: call,
            workingDirectory: URL(fileURLWithPath: "/work"),
            status: .completed,
            summary: "ok",
            duration: nil,
            error: nil
        )
        #expect(entry.event == Reader.eventName)
        #expect(SystemLogEmitter.linuxTag == Reader.syslogTag)
        #expect(Reader.journalctlPaths.allSatisfy { $0.hasPrefix("/") })
        #expect(Reader.syslogPaths.allSatisfy { $0.hasPrefix("/var/log/") })
    }
}
