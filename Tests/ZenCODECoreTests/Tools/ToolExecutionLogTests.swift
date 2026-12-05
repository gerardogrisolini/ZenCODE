//
//  ToolExecutionLogTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The record of a tool call that failed carries the description of its error
/// in `summary`, within the bytes the system logger keeps of a message. The
/// tests build records with `makeEntry` and read them with `encodedMessage`:
/// nothing here reaches the real system log.
@Suite("ToolExecutionLog")
struct ToolExecutionLogTests {
    private struct SomeError: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private static func call(
        _ name: String = "local.exec",
        arguments: [String: Any] = [:]
    ) -> DirectAgentToolCall {
        DirectAgentToolCall(
            id: "call_1",
            name: name,
            argumentsObject: arguments,
            argumentsJSON: "{}"
        )
    }

    private static func entry(
        _ toolCall: DirectAgentToolCall = call(),
        status: DirectAgentToolResult.Status,
        summary: String,
        output: String,
        error: Error? = nil
    ) -> ToolExecutionLogEntry {
        ToolExecutionLog.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "model"),
            sessionID: "session-1",
            toolCall: toolCall,
            workingDirectory: URL(fileURLWithPath: "/work"),
            status: status,
            summary: summary,
            output: output,
            duration: .milliseconds(42),
            error: error
        )
    }

    private static func bytes(of entry: ToolExecutionLogEntry) -> Int {
        ToolExecutionLog.encodedMessage(for: entry).utf8.count
    }

    private static func decoded(_ entry: ToolExecutionLogEntry) throws -> ToolExecutionLogEntry {
        let message = ToolExecutionLog.encodedMessage(for: entry)
        return try JSONDecoder().decode(ToolExecutionLogEntry.self, from: Data(message.utf8))
    }

    // MARK: A call that succeeded

    @Test
    func aCallThatSucceededKeepsItsSummaryAndItsFormat() throws {
        let output = String(repeating: "the file contents\n", count: 500)
        let withOutput = Self.entry(
            Self.call("local.read"),
            status: .completed,
            summary: "read 1 file",
            output: output
        )
        let withoutOutput = Self.entry(
            Self.call("local.read"),
            status: .completed,
            summary: "read 1 file",
            output: ""
        )

        #expect(withOutput.summary == "read 1 file")
        #expect(withOutput == withoutOutput)
        #expect(try Self.decoded(withOutput) == withOutput)
    }

    @Test
    func aLocalExecThatEndedWithExitCodeZeroKeepsItsSummary() {
        let entry = Self.entry(
            status: .completed,
            summary: "exit_code: 0",
            output: "exit_code: 0\nstdout:\nall good\n"
        )

        #expect(entry.summary == "exit_code: 0")
    }

    @Test
    func theSummaryOfASuccessIsStillLimitedTo2048Characters() {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .completed,
            summary: String(repeating: "a", count: 3_000),
            output: "ok"
        )

        #expect(entry.summary == String(repeating: "a", count: 2_048) + "…")
    }

    // MARK: A call that failed

    @Test
    func aFailedStatusLogsItsOutputAsTheSummary() {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "No such file: a.swift"
        )

        #expect(entry.status == "failed")
        #expect(entry.summary == "No such file: a.swift")
    }

    @Test
    func aDeniedStatusLogsItsOutputAsTheSummary() {
        let entry = Self.entry(
            Self.call("local.write"),
            status: .permissionDenied,
            summary: "denied",
            output: "Permission denied by the operator"
        )

        #expect(entry.status == "permissionDenied")
        #expect(entry.summary == "Permission denied by the operator")
    }

    @Test
    func theDescriptionWithoutItsLeadingAndTrailingWhitespace() {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "\n  boom\nsecond line \n\n"
        )

        #expect(entry.summary == "boom\nsecond line")
    }

    @Test(arguments: ["", " \n\t "])
    func anOutputWithoutTextFallsBackToTheSummaryOfTheResult(_ output: String) {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "Operation failed",
            output: output
        )

        #expect(entry.summary == "Operation failed")
    }

    @Test
    func aLocalExecThatFailedLogsItsStderr() {
        let entry = Self.entry(
            status: .completed,
            summary: "exit_code: 1",
            output: "exit_code: 1\nstderr:\nerror: cannot find 'foo' in scope\n"
        )

        #expect(entry.status == "completed")
        #expect(entry.summary == "exit_code: 1\nstderr:\nerror: cannot find 'foo' in scope")
        #expect(entry.summary.contains("cannot find 'foo' in scope"))
    }

    @Test
    func aCompletedResultThatIsAToolErrorLogsItsMessage() {
        let entry = Self.entry(
            Self.call("mcp.search"),
            status: .completed,
            summary: "Tool error:",
            output: "Tool error:\nil server MCP non risponde"
        )

        #expect(entry.status == "completed")
        #expect(entry.summary == "Tool error:\nil server MCP non risponde")
    }

    // MARK: The budget of the message

    @Test
    func aLongOutputIsCutAtTheBudgetAndTheRecordStaysJSON() throws {
        let entry = Self.entry(
            status: .completed,
            summary: "exit_code: 1",
            output: "exit_code: 1\nstderr:\n" + String(repeating: "error: something broke\n", count: 600)
        )
        let message = ToolExecutionLog.encodedMessage(for: entry)

        #expect(ToolExecutionLog.maximumMessageBytes == 900)
        #expect(message.utf8.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(entry.summary.hasSuffix("…"))
        #expect(entry.summary.hasPrefix("exit_code: 1\nstderr:\nerror: something broke"))

        let record = try Self.decoded(entry)
        #expect(record.status == "completed")
        #expect(record.tool == "local.exec")
        #expect(record.toolCallID == "call_1")
        #expect(record == entry)
    }

    @Test
    func theDescriptionIsTheLongestPrefixThatFits() {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: String(repeating: "a", count: 5_000)
        )

        // One byte per character: not a byte of the budget is left unused.
        #expect(Self.bytes(of: entry) == ToolExecutionLog.maximumMessageBytes)
        #expect(entry.summary.hasSuffix("…"))
    }

    /// The characters the JSON encoder escapes take two bytes (a quote or a
    /// newline) or more (a character outside ASCII takes up to four), so the
    /// number of characters that fit is not the number of bytes that are left.
    @Test(arguments: [
        ("\"", 2),
        ("\n", 2),
        ("\u{1}", 6),
        ("é", 2),
        ("€", 3),
        ("🔴", 4)
    ])
    func theCharactersThatTakeMoreBytesStillFitTheBudget(_ sample: (String, Int)) throws {
        let (character, width) = sample
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "x" + String(repeating: character, count: 3_000) + "x"
        )
        let bytes = Self.bytes(of: entry)

        #expect(bytes <= ToolExecutionLog.maximumMessageBytes)
        // The next character would not have fit.
        #expect(bytes > ToolExecutionLog.maximumMessageBytes - width)
        #expect(entry.summary.hasSuffix("…"))
        #expect(try Self.decoded(entry) == entry)
    }

    @Test
    func aDescriptionThatFitsIsNotMarkedAsCut() {
        let output = String(repeating: "b", count: 300)
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: output
        )

        #expect(entry.summary == output)
    }

    // MARK: Secrets

    @Test
    func aSecretInTheOutputIsRedacted() {
        let entry = Self.entry(
            status: .completed,
            summary: "exit_code: 1",
            output: """
            exit_code: 1
            stderr:
            curl: (22) 401 with Authorization: Bearer abcdef0123456789
            key sk-abcdefghijklmnopqrstuvwxyz
            https://user:hunter2@example.com/x
            password=hunter2
            """
        )
        let message = ToolExecutionLog.encodedMessage(for: entry)

        #expect(entry.summary.contains(ZenSecretRedactor.placeholder))
        #expect(entry.summary.contains("curl: (22) 401"))
        for secret in ["abcdef0123456789", "sk-abcdefghijklmnopqrstuvwxyz", "hunter2"] {
            #expect(!entry.summary.contains(secret))
            #expect(!message.contains(secret))
        }
    }

    @Test
    func theSecretOfASummaryWithoutOutputIsRedactedToo() {
        let entry = Self.entry(
            Self.call("web.fetch"),
            status: .failed,
            summary: "failed with Bearer abcdef0123456789",
            output: ""
        )

        #expect(entry.summary == "failed with Bearer \(ZenSecretRedactor.placeholder)")
    }

    @Test
    func aSecretNextToTheCutIsRedactedBeforeIt() {
        // The text is placed so that the budget cuts the secret in half:
        // redacting after the cut would not recognize what is left of it.
        let empty = Self.entry(Self.call("web.fetch"), status: .failed, summary: "", output: "")
        let characters = ToolExecutionLog.maximumMessageBytes - Self.bytes(of: empty)
        let prefix = String(repeating: "a", count: characters - "…".utf8.count - " [reda".count)
        let entry = Self.entry(
            Self.call("web.fetch"),
            status: .failed,
            summary: "failed",
            output: prefix + " sk-abcdefghijklmnopqrstuvwxyz and then more text"
        )

        #expect(entry.summary == prefix + " [reda…")
        #expect(Self.bytes(of: entry) == ToolExecutionLog.maximumMessageBytes)
    }

    @Test
    func anOutputOfMoreThan64KiBIsNotReplacedByTheRedactorsPlaceholder() {
        let entry = Self.entry(
            status: .completed,
            summary: "exit_code: 2",
            output: "exit_code: 2\nstderr:\nlink failed\n" + String(repeating: "x", count: 200_000)
        )

        #expect(entry.summary.hasPrefix("exit_code: 2\nstderr:\nlink failed\nxxx"))
        #expect(entry.summary != ZenSecretRedactor.placeholder)
        #expect(Self.bytes(of: entry) <= ToolExecutionLog.maximumMessageBytes)
    }

    // MARK: The summary of today

    @Test
    func hugeArgumentsKeepTheSummaryOfToday() {
        let arguments: [String: Any] = ["command": String(repeating: "x", count: 10_000)]
        let entry = Self.entry(
            Self.call(arguments: arguments),
            status: .completed,
            summary: "exit_code: 1",
            output: "exit_code: 1\nstderr:\nerror: cannot find 'foo' in scope\n"
        )

        #expect(entry.summary == "exit_code: 1")
    }

    @Test
    func aLongErrorKeepsTheSummaryOfToday() {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "No such file: a.swift",
            error: SomeError(text: String(repeating: "e", count: 4_000))
        )

        #expect(entry.summary == "failed")
        #expect(entry.error != nil)
    }

    @Test
    func theSummaryOfTodayIsStillRedactedAndLimited() {
        let arguments: [String: Any] = ["command": String(repeating: "x", count: 10_000)]
        let entry = Self.entry(
            Self.call(arguments: arguments),
            status: .failed,
            summary: "failed with Bearer abcdef0123456789",
            output: "unused"
        )

        #expect(entry.summary == "failed with Bearer \(ZenSecretRedactor.placeholder)")
    }

    // MARK: The format

    @Test
    func theKeysOfAFailedRecordAreThoseOfAnyOther() throws {
        let failed = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "No such file: a.swift"
        )
        let succeeded = Self.entry(
            Self.call("local.read"),
            status: .completed,
            summary: "ok",
            output: ""
        )

        func keys(_ entry: ToolExecutionLogEntry) throws -> Set<String> {
            let message = ToolExecutionLog.encodedMessage(for: entry)
            let object = try JSONSerialization.jsonObject(with: Data(message.utf8))
            return Set(try #require(object as? [String: Any]).keys)
        }

        #expect(try keys(failed) == keys(succeeded))
        #expect(try keys(failed).isSuperset(of: ["event", "tool", "toolCallID", "status", "summary"]))
    }

    // MARK: The emitted writer message

    @Test
    func aMessageWithinBudgetIsByteForByteUnchanged() throws {
        let entry = Self.entry(
            Self.call("web.fetch", arguments: ["url": "https://example.com/a"]),
            status: .completed, summary: "ok", output: ""
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let original = try encoder.encode(entry)
        #expect(original.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(Data(ToolExecutionLog.encodedMessage(for: entry).utf8) == original)
    }

    @Test
    func aLongSuccessfulRecordKeepsIdentityTargetAndRedaction() throws {
        let entry = Self.entry(
            Self.call("web.fetch", arguments: [
                "url": "https://example.com/resource",
                "body": "Authorization: Bearer abcdef0123456789 " + String(repeating: "payload ", count: 400) + " password=hunter2",
                "token": "secret-token-value"
            ]),
            status: .completed, summary: String(repeating: "done ", count: 500), output: ""
        )
        let message = ToolExecutionLog.encodedMessage(for: entry)
        let record = try Self.decoded(entry)
        #expect(message.utf8.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(record.event == "tool_execution")
        #expect(record.tool == "web.fetch")
        #expect(record.toolCallID == "call_1")
        #expect(record.status == "completed")
        #expect(record.durationMilliseconds == 42)
        #expect(record.agentID == "developer")
        #expect(record.sessionID == "session-1")
        #expect(message.contains("https://example.com/resource"))
        #expect(message.contains("…"))
        #expect(message.contains(ZenSecretRedactor.placeholder))
        #expect(!message.contains("abcdef0123456789"))
        #expect(!message.contains("hunter2"))
        #expect(!message.contains("secret-token-value"))
    }

    @Test
    func aLongErrorIsCompactAndPreservesOrdinaryFields() throws {
        let entry = Self.entry(
            Self.call("local.read", arguments: ["path": "/work/file.swift"]),
            status: .failed, summary: "failed", output: "read failed",
            error: SomeError(text: "Cannot read: " + String(repeating: "failure ", count: 700))
        )
        let message = ToolExecutionLog.encodedMessage(for: entry)
        let record = try Self.decoded(entry)
        #expect(message.utf8.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(record.event == "tool_execution")
        #expect(record.tool == "local.read")
        #expect(record.toolCallID == "call_1")
        #expect(record.status == "failed")
        #expect(record.durationMilliseconds == 42)
        #expect(record.agentID == "developer")
        #expect(record.sessionID == "session-1")
        #expect(message.contains("/work/file.swift"))
        #expect(record.error?.message.hasPrefix("Cannot read:") == true)
        #expect(record.error?.message.hasSuffix("…") == true)
    }

    @Test(arguments: ["\"", "\n", "\u{1}", "é", "🔴", "\\"])
    func oversizedSuccessfulSummariesCountEncodedBytes(_ character: String) throws {
        let entry = Self.entry(
            Self.call("local.read"), status: .completed,
            summary: "start " + String(repeating: character, count: 2_000), output: ""
        )
        let message = ToolExecutionLog.encodedMessage(for: entry)
        let record = try Self.decoded(entry)
        #expect(message.utf8.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(record.summary.hasPrefix("start "))
        #expect(record.summary.hasSuffix("…"))
        #expect(record.toolCallID == "call_1")
    }

    @Test
    func extremeFieldSizesStillProduceACompatibleBoundedRecord() throws {
        var entry = Self.entry(status: .failed, summary: "failed", output: "")
        let huge = String(repeating: "🔴\"\n", count: 4_000)
        entry.tool = huge
        entry.toolCallID = huge
        entry.agentID = huge
        entry.agentName = huge
        entry.sessionID = huge
        entry.model = huge
        entry.workingDirectory = huge
        entry.summary = huge
        let message = ToolExecutionLog.encodedMessage(for: entry)
        let record = try Self.decoded(entry)
        #expect(message.utf8.count <= ToolExecutionLog.maximumMessageBytes)
        #expect(record.durationMilliseconds == 42)
        #expect(record.event == "tool_execution")
        #expect(record.status == "failed")
        #expect(record.tool.hasSuffix("…"))
        #expect(record.toolCallID.hasSuffix("…"))
    }

    @Test
    func unencodableArgumentsDoNotHideTheTool() throws {
        var entry = Self.entry(status: .completed, summary: "ok", output: "")
        entry.arguments = .array([.number(.infinity)])

        let record = try Self.decoded(entry)
        #expect(record.arguments == .string("…"))
        #expect(record.event == entry.event)
        #expect(record.tool == entry.tool)
        #expect(record.toolCallID == entry.toolCallID)
        #expect(record.status == entry.status)
    }

    // MARK: The owner of the record

    private static func ownedEntry(
        sessionID: String?,
        rootSessionID: String?,
        summary: String = "ok"
    ) -> ToolExecutionLogEntry {
        ToolExecutionLog.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "model"),
            sessionID: sessionID,
            rootSessionID: rootSessionID,
            toolCall: call("local.read"),
            workingDirectory: URL(fileURLWithPath: "/work"),
            status: .completed,
            summary: summary,
            duration: .milliseconds(42),
            error: nil
        )
    }

    private static func keys(of entry: ToolExecutionLogEntry) throws -> Set<String> {
        let message = ToolExecutionLog.encodedMessage(for: entry)
        return Set(try #require(
            try JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
        ).keys)
    }

    @Test
    func aCoordinatorRecordHasNoRootSessionAndIsAsItAlwaysWas() throws {
        let plain = Self.ownedEntry(sessionID: "terminal-1", rootSessionID: nil)
        // The executor of a coordinator has no root room; one that names its own
        // session as the root, or a blank one, says nothing more either.
        for root in [nil, "terminal-1", "", " \n"] {
            let entry = Self.ownedEntry(sessionID: "terminal-1", rootSessionID: root)
            #expect(entry == plain)
            #expect(entry.rootSessionID == nil)
            #expect(!ToolExecutionLog.encodedMessage(for: entry).contains("rootSessionID"))
        }
        #expect(plain.sessionID == "terminal-1")
        #expect(try Self.keys(of: plain).contains("sessionID"))
    }

    @Test
    func aDelegatedAgentRecordNamesTheRootSessionNextToItsOwn() throws {
        let entry = Self.ownedEntry(sessionID: "dev_session", rootSessionID: " terminal-1 ")
        let message = ToolExecutionLog.encodedMessage(for: entry)
        let record = try Self.decoded(entry)

        // `sessionID` keeps its meaning, the session that ran the call.
        #expect(record.sessionID == "dev_session")
        #expect(record.rootSessionID == "terminal-1")
        #expect(message.contains("\"rootSessionID\":\"terminal-1\""))
        #expect(try Self.keys(of: entry) == Self.keys(of: Self.ownedEntry(sessionID: "s", rootSessionID: nil)).union(["rootSessionID"]))
        // A root with no session of its own is still the owner.
        let withoutSession = Self.ownedEntry(sessionID: nil, rootSessionID: "terminal-1")
        #expect(withoutSession.sessionID == nil)
        #expect(withoutSession.rootSessionID == "terminal-1")
    }

    @Test
    func aRecordWrittenBeforeTheRootSessionStillReads() throws {
        let legacy = """
        {"agentID":"developer","arguments":{},"event":"tool_execution","isSubAgent":false,\
        "model":"model","sessionID":"terminal-1","status":"completed","summary":"ok",\
        "tool":"local.read","toolCallID":"call_1","workingDirectory":"/work"}
        """
        let record = try JSONDecoder().decode(ToolExecutionLogEntry.self, from: Data(legacy.utf8))

        #expect(record.sessionID == "terminal-1")
        #expect(record.rootSessionID == nil)
        // Writing it back adds nothing.
        #expect(!ToolExecutionLog.encodedMessage(for: record).contains("rootSessionID"))
    }

    @Test
    func theRootSessionOfALongRecordSurvivesTheBudgetIntact() throws {
        let entry = Self.ownedEntry(
            sessionID: "dev_session",
            rootSessionID: "terminal-1",
            summary: String(repeating: "done ", count: 800)
        )
        let withLongArguments = Self.entry(
            Self.call("web.fetch", arguments: ["body": String(repeating: "payload ", count: 400)]),
            status: .failed, summary: "failed", output: "boom",
            error: SomeError(text: String(repeating: "failure ", count: 700))
        )
        var long = withLongArguments
        long.sessionID = "dev_session"
        long.rootSessionID = "terminal-1"

        for candidate in [entry, long] {
            let record = try Self.decoded(candidate)
            #expect(Self.bytes(of: candidate) <= ToolExecutionLog.maximumMessageBytes)
            #expect(record.sessionID == "dev_session")
            #expect(record.rootSessionID == "terminal-1")
            #expect(record.tool.isEmpty == false)
        }
    }

    @Test
    func theOwnerIsTheLastFieldToBeCut() throws {
        let huge = String(repeating: "🔴\"\n", count: 4_000)
        var delegated = Self.entry(status: .failed, summary: "failed", output: "")
        delegated.tool = huge
        delegated.toolCallID = huge
        delegated.agentID = huge
        delegated.agentName = huge
        delegated.model = huge
        delegated.workingDirectory = huge
        delegated.summary = huge
        delegated.sessionID = huge
        delegated.rootSessionID = "terminal-1"

        // The private session of a delegated agent goes before its owner, and
        // the owner is never converted into, or replaced by, the private session.
        let record = try Self.decoded(delegated)
        #expect(Self.bytes(of: delegated) <= ToolExecutionLog.maximumMessageBytes)
        #expect(record.rootSessionID == "terminal-1")
        #expect(record.sessionID?.hasSuffix("…") == true)
        #expect(record.tool.hasSuffix("…"))

        // The session of a coordinator is its owner: cut after everything else.
        var coordinator = delegated
        coordinator.sessionID = "terminal-1"
        coordinator.rootSessionID = nil
        let coordinatorRecord = try Self.decoded(coordinator)
        #expect(Self.bytes(of: coordinator) <= ToolExecutionLog.maximumMessageBytes)
        #expect(coordinatorRecord.sessionID == "terminal-1")
        #expect(coordinatorRecord.rootSessionID == nil)
    }
}
