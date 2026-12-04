//
//  TerminalToolLogReaderTests+Records.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// What the reader makes of a message: which ones are tool records, and that
/// nothing it shows can act on a terminal or leak a secret.
extension TerminalToolLogReaderTests {
    /// A message of the shared syslog tag and whether it is a tool record.
    struct IdentityCase: Sendable, CustomTestStringConvertible {
        let name: String
        let message: String
        let isToolRecord: Bool

        var testDescription: String { name }
    }

    static let complete = Fixture.message()

    static let identityCases: [IdentityCase] = [
        IdentityCase(name: "complete record", message: complete, isToolRecord: true),
        IdentityCase(
            name: "complete JSON of another event",
            message: #"{"event":"other","tool":"x","status":"completed"}"#,
            isToolRecord: false
        ),
        IdentityCase(
            name: "complete JSON with only error and status keys",
            message: #"{"error":null,"status":"completed","summary":"s"}"#,
            isToolRecord: false
        ),
        IdentityCase(
            name: "cut record opening with agentID",
            message: Fixture.cut(complete, bytes: 40),
            isToolRecord: true
        ),
        IdentityCase(name: "cut record opening with agentName", message: #"{"agentName":"Dev"#, isToolRecord: true),
        IdentityCase(name: "cut record opening with arguments", message: #"{"arguments":{"path":"x"#, isToolRecord: true),
        IdentityCase(
            name: "cut record that still says its event",
            message: #"{"other":1,"event":"tool_execution","to"#,
            isToolRecord: true
        ),
        IdentityCase(
            name: "cut JSON that opens with a generic key",
            message: #"{"status":"completed","error":{"type":"x"#,
            isToolRecord: false
        ),
        IdentityCase(
            name: "plain text the writer logs when it cannot encode a record",
            message: "tool_execution status=failed tool=local.read",
            isToolRecord: true
        ),
        IdentityCase(name: "diagnostic of another category", message: "[MemoryService][ERROR] boom", isToolRecord: false),
        IdentityCase(name: "empty", message: "", isToolRecord: false)
    ]

    @Test(arguments: identityCases)
    func aRecordOfTheSharedTagIsRecognizedOnlyByItsOwnIdentity(_ identity: IdentityCase) {
        #expect(Reader.isToolRecord(identity.message) == identity.isToolRecord)
    }

    @Test
    func aRecordTheWriterEncodedIsShownRedactedWithItsErrorAndEveryCutOfItStaysARecord() throws {
        struct NetworkDown: LocalizedError {
            var errorDescription: String? { "network down" }
        }
        let call = DirectAgentToolCall(
            id: "call_9",
            name: "web.fetch",
            argumentsObject: [
                "url": "https://user:hunter2@example.com/x",
                "password": "hunter2",
                "apiKey": "sk-abcdefghijklmnopqrstuvwxyz"
            ],
            argumentsJSON: "{}"
        )
        let entry = ToolExecutionLog.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "m"),
            sessionID: "terminal-1",
            toolCall: call,
            workingDirectory: URL(fileURLWithPath: "/work"),
            status: .failed,
            summary: "failed with Bearer abcdef0123456789",
            duration: .milliseconds(42),
            error: NetworkDown()
        )
        let message = ToolExecutionLog.encodedMessage(for: entry)

        let record = Reader.makeRecord(message: message, time: "2026-12-04 08:50:45", source: "test")

        #expect(Reader.isToolRecord(message))
        #expect(record.title == "2026-12-04 08:50:45 · web.fetch · failed · 42 ms")
        #expect(record.detail.contains("\"message\" : \"network down\""))
        #expect(record.detail.contains("[redacted]"))
        for secret in ["hunter2", "sk-abcdefghijklmnopqrstuvwxyz", "abcdef0123456789"] {
            #expect(!record.detail.contains(secret))
        }
        // A logger may cut the message at any byte: it still reads as a record.
        for bytes in [20, 200, 700] {
            let cut = Fixture.cut(message, bytes: bytes)
            #expect(Reader.isToolRecord(cut))
            #expect(Reader.makeRecord(message: cut, time: nil, source: "test").title == "incomplete record")
        }
    }

    @Test
    func theTextOfARecordCannotActOnATerminal() async throws {
        let hostile = "a\u{1B}[2J\u{1B}]8;;http://evil\u{07}b\r\u{9B}31m\u{202E}c\u{2028}d\u{7F}\u{0}"
        let message = Fixture.message(
            tool: hostile,
            status: hostile,
            summary: hostile,
            agentName: hostile,
            arguments: .object([hostile: .string(hostile)])
        )
        let incomplete = "{\"agentID\":\"\(hostile)\",\"arguments\":{\"k\":\"\(hostile)"

        for text in [message, incomplete, hostile] {
            let record = Reader.makeRecord(message: text, time: hostile, source: hostile)
            #expect(!Fixture.containsTerminalControl(record.title))
            #expect(!record.title.contains("\n"))
            #expect(!Fixture.containsTerminalControl(record.detail))
        }
        // The same through a whole answer of the system log.
        let environment = Fixture.environment(
            backend: .unifiedLog,
            executables: [Reader.logPath]
        ) { _ in Fixture.result([Fixture.unifiedLine(message: message), Fixture.unifiedLine(message: hostile)]) }
        let records = try await Reader.recent(in: environment)
        #expect(records.count == 2)
        for record in records {
            #expect(!Fixture.containsTerminalControl(record.title))
            #expect(!Fixture.containsTerminalControl(record.detail))
        }
    }

    @Test
    func theTextOfAnErrorCannotActOnATerminalEither() async {
        let hostile = "boom\u{1B}[2J\u{1B}]0;title\u{07}\u{9B}\u{202E}x\ry"
        for error in [TerminalToolLogError.unavailable(hostile), .failed(hostile)] {
            #expect(!Fixture.containsTerminalControl(error.errorDescription ?? ""))
        }
        // Through the reader: what a child process says, and what it fails with.
        let failures: [@Sendable (Fixture.Call) throws -> AsyncProcessResult] = [
            { _ in throw Fixture.FakeFailure(text: hostile) },
            { _ in Fixture.result(stderr: hostile, exitCode: 1) }
        ]
        for run in failures {
            let environment = Fixture.environment(backend: .unifiedLog, executables: [Reader.logPath], run: run)
            let thrown = await #expect(throws: TerminalToolLogError.self) {
                try await Reader.recent(in: environment)
            }
            #expect(thrown?.errorDescription?.contains("boom") == true)
            #expect(!Fixture.containsTerminalControl(thrown?.errorDescription ?? ""))
        }
    }

    @Test
    func theWritersPlainTextRecordGivesItsToolAndStatusToTheTitle() {
        let record = Reader.makeRecord(
            message: "tool_execution status=failed tool=local.read",
            time: "2026-12-04 08:50:45",
            source: "test"
        )

        #expect(record.title == "2026-12-04 08:50:45 · tool_execution status=failed tool=local.read")
        #expect(!record.detail.contains("Note:"))
        #expect(record.detail.hasSuffix("\n\ntool_execution status=failed tool=local.read"))
    }

    @Test(arguments: ["1e300", "-5", "1.5", "99999999999999999999"])
    func aDurationThatIsNotAMillisecondCountIsLeftOutOfTheTitle(_ duration: String) throws {
        let message = Fixture.message().replacingOccurrences(of: "\"durationMilliseconds\":235", with: "\"durationMilliseconds\":\(duration)")

        let record = Reader.makeRecord(message: message, time: nil, source: "test")

        #expect(record.title == "local.read · completed")
    }

    @Test
    func rawTextIsRedactedAndEveryTextIsBounded() {
        let secret = #"{"agentID":"d","arguments":{"headers":"Authorization: Bearer abcdef0123456789","x":"sk-abcdefghijklmnopqrstuvwxyz"#
        let raw = Reader.makeRecord(message: secret, time: nil, source: "test")
        #expect(!raw.detail.contains("abcdef0123456789"))
        #expect(!raw.detail.contains("sk-abcdefghijklmnopqrstuvwxyz"))
        #expect(raw.detail.contains("[redacted]"))

        let huge = Fixture.message(summary: String(repeating: "s", count: 100_000))
        let bounded = Reader.makeRecord(message: huge, time: nil, source: "test")
        #expect(bounded.title == "incomplete record")
        #expect(bounded.detail.unicodeScalars.count < 8_500)

        let long = Fixture.message(tool: String(repeating: "t", count: 5_000))
        #expect(Reader.makeRecord(message: long, time: nil, source: "test").title.unicodeScalars.count <= 221)
    }
}
