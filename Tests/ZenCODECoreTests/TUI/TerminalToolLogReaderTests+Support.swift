//
//  TerminalToolLogReaderTests+Support.swift
//  ZenCODE
//

import Foundation
import Synchronization
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Fixtures of the tool-log reader tests: the messages and lines the system
/// loggers hold, and a reader environment that never touches the real log.
enum ToolLogFixture {
    typealias Reader = TerminalToolLogReader

    /// The message the writer encodes (`ToolExecutionLogEntry`): sorted keys,
    /// unescaped slashes. By default a coordinator's record of session
    /// ``sessionID``; `rootSessionID` makes it a delegated agent's, as the writer
    /// spells it, and a `nil` `sessionID` leaves the key out.
    static func message(
        tool: String = "local.read",
        status: String = "completed",
        summary: String = "ok",
        durationMilliseconds: Int? = 235,
        agentName: String? = "Developer",
        arguments: JSONValue = .object(["path": .string("Docs/security.md")]),
        sessionID: String? = ownSessionID,
        rootSessionID: String? = nil
    ) -> String {
        var fields: [String: JSONValue] = [
            "event": .string("tool_execution"),
            "tool": .string(tool),
            "toolCallID": .string("call_1"),
            "arguments": arguments,
            "agentID": .string("developer"),
            "model": .string("test-model"),
            "isSubAgent": .bool(false),
            "workingDirectory": .string("/work/project"),
            "status": .string(status),
            "summary": .string(summary)
        ]
        if let sessionID { fields["sessionID"] = .string(sessionID) }
        if let rootSessionID { fields["rootSessionID"] = .string(rootSessionID) }
        if let agentName { fields["agentName"] = .string(agentName) }
        if let durationMilliseconds { fields["durationMilliseconds"] = .number(Double(durationMilliseconds)) }
        return encode(fields)
    }

    /// The session the reader tests read, and whose ID the default fixture
    /// record carries.
    static let ownSessionID = "terminal-1"

    static func encode(_ fields: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try! encoder.encode(fields), as: UTF8.self)
    }

    /// The first `bytes` UTF-8 bytes of `text`, as a logger that cuts a message
    /// leaves it.
    static func cut(_ text: String, bytes: Int) -> String {
        var result = ""
        var count = 0
        for scalar in text.unicodeScalars {
            let length = String(scalar).utf8.count
            if count + length > bytes { break }
            result.unicodeScalars.append(scalar)
            count += length
        }
        return result
    }

    /// One `log show --style ndjson` line.
    static func unifiedLine(
        message: String,
        timestamp: String = "2026-12-04 08:50:45.948999+0100",
        subsystem: String = "com.zencode.zen",
        category: String = "tool-execution"
    ) -> String {
        encode([
            "messageType": .string("Default"),
            "eventType": .string("logEvent"),
            "subsystem": .string(subsystem),
            "category": .string(category),
            "timestamp": .string(timestamp),
            "processID": .number(1775),
            "eventMessage": .string(message)
        ])
    }

    /// One `journalctl -o json` line; a `message` of `nil` is the `null` the
    /// journal prints for a field it does not show.
    static func journalLine(message: String?, microseconds: String = "1796383845000000") -> String {
        encode([
            "__REALTIME_TIMESTAMP": .string(microseconds),
            "PRIORITY": .string("5"),
            "SYSLOG_IDENTIFIER": .string("zen"),
            "MESSAGE": message.map { .string($0) } ?? .null
        ])
    }

    /// A journal line whose `MESSAGE` is the array of bytes the journal prints
    /// for a field it holds as binary.
    static func journalBytesLine(message: String) -> String {
        encode([
            "__REALTIME_TIMESTAMP": .string("1796383845000000"),
            "MESSAGE": .array(message.utf8.map { .number(Double($0)) })
        ])
    }

    static func syslogLine(
        time: String = "Dec  4 11:30:45",
        tag: String = "zen[4242]",
        message: String
    ) -> String {
        "\(time) raspberrypi \(tag): \(message)"
    }

    static func data(_ lines: [String]) -> Data {
        Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    // MARK: - Environment

    static func result(
        _ lines: [String] = [],
        stderr: String = "",
        exitCode: Int32 = 0,
        timedOut: Bool = false,
        truncated: Bool = false
    ) -> AsyncProcessResult {
        AsyncProcessResult(
            exitCode: exitCode,
            stdoutData: data(lines),
            stderrData: Data(stderr.utf8),
            timedOut: timedOut,
            stdoutWasTruncated: truncated,
            stderrWasTruncated: false
        )
    }

    /// A child process the reader started.
    struct Call: Sendable, Equatable {
        let executable: String
        let arguments: [String]
        var timeout: TimeInterval = Reader.processTimeout
    }

    final class Recorder: Sendable {
        private let storage = Mutex<[Call]>([])

        func record(_ call: Call) {
            storage.withLock { $0.append(call) }
        }

        var calls: [Call] { storage.withLock { $0 } }
    }

    /// What a fake file does when the reader asks for its tail.
    enum FileScript: Sendable {
        case tail(String)
        case failing
    }

    struct FakeFailure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// An environment of fakes: only `executables` exist, `run` answers each
    /// child (the recorder keeps the calls), and a path not in `files` is missing.
    /// It reads the records of `sessionID`.
    static func environment(
        backend: Reader.Backend?,
        sessionID: String = ownSessionID,
        executables: Set<String> = [],
        files: [String: FileScript] = [:],
        recorder: Recorder = Recorder(),
        run: @escaping @Sendable (Call) throws -> AsyncProcessResult = { _ in
            throw FakeFailure(text: "unexpected child process")
        }
    ) -> Reader.Environment {
        Reader.Environment(
            backend: backend,
            sessionID: sessionID,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            isExecutableFile: { executables.contains($0) },
            run: { executable, arguments, timeout in
                let call = Call(executable: executable, arguments: arguments, timeout: timeout)
                recorder.record(call)
                return try run(call)
            },
            readTail: { path in
                switch files[path] {
                case nil:
                    return nil
                case let .tail(text)?:
                    return Data(text.utf8)
                case .failing?:
                    throw FakeFailure(text: "permission denied")
                }
            }
        )
    }

    /// True when `text` holds a scalar a terminal could act on: a control (the
    /// line feed excepted, which a detail keeps), a bidirectional or other format
    /// control, or a Unicode line separator.
    static func containsTerminalControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (scalar.value < 0x20 && scalar.value != 0x0A)
                || (0x7F...0x9F).contains(scalar.value)
                || scalar.value == 0x2028
                || scalar.value == 0x2029
                || scalar.properties.isBidiControl
                || scalar.properties.isJoinControl
                || scalar.properties.generalCategory == .format
        }
    }
}
