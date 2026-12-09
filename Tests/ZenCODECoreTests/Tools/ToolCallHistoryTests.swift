//
//  ToolCallHistoryTests.swift
//  ZenCODE
//
//  The in-memory history of the tool calls that `/tools logs` shows: what an
//  entry keeps (redacted arguments, the description of a failed call's error,
//  the metadata of a thrown error), which session owns a call, the limits, and
//  how the history reaches every executor of a root session.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Every test uses a history of its own, or a runner of its own, and session
/// IDs made with a UUID: nothing is shared with another test, and nothing
/// reaches the system log or the disk. The tests of how the history reaches
/// the executors and the runners are in `ToolCallHistoryTests+Propagation`.
@Suite("ToolCallHistory")
struct ToolCallHistoryTests {
    private struct SomeError: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    static func call(
        _ name: String = "local.exec",
        id: String = "call_1",
        arguments: [String: Any] = [:]
    ) -> DirectAgentToolCall {
        // The call canonicalizes its arguments itself: the JSON text is not kept.
        DirectAgentToolCall(id: id, name: name, argumentsObject: arguments, argumentsJSON: "")
    }

    static func entry(
        _ toolCall: DirectAgentToolCall = call(),
        status: DirectAgentToolResult.Status = .completed,
        summary: String = "ok",
        output: String = "",
        error: Error? = nil,
        sessionID: String? = "session-\(UUID().uuidString)",
        rootSessionID: String? = nil
    ) -> ToolCallHistoryEntry {
        ToolCallHistory.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "model"),
            sessionID: sessionID,
            rootSessionID: rootSessionID,
            toolCall: toolCall,
            workingDirectory: URL(fileURLWithPath: "/work"),
            result: DirectAgentToolResult(output: output, summary: summary, status: status),
            duration: .milliseconds(42),
            error: error
        )
    }

    static func newSessionID() -> String {
        "terminal-\(UUID().uuidString)"
    }

    private static func encoded(_ entry: ToolCallHistoryEntry) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(entry), as: UTF8.self)
    }

    // MARK: - The arguments

    @Test
    func theArgumentsAreRedactedByKeyAndByValue() {
        let entry = Self.entry(Self.call("web.fetch", arguments: [
            "url": "https://example.com/a",
            "token": "secret-token-value",
            "headers": [
                "Authorization": "Bearer abcdef0123456789",
                "Note": "key sk-abcdefghijklmnopqrstuvwxyz",
            ],
            "items": ["password=hunter2", 3],
        ]))

        guard case let .object(arguments) = entry.arguments else {
            Issue.record("The arguments are not an object: \(entry.arguments)")
            return
        }
        #expect(arguments["url"] == .string("https://example.com/a"))
        #expect(arguments["token"] == .string(ZenSecretRedactor.placeholder))
        guard case let .object(headers)? = arguments["headers"] else {
            Issue.record("The headers are not an object")
            return
        }
        #expect(headers["Authorization"] == .string(ZenSecretRedactor.placeholder))
        guard case let .string(note)? = headers["Note"] else {
            Issue.record("The note is not a string")
            return
        }
        #expect(note.hasPrefix("key "))
        #expect(note.contains(ZenSecretRedactor.placeholder))
        let text = (try? Self.encoded(entry)) ?? ""
        for secret in ["secret-token-value", "abcdef0123456789", "sk-abcdefghijklmnopqrstuvwxyz", "hunter2"] {
            #expect(!text.contains(secret))
        }
    }

    @Test
    func longArgumentsAreKeptAsACutString() throws {
        let entry = Self.entry(Self.call(arguments: ["command": String(repeating: "x", count: 10_000)]))

        guard case let .string(text) = entry.arguments else {
            Issue.record("Long arguments are not a string: \(entry.arguments)")
            return
        }
        #expect(text.hasPrefix(#"{"command":"xxx"#))
        #expect(text.hasSuffix("…"))
        #expect(text.count == 4_096 + 1)
    }

    // MARK: - A call that succeeded

    @Test
    func aCallThatSucceededKeepsItsSummaryAndNothingOfItsOutput() throws {
        let output = "the file contents, line after line"
        let entry = Self.entry(Self.call("local.read"), summary: "read 1 file", output: output)

        #expect(entry.status == .completed)
        #expect(entry.summary == "read 1 file")
        #expect(entry.errorDescription == nil)
        #expect(entry.error == nil)
        #expect(entry.durationMilliseconds == 42)
        #expect(entry.agentID == "developer")
        #expect(entry.model == "model")
        #expect(entry.workingDirectory == "/work")
        #expect(!(try Self.encoded(entry)).contains(output))
    }

    @Test
    func aLocalExecThatEndedWithExitCodeZeroHasNoErrorDescription() {
        let entry = Self.entry(summary: "exit_code: 0", output: "exit_code: 0\nstdout:\nall good\n")

        #expect(entry.summary == "exit_code: 0")
        #expect(entry.errorDescription == nil)
    }

    @Test
    func theSummaryIsLimitedTo2048Characters() {
        let entry = Self.entry(Self.call("local.read"), summary: String(repeating: "a", count: 3_000))

        #expect(entry.summary == String(repeating: "a", count: 2_048) + "…")
    }

    // MARK: - A call that failed

    @Test
    func aFailedStatusKeepsItsOutputAsTheErrorDescription() {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "No such file: a.swift"
        )

        #expect(entry.status == .failed)
        #expect(entry.summary == "failed")
        #expect(entry.errorDescription == "No such file: a.swift")
    }

    @Test
    func aDeniedStatusKeepsItsOutputAsTheErrorDescription() {
        let entry = Self.entry(
            Self.call("local.write"),
            status: .permissionDenied,
            summary: "denied",
            output: "Permission denied by the operator"
        )

        #expect(entry.status == .permissionDenied)
        #expect(entry.errorDescription == "Permission denied by the operator")
    }

    @Test
    func theDescriptionLosesItsLeadingAndTrailingWhitespace() {
        let entry = Self.entry(Self.call("local.read"), status: .failed, summary: "failed", output: "\n  boom\nsecond line \n\n")

        #expect(entry.errorDescription == "boom\nsecond line")
    }

    @Test(arguments: ["", " \n\t "])
    func anOutputWithoutTextFallsBackToTheSummary(_ output: String) {
        let entry = Self.entry(Self.call("local.read"), status: .failed, summary: "Operation failed", output: output)

        #expect(entry.errorDescription == "Operation failed")
    }

    @Test
    func aLocalExecThatFailedKeepsItsStderr() {
        let entry = Self.entry(
            summary: "exit_code: 1",
            output: "exit_code: 1\nstderr:\nerror: cannot find 'foo' in scope\n"
        )

        #expect(entry.status == .completed)
        #expect(entry.summary == "exit_code: 1")
        #expect(entry.errorDescription == "exit_code: 1\nstderr:\nerror: cannot find 'foo' in scope")
    }

    @Test
    func aCompletedResultThatIsAToolErrorKeepsItsMessage() {
        let entry = Self.entry(
            Self.call("mcp.search"),
            summary: "Tool error:",
            output: "Tool error:\nil server MCP non risponde"
        )

        #expect(entry.errorDescription == "Tool error:\nil server MCP non risponde")
    }

    @Test
    func aSecretInTheDescriptionIsRedacted() throws {
        let entry = Self.entry(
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
        let description = try #require(entry.errorDescription)

        #expect(description.contains(ZenSecretRedactor.placeholder))
        #expect(description.contains("curl: (22) 401"))
        for secret in ["abcdef0123456789", "sk-abcdefghijklmnopqrstuvwxyz", "hunter2"] {
            #expect(!description.contains(secret))
            #expect(!(try Self.encoded(entry)).contains(secret))
        }
    }

    @Test
    func theSummaryOfAFailureWithoutOutputIsRedactedToo() {
        let entry = Self.entry(
            Self.call("web.fetch"),
            status: .failed,
            summary: "failed with Bearer abcdef0123456789",
            output: ""
        )

        #expect(entry.errorDescription == "failed with Bearer \(ZenSecretRedactor.placeholder)")
        #expect(entry.summary == "failed with Bearer \(ZenSecretRedactor.placeholder)")
    }

    @Test
    func aLongDescriptionIsCutAtItsLimitWithAnEllipsis() throws {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: String(repeating: "a", count: 20_000)
        )
        let description = try #require(entry.errorDescription)

        #expect(ToolCallHistory.maximumErrorDescriptionCharacters == 8_192)
        #expect(description == String(repeating: "a", count: ToolCallHistory.maximumErrorDescriptionCharacters) + "…")
    }

    @Test
    func aDescriptionThatFitsIsNotMarkedAsCut() {
        let output = String(repeating: "b", count: ToolCallHistory.maximumErrorDescriptionCharacters)
        let entry = Self.entry(Self.call("local.read"), status: .failed, summary: "failed", output: output)

        #expect(entry.errorDescription == output)
    }

    @Test
    func anOutputOfMoreThan64KiBIsNotReplacedByTheRedactorsPlaceholder() throws {
        let entry = Self.entry(
            summary: "exit_code: 2",
            output: "exit_code: 2\nstderr:\nlink failed\n" + String(repeating: "x", count: 200_000)
        )
        let description = try #require(entry.errorDescription)

        #expect(description.hasPrefix("exit_code: 2\nstderr:\nlink failed\nxxx"))
        #expect(description.hasSuffix("…"))
        #expect(description != ZenSecretRedactor.placeholder)
    }

    @Test
    func aThrownErrorKeepsItsTypedMetadataRedactedAndBounded() throws {
        let entry = Self.entry(
            Self.call("local.read"),
            status: .failed,
            summary: "failed",
            output: "read failed",
            error: SomeError(text: "Cannot read with Bearer abcdef0123456789 " + String(repeating: "e", count: 5_000))
        )
        let error = try #require(entry.error)

        #expect(error.type.contains("SomeError"))
        #expect(error.message.hasPrefix("Cannot read with Bearer \(ZenSecretRedactor.placeholder)"))
        #expect(error.message.hasSuffix("…"))
        #expect(error.message.count <= 4_096 + 1)
        #expect(!error.debugDescription.contains("abcdef0123456789"))
        #expect(entry.errorDescription == "read failed")
    }

    @Test
    func aSecretAcrossTheCutOfTheDescriptionIsRedactedBeforeTheCut() throws {
        let limit = ToolCallHistory.maximumErrorDescriptionCharacters
        // The key begins 8 characters before the cut. Cut first, 5 characters
        // of it past `sk-` would stay, too few for the redactor to know it.
        let output = String(repeating: "a", count: limit - 9)
            + " sk-abcdefghijklmnopqrstuvwxyz0123456789"
            + String(repeating: "b", count: 100)
        let entry = Self.entry(Self.call("local.read"), status: .failed, summary: "failed", output: output)
        let description = try #require(entry.errorDescription)

        #expect(!description.contains("sk-"))
        #expect(!description.contains("abcde"))
        #expect(description.hasSuffix(String(ZenSecretRedactor.placeholder.prefix(8)) + "…"))
        #expect(description.count == limit + 1)
    }

    @Test
    func aThrownErrorKeepsItsUnderlyingErrorsFourLevelsDeep() throws {
        let depth = ToolCallHistory.maximumUnderlyingErrorDepth
        // A chain far longer than the limit, each error with the code of its
        // level: 0 for the deepest, `top` for the one thrown.
        let top = depth + 5
        var error = NSError(domain: "chain", code: 0)
        for code in 1...top {
            error = NSError(domain: "chain", code: code, userInfo: [NSUnderlyingErrorKey: error])
        }
        let entry = Self.entry(Self.call("local.read"), status: .failed, summary: "failed", error: error)
        var metadata = try #require(entry.error)

        #expect(depth == 4)
        var codes = [metadata.code]
        while let next = metadata.underlyingErrors.first {
            #expect(metadata.underlyingErrors.count == 1)
            codes.append(next.code)
            metadata = next
        }
        // The error, then four levels of underlying errors, and no more.
        #expect(codes == Array((top - depth)...top).reversed())
    }

    @Test
    func aThrownErrorKeepsAtMostFourUnderlyingErrorsOfEachError() throws {
        let width = ToolCallHistory.maximumUnderlyingErrorsPerError
        let depth = ToolCallHistory.maximumUnderlyingErrorDepth
        // The one underlying error comes first, then the first of the many.
        let wide = NSError(domain: "wide", code: 99, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "wide", code: 100),
            "NSMultipleUnderlyingErrors": (0..<10).map { NSError(domain: "wide", code: $0) },
        ])
        let wideMetadata = try #require(
            Self.entry(Self.call("local.read"), status: .failed, summary: "failed", error: wide).error
        )

        #expect(width == 4)
        #expect(wideMetadata.underlyingErrors.map(\.code) == [100, 0, 1, 2])

        // A tree wider and deeper than the limits keeps the full tree of the
        // limits, no more: 1 + 4 + 16 + 64 + 256 errors.
        func tree(levels: Int) -> NSError {
            guard levels > 0 else { return NSError(domain: "tree", code: 0) }
            let children = (0..<(width + 2)).map { _ in tree(levels: levels - 1) }
            return NSError(domain: "tree", code: 0, userInfo: ["NSMultipleUnderlyingErrors": children])
        }
        func count(_ metadata: ToolExecutionErrorMetadata) -> Int {
            1 + metadata.underlyingErrors.map(count).reduce(0, +)
        }
        let treeMetadata = try #require(
            Self.entry(Self.call("local.read"), status: .failed, summary: "failed", error: tree(levels: depth + 1)).error
        )
        var expected = 0
        var level = 1
        for _ in 0...depth {
            expected += level
            level *= width
        }
        #expect(expected == 341)
        #expect(count(treeMetadata) == expected)
    }

    // MARK: - The owner of a call

    @Test
    func theOwnerIsTheRootWhenItDiffersFromTheSessionOtherwiseTheSession() {
        let session = Self.newSessionID()
        let root = Self.newSessionID()

        // A coordinator, or an executor whose root is its own session.
        #expect(ToolCallHistory.owner(sessionID: session, rootSessionID: nil) == session)
        #expect(ToolCallHistory.owner(sessionID: session, rootSessionID: session) == session)
        #expect(ToolCallHistory.owner(sessionID: session, rootSessionID: "  ") == session)
        // A delegated agent: the root prevails, whatever its own session is.
        #expect(ToolCallHistory.owner(sessionID: "agent-1_session", rootSessionID: root) == root)
        #expect(ToolCallHistory.owner(sessionID: session, rootSessionID: root) == root)
        #expect(ToolCallHistory.owner(sessionID: nil, rootSessionID: root) == root)
        // Without a non-blank ID, no owner.
        #expect(ToolCallHistory.owner(sessionID: nil, rootSessionID: nil) == nil)
        #expect(ToolCallHistory.owner(sessionID: " \n", rootSessionID: "") == nil)
    }

    @Test
    func anEntryKeepsItsRootSessionOnlyWhenItDiffersFromItsSession() {
        let session = Self.newSessionID()
        let root = Self.newSessionID()

        #expect(Self.entry(sessionID: session, rootSessionID: nil).rootSessionID == nil)
        #expect(Self.entry(sessionID: session, rootSessionID: session).rootSessionID == nil)
        let delegated = Self.entry(sessionID: "agent-1_session", rootSessionID: root)
        #expect(delegated.sessionID == "agent-1_session")
        #expect(delegated.rootSessionID == root)
    }

    @Test
    func aCallIsRecordedUnderItsOwnerOnly() {
        let history = ToolCallHistory()
        let coordinator = Self.newSessionID()
        let other = Self.newSessionID()

        func record(sessionID: String?, rootSessionID: String?, id: String) {
            history.record(
                context: ToolExecutionContext(),
                sessionID: sessionID,
                rootSessionID: rootSessionID,
                toolCall: Self.call("local.read", id: id),
                workingDirectory: URL(fileURLWithPath: "/work"),
                result: DirectAgentToolResult(output: "", summary: "ok", status: .completed),
                duration: nil,
                error: nil
            )
        }
        record(sessionID: coordinator, rootSessionID: nil, id: "own")
        record(sessionID: "agent-1_session", rootSessionID: coordinator, id: "agent")
        // A call that names this session but belongs to another root.
        record(sessionID: coordinator, rootSessionID: other, id: "foreign")
        // No owner: not kept.
        record(sessionID: nil, rootSessionID: "  ", id: "nobody")

        #expect(history.entries(sessionID: coordinator).map(\.toolCallID) == ["own", "agent"])
        #expect(history.entries(sessionID: other).map(\.toolCallID) == ["foreign"])
        #expect(history.entries(sessionID: "agent-1_session").isEmpty)
        #expect(history.entries(sessionID: "  ").isEmpty)
        #expect(history.entries(sessionID: Self.newSessionID()).isEmpty)
    }

    // MARK: - Limits

    @Test
    func aSessionKeepsItsLatest100Calls() {
        let history = ToolCallHistory()
        let session = Self.newSessionID()

        for index in 1...150 {
            history.append(Self.entry(Self.call(id: "call-\(index)"), sessionID: session), owner: session)
        }

        let entries = history.entries(sessionID: session)
        #expect(ToolCallHistory.maximumEntriesPerSession == 100)
        #expect(entries.count == 100)
        #expect(entries.first?.toolCallID == "call-51")
        #expect(entries.last?.toolCallID == "call-150")
    }

    @Test
    func theSessionWrittenLeastRecentlyGoesPast32Sessions() {
        let history = ToolCallHistory()
        let sessions = (0..<ToolCallHistory.maximumSessions).map { _ in Self.newSessionID() }
        for session in sessions {
            history.append(Self.entry(sessionID: session), owner: session)
        }
        // The first session is written again: the second is now the oldest.
        history.append(Self.entry(sessionID: sessions[0]), owner: sessions[0])

        let newcomer = Self.newSessionID()
        history.append(Self.entry(sessionID: newcomer), owner: newcomer)

        #expect(ToolCallHistory.maximumSessions == 32)
        #expect(history.entries(sessionID: newcomer).count == 1)
        #expect(history.entries(sessionID: sessions[0]).count == 2)
        #expect(history.entries(sessionID: sessions[1]).isEmpty)
        for session in sessions.dropFirst(2) {
            #expect(history.entries(sessionID: session).count == 1)
        }
    }
}
