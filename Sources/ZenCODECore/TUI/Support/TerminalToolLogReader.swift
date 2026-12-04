//
//  TerminalToolLogReader.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 04/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// One tool-execution record of the system log, ready for a terminal list.
///
/// Every text it shows is redacted and safe to print: no terminal control,
/// bidirectional control, or Unicode line separator survives in the title, the
/// detail, the tool, and the result. The lookup keys (``toolCallID``,
/// ``sessionID``, ``agentID``) are only compared, never drawn.
struct TerminalToolLogRecord: Sendable, Equatable {
    /// One line: when, which tool, and how it ended, joined by
    /// ``TerminalToolLogReader/titleSeparator``.
    let title: String
    /// The log metadata as `Label: value` lines, a blank line, then the
    /// record's JSON as the writer redacted it, indented; when the system
    /// logger cut the record short, its text marked incomplete, indented as
    /// far as it goes when it opens as JSON.
    let detail: String
    /// The tool the title names, spelled as the title spells it; `nil` when
    /// the record does not say (a record cut short, or one without a tool).
    let tool: String?
    /// The id of the tool call, as the writer logged it. A key to look the
    /// call's result up with (``TerminalToolLogResults``), never drawn: unlike
    /// the texts above it is not made inert. `nil` for a record that is not
    /// complete JSON (a record cut short, or the writer's plain-text one).
    let toolCallID: String?
    /// The session whose executor ran the call, as the writer logged it: the
    /// chat session for the coordinator, the agent's own session for a
    /// delegated agent. A lookup key like ``toolCallID``; `nil` when the
    /// record does not say.
    let sessionID: String?
    /// The agent that made the call, as the writer logged it: a delegated
    /// agent's id, while the coordinator logs the selected profile's id, or
    /// `coordinator`. A lookup key like ``toolCallID``; `nil` when the record
    /// does not say.
    let agentID: String?
    /// Whether a delegated agent made the call; `nil` when the record does not
    /// say.
    let isSubAgent: Bool?
    /// What the search of the call's result found; `nil` while no search was
    /// made (the record as the reader returns it), which shows no result at
    /// all.
    let result: Result?

    /// The outcome of the search of a tool call's result in the transcripts
    /// the process holds in memory. The system log does not carry the result.
    ///
    /// Every text is redacted and safe to print, like the rest of the record
    /// (see ``TerminalToolLogResults/resultText(for:)``).
    enum Result: Sendable, Equatable {
        /// The result of the call, redacted, bounded, and made inert; JSON
        /// indented.
        case found(String)
        /// Why the result is not shown: a short English reason.
        case unavailable(String)
    }

    init(
        title: String,
        detail: String,
        tool: String? = nil,
        toolCallID: String? = nil,
        sessionID: String? = nil,
        agentID: String? = nil,
        isSubAgent: Bool? = nil,
        result: Result? = nil
    ) {
        self.title = title
        self.detail = detail
        self.tool = tool
        self.toolCallID = toolCallID
        self.sessionID = sessionID
        self.agentID = agentID
        self.isSubAgent = isSubAgent
        self.result = result
    }

    /// The same record with `result` as the outcome of the search of its
    /// call's result.
    func withResult(_ result: Result?) -> TerminalToolLogRecord {
        TerminalToolLogRecord(
            title: title,
            detail: detail,
            tool: tool,
            toolCallID: toolCallID,
            sessionID: sessionID,
            agentID: agentID,
            isSubAgent: isSubAgent,
            result: result
        )
    }
}

/// Why the tool logs could not be read. A log without records is not an error:
/// the reader returns no records for it.
enum TerminalToolLogError: LocalizedError, Equatable {
    case unsupportedPlatform
    /// No reader or log file exists; the text names what was looked for.
    case unavailable(String)
    case timedOut
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "Tool logs cannot be read on this platform."
        case let .unavailable(searched):
            return "No system log source is available (\(TerminalToolLogReader.oneLine(searched)))."
        case .timedOut:
            return "The system log did not answer before the timeout."
        case let .failed(detail):
            return "The system log could not be read: \(TerminalToolLogReader.oneLine(detail))"
        }
    }
}

/// Reads the tool-execution records ``ToolExecutionLog`` wrote to the platform
/// system log, without a graphical viewer and without a log of its own.
///
/// macOS asks Unified Logging (`log show`) for the writer's subsystem and
/// category. Linux and WSL ask the systemd journal (`journalctl`) and, on a
/// machine with syslog and no journal, read the tail of the usual syslog files.
/// The `zen` syslog tag is shared by every ZenCODE category there, so a record
/// is only recognized by its own `tool_execution` event, by the first key of
/// its message, or by the writer's plain-text fallback, never by the category.
///
/// Reading is bounded: one query is held to ``processTimeout`` and
/// ``maximumOutputBytes``, a file to ``maximumFileBytes``, and the result to
/// ``maximumRecords``.
enum TerminalToolLogReader {
    static let maximumRecords = 100
    /// The syslog tag of the writer's `logger(1)` bridge on Linux/WSL
    /// (`SystemLogEmitter.linuxTag`, which is private to the runtime).
    static let syslogTag = "zen"
    static let processTimeout: TimeInterval = 10
    static let maximumOutputBytes = 8 * 1_024 * 1_024
    static let maximumFileBytes = 2 * 1_024 * 1_024
    static let journalEntries = 1_000
    /// `log show --last` windows, widest first. The output is oldest first and
    /// the output limit keeps its head, so a window it cuts holds the oldest
    /// records of the window, never the latest: the next, narrower one is asked.
    static let unifiedLogWindows = ["1d", "1h", "5m"]

    static let logPath = "/usr/bin/log"
    static let journalctlPaths = ["/usr/bin/journalctl", "/bin/journalctl"]
    /// `user.log` first: the writer logs with the `user` facility, so it is the
    /// smallest of them.
    static let syslogPaths = ["/var/log/user.log", "/var/log/syslog", "/var/log/messages"]

    /// The latest tool-execution records, the most recent first.
    ///
    /// - Throws: ``TerminalToolLogError``, or `CancellationError`.
    static func recent() async throws -> [TerminalToolLogRecord] {
        try await recent(in: .live)
    }

    static func recent(in environment: Environment) async throws -> [TerminalToolLogRecord] {
        try Task.checkCancellation()
        switch environment.backend {
        case .unifiedLog:
            return try await readUnifiedLog(environment)
        case .journalAndSyslog:
            return try await readJournalAndSyslog(environment)
        case nil:
            throw TerminalToolLogError.unsupportedPlatform
        }
    }

    // MARK: - Environment

    enum Backend: Sendable, Equatable {
        /// macOS: Unified Logging.
        case unifiedLog
        /// Linux and WSL: the systemd journal, then the syslog files.
        case journalAndSyslog
    }

    /// The platform, the child processes, and the files: the seams that keep the
    /// tests off the machine's real log.
    struct Environment: Sendable {
        var backend: Backend?
        /// The zone of the journal's epoch timestamps.
        var timeZone = TimeZone.current
        var isExecutableFile: @Sendable (String) -> Bool
        var run: @Sendable (_ executable: String, _ arguments: [String]) async throws -> AsyncProcessResult
        /// The last ``maximumFileBytes`` of a file, from the start of a line;
        /// `nil` when it does not exist or is not a regular file.
        var readTail: @Sendable (_ path: String) throws -> Data?

        static let live = Environment(
            backend: liveBackend,
            isExecutableFile: { FileManager.default.isExecutableFile(atPath: $0) },
            run: { executable, arguments in
                try await AsyncProcessRunner.run(
                    executableURL: URL(fileURLWithPath: executable),
                    arguments: arguments,
                    timeout: processTimeout,
                    maximumOutputBytesPerStream: maximumOutputBytes
                )
            },
            readTail: { try readFileTail(atPath: $0) }
        )

        private static var liveBackend: Backend? {
            #if os(macOS)
            return .unifiedLog
            #elseif os(Linux)
            return .journalAndSyslog
            #else
            return nil
            #endif
        }
    }

    // MARK: - macOS: Unified Logging

    private static func readUnifiedLog(_ environment: Environment) async throws -> [TerminalToolLogRecord] {
        guard environment.isExecutableFile(logPath) else {
            throw TerminalToolLogError.unavailable(logPath)
        }
        let predicate = "subsystem == \"\(ToolExecutionLog.subsystem)\" "
            + "AND category == \"\(ToolExecutionLog.category)\""
        for window in unifiedLogWindows {
            let result = try await run(
                environment,
                logPath,
                ["show", "--predicate", predicate, "--style", "ndjson", "--last", window]
            )
            if result.stdoutWasTruncated { continue }
            guard result.exitCode == 0 else {
                throw TerminalToolLogError.failed(describe(result, program: "log"))
            }
            return parseUnifiedLog(result.stdoutData)
        }
        throw TerminalToolLogError.failed(
            "the answer of log show exceeds the size limit, even for the last \(unifiedLogWindows.last ?? "")"
        )
    }

    /// Newest first, from the `ndjson` lines of `log show` (oldest first).
    static func parseUnifiedLog(_ data: Data) -> [TerminalToolLogRecord] {
        var records: [TerminalToolLogRecord] = []
        for line in lines(of: data).reversed() where line.first == "{" {
            guard records.count < maximumRecords else { break }
            // The query filters on both; a line that says otherwise is not ours.
            guard let entry = try? JSONDecoder().decode(UnifiedLogEntry.self, from: Data(line.utf8)),
                  entry.subsystem == ToolExecutionLog.subsystem,
                  entry.category == ToolExecutionLog.category,
                  let message = entry.eventMessage else {
                continue
            }
            // The category is verified: even a cut message is a tool record.
            records.append(
                makeRecord(
                    message: message,
                    time: entry.timestamp.map { String($0.prefix(19)) },
                    source: "Unified Logging (\(ToolExecutionLog.subsystem) / \(ToolExecutionLog.category))"
                )
            )
        }
        return records
    }

    /// The fields of a `log show --style ndjson` line the reader uses.
    private struct UnifiedLogEntry: Decodable {
        let eventMessage: String?
        let timestamp: String?
        let subsystem: String?
        let category: String?
    }

    // MARK: - Linux and WSL: journal, then syslog files

    private static func readJournalAndSyslog(_ environment: Environment) async throws -> [TerminalToolLogRecord] {
        var failure: TerminalToolLogError?
        var readSomething = false

        if let journalctl = journalctlPaths.first(where: environment.isExecutableFile) {
            do {
                let records = try await queryJournal(journalctl, environment)
                if !records.isEmpty { return records }
                readSomething = true
            } catch let error as TerminalToolLogError {
                failure = error
            }
        }
        for path in syslogPaths {
            try Task.checkCancellation()
            do {
                guard let tail = try environment.readTail(path) else { continue }
                let records = parseSyslog(tail, path: path)
                if !records.isEmpty { return records }
                readSomething = true
            } catch {
                failure = failure ?? .failed("\(path): \(error.localizedDescription)")
            }
        }
        // A log that could be read and holds no record is an answer; one that
        // could not be read is not.
        if readSomething { return [] }
        throw failure ?? TerminalToolLogError.unavailable(
            (journalctlPaths.prefix(1) + syslogPaths).joined(separator: ", ")
        )
    }

    private static func queryJournal(
        _ journalctl: String,
        _ environment: Environment
    ) async throws -> [TerminalToolLogRecord] {
        // Newest first, so a cut answer still holds the latest entries.
        let result = try await run(
            environment,
            journalctl,
            ["-t", syslogTag, "-o", "json", "-a", "--no-pager", "-r", "-n", String(journalEntries)]
        )
        guard result.exitCode == 0 || result.stdoutWasTruncated else {
            throw TerminalToolLogError.failed(describe(result, program: "journalctl"))
        }
        let records = parseJournal(result.stdoutData, timeZone: environment.timeZone)
        // Without the right group `journalctl` exits normally, with a hint.
        if records.isEmpty,
           let hint = result.stderr.split(whereSeparator: \.isNewline)
            .first(where: { $0.lowercased().contains("permission") }) {
            throw TerminalToolLogError.failed("journalctl: \(hint)")
        }
        return records
    }

    /// Newest first, from the `-o json` lines of `journalctl -r`.
    static func parseJournal(_ data: Data, timeZone: TimeZone = .current) -> [TerminalToolLogRecord] {
        var records: [TerminalToolLogRecord] = []
        for line in lines(of: data) where line.first == "{" {
            guard records.count < maximumRecords else { break }
            guard let entry = jsonObject(line),
                  let message = journalMessage(entry["MESSAGE"]),
                  isToolRecord(message) else {
                continue
            }
            records.append(
                makeRecord(
                    message: message,
                    time: journalTime(entry["__REALTIME_TIMESTAMP"], timeZone: timeZone),
                    source: "systemd journal (tag \(syslogTag))"
                )
            )
        }
        return records
    }

    /// Newest first, from the tail of a syslog file (oldest first).
    static func parseSyslog(_ tail: Data, path: String) -> [TerminalToolLogRecord] {
        // `<time> <host> zen[<pid>]: <message>`, the time traditional or RFC 3339.
        guard let expression = try? NSRegularExpression(
            pattern: #"^(.*?)\s\S+\s\#(syslogTag)(?:\[\d+\])?:\s?(.*)$"#
        ) else {
            return []
        }
        var records: [TerminalToolLogRecord] = []
        for line in lines(of: tail).reversed() {
            guard records.count < maximumRecords else { break }
            let text = String(line.prefix(65_536))
            guard let match = expression.firstMatch(
                in: text,
                options: [],
                range: NSRange(text.startIndex..., in: text)
            ),
                  let time = Range(match.range(at: 1), in: text),
                  let message = Range(match.range(at: 2), in: text),
                  isToolRecord(String(text[message])) else {
                continue
            }
            records.append(
                makeRecord(message: String(text[message]), time: String(text[time]), source: path)
            )
        }
        return records
    }

    /// `MESSAGE` is a string, an array of bytes when the journal holds it as
    /// binary, or `null` when it was too long for the output.
    private static func journalMessage(_ value: JSONValue?) -> String? {
        switch value {
        case let .string(text)?:
            return text
        case let .array(items)?:
            let bytes = items.compactMap { item -> UInt8? in
                guard case let .number(number) = item else { return nil }
                return UInt8(exactly: number)
            }
            return bytes.count == items.count ? String(decoding: bytes, as: UTF8.self) : nil
        default:
            return nil
        }
    }

    private static func journalTime(_ value: JSONValue?, timeZone: TimeZone) -> String? {
        // Microseconds since the epoch, up to the year 9999.
        guard case let .string(text)? = value, let microseconds = UInt64(text),
              microseconds < 253_402_300_800_000_000 else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(microseconds) / 1_000_000))
    }

    /// The last ``maximumFileBytes`` of a regular file, from the start of a
    /// line; `nil` when the path does not exist or is not a regular file.
    static func readFileTail(atPath path: String) throws -> Data? {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path),
              (try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType)
                == .typeRegular else {
            return nil
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let offset = size > UInt64(maximumFileBytes) ? size - UInt64(maximumFileBytes) : 0
        try handle.seek(toOffset: offset)
        var data = try handle.read(upToCount: maximumFileBytes) ?? Data()
        if offset > 0 {
            // It starts mid-line: drop that line, all of it when no line ends.
            guard let newline = data.firstIndex(of: 0x0A) else { return Data() }
            data.removeSubrange(data.startIndex...newline)
        }
        return data
    }

    // MARK: - Child processes

    /// One child process; a timeout, or any error but a cancellation, is a
    /// ``TerminalToolLogError``.
    private static func run(
        _ environment: Environment,
        _ executable: String,
        _ arguments: [String]
    ) async throws -> AsyncProcessResult {
        try Task.checkCancellation()
        let result: AsyncProcessResult
        do {
            result = try await environment.run(executable, arguments)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TerminalToolLogError.failed(error.localizedDescription)
        }
        guard !result.timedOut else { throw TerminalToolLogError.timedOut }
        return result
    }

    private static func describe(_ result: AsyncProcessResult, program: String) -> String {
        let status = "\(program) exited with status \(result.exitCode)"
        let firstLine = result.stderr.split(whereSeparator: \.isNewline)
            .first { !$0.allSatisfy(\.isWhitespace) }
        return firstLine.map { "\(status): \($0)" } ?? status
    }

    /// The lines of `data`, split on `\n` only: a log message may hold the other
    /// Unicode line separators.
    private static func lines(of data: Data) -> [String] {
        String(decoding: data, as: UTF8.self)
            .split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map(String.init)
    }
}
