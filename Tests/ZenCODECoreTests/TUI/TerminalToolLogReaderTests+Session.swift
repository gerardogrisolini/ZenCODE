//
//  TerminalToolLogReaderTests+Session.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The tool logs of one session: the reader shows the records of the session
/// it is asked for and no others, through every source of the system log, and
/// applies its limit to the records of that session only. Driven only by fakes:
/// no test starts `log` or `journalctl`, reads a system log file, or writes to
/// the system log.
extension TerminalToolLogReaderTests {
    private static let other = "terminal-2"

    /// A record of the shared log and whether the session `terminal-1` owns it.
    struct OwnershipCase: Sendable, CustomTestStringConvertible {
        let name: String
        let message: String
        let isOwned: Bool

        var testDescription: String { name }
    }

    /// The whole account of what the log of a machine holds, which the reader
    /// must tell apart: the writer's own records of every shape, and what is no
    /// one's.
    static let ownershipCases: [OwnershipCase] = {
        typealias F = TerminalToolLogReaderTests.Fixture
        let own = F.ownSessionID
        /// `message` with `member` added to its JSON object, whatever its key order.
        func adding(_ member: String, to message: String) -> String {
            message.replacingOccurrences(of: "{", with: "{\(member),", options: .anchored)
        }
        let cutOwn = F.cut(F.message(summary: String(repeating: "x", count: 3_000)), bytes: 1_020) + "<…>"
        return [
            OwnershipCase(name: "coordinator, own", message: F.message(), isOwned: true),
            OwnershipCase(
                name: "delegated agent of this session",
                message: F.message(sessionID: "dev_session", rootSessionID: own),
                isOwned: true
            ),
            OwnershipCase(
                name: "nested delegated agent, whatever its private session",
                message: F.message(sessionID: "grandchild_session", rootSessionID: own),
                isOwned: true
            ),
            OwnershipCase(name: "coordinator of another session", message: F.message(sessionID: other), isOwned: false),
            OwnershipCase(
                name: "delegated agent of another session",
                message: F.message(sessionID: "dev_session", rootSessionID: other),
                isOwned: false
            ),
            OwnershipCase(
                name: "delegated agent written before the root field: only its private session",
                message: F.message(sessionID: "dev_session"),
                isOwned: false
            ),
            OwnershipCase(
                name: "a root that is not this session prevails over a sessionID that is",
                message: F.message(sessionID: own, rootSessionID: other),
                isOwned: false
            ),
            OwnershipCase(
                name: "a root that is not a string is no attribution, whatever the sessionID",
                message: adding("\"rootSessionID\":42", to: F.message()),
                isOwned: false
            ),
            OwnershipCase(
                name: "a null root is no attribution either",
                message: adding("\"rootSessionID\":null", to: F.message()),
                isOwned: false
            ),
            OwnershipCase(
                name: "an empty root is not this session",
                message: F.message(sessionID: own, rootSessionID: ""),
                isOwned: false
            ),
            OwnershipCase(name: "no session at all", message: F.message(sessionID: nil), isOwned: false),
            OwnershipCase(name: "a session ID is compared exactly: case", message: F.message(sessionID: "Terminal-1"), isOwned: false),
            OwnershipCase(name: "a session ID is compared exactly: prefix", message: F.message(sessionID: "terminal-10"), isOwned: false),
            OwnershipCase(name: "a session ID is compared exactly: suffix", message: F.message(sessionID: "xterminal-1"), isOwned: false),
            OwnershipCase(
                name: "a record cut short, though its text still names this session",
                message: cutOwn,
                isOwned: false
            ),
            OwnershipCase(name: "the plain-text record of the writer", message: "tool_execution status=completed tool=local.read", isOwned: false),
            OwnershipCase(
                name: "another event of this session",
                message: #"{"event":"other_event","sessionID":"terminal-1","tool":"x"}"#,
                isOwned: false
            ),
            OwnershipCase(name: "JSON without an event", message: #"{"sessionID":"terminal-1","tool":"x"}"#, isOwned: false),
            OwnershipCase(name: "another category's line", message: "[MemoryService][ERROR] terminal-1", isOwned: false)
        ]
    }()

    @Test(arguments: ownershipCases)
    func aRecordIsOwnedOnlyWhenItsOwnerIsCertain(_ ownership: OwnershipCase) {
        #expect(Reader.isRecord(ownership.message, ownedBySession: ToolLogFixture.ownSessionID) == ownership.isOwned)
        // A session that is nothing never owns anything.
        #expect(!Reader.isRecord(ownership.message, ownedBySession: ""))
    }

    // MARK: - Each source shows the records of the session and no others

    /// The messages of the cases, tagged by tool so that the answer can name them.
    private static var taggedMessages: [(tool: String, message: String, isOwned: Bool)] {
        var tagged: [(tool: String, message: String, isOwned: Bool)] = []
        for (index, ownership) in ownershipCases.enumerated() {
            // The writer's plain text and the foreign lines carry no JSON to tag.
            guard ownership.message.first == "{",
                  var object = Reader.jsonObject(ownership.message),
                  object["event"] == .string("tool_execution"),
                  object["tool"] != nil else {
                tagged.append(("untagged.\(index)", ownership.message, ownership.isOwned))
                continue
            }
            object["tool"] = .string("case.\(index)")
            tagged.append(("case.\(index)", ToolLogFixture.encode(object), ownership.isOwned))
        }
        return tagged
    }

    private static var ownedTools: [String] {
        taggedMessages.filter(\.isOwned).map(\.tool)
    }

    @Test
    func unifiedLogShowsOnlyTheRecordsOfTheSession() async throws {
        let messages = Self.taggedMessages
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result(messages.map { Fixture.unifiedLine(message: $0.message) }) }

        let records = try await Reader.recent(in: environment)

        // The newest first: the log prints the oldest first.
        #expect(records.compactMap(\.tool) == Self.ownedTools.reversed())
        #expect(records.count == Self.ownedTools.count)
    }

    @Test
    func theJournalShowsOnlyTheRecordsOfTheSession() async throws {
        let messages = Self.taggedMessages
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl]
        ) { _ in
            // `journalctl -r` prints the newest entry first.
            Fixture.result(messages.reversed().map { Fixture.journalLine(message: $0.message) })
        }

        let records = try await Reader.recent(in: environment)

        #expect(records.compactMap(\.tool) == Self.ownedTools.reversed())
        #expect(records.count == Self.ownedTools.count)
    }

    @Test
    func theSyslogFilesShowOnlyTheRecordsOfTheSession() async throws {
        let text = Self.taggedMessages.map { Fixture.syslogLine(message: $0.message) }.joined(separator: "\n")
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/user.log": .tail(text)]
        )

        let records = try await Reader.recent(in: environment)

        #expect(records.compactMap(\.tool) == Self.ownedTools.reversed())
        #expect(records.count == Self.ownedTools.count)
    }

    @Test
    func aSessionWithNoRecordOfItsOwnSeesNothingOfTheOthers() async throws {
        let others = [
            Fixture.message(tool: "elsewhere", sessionID: Self.other),
            Fixture.message(tool: "agent.elsewhere", sessionID: "dev_session", rootSessionID: Self.other)
        ]
        let unified = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result(others.map { Fixture.unifiedLine(message: $0) }) }
        let journal = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl]
        ) { _ in Fixture.result(others.map { Fixture.journalLine(message: $0) }) }
        let files = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/user.log": .tail(others.map { Fixture.syslogLine(message: $0) }.joined(separator: "\n"))]
        )

        #expect(try await Reader.recent(in: unified).isEmpty)
        #expect(try await Reader.recent(in: journal).isEmpty)
        #expect(try await Reader.recent(in: files).isEmpty)
    }

    @Test
    func theSameLogServesEachSessionItsOwnRecords() async throws {
        let lines = [
            Fixture.unifiedLine(message: Fixture.message(tool: "a.main", sessionID: "terminal-a")),
            Fixture.unifiedLine(message: Fixture.message(tool: "b.main", sessionID: "terminal-b")),
            Fixture.unifiedLine(
                message: Fixture.message(tool: "a.child", sessionID: "child_session", rootSessionID: "terminal-a")
            ),
            Fixture.unifiedLine(
                message: Fixture.message(tool: "b.child", sessionID: "child_session", rootSessionID: "terminal-b")
            )
        ]
        func tools(of sessionID: String) async throws -> [String] {
            let environment = Fixture.environment(
                backend: .unifiedLog,
                sessionID: sessionID,
                executables: [Reader.logPath]
            ) { _ in Fixture.result(lines) }
            return try await Reader.recent(in: environment).compactMap(\.tool)
        }

        #expect(try await tools(of: "terminal-a") == ["a.child", "a.main"])
        #expect(try await tools(of: "terminal-b") == ["b.child", "b.main"])
        // The private session of a delegated agent is nobody's to ask for.
        #expect(try await tools(of: "child_session").isEmpty)
    }

    @Test(arguments: ["", "   ", "\n\t"])
    func aBlankSessionHasNoRecordsAndReadsNothing(_ sessionID: String) async throws {
        let recorder = Fixture.Recorder()
        let environment = Fixture.environment(
            backend: .unifiedLog,
            sessionID: sessionID,
            executables: [Reader.logPath],
            recorder: recorder
        ) { _ in Fixture.result([Fixture.unifiedLine(message: Fixture.message(sessionID: sessionID))]) }

        #expect(try await Reader.recent(in: environment).isEmpty)
        #expect(recorder.calls.isEmpty)
    }

    // MARK: - The writer's own records

    /// The record the writer emits for a call of `sessionID` that belongs to `rootSessionID`.
    private static func writerMessage(
        tool: String,
        sessionID: String,
        rootSessionID: String?,
        summary: String = "ok"
    ) -> String {
        let call = DirectAgentToolCall(
            id: "call_1",
            name: tool,
            argumentsObject: ["path": "Docs/security.md"],
            argumentsJSON: #"{"path":"Docs/security.md"}"#
        )
        let entry = ToolExecutionLog.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "model"),
            sessionID: sessionID,
            rootSessionID: rootSessionID,
            toolCall: call,
            workingDirectory: URL(fileURLWithPath: "/work"),
            status: .completed,
            summary: summary,
            duration: .milliseconds(7),
            error: nil
        )
        return ToolExecutionLog.encodedMessage(for: entry)
    }

    @Test
    func theReaderRoutesWhatTheWriterEmitsByTheRootSession() async throws {
        let main = Self.writerMessage(tool: "main.tool", sessionID: "terminal-1", rootSessionID: nil)
        // The root room of the executor of a delegated agent, which for a
        // coordinator is nil (here the executor's own session is the root).
        let coordinatorWithRoot = Self.writerMessage(tool: "root.is.session", sessionID: "terminal-1", rootSessionID: "terminal-1")
        let child = Self.writerMessage(tool: "child.tool", sessionID: "dev_session", rootSessionID: "terminal-1")
        let nested = Self.writerMessage(tool: "nested.tool", sessionID: "nested_session", rootSessionID: "terminal-1")
        let foreign = Self.writerMessage(tool: "foreign.tool", sessionID: "foreign_session", rootSessionID: "terminal-2")
        // The coordinator's record is as it always was; the delegated agent's adds one key.
        #expect(!main.contains("rootSessionID"))
        #expect(!coordinatorWithRoot.contains("rootSessionID"))
        #expect(child.contains("\"rootSessionID\":\"terminal-1\""))
        #expect(child.contains("\"sessionID\":\"dev_session\""))

        let lines = [main, coordinatorWithRoot, child, foreign, nested].map { Fixture.unifiedLine(message: $0) }
        func tools(of sessionID: String) async throws -> [String] {
            let environment = Fixture.environment(
                backend: .unifiedLog,
                sessionID: sessionID,
                executables: [Reader.logPath]
            ) { _ in Fixture.result(lines) }
            return try await Reader.recent(in: environment).compactMap(\.tool)
        }

        #expect(try await tools(of: "terminal-1") == ["nested.tool", "child.tool", "root.is.session", "main.tool"])
        #expect(try await tools(of: "terminal-2") == ["foreign.tool"])
        #expect(try await tools(of: "dev_session").isEmpty)
    }

    @Test
    func aRecordTheWriterCompactedStillBelongsToItsSession() async throws {
        // Long details cost the record its tail, never its owner.
        let summary = String(repeating: "done ", count: 800)
        let message = Self.writerMessage(
            tool: "long.tool",
            sessionID: "dev_session",
            rootSessionID: "terminal-1",
            summary: summary
        )
        #expect(message.utf8.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(Reader.isRecord(message, ownedBySession: "terminal-1"))
        #expect(!Reader.isRecord(message, ownedBySession: "dev_session"))
    }

    @Test
    func aSessionIDTheWriterWouldChangeMatchesNoRecordInsteadOfWideningTheScope() async throws {
        // The writer redacts what looks like a secret: the record then holds a
        // placeholder, and the reader, which compares the effective ID as it is,
        // shows nothing of it rather than every record of that placeholder.
        let secretLike = "sk-abcdefghijklmnopqrstuvwxyz0123456789"
        let record = Self.writerMessage(tool: "redacted.tool", sessionID: secretLike, rootSessionID: nil)
        guard case let .string(logged)? = Reader.jsonObject(record)?["sessionID"] else {
            Issue.record("the record has no sessionID")
            return
        }
        try #require(logged != secretLike)
        let neighbor = Self.writerMessage(tool: "neighbor.tool", sessionID: "sk-zyxwvutsrqponmlkjihgfedcba9876543210", rootSessionID: nil)
        let environment = Fixture.environment(
            backend: .unifiedLog,
            sessionID: secretLike,
            executables: [Reader.logPath]
        ) { _ in Fixture.result([record, neighbor].map { Fixture.unifiedLine(message: $0) }) }

        #expect(try await Reader.recent(in: environment).isEmpty)
    }

    // MARK: - The limit counts the records of the session

    /// Lines of other sessions, newer than every record of this one, that an early limit would count.
    private static let foreignCount = 300
    private static let ownCount = 150

    private static func foreignMessages() -> [String] {
        (0..<foreignCount).map {
            $0.isMultiple(of: 2)
                ? Fixture.message(tool: "foreign.\($0)", sessionID: other)
                : Fixture.message(tool: "foreign.\($0)", sessionID: "dev_session", rootSessionID: other)
        }
    }

    private static func ownMessages() -> [String] {
        (0..<ownCount).map {
            $0.isMultiple(of: 2)
                ? Fixture.message(tool: "own.\($0)")
                : Fixture.message(tool: "own.\($0)", sessionID: "dev_session", rootSessionID: Fixture.ownSessionID)
        }
    }

    @Test
    func unifiedLogAppliesTheLimitToTheRecordsOfTheSessionNotToTheLinesRead() async throws {
        // Oldest first: the session's records, then the newer ones of the others.
        let lines = (Self.ownMessages() + Self.foreignMessages()).map { Fixture.unifiedLine(message: $0) }
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result(lines) }

        let records = try await Reader.recent(in: environment)

        #expect(records.count == Reader.maximumRecords)
        #expect(records.first?.tool == "own.149")
        #expect(records.last?.tool == "own.50")
        #expect(records.allSatisfy { $0.tool?.hasPrefix("own.") == true })
    }

    @Test
    func theJournalAppliesTheLimitToTheRecordsOfTheSessionNotToTheLinesRead() async throws {
        // Newest first: the others' records, then the session's.
        let lines = (Self.foreignMessages().reversed() + Self.ownMessages().reversed())
            .map { Fixture.journalLine(message: $0) }
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl]
        ) { _ in Fixture.result(lines) }

        let records = try await Reader.recent(in: environment)

        #expect(records.count == Reader.maximumRecords)
        #expect(records.first?.tool == "own.149")
        #expect(records.last?.tool == "own.50")
        #expect(records.allSatisfy { $0.tool?.hasPrefix("own.") == true })
    }

    @Test
    func theSyslogFilesApplyTheLimitToTheRecordsOfTheSessionNotToTheLinesRead() async throws {
        let text = (Self.ownMessages() + Self.foreignMessages())
            .map { Fixture.syslogLine(message: $0) }
            .joined(separator: "\n")
        let environment = Fixture.environment(
            backend: .journalAndSyslog,
            files: ["/var/log/user.log": .tail(text)]
        )

        let records = try await Reader.recent(in: environment)

        #expect(records.count == Reader.maximumRecords)
        #expect(records.first?.tool == "own.149")
        #expect(records.last?.tool == "own.50")
        #expect(records.allSatisfy { $0.tool?.hasPrefix("own.") == true })
    }

    // MARK: - The reads stay bounded and cancellable

    @Test
    func theFilterChangesNeitherTheQueriesNorTheirBounds() async throws {
        let unified = Fixture.Recorder()
        _ = try await Reader.recent(in: Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath],
            recorder: unified
        ) { _ in Fixture.result() })
        let journal = Fixture.Recorder()
        _ = try await Reader.recent(in: Fixture.environment(
            backend: .journalAndSyslog,
            executables: [Self.journalctl],
            recorder: journal
        ) { _ in Fixture.result() })

        // The same windows, predicate, entries, and timeouts as for a read of every session.
        #expect(unified.calls.map(\.arguments) == [[
            "show",
            "--predicate", "subsystem == \"com.zencode.zen\" AND category == \"tool-execution\"",
            "--style", "ndjson",
            "--last", "1d"
        ]])
        #expect(unified.calls.map(\.timeout) == [10])
        #expect(journal.calls.map(\.arguments) == [
            ["-t", "zen", "-o", "json", "-a", "--no-pager", "-r", "-n", "1000"]
        ])
        #expect(journal.calls.map(\.timeout) == [Reader.processTimeout])
    }

    @Test
    func aCancelledReadStaysCancelled() async {
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result([Fixture.unifiedLine(message: Fixture.message())]) }

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Reader.recent(in: environment)
        }

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
