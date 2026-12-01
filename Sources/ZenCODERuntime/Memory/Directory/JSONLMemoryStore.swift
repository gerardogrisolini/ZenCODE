//
//  JSONLMemoryStore.swift
//  ZenCODE
//
//  Network-free storage of the shared memory directory: one append-only JSONL
//  log per device, merged on read with a last-write-wins rule.
//

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
// On Linux the clang importer attributes `struct stat` and its fields to
// CoreFoundation, which this module also loads; `MemberImportVisibility`
// then requires the import in the file that uses them.
import CoreFoundation
#endif

// MARK: - Events

/// The kind of memory record an event refers to.
package enum MemoryEntityType: String, Codable, Sendable {
    case node
    case edge
}

/// What an event does to the record it names.
package enum MemoryOperation: String, Codable, Sendable {
    case upsert
    case delete
}

/// One line of a device log.
///
/// A log is append-only, so the same `id` may appear many times; the event that
/// `winsOver(_:)` all the others is the current state of that record. `data` is
/// the entity payload and is encoded as a base64 string, the `JSONEncoder`
/// default for `Data`.
package struct MemoryEvent: Codable, Sendable, Equatable {
    package let op: MemoryOperation
    package let type: MemoryEntityType
    package let id: String
    package let ts: Date
    package let dev: String
    package let data: Data?

    package init(
        op: MemoryOperation,
        type: MemoryEntityType,
        id: String,
        ts: Date = Date(),
        dev: String,
        data: Data? = nil
    ) {
        self.op = op
        self.type = type
        self.id = id
        self.ts = ts
        self.dev = dev
        self.data = data
    }

    /// Deterministic last-write-wins comparison: the newer timestamp wins and,
    /// at the same nanosecond, the greater device identifier wins.
    package func winsOver(_ other: MemoryEvent) -> Bool {
        if ts != other.ts { return ts > other.ts }
        return dev > other.dev
    }
}

// MARK: - Errors

/// Errors raised by the memory directory layout.
package enum MemoryDirectoryError: LocalizedError, Sendable, Equatable {
    /// The project identifier contains characters that are not allowed in a
    /// directory name, or is empty.
    case invalidProjectID(String)
    /// The configured device identifier cannot be used as a file name.
    case invalidDeviceID(String)

    package var errorDescription: String? {
        switch self {
        case let .invalidProjectID(projectId):
            return "Invalid memory project identifier: \"\(projectId)\"."
        case let .invalidDeviceID(deviceId):
            return "Invalid memory device identifier: \"\(deviceId)\"."
        }
    }
}

// MARK: - Store

/// Append-only JSONL storage of the shared memory directory.
///
/// Layout: `<directory>/projects/<projectId>/log-<deviceId>.jsonl`. Each device
/// writes only its own log, so two machines sharing the directory through an
/// external synchronization tool never write the same file. A reader merges
/// every `log-*.jsonl` of the project with last-write-wins.
///
/// Appends use `open(O_APPEND)` plus `flock(LOCK_EX)`, so independent processes
/// never interleave lines, and compaction rewrites the log under the same lock.
/// Because compaction renames a new file over the log, a writer that opened the
/// old file checks, once it holds the lock, that its descriptor is still the
/// file at that path and opens it again otherwise, so no line is ever written
/// to a replaced log. Reads are tolerant by design: a line that is truncated
/// mid-write or corrupted by a sync is skipped instead of failing the whole
/// read.
package actor JSONLMemoryStore {
    package let config: MemoryDirectoryConfig

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    package init(
        config: MemoryDirectoryConfig
    ) {
        self.config = config
        self.fileManager = .default

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = MemoryJSONDateCoding.encodingStrategy()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = MemoryJSONDateCoding.decodingStrategy()
        self.decoder = decoder
    }

    // MARK: - Append

    /// Appends an upsert or delete of `id` to the log of this device.
    package func append(
        op: MemoryOperation,
        type: MemoryEntityType,
        id: String,
        data: Data? = nil,
        ts: Date = Date(),
        for projectId: String
    ) throws {
        let event = MemoryEvent(
            op: op,
            type: type,
            id: id,
            ts: ts,
            dev: try localDeviceID(),
            data: data
        )
        try append([event], for: projectId)
    }

    /// Appends an already built event to the log of this device.
    package func append(_ event: MemoryEvent, for projectId: String) throws {
        try append([event], for: projectId)
    }

    /// Appends a batch of events under a single exclusive lock, so a reader
    /// sees either none or all of them.
    package func append(_ events: [MemoryEvent], for projectId: String) throws {
        guard !events.isEmpty else { return }
        let projectDirectory = try ensureProjectDirectory(for: projectId)
        let logURL = try localLogURL(in: projectDirectory)
        try appendLocked(try encodedLines(events), to: logURL)
    }

    // MARK: - Read

    /// The current state of every record of `projectId` after the
    /// last-write-wins merge of all device logs, tombstones excluded.
    package func loadActiveRecords(for projectId: String) throws -> [String: MemoryEvent] {
        let merged = try loadMergedEvents(for: projectId)
        return merged.filter { $0.value.op != .delete }
    }

    /// The winning event of every record of `projectId`, including deletes.
    ///
    /// The tombstones are what lets a deletion propagate to the other devices,
    /// so this is the view an incremental merger needs.
    package func loadMergedEvents(for projectId: String) throws -> [String: MemoryEvent] {
        try mergedEvents(in: projectDirectoryURL(for: projectId))
    }

    /// Whether the log of this device exists for `projectId`.
    package func localLogExists(for projectId: String) -> Bool {
        guard let logURL = try? localLogURL(for: projectId) else { return false }
        return fileManager.fileExists(atPath: logURL.path)
    }

    /// Number of lines of the log of this device, including corrupt ones.
    ///
    /// Returns `0` when the log does not exist or cannot be read.
    package func localLogLineCount(for projectId: String) -> Int {
        guard let logURL = try? localLogURL(for: projectId) else { return 0 }
        return readLog(from: logURL).lineCount
    }

    // MARK: - Compaction

    /// Compacts the log of this device when it holds at least `lineThreshold`
    /// lines.
    ///
    /// Only the winning event of every `id` is kept, deletes included: dropping
    /// a tombstone early would resurrect the record on the next merge. The
    /// rewritten log is sorted by timestamp, then identifier, so two devices
    /// compacting the same content produce the same bytes. The logs of other
    /// devices are never touched.
    ///
    /// The log is read and replaced while holding the exclusive lock that every
    /// append takes, so a line appended by another process of this device is
    /// either part of the compacted log or written after it, never lost.
    ///
    /// Returns `false` when the log is missing or below the threshold.
    @discardableResult
    package func compactLocalLog(
        for projectId: String,
        lineThreshold: Int = 1000
    ) throws -> Bool {
        let projectDirectory = try projectDirectoryURL(for: projectId)
        let logURL = try localLogURL(in: projectDirectory)
        guard fileManager.fileExists(atPath: logURL.path) else { return false }

        #if canImport(Darwin) || canImport(Glibc)
        let compacted = try JSONLFileIO.withExclusiveLock(on: logURL, create: false) { _ in
            try compactLog(at: logURL, in: projectDirectory, lineThreshold: lineThreshold)
        }
        return compacted ?? false
        #else
        return try compactLog(at: logURL, in: projectDirectory, lineThreshold: lineThreshold)
        #endif
    }

    /// The compaction itself; the caller holds the log lock where it exists.
    private func compactLog(
        at logURL: URL,
        in projectDirectory: URL,
        lineThreshold: Int
    ) throws -> Bool {
        let log = readLog(from: logURL)
        guard log.lineCount >= lineThreshold else { return false }

        var winners: [String: MemoryEvent] = [:]
        for event in log.events {
            if let current = winners[event.id], !event.winsOver(current) {
                continue
            }
            winners[event.id] = event
        }

        let sortedEvents = winners.values.sorted { lhs, rhs in
            if lhs.ts != rhs.ts { return lhs.ts < rhs.ts }
            return lhs.id < rhs.id
        }
        try replaceLog(at: logURL, in: projectDirectory, with: try encodedLines(sortedEvents))
        return true
    }

    // MARK: - Outbox

    /// Keeps `events` in the local outbox at `outboxURL`, an owner-only JSONL
    /// file outside the shared directory, so a batch that the shared directory
    /// refused is delivered later instead of being lost.
    package func stash(_ events: [MemoryEvent], in outboxURL: URL) throws {
        guard !events.isEmpty else { return }
        try ensureDirectory(at: outboxURL.deletingLastPathComponent())
        try appendLocked(try encodedLines(events), to: outboxURL)
    }

    /// Delivers the outbox at `outboxURL` to the log of this device and removes
    /// it. Returns the events that are still pending: none when the outbox is
    /// missing, empty or delivered, all of them when the shared directory
    /// refused the batch again.
    ///
    /// The outbox stays locked while it is delivered, so an event stashed
    /// meanwhile by another process waits and lands in a fresh outbox instead
    /// of being removed with the delivered one. A batch delivered twice (a
    /// failure after the append) is harmless: every event is idempotent under
    /// last-write-wins.
    package func deliverOutbox(at outboxURL: URL, for projectId: String) -> [MemoryEvent] {
        guard fileManager.fileExists(atPath: outboxURL.path) else { return [] }
        #if canImport(Darwin) || canImport(Glibc)
        do {
            return try JSONLFileIO.withExclusiveLock(on: outboxURL, create: false) { _ in
                deliverLockedOutbox(at: outboxURL, for: projectId)
            } ?? []
        } catch {
            // The outbox could not be locked: nothing was delivered, so every
            // event in it is still pending.
            return readLog(from: outboxURL).events
        }
        #else
        return deliverLockedOutbox(at: outboxURL, for: projectId)
        #endif
    }

    private func deliverLockedOutbox(at outboxURL: URL, for projectId: String) -> [MemoryEvent] {
        let events = readLog(from: outboxURL).events
        if !events.isEmpty {
            do {
                try append(events, for: projectId)
            } catch {
                return events
            }
        }
        // Removed while still locked: a process waiting on this outbox sees
        // that the path changed and opens a new file.
        try? fileManager.removeItem(at: outboxURL)
        return []
    }

    // MARK: - Paths

    private func projectDirectoryURL(for projectId: String) throws -> URL {
        let component = try validatedProjectID(projectId)
        return config.resolvedDirectoryURL
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(component, isDirectory: true)
    }

    private func localLogURL(for projectId: String) throws -> URL {
        try localLogURL(in: projectDirectoryURL(for: projectId))
    }

    private func localLogURL(in projectDirectory: URL) throws -> URL {
        projectDirectory.appendingPathComponent("log-\(try localDeviceID()).jsonl")
    }

    /// Creates the memory directory, the `projects` container, and the project
    /// directory, each with owner-only permissions.
    private func ensureProjectDirectory(for projectId: String) throws -> URL {
        let baseURL = config.resolvedDirectoryURL
        let projectsURL = baseURL.appendingPathComponent("projects", isDirectory: true)
        let projectURL = try projectDirectoryURL(for: projectId)

        try ensureDirectory(at: baseURL)
        try ensureDirectory(at: projectsURL)
        try ensureDirectory(at: projectURL)
        return projectURL
    }

    /// Creates `url` owner-only when it is missing. An existing directory keeps
    /// its permissions.
    private func ensureDirectory(at url: URL) throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
            }
            return
        }
        try fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        // `createDirectory` applies the attributes to the leaf directory only,
        // which is the one just created here; make it explicit anyway.
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o700)],
            ofItemAtPath: url.path
        )
    }

    private func validatedProjectID(_ projectId: String) throws -> String {
        guard let sanitized = MemoryDirectoryConfig.sanitizedPathComponent(projectId),
              sanitized == projectId else {
            throw MemoryDirectoryError.invalidProjectID(projectId)
        }
        return sanitized
    }

    private func localDeviceID() throws -> String {
        guard let sanitized = MemoryDirectoryConfig.sanitizedDeviceId(config.deviceId),
              sanitized == config.deviceId else {
            throw MemoryDirectoryError.invalidDeviceID(config.deviceId)
        }
        return sanitized
    }

    // MARK: - File Access

    /// One JSON line per event, each terminated by a newline.
    private func encodedLines(_ events: [MemoryEvent]) throws -> Data {
        var payload = Data()
        for event in events {
            payload.append(try encoder.encode(event))
            payload.append(0x0A)
        }
        return payload
    }

    /// Merges every `log-*.jsonl` of the project, in file-name order.
    private func mergedEvents(in projectDirectory: URL) -> [String: MemoryEvent] {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: projectDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return [:]
        }
        let logURLs = ((try? fileManager.contentsOfDirectory(
            at: projectDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("log-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var merged: [String: MemoryEvent] = [:]
        for logURL in logURLs {
            for event in readLog(from: logURL).events {
                if let current = merged[event.id], !event.winsOver(current) {
                    continue
                }
                merged[event.id] = event
            }
        }
        return merged
    }

    /// Reads a log line by line. Corrupt, blank, and truncated lines are
    /// skipped; `lineCount` still reports how many lines the file holds.
    private func readLog(from url: URL) -> (events: [MemoryEvent], lineCount: Int) {
        guard let data = try? Data(contentsOf: url) else { return ([], 0) }

        var events: [MemoryEvent] = []
        var lineCount = 0
        for line in data.split(separator: 0x0A) {
            var lineData = Data(line)
            if lineData.last == 0x0D {
                lineData.removeLast()
            }
            guard !lineData.isEmpty else { continue }
            lineCount += 1
            guard let event = try? decoder.decode(MemoryEvent.self, from: lineData) else {
                continue
            }
            events.append(event)
        }
        return (events, lineCount)
    }

    private func appendLocked(_ data: Data, to logURL: URL) throws {
        #if canImport(Darwin) || canImport(Glibc)
        try JSONLFileIO.append(data, to: logURL)
        #else
        if fileManager.fileExists(atPath: logURL.path) {
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: logURL, options: .atomic)
        }
        #endif
    }

    /// Publishes a compacted log: full write to a 0600 temporary file in the
    /// same directory, `fsync`, then an atomic rename over the log.
    private func replaceLog(
        at logURL: URL,
        in projectDirectory: URL,
        with data: Data
    ) throws {
        let temporaryURL = projectDirectory.appendingPathComponent(
            ".\(logURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        do {
            #if canImport(Darwin) || canImport(Glibc)
            try JSONLFileIO.writeTemporaryFile(data, to: temporaryURL)
            try JSONLFileIO.replaceItem(at: logURL, with: temporaryURL)
            #else
            try data.write(to: temporaryURL, options: .atomic)
            _ = try fileManager.replaceItemAt(logURL, withItemAt: temporaryURL)
            #endif
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }
}

// MARK: - POSIX File I/O

#if canImport(Darwin) || canImport(Glibc)
/// The POSIX file primitives of the store. Kept separate from the actor so the
/// `#if` branches stay in one place.
private enum JSONLFileIO {
    /// How many times a lock is taken again because the file at the path was
    /// replaced while waiting for it. Each retry follows a completed
    /// compaction, so the bound is only a guard against a pathological loop.
    private static let maximumLockAttempts = 64

    /// Runs `body` while holding an exclusive `flock` on the file that is at
    /// `url` when the lock is granted.
    ///
    /// Compaction renames a new log over the old one while holding the lock of
    /// the old one, so a process that opened the path before the rename and
    /// waited for the lock would otherwise hold a descriptor of a file no
    /// longer reachable by name. Once the lock is granted the descriptor is
    /// compared with the path, and on a mismatch the file is opened and locked
    /// again. Returns `nil` when `create` is `false` and no file exists at
    /// `url`.
    static func withExclusiveLock<T>(
        on url: URL,
        create: Bool,
        _ body: (Int32) throws -> T
    ) throws -> T? {
        let path = url.path
        for _ in 0..<maximumLockAttempts {
            let descriptor = path.withCString { open($0, create: create) }
            guard descriptor >= 0 else {
                let code = errno
                if !create, code == ENOENT { return nil }
                throw failure(code, path: path)
            }

            var lockResult: Int32
            repeat {
                lockResult = flock(descriptor, LOCK_EX)
            } while lockResult != 0 && errno == EINTR
            guard lockResult == 0 else {
                let code = errno
                _ = close(descriptor)
                throw failure(code, path: path)
            }

            guard isFile(descriptor, at: path) else {
                _ = flock(descriptor, LOCK_UN)
                _ = close(descriptor)
                continue
            }
            defer {
                _ = flock(descriptor, LOCK_UN)
                _ = close(descriptor)
            }
            return try body(descriptor)
        }
        throw failure(EAGAIN, path: path)
    }

    /// Appends `data` as one uninterrupted run of bytes: the exclusive `flock`
    /// is what keeps two ZenCODE processes from interleaving the lines of the
    /// same device log.
    static func append(_ data: Data, to url: URL) throws {
        _ = try withExclusiveLock(on: url, create: true) { descriptor in
            // The mode passed to `open` only applies when the file is created;
            // harden a pre-existing log when the file system allows it.
            _ = fchmod(descriptor, mode_t(0o600))

            // A line truncated by an interrupted write or by the sync tool
            // leaves the file without a trailing newline. Start a fresh line
            // instead of gluing the new event to the fragment, which the
            // reader would skip together with the event.
            let payload = endsWithNewline(descriptor) ? data : Data("\n".utf8) + data

            try writeAll(payload, to: descriptor, path: url.path)
            guard fsync(descriptor) == 0 else {
                throw failure(errno, path: url.path)
            }
        }
    }

    /// Whether `descriptor` is still the file reachable at `path`: same device
    /// and inode. A path that no longer exists is not.
    private static func isFile(_ descriptor: Int32, at path: String) -> Bool {
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0,
              stat(path, &current) == 0 else {
            return false
        }
        return opened.st_dev == current.st_dev && opened.st_ino == current.st_ino
    }

    /// Whether the file ends with a newline. An empty file, and a descriptor
    /// that cannot be inspected, are treated as ending on a fresh line.
    private static func endsWithNewline(_ descriptor: Int32) -> Bool {
        let end = lseek(descriptor, 0, SEEK_END)
        guard end > 0, lseek(descriptor, end - 1, SEEK_SET) >= 0 else { return true }
        var byte: UInt8 = 0
        var readCount: Int
        repeat {
            readCount = read(descriptor, &byte, 1)
        } while readCount < 0 && errno == EINTR
        return readCount != 1 || byte == 0x0A
    }

    /// Creates (or replaces) `url` with a 0600 temporary file and synchronizes
    /// its contents before it is renamed into place.
    static func writeTemporaryFile(_ data: Data, to url: URL) throws {
        let descriptor = url.path.withCString { openExclusively($0) }
        guard descriptor >= 0 else {
            throw failure(errno, path: url.path)
        }
        defer { _ = close(descriptor) }

        try writeAll(data, to: descriptor, path: url.path)
        guard fsync(descriptor) == 0 else {
            throw failure(errno, path: url.path)
        }
    }

    /// Atomically replaces `destination` with `temporaryURL`.
    static func replaceItem(at destination: URL, with temporaryURL: URL) throws {
        guard rename(temporaryURL.path, destination.path) == 0 else {
            throw failure(errno, path: destination.path)
        }
    }

    /// Opens a log for reading and appending, creating it owner-only when
    /// `create` is set. The descriptor is close-on-exec, so a child process
    /// spawned meanwhile never inherits it together with its lock.
    private static func open(_ path: UnsafePointer<CChar>, create: Bool) -> Int32 {
        let flags = O_RDWR | O_APPEND | O_CLOEXEC | (create ? O_CREAT : 0)
        #if canImport(Darwin)
        return Darwin.open(path, flags, mode_t(0o600))
        #else
        return Glibc.open(path, flags, mode_t(0o600))
        #endif
    }

    private static func openExclusively(_ path: UnsafePointer<CChar>) -> Int32 {
        #if canImport(Darwin)
        return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        #else
        return Glibc.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
        #endif
    }

    /// Writes every byte of `data`, retrying the interrupted writes.
    private static func writeAll(_ data: Data, to descriptor: Int32, path: String) throws {
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written: Int
                #if canImport(Darwin)
                written = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )
                #else
                written = Glibc.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )
                #endif

                if written < 0 {
                    if errno == EINTR { continue }
                    throw failure(errno, path: path)
                }
                guard written > 0 else {
                    throw failure(EIO, path: path)
                }
                offset += written
            }
        }
    }

    private static func failure(_ code: Int32, path: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: path,
                NSLocalizedDescriptionKey: "Memory directory I/O failed: \(String(cString: strerror(code)))."
            ]
        )
    }
}
#endif
