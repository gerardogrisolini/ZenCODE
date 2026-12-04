//
//  TerminalToolLogResultsTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// How `/tools logs` finds the result of a logged call: which record is read
/// from which history, that nothing is read for a record that cannot match, and
/// the text a result is shown as. Everything runs on fakes: no test reads the
/// system log or `~/.zencode`.
@ChatSessionActor
@Suite("Terminal tool log results")
struct TerminalToolLogResultsTests {
    typealias Fixture = ToolLogFixture
    typealias Reader = TerminalToolLogReader
    typealias Results = TerminalToolLogResults
    typealias Result = TerminalToolLogRecord.Result

    private static let sessionID = "terminal-1"

    // MARK: Fixtures

    /// A record as the reader makes it from a complete message of the writer.
    private static func record(
        toolCallID: String = "call_1",
        sessionID: String = TerminalToolLogResultsTests.sessionID,
        agentID: String = "developer",
        isSubAgent: Bool = false
    ) -> TerminalToolLogRecord {
        Reader.makeRecord(
            message: Fixture.message(
                toolCallID: toolCallID,
                sessionID: sessionID,
                agentID: agentID,
                isSubAgent: isSubAgent
            ),
            time: nil,
            source: "test"
        )
    }

    /// The record of a call of the delegated agent `agentID`, logged with the
    /// agent's own session.
    private static func agentRecord(
        _ agentID: String,
        toolCallID: String = "call_1",
        sessionID: String? = nil
    ) -> TerminalToolLogRecord {
        record(
            toolCallID: toolCallID,
            sessionID: sessionID ?? Results.subAgentSessionID(forAgentID: agentID),
            agentID: agentID,
            isSubAgent: true
        )
    }

    /// The call the panel would read, as the history of this session answers it:
    /// the calls of `calls` by id, and `nil` for any other.
    private static func lookup(
        _ calls: [String: String],
        reads: Recorder
    ) -> @ChatSessionActor (String, String?) async -> DirectAgentToolResult? {
        { callID, agentID in
            reads.record(callID: callID, agentID: agentID)
            guard let output = calls[callID] else { return nil }
            return DirectAgentToolResult(output: output, summary: "ok")
        }
    }

    /// The calls the panel asked the history for.
    @ChatSessionActor
    final class Recorder {
        private(set) var calls: [(callID: String, agentID: String?)] = []

        func record(callID: String, agentID: String?) {
            calls.append((callID: callID, agentID: agentID))
        }
    }

    private static func result(
        for record: TerminalToolLogRecord,
        calls: [String: String] = [:],
        reads: Recorder = Recorder()
    ) async -> Result {
        await Results.result(
            for: record,
            sessionID: sessionID,
            toolCallDetail: lookup(calls, reads: reads)
        )
    }

    // MARK: Records the panel can read

    @Test
    func aCallOfTheCurrentSessionIsReadFromTheSessionHistory() async {
        let reads = Recorder()

        let found = await Self.result(for: Self.record(toolCallID: "call_1"), calls: ["call_1": "output"], reads: reads)
        let missing = await Self.result(for: Self.record(toolCallID: "call_9"), calls: ["call_1": "output"])

        #expect(found == .found("output"))
        #expect(reads.calls.map(\.callID) == ["call_1"])
        // The coordinator is read without an agent.
        #expect(reads.calls.first?.agentID == nil)
        #expect(missing == .unavailable(Results.notInTranscriptReason))
    }

    @Test
    func theCoordinatorIsMatchedBySessionWhateverAgentIDItLogged() async {
        // The writer logs the selected profile's id for the coordinator, or
        // `coordinator`: only the session identifies the call.
        for agentID in ["coordinator", "developer", "agent_zzz"] {
            let result = await Self.result(for: Self.record(agentID: agentID), calls: ["call_1": "output"])
            #expect(result == .found("output"))
        }
    }

    @Test
    func aCallOfADelegatedAgentIsReadWithItsAgent() async {
        let reads = Recorder()

        let result = await Self.result(
            for: Self.agentRecord("agent_a"),
            calls: ["call_1": "from the agent"],
            reads: reads
        )

        #expect(result == .found("from the agent"))
        #expect(reads.calls.map(\.callID) == ["call_1"])
        #expect(reads.calls.map(\.agentID) == ["agent_a"])
        // The agent's own session is what the runtime names after its id.
        #expect(Results.subAgentSessionID(forAgentID: "agent_a") == "agent_a_session")
    }

    @Test
    func aDelegatedAgentThatAnswersNothingSaysSo() async {
        let result = await Self.result(for: Self.agentRecord("agent_gone"))

        #expect(result == .unavailable(Results.notInAgentTranscriptReason))
    }

    // MARK: Records the panel does not read

    @Test
    func aCallOfAnotherSessionIsNotReadEvenWhenItsIDRepeats() async {
        // `call_1` is in this session's history, but the record ran in another
        // session (or an earlier process): its result is not this call's.
        let reads = Recorder()

        let result = await Self.result(
            for: Self.record(sessionID: "terminal-0"),
            calls: ["call_1": "someone else's output"],
            reads: reads
        )

        #expect(result == .unavailable(Results.anotherSessionReason))
        #expect(reads.calls.isEmpty)
    }

    @Test
    func aDelegatedAgentsRecordOfAnotherSessionIsNotRead() async {
        // Logged with the chat session's id, or with the session of an agent
        // that is not the one it names.
        for sessionID in [Self.sessionID, "agent_b_session", "agent_a"] {
            let reads = Recorder()
            let result = await Self.result(
                for: Self.agentRecord("agent_a", sessionID: sessionID),
                calls: ["call_1": "from the agent"],
                reads: reads
            )

            #expect(result == .unavailable(Results.anotherSessionReason))
            #expect(reads.calls.isEmpty)
        }
    }

    @Test
    func aRecordTheSystemLogCutShortIsNotRead() async {
        // Unified Logging cuts the record before its `toolCallID`: there is no
        // call to look up, and the history is not read.
        let message = Fixture.message()
        let cut = Reader.makeRecord(message: Fixture.cut(message, bytes: 200), time: nil, source: "test")
        let text = Reader.makeRecord(
            message: "tool_execution status=failed tool=local.read",
            time: nil,
            source: "test"
        )

        for record in [cut, text] {
            let reads = Recorder()
            let result = await Self.result(for: record, calls: ["call_1": "output"], reads: reads)
            #expect(result == .unavailable(Results.noToolCallIDReason))
            #expect(reads.calls.isEmpty)
        }
    }

    @Test
    func aRecordWithoutASessionOrAnAgentIsNotRead() async {
        let noSession = TerminalToolLogRecord(title: "t", detail: "d", toolCallID: "call_1", isSubAgent: false)
        let noAgent = TerminalToolLogRecord(
            title: "t",
            detail: "d",
            toolCallID: "call_1",
            sessionID: "agent_a_session",
            isSubAgent: true
        )

        for record in [noSession, noAgent] {
            let reads = Recorder()
            _ = await Self.result(for: record, calls: ["call_1": "output"], reads: reads)
            #expect(reads.calls.isEmpty)
        }
        #expect(await Self.result(for: noSession) == .unavailable(Results.noSessionReason))
        #expect(await Self.result(for: noAgent) == .unavailable(Results.noAgentReason))
    }

    // MARK: Text

    @Test
    func aJSONResultIsIndentedWithSortedKeys() {
        let object = Results.resultText(for: #"{"b":2,"a":{"z":[1,2],"y":"x/y"}}"#)
        let array = Results.resultText(for: " \n[1,{\"k\":null}]\n")

        #expect(object == "{\n  \"a\" : {\n    \"y\" : \"x/y\",\n    \"z\" : [\n      1,\n      2\n    ]\n  },\n  \"b\" : 2\n}")
        #expect(array == "[\n  1,\n  {\n    \"k\" : null\n  }\n]")
    }

    @Test
    func aResultThatIsNotACompleteJSONObjectOrArrayIsShownAsItIs() {
        let texts = [
            "line one\nline two\n  indented",
            "{not json",
            "{\"a\":1} trailing",
            "\"a string\"",
            "42",
            "true",
            ""
        ]

        for text in texts {
            #expect(Results.resultText(for: text) == text)
        }
    }

    @Test
    func aResultIsRedactedWhateverItsShape() {
        let secret = "sk-abcdefghijklmnopqrstuvwxyz"
        let outputs = [
            "token \(secret) and Authorization: Bearer abcdef0123456789",
            #"{"apiKey":"\#(secret)","note":"Authorization: Bearer abcdef0123456789"}"#,
            "[\"\(secret)\"]"
        ]

        for output in outputs {
            let text = Results.resultText(for: output)
            #expect(!text.contains(secret))
            #expect(!text.contains("abcdef0123456789"))
            #expect(text.contains("[redacted]"))
        }
    }

    @Test
    func aResultCannotActOnATerminal() throws {
        let hostile = "a\u{1B}[2J\u{1B}]8;;http://evil\u{07}b\r\u{9B}31m\u{202E}c\u{2028}d\u{7F}\u{0}"
        func json(_ value: JSONValue) throws -> String {
            String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        let outputs = [
            hostile,
            try json(.object([hostile: .string(hostile)])),
            try json(.array([.string(hostile), .object(["k": .array([.string(hostile)])])]))
        ]

        for output in outputs {
            let text = Results.resultText(for: output)
            #expect(!Fixture.containsTerminalControl(text))
            #expect(!text.isEmpty)
        }
    }

    @Test
    func aLongResultIsBoundedAndSaysSo() {
        let long = String(repeating: "x", count: 40_000)
        let text = Results.resultText(for: long)
        let jsonObject = "{\"k\":\"" + String(repeating: "y", count: 40_000) + "\"}"
        let json = Results.resultText(for: jsonObject)
        // Larger than the size worth decoding: shown as it is, bounded all the same.
        let hugeJSON = "{\"k\":\"" + String(repeating: "z", count: Results.maximumJSONBytes) + "\"}"
        let huge = Results.resultText(for: hugeJSON)

        #expect(text == String(repeating: "x", count: Results.maximumResultScalars) + "…")
        #expect(json.unicodeScalars.count == Results.maximumResultScalars + 1)
        #expect(json.hasSuffix("…"))
        #expect(huge.hasPrefix("{\"k\":\"zzz"))
        #expect(huge.unicodeScalars.count == Results.maximumResultScalars + 1)
        // A result within the bound is not marked.
        #expect(!Results.resultText(for: "short").hasSuffix("…"))
        // Never past the bound `terminalSafeText` applies itself, which would
        // mark the cut a second time.
        #expect(Results.maximumResultScalars <= AgentSharedChat.maximumMessageLength)
    }

    // MARK: From the log to the result

    @Test
    func aRecordTheWriterEncodedFindsItsResult() async throws {
        let call = DirectAgentToolCall(id: "call_42", name: "web.fetch", argumentsObject: [:], argumentsJSON: "{}")
        let entry = ToolExecutionLog.makeEntry(
            context: ToolExecutionContext(agentID: "developer", agentName: "Developer", modelID: "m"),
            sessionID: Self.sessionID,
            toolCall: call,
            workingDirectory: URL(fileURLWithPath: "/work"),
            status: .completed,
            summary: "ok",
            duration: .milliseconds(5),
            error: nil
        )
        let record = Reader.makeRecord(
            message: ToolExecutionLog.encodedMessage(for: entry),
            time: nil,
            source: "test"
        )

        let result = await Self.result(for: record, calls: ["call_42": #"{"ok":true}"#])

        #expect(record.toolCallID == "call_42")
        #expect(record.sessionID == Self.sessionID)
        #expect(result == .found("{\n  \"ok\" : true\n}"))
    }
}
