//
//  UsageStatisticsStore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The group the statistics accumulate under: local day, provider id and model.
/// The provider's display name is a label (see ``UsageStatisticsEntry``), not part of the identity.
public struct UsageStatisticsKey: Hashable, Sendable {
    /// Local day, `yyyy-MM-dd`.
    public let day: String
    public let providerID: String
    public let modelID: String

    /// `modelID` goes through ``AgentRemoteProvider/normalizedModelID(_:)``, so `" gpt-5\n"` and
    /// `"gpt-5"` are one key. `providerID` is kept as given.
    public init(day: String, providerID: String, modelID: String) {
        self.day = day
        self.providerID = providerID
        self.modelID = AgentRemoteProvider.normalizedModelID(modelID)
    }

    /// `yyyy-MM` of `day`.
    public var month: String { UsageStatisticsDay.month(ofDay: day) }
}

/// Sums of the requests, tokens and times of one ``UsageStatisticsKey``.
public struct UsageStatisticsTotals: Sendable, Equatable {
    public var requests: Int
    public var inputTokens: Int
    public var cachedInputTokens: Int
    public var outputTokens: Int
    public var requestSeconds: Double
    public var firstTokenSeconds: Double
    public var generationSeconds: Double

    public init(
        requests: Int = 0, inputTokens: Int = 0, cachedInputTokens: Int = 0, outputTokens: Int = 0,
        requestSeconds: Double = 0, firstTokenSeconds: Double = 0, generationSeconds: Double = 0
    ) {
        self.requests = requests
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.requestSeconds = requestSeconds
        self.firstTokenSeconds = firstTokenSeconds
        self.generationSeconds = generationSeconds
    }

    public mutating func add(_ other: UsageStatisticsTotals) {
        requests += other.requests
        inputTokens += other.inputTokens
        cachedInputTokens += other.cachedInputTokens
        outputTokens += other.outputTokens
        requestSeconds += other.requestSeconds
        firstTokenSeconds += other.firstTokenSeconds
        generationSeconds += other.generationSeconds
    }
}

/// The totals of one ``UsageStatisticsKey`` with the display name of its provider.
public struct UsageStatisticsEntry: Sendable, Equatable {
    public var providerName: String
    public var totals: UsageStatisticsTotals

    public init(providerName: String, totals: UsageStatisticsTotals = UsageStatisticsTotals()) {
        self.providerName = providerName
        self.totals = totals
    }

    /// Sums `newer` into this entry; the last provider name wins.
    public mutating func add(_ newer: UsageStatisticsEntry) {
        providerName = newer.providerName
        totals.add(newer.totals)
    }
}

/// A month file of the store: `usage-YYYY-MM.jsonl`.
public struct UsageStatisticsMonthFile: Sendable, Equatable {
    /// `yyyy-MM`.
    public let month: String
    public let url: URL
    /// Size in bytes; `nil` when the file system does not report it.
    public let size: Int64?

    public init(month: String, url: URL, size: Int64?) {
        self.month = month
        self.url = url
        self.size = size
    }
}

/// Append-only, per-month JSON Lines store: one delta line per key in `usage-YYYY-MM.jsonl`,
/// summed by `load`, and one line per binding verdict.
///
/// An append is one `write` per month on an `O_APPEND` descriptor, so concurrent `zen` processes
/// need no lock.
/// Every write starts with a newline that closes a line cut short by a crash; readers skip the
/// empty lines.
public struct UsageStatisticsStore: Sendable {
    public static let directoryName = "usage"

    static let lineVersion = 1
    private static let filePrefix = "usage-"
    private static let fileExtension = ".jsonl"
    private static let newline = UInt8(ascii: "\n")

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func fileName(month: String) -> String { "\(filePrefix)\(month)\(fileExtension)" }

    /// `<support directory>/usage`, honouring the support-directory overrides.
    public static func defaultDirectoryURL() -> URL {
        AppStorageDirectory.appSupportDirectoryURL()
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// What ``append(_:)`` could not write.
    public struct AppendError: Error, Sendable, LocalizedError {
        /// Deltas of which not a byte reached a file: appending them again cannot count anything twice.
        public let unwritten: [UsageStatisticsKey: UsageStatisticsEntry]
        /// Months (`yyyy-MM`) whose `write` failed after storing some bytes. Their deltas are not in
        /// ``unwritten``: the file may hold some of their lines, and losing a line beats counting it twice.
        public let partiallyWrittenMonths: [String]
        /// The first error met.
        public let underlying: any Error

        public init(
            unwritten: [UsageStatisticsKey: UsageStatisticsEntry],
            partiallyWrittenMonths: [String],
            underlying: any Error
        ) {
            self.unwritten = unwritten
            self.partiallyWrittenMonths = partiallyWrittenMonths
            self.underlying = underlying
        }

        public var errorDescription: String? { underlying.localizedDescription }
    }

    /// Appends `deltas` to the month files, one line per key. Empty `deltas` do nothing; a key whose
    /// `day` is not a valid date is dropped, as it could not be read back.
    ///
    /// The months are written one after the other and a failure does not stop the others: the error
    /// says which deltas were not written (``AppendError/unwritten``), so a caller can retry exactly
    /// those, and which months were written in part (``AppendError/partiallyWrittenMonths``).
    public func append(
        _ deltas: [UsageStatisticsKey: UsageStatisticsEntry]
    ) throws(AppendError) {
        let valid = deltas.filter { Self.isValidDay($0.key.day) }
        guard !valid.isEmpty else {
            return
        }
        var unwritten: [UsageStatisticsKey: UsageStatisticsEntry] = [:]
        var partiallyWrittenMonths: [String] = []
        var firstError: (any Error)?
        for (month, group) in Dictionary(grouping: valid, by: { $0.key.month }).sorted(by: { $0.key < $1.key }) {
            let entries = group.sorted {
                ($0.key.day, $0.key.providerID, $0.key.modelID)
                    < ($1.key.day, $1.key.providerID, $1.key.modelID)
            }
            do {
                try appendLines(entries.map { Line(key: $0.key, entry: $0.value) }, month: month)
            } catch {
                let failure = error as? WriteFailure
                if failure?.mayHaveStoredBytes == true {
                    partiallyWrittenMonths.append(month)
                } else {
                    for (key, entry) in entries {
                        unwritten[key] = entry
                    }
                }
                firstError = firstError ?? failure.map { Self.posixError($0.code) } ?? error
            }
        }
        if let firstError {
            throw AppendError(
                unwritten: unwritten,
                partiallyWrittenMonths: partiallyWrittenMonths,
                underlying: firstError
            )
        }
    }

    /// Appends one line per verdict to its month file, among the usage deltas.
    func append(_ verdicts: [BindingVerdict]) throws {
        for (month, lines) in Dictionary(grouping: verdicts, by: { UsageStatisticsDay.month(ofDay: $0.day) }) {
            do {
                try appendLines(lines, month: month)
            } catch let failure as WriteFailure {
                throw Self.posixError(failure.code)
            }
        }
    }

    /// The stored verdicts, in the order they were written. Lines that are undecodable, not `v1`,
    /// with an invalid `day`, or with a `complexity` out of range are ignored.
    func loadVerdicts() throws -> [BindingVerdict] {
        // The keys are sorted, so only a verdict line starts like this: the others skip the decoder.
        let prefix = Data(#"{"accepted":"#.utf8)
        let decoder = JSONDecoder()
        var verdicts: [BindingVerdict] = []
        try forEachLine { line in
            guard line.starts(with: prefix),
                  let verdict = try? decoder.decode(BindingVerdict.self, from: Data(line)),
                  verdict.v == Self.lineVersion,
                  Self.isValidDay(verdict.day),
                  TaskRecord.complexityRange.contains(verdict.complexity) else {
                return
            }
            verdicts.append(verdict)
        }
        return verdicts
    }

    /// Appends `lines` to the file of `month` with one `write`, creating the directory first.
    private func appendLines(_ lines: [some Encodable], month: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var payload = Data([Self.newline])
        for line in lines {
            payload.append(try encoder.encode(line))
            payload.append(Self.newline)
        }
        try Self.appendBytes(payload, toFileAt: directory.appendingPathComponent(Self.fileName(month: month)))
    }

    /// Calls `body` with every non-empty line of the month files, only those of `months` when
    /// given, oldest month first. A file removed meanwhile is skipped.
    private func forEachLine(months: ClosedRange<String>? = nil, _ body: (Data) -> Void) throws {
        // `monthFiles()` lists the newest first; the newest line must be read last.
        for file in try monthFiles().reversed() where months?.contains(file.month) ?? true {
            let data: Data
            do {
                data = try Data(contentsOf: file.url)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            }
            data.split(separator: Self.newline).forEach(body)
        }
    }

    /// A failed `open` or `write`: its `errno`, and whether a `write` had already stored bytes.
    private struct WriteFailure: Error {
        let code: Int32
        let mayHaveStoredBytes: Bool
    }

    /// Writes `data` with `O_APPEND`, repeating `write` only for the remainder of a partial write.
    /// `errno` is read right after the failing call.
    private static func appendBytes(_ data: Data, toFileAt url: URL) throws {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                throw WriteFailure(code: EINVAL, mayHaveStoredBytes: false)
            }
            let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else {
                throw WriteFailure(code: errno, mayHaveStoredBytes: false)
            }
            defer { _ = close(descriptor) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count, let base = buffer.baseAddress {
                    let written = write(descriptor, base + offset, buffer.count - offset)
                    if written > 0 {
                        offset += written
                        continue
                    }
                    // A regular file never returns 0: fail instead of spinning if it does.
                    let code = written < 0 ? errno : EIO
                    if code != EINTR {
                        throw WriteFailure(code: code, mayHaveStoredBytes: offset > 0)
                    }
                }
            }
        }
    }

    private static func posixError(_ code: Int32) -> any Error {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// Sums the lines of every key, only for the days in `days` (`yyyy-MM-dd`, both bounds included)
    /// when given. A missing directory yields an empty result; see ``loadEntries(days:)``.
    public func load(
        days: ClosedRange<String>? = nil
    ) throws -> [UsageStatisticsKey: UsageStatisticsTotals] {
        try loadEntries(days: days).mapValues(\.totals)
    }

    /// Like ``load(days:)``, with the display name of every key's provider, the last one read winning
    /// (month files oldest first). Only the month files in range are read. Lines that are empty,
    /// undecodable, not `v1`, with an invalid `day` or with a negative or non-finite value are ignored.
    public func loadEntries(
        days: ClosedRange<String>? = nil
    ) throws -> [UsageStatisticsKey: UsageStatisticsEntry] {
        var result: [UsageStatisticsKey: UsageStatisticsEntry] = [:]
        let decoder = JSONDecoder()
        let months = days.map {
            UsageStatisticsDay.month(ofDay: $0.lowerBound)...UsageStatisticsDay.month(ofDay: $0.upperBound)
        }
        try forEachLine(months: months) { lineData in
            guard let line = try? decoder.decode(Line.self, from: Data(lineData)),
                  line.v == Self.lineVersion,
                  Self.isValidDay(line.day),
                  line.hasValidValues,
                  days?.contains(line.day) ?? true else {
                return
            }
            let entry = line.entry
            result[line.key, default: UsageStatisticsEntry(providerName: entry.providerName)].add(entry)
        }
        return result
    }

    /// The `usage-YYYY-MM.jsonl` files, newest month first. A missing directory yields an empty
    /// list; a path that is not a directory is an error.
    public func monthFiles() throws -> [UsageStatisticsMonthFile] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
            return []
        }
        // Explicit: on Linux `contentsOfDirectory` lists a regular file as an empty directory.
        guard isDirectory.boolValue else {
            throw POSIXError(.ENOTDIR)
        }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        var files: [UsageStatisticsMonthFile] = []
        for url in urls {
            let name = url.lastPathComponent
            let month = String(name.dropFirst(Self.filePrefix.count).dropLast(Self.fileExtension.count))
            guard name == Self.fileName(month: month), Self.isValidMonth(month) else {
                continue
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile ?? true else {
                continue
            }
            files.append(UsageStatisticsMonthFile(month: month, url: url, size: values?.fileSize.map(Int64.init)))
        }
        return files.sorted { $0.month > $1.month }
    }

    /// Deletes the files of `months` (`yyyy-MM`). A missing file is not an error; a value that is
    /// not a month is ignored.
    public func removeMonths(_ months: [String]) throws {
        for month in months where Self.isValidMonth(month) {
            let url = directory.appendingPathComponent(Self.fileName(month: month))
            let code: Int32 = url.withUnsafeFileSystemRepresentation { path in
                guard let path else {
                    return EINVAL
                }
                return unlink(path) == 0 ? 0 : errno
            }
            if code != 0, code != ENOENT {
                throw Self.posixError(code)
            }
        }
    }

    /// `yyyy-MM-dd` with a month 01–12 and a day 01–31: the shape ``UsageStatisticsDay`` writes.
    private static func isValidDay(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard value.utf8.count == 10, parts.count == 3,
              let year = parts[0], let month = parts[1], let day = parts[2],
              (1...12).contains(month), (1...31).contains(day) else {
            return false
        }
        return UsageStatisticsDay.string(year: year, month: month, day: day) == value
    }

    private static func isValidMonth(_ value: String) -> Bool {
        isValidDay(value + "-01")
    }

    /// One persisted line: `{"v":1,"day":…,"providerID":…,"provider":…,"model":…,"requests":…,…}`.
    private struct Line: Codable {
        let v: Int
        let day, providerID, provider, model: String
        let requests, inputTokens, cachedInputTokens, outputTokens: Int
        let requestSeconds, firstTokenSeconds, generationSeconds: Double

        /// Writes only what ``hasValidValues`` accepts: negative values and NaN or infinity (which
        /// JSON cannot encode, failing the batch) become 0.
        init(key: UsageStatisticsKey, entry: UsageStatisticsEntry) {
            let totals = entry.totals
            func seconds(_ value: Double) -> Double { value.isFinite ? max(value, 0) : 0 }
            v = UsageStatisticsStore.lineVersion
            day = key.day
            providerID = key.providerID
            provider = entry.providerName
            model = key.modelID
            requests = max(totals.requests, 0)
            inputTokens = max(totals.inputTokens, 0)
            cachedInputTokens = max(totals.cachedInputTokens, 0)
            outputTokens = max(totals.outputTokens, 0)
            requestSeconds = seconds(totals.requestSeconds)
            firstTokenSeconds = seconds(totals.firstTokenSeconds)
            generationSeconds = seconds(totals.generationSeconds)
        }

        var hasValidValues: Bool {
            [requests, inputTokens, cachedInputTokens, outputTokens].allSatisfy { $0 >= 0 }
                && [requestSeconds, firstTokenSeconds, generationSeconds].allSatisfy { $0.isFinite && $0 >= 0 }
        }

        var key: UsageStatisticsKey {
            UsageStatisticsKey(day: day, providerID: providerID, modelID: model)
        }

        var entry: UsageStatisticsEntry {
            UsageStatisticsEntry(
                providerName: provider,
                totals: UsageStatisticsTotals(
                    requests: requests, inputTokens: inputTokens, cachedInputTokens: cachedInputTokens,
                    outputTokens: outputTokens, requestSeconds: requestSeconds,
                    firstTokenSeconds: firstTokenSeconds, generationSeconds: generationSeconds
                )
            )
        }
    }
}
