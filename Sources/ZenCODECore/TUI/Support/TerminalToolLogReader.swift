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
/// bidirectional control, or Unicode line separator survives in its text
/// fields. The record is only what the system log holds: the log
/// carries no tool result, and a failed call's error description is already in
/// the `summary` of the record's JSON.
struct TerminalToolLogRecord: Sendable, Equatable {
    /// One line: the marker of how the call ended
    /// (``TerminalToolLogReader/succeededMarker`` or
    /// ``TerminalToolLogReader/failedMarker``, absent when the record does not
    /// say), when, which tool, the main parameter of the call, and how long it
    /// took, the parts joined by ``TerminalToolLogReader/titleSeparator``. The
    /// status itself is only in the ``detail``.
    let title: String
    /// The log metadata as `Label: value` lines, a blank line, then the
    /// record's JSON as the writer redacted it, indented; when the system
    /// logger cut the record short, its text marked incomplete, indented as
    /// far as it goes when it opens as JSON.
    let detail: String
    /// The timestamp as it appears in the title, or `nil` if absent.
    let time: String?
    /// The tool the title names, spelled as the title spells it; `nil` when
    /// the record does not say (a record cut short, or one without a tool).
    let tool: String?
    /// The main parameter of the call the title names after ``tool``, spelled
    /// as the title spells it (unless the title is cut inside it); `nil` when
    /// the title names none.
    let parameter: String?
    /// Whether the call completed: `true` for `completed`, `false` for any
    /// other status, `nil` when the record does not say (its title opens with
    /// no marker). The panel colors the marker of the title with it.
    let callCompleted: Bool?

    init(
        title: String,
        detail: String,
        time: String? = nil,
        tool: String? = nil,
        parameter: String? = nil,
        callCompleted: Bool? = nil
    ) {
        self.title = title
        self.detail = detail
        self.time = time
        self.tool = tool
        self.parameter = parameter
        self.callCompleted = callCompleted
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
/// system log for one session, without a graphical viewer and without a log of
/// its own.
///
/// It shows only the records of the session it is asked for: the log is shared
/// by every session and every process of the machine, and the reader never
/// shows another's, nor the global history. A record belongs to a session when
/// it is a complete JSON record and its `rootSessionID`, the owner a delegated
/// agent writes (the session that started the delegation, nested agents
/// included, even once they ended), is that session's ID exactly; a record
/// without `rootSessionID` (a coordinator's, or one written before the field
/// existed) belongs to the session that is its `sessionID`. A record that is
/// cut short, not JSON, or without either ID has no certain owner and is left
/// out. The filter runs before the limit of ``maximumRecords``.
///
/// macOS asks Unified Logging (`log show`) for the writer's subsystem and
/// category. Linux and WSL ask the systemd journal (`journalctl`) and, on a
/// machine with syslog and no journal, read the tail of the usual syslog files.
/// The `zen` syslog tag is shared by every ZenCODE category there, so a record
/// is only recognized by its own `tool_execution` event, never by the category.
///
/// Reading is bounded: Unified Logging tries up to three windows with timeouts
/// of 10, 6, and 4 seconds (20 seconds total); the journal query is held to
/// ``processTimeout``. Each query is also held to ``maximumOutputBytes``, a
/// file to ``maximumFileBytes``, and the result to ``maximumRecords`` records
/// of the session.
enum TerminalToolLogReader {
    static let maximumRecords = 100
    /// The syslog tag of the writer's `logger(1)` bridge on Linux/WSL
    /// (`SystemLogEmitter.linuxTag`, which is private to the runtime).
    static let syslogTag = "zen"
    static let processTimeout: TimeInterval = 10
    static let maximumOutputBytes = 8 * 1_024 * 1_024
    static let maximumFileBytes = 2 * 1_024 * 1_024
    static let journalEntries = 1_000
    /// `log show --last` windows and their timeouts, widest first. The output is
    /// oldest first and the output limit keeps its head, so a window it cuts
    /// holds the oldest records of the window, never the latest: the next,
    /// narrower one is asked. A timeout also advances to the next window.
    static let unifiedLogWindows: [(window: String, timeout: TimeInterval)] = [
        ("1d", 10), ("1h", 6), ("5m", 4)
    ]

    static let logPath = "/usr/bin/log"
    static let journalctlPaths = ["/usr/bin/journalctl", "/bin/journalctl"]
    /// `user.log` first: the writer logs with the `user` facility, so it is the
    /// smallest of them.
    static let syslogPaths = ["/var/log/user.log", "/var/log/syslog", "/var/log/messages"]

    /// The latest tool-execution records of one session, the most recent first.
    ///
    /// - Parameter sessionID: The session whose records are read: the one the
    ///   terminal shows. Required, so that no caller can ask for the log of
    ///   every session; a blank one has no records.
    /// - Parameter toolDescriptors: The tool descriptors the process already
    ///   knows, by name, that give the title of a record the compact target the
    ///   chat shows for the call (`AgentCoreSessionRunner.knownToolDescriptorLookup(sessionID:)`).
    ///   Without them the target comes from the call's own arguments.
    /// - Throws: ``TerminalToolLogError``, or `CancellationError`.
    static func recent(
        sessionID: String,
        toolDescriptors: [String: DirectToolDescriptor] = [:]
    ) async throws -> [TerminalToolLogRecord] {
        var environment = Environment.live(sessionID: sessionID)
        environment.toolDescriptors = toolDescriptors
        return try await recent(in: environment)
    }

    static func recent(in environment: Environment) async throws -> [TerminalToolLogRecord] {
        try Task.checkCancellation()
        // The session's effective ID, as the executor spells it to the writer:
        // never redacted or cut, so that an ID the writer would change matches
        // no record. None to look for when blank.
        guard let sessionID = environment.sessionID.nilIfBlank else {
            return []
        }
        switch environment.backend {
        case .unifiedLog:
            return try await readUnifiedLog(environment, sessionID: sessionID)
        case .journalAndSyslog:
            return try await readJournalAndSyslog(environment, sessionID: sessionID)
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
        /// The session whose records are read (``TerminalToolLogReader/recent(sessionID:toolDescriptors:)``).
        var sessionID: String
        /// The zone of the journal's epoch timestamps.
        var timeZone = TimeZone.current
        var isExecutableFile: @Sendable (String) -> Bool
        var run: @Sendable (_ executable: String, _ arguments: [String], _ timeout: TimeInterval) async throws -> AsyncProcessResult
        /// The last ``maximumFileBytes`` of a file, from the start of a line;
        /// `nil` when it does not exist or is not a regular file.
        var readTail: @Sendable (_ path: String) throws -> Data?
        /// The tool descriptors the titles of the records are completed with, by
        /// tool name (``TerminalToolLogReader/recent(sessionID:toolDescriptors:)``).
        var toolDescriptors: [String: DirectToolDescriptor] = [:]

        static func live(sessionID: String) -> Environment {
            Environment(
                backend: liveBackend,
                sessionID: sessionID,
                isExecutableFile: { FileManager.default.isExecutableFile(atPath: $0) },
                run: { executable, arguments, timeout in
                    try await AsyncProcessRunner.run(
                        executableURL: URL(fileURLWithPath: executable),
                        arguments: arguments,
                        timeout: timeout,
                        maximumOutputBytesPerStream: maximumOutputBytes
                    )
                },
                readTail: { try readFileTail(atPath: $0) }
            )
        }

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

    private static func readUnifiedLog(
        _ environment: Environment,
        sessionID: String
    ) async throws -> [TerminalToolLogRecord] {
        guard environment.isExecutableFile(logPath) else {
            throw TerminalToolLogError.unavailable(logPath)
        }
        let predicate = "subsystem == \"\(ToolExecutionLog.subsystem)\" "
            + "AND category == \"\(ToolExecutionLog.category)\""
        for (index, query) in unifiedLogWindows.enumerated() {
            let result: AsyncProcessResult
            do {
                result = try await run(
                    environment,
                    logPath,
                    ["show", "--predicate", predicate, "--style", "ndjson", "--last", query.window],
                    timeout: query.timeout
                )
            } catch TerminalToolLogError.timedOut where index < unifiedLogWindows.count - 1 {
                continue
            }
            if result.stdoutWasTruncated { continue }
            guard result.exitCode == 0 else {
                throw TerminalToolLogError.failed(describe(result, program: "log"))
            }
            return parseUnifiedLog(
                result.stdoutData,
                sessionID: sessionID,
                toolDescriptors: environment.toolDescriptors
            )
        }
        throw TerminalToolLogError.failed(
            "the answer of log show exceeds the size limit, even for the last \(unifiedLogWindows.last?.window ?? "")"
        )
    }

    /// Newest first, from the `ndjson` lines of `log show` (oldest first): the
    /// complete records of `sessionID` (see ``isRecord(_:ownedBySession:)``),
    /// at most ``maximumRecords`` of them. The limit counts the records kept,
    /// never the lines read.
    static func parseUnifiedLog(
        _ data: Data,
        sessionID: String,
        toolDescriptors: [String: DirectToolDescriptor] = [:]
    ) -> [TerminalToolLogRecord] {
        var records: [TerminalToolLogRecord] = []
        for line in lines(of: data).reversed() where line.first == "{" {
            guard records.count < maximumRecords else { break }
            // The query filters on both; a line that says otherwise is not ours.
            guard let entry = try? JSONDecoder().decode(UnifiedLogEntry.self, from: Data(line.utf8)),
                  entry.subsystem == ToolExecutionLog.subsystem,
                  entry.category == ToolExecutionLog.category,
                  let message = entry.eventMessage,
                  isRecord(message, ownedBySession: sessionID) else {
                continue
            }
            records.append(
                makeRecord(
                    message: message,
                    time: entry.timestamp.map { String($0.prefix(19)) },
                    source: "Unified Logging (\(ToolExecutionLog.subsystem) / \(ToolExecutionLog.category))",
                    toolDescriptors: toolDescriptors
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

    private static func readJournalAndSyslog(
        _ environment: Environment,
        sessionID: String
    ) async throws -> [TerminalToolLogRecord] {
        var failure: TerminalToolLogError?
        var readSomething = false

        if let journalctl = journalctlPaths.first(where: environment.isExecutableFile) {
            do {
                let records = try await queryJournal(journalctl, environment, sessionID: sessionID)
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
                let records = parseSyslog(
                    tail,
                    path: path,
                    sessionID: sessionID,
                    toolDescriptors: environment.toolDescriptors
                )
                if !records.isEmpty { return records }
                readSomething = true
            } catch {
                failure = failure ?? .failed("\(path): \(error.localizedDescription)")
            }
        }
        // A log that could be read and holds no record of the session is an
        // answer; one that could not be read is not.
        if readSomething { return [] }
        throw failure ?? TerminalToolLogError.unavailable(
            (journalctlPaths.prefix(1) + syslogPaths).joined(separator: ", ")
        )
    }

    private static func queryJournal(
        _ journalctl: String,
        _ environment: Environment,
        sessionID: String
    ) async throws -> [TerminalToolLogRecord] {
        // Newest first, so a cut answer still holds the latest entries.
        let result = try await run(
            environment,
            journalctl,
            ["-t", syslogTag, "-o", "json", "-a", "--no-pager", "-r", "-n", String(journalEntries)],
            timeout: processTimeout
        )
        guard result.exitCode == 0 || result.stdoutWasTruncated else {
            throw TerminalToolLogError.failed(describe(result, program: "journalctl"))
        }
        let records = parseJournal(
            result.stdoutData,
            sessionID: sessionID,
            timeZone: environment.timeZone,
            toolDescriptors: environment.toolDescriptors
        )
        // Without the right group `journalctl` exits normally, with a hint.
        if records.isEmpty,
           let hint = result.stderr.split(whereSeparator: \.isNewline)
            .first(where: { $0.lowercased().contains("permission") }) {
            throw TerminalToolLogError.failed("journalctl: \(hint)")
        }
        return records
    }

    /// Newest first, from the `-o json` lines of `journalctl -r`: the complete
    /// records of `sessionID`, at most ``maximumRecords`` of them (the limit
    /// counts the records kept, never the lines read).
    static func parseJournal(
        _ data: Data,
        sessionID: String,
        timeZone: TimeZone = .current,
        toolDescriptors: [String: DirectToolDescriptor] = [:]
    ) -> [TerminalToolLogRecord] {
        var records: [TerminalToolLogRecord] = []
        for line in lines(of: data) where line.first == "{" {
            guard records.count < maximumRecords else { break }
            guard let entry = jsonObject(line),
                  let message = journalMessage(entry["MESSAGE"]),
                  isRecord(message, ownedBySession: sessionID) else {
                continue
            }
            records.append(
                makeRecord(
                    message: message,
                    time: journalTime(entry["__REALTIME_TIMESTAMP"], timeZone: timeZone),
                    source: "systemd journal (tag \(syslogTag))",
                    toolDescriptors: toolDescriptors
                )
            )
        }
        return records
    }

    /// Newest first, from the tail of a syslog file (oldest first): the
    /// complete records of `sessionID`, at most ``maximumRecords`` of them (the
    /// limit counts the records kept, never the lines read).
    static func parseSyslog(
        _ tail: Data,
        path: String,
        sessionID: String,
        toolDescriptors: [String: DirectToolDescriptor] = [:]
    ) -> [TerminalToolLogRecord] {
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
                  isRecord(String(text[message]), ownedBySession: sessionID) else {
                continue
            }
            records.append(
                makeRecord(
                    message: String(text[message]),
                    time: String(text[time]),
                    source: path,
                    toolDescriptors: toolDescriptors
                )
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
        _ arguments: [String],
        timeout: TimeInterval
    ) async throws -> AsyncProcessResult {
        try Task.checkCancellation()
        let result: AsyncProcessResult
        do {
            result = try await environment.run(executable, arguments, timeout)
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
