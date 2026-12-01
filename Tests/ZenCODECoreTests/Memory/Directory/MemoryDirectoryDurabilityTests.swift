//
//  MemoryDirectoryDurabilityTests.swift
//  ZenCODECoreTests (memory directory)
//
//  Durability of the shared memory directory: the merge and the graph order
//  records by one clock, a deletion survives clock skew and an unavailable
//  directory, a lost append is contributed again, compaction and appends never
//  lose each other's lines, a deleted project folder stays deleted on every
//  device, and a disabled directory never runs git.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
// `struct stat` and its fields are attributed to CoreFoundation on Linux.
import CoreFoundation
#endif

@Suite struct MemoryDirectoryDurabilityTests {
    // MARK: - Fixtures

    private struct Environment {
        let root: URL
        let shared: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("MemoryDirectoryDurabilityTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.root = root
            self.shared = root.appendingPathComponent("shared", isDirectory: true)
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        }

        func graphURL(_ name: String) throws -> URL {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory.appendingPathComponent("memory.graph.json")
        }

        func config(_ deviceID: String) -> MemoryDirectoryConfig {
            MemoryDirectoryConfig(directory: shared.path, deviceId: deviceID)
        }

        func logURL(_ deviceID: String) -> URL {
            shared
                .appendingPathComponent("projects", isDirectory: true)
                .appendingPathComponent(MemoryDirectoryDurabilityTests.projectID, isDirectory: true)
                .appendingPathComponent("log-\(deviceID).jsonl", isDirectory: false)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static let projectID = "fedcba9876543210fedcba9876543210"

    private static func openStore(
        _ graphURL: URL,
        config: MemoryDirectoryConfig?
    ) async throws -> MemoryGraphStore {
        try await MemoryDirectorySync.withConfig(config) {
            try await MemoryGraphStore.open(
                graphURL: graphURL,
                projectID: projectID
            )
        }
    }

    private static func contents(of store: MemoryGraphStore) async throws -> [String] {
        try await store
            .entries(includeArchived: false, offset: 0, limit: 50, filter: .none)
            .map(\.content)
    }

    private static func event(_ id: String, ts: Date) -> MemoryEvent {
        MemoryEvent(op: .upsert, type: .node, id: id, ts: ts, dev: "device-a", data: Data(id.utf8))
    }

    /// One log line, encoded exactly as the store encodes it.
    private static func line(_ event: MemoryEvent) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = MemoryJSONDateCoding.encodingStrategy()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(event) + Data("\n".utf8)
    }

    /// Runs `body` on a thread of its own, outside the cooperative pool, so
    /// it can hold a lock that a task of the pool is blocked on.
    private static func onThread<T: Sendable>(
        _ body: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            Thread { continuation.resume(returning: body()) }.start()
        }
    }

    // MARK: - One clock

    @Test func anUpsertCarriesTheUpdateDateOfItsEntry() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let store = try await Self.openStore(
            try environment.graphURL("device-a"),
            config: environment.config("device-a")
        )
        let entry = try await store.writeDetailed(content: "timestamped", category: .fact, tags: []).entry

        let merged = try await JSONLMemoryStore(config: environment.config("device-a"))
            .loadMergedEvents(for: Self.projectID)
        #expect(merged[entry.id]?.ts == entry.updatedAt)
    }

    @Test func theNewestUpdateWinsOnEveryDeviceWhateverTheAppendOrder() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let graphB = try environment.graphURL("device-b")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        let id = try await storeA.writeDetailed(
            content: "original wording",
            category: .fact,
            tags: []
        ).entry.id
        let storeB = try await Self.openStore(graphB, config: environment.config("device-b"))

        // B's change is the newest; A's older change is appended after it.
        let base = Date()
        _ = try await storeB.update(
            id: id,
            content: "newest wording from B",
            tags: nil,
            updatedAt: base.addingTimeInterval(20),
            timeZone: .current
        )
        _ = try await storeA.update(
            id: id,
            content: "older wording from A",
            tags: nil,
            updatedAt: base.addingTimeInterval(10),
            timeZone: .current
        )

        let reopenedA = try await Self.openStore(graphA, config: environment.config("device-a"))
        let reopenedB = try await Self.openStore(graphB, config: environment.config("device-b"))
        for store in [reopenedA, reopenedB] {
            let content = try #require(try await store.entry(id: id)?.content)
            #expect(content.contains("newest wording from B"))
        }
    }

    @Test func aDeletionWinsOverAStateWrittenByAClockThatRunsAhead() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        // Device B's clock runs an hour ahead of this one.
        let future = Date().addingTimeInterval(3_600)
        let entry = EngineMemoryEntry(
            id: MemoryIdentifier.makeNew(),
            category: .fact,
            content: "written by a fast clock",
            createdAt: future,
            updatedAt: future
        )
        let payload = try #require(MemoryDirectorySync.encode(entry))
        try await JSONLMemoryStore(config: environment.config("device-b")).append(
            op: .upsert,
            type: .node,
            id: entry.id,
            data: payload,
            ts: future,
            for: Self.projectID
        )

        let graphA = try environment.graphURL("device-a")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: storeA) == ["written by a fast clock"])
        try await storeA.delete(id: entry.id)

        let reopened = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: reopened).isEmpty)
        let merged = try await JSONLMemoryStore(config: environment.config("device-a"))
            .loadMergedEvents(for: Self.projectID)
        #expect(merged[entry.id]?.op == .delete)
        #expect(merged[entry.id].map { $0.ts > future } == true)
    }

    // MARK: - Lost appends

    @Test func aDeletionTheDirectoryRefusedWaitsInTheOutboxAndIsNeverUndone() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let graphB = try environment.graphURL("device-b")
        let storeB = try await Self.openStore(graphB, config: environment.config("device-b"))
        let id = try await storeB.writeDetailed(
            content: "shared by device B",
            category: .fact,
            tags: []
        ).entry.id
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: storeA) == ["shared by device B"])

        // A's log can no longer be written: a folder now occupies its path.
        let logA = environment.logURL("device-a")
        try? FileManager.default.removeItem(at: logA)
        try FileManager.default.createDirectory(at: logA, withIntermediateDirectories: true)
        try await storeA.delete(id: id)
        let outbox = MemoryDirectorySync.outboxURL(forGraphURL: graphA)
        #expect(FileManager.default.fileExists(atPath: outbox.path))

        // Still refused: the pending tombstone keeps B's older record away.
        let offline = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: offline).isEmpty)

        // The log can be written again: opening delivers the outbox.
        try FileManager.default.removeItem(at: logA)
        let online = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: online).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: outbox.path))
        let merged = try await JSONLMemoryStore(config: environment.config("device-a"))
            .loadMergedEvents(for: Self.projectID)
        #expect(merged[id]?.op == .delete)

        let reopenedB = try await Self.openStore(graphB, config: environment.config("device-b"))
        #expect(try await Self.contents(of: reopenedB).isEmpty)
    }

    @Test func aLostUpdateIsContributedAgainOnTheNextOpen() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        let id = try await storeA.writeDetailed(
            content: "first wording",
            category: .fact,
            tags: []
        ).entry.id
        _ = try await storeA.update(
            id: id,
            content: "second wording",
            tags: nil,
            updatedAt: Date().addingTimeInterval(5),
            timeZone: .current
        )

        // The update's line is lost: only the original record is left.
        let logA = environment.logURL("device-a")
        let lines = try String(contentsOf: logA, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
        #expect(lines.count == 2)
        try (String(lines[0]) + "\n").write(to: logA, atomically: true, encoding: .utf8)

        // Opening again contributes the newer local state, and B receives it.
        _ = try await Self.openStore(graphA, config: environment.config("device-a"))
        let storeB = try await Self.openStore(
            try environment.graphURL("device-b"),
            config: environment.config("device-b")
        )
        let content = try #require(try await storeB.entry(id: id)?.content)
        #expect(content.contains("second wording"))
    }

    // MARK: - Compaction and appends

    #if canImport(Darwin) || canImport(Glibc)
    @Test func aCompactionWaitsForAnAppendInProgressAndKeepsItsLine() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let store = JSONLMemoryStore(config: environment.config("device-a"))
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.append([Self.event("first", ts: base)], for: Self.projectID)

        // Another process of this device holds the log lock while it appends.
        let descriptor = open(environment.logURL("device-a").path, O_RDWR | O_APPEND)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX) == 0)
        let compaction = Task {
            try await store.compactLocalLog(for: Self.projectID, lineThreshold: 1)
        }
        let line = try Self.line(Self.event("second", ts: base.addingTimeInterval(1)))
        let compactionWaited = await Self.onThread {
            let waiting = LockProbe.waitForAnotherDescriptor(sharingFileWith: descriptor)
            _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
            return waiting
        }

        #expect(compactionWaited)
        #expect(try await compaction.value)
        let records = try await store.loadActiveRecords(for: Self.projectID)
        #expect(Set(records.keys) == ["first", "second"])
    }

    @Test func anAppendWaitingOnALogThatIsReplacedWritesToTheNewLog() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let config = environment.config("device-a")
        let store = JSONLMemoryStore(config: config)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.append([Self.event("kept", ts: base)], for: Self.projectID)
        let logURL = environment.logURL("device-a")
        let logPath = logURL.path
        let original = try Data(contentsOf: logURL)

        // A compaction holds the lock of the current log.
        let descriptor = open(logPath, O_RDWR | O_APPEND)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX) == 0)
        let appender = Task {
            try await JSONLMemoryStore(config: config).append(
                [Self.event("appended", ts: base.addingTimeInterval(1))],
                for: Self.projectID
            )
        }
        let replacementPath = logURL
            .deletingLastPathComponent()
            .appendingPathComponent(".replacement-\(UUID().uuidString)")
            .path
        let appenderWaited = await Self.onThread {
            let waiting = LockProbe.waitForAnotherDescriptor(sharingFileWith: descriptor)
            // What a compaction does: publish a new log over the old one while
            // it still holds the old one's lock.
            _ = FileManager.default.createFile(atPath: replacementPath, contents: original)
            _ = rename(replacementPath, logPath)
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
            return waiting
        }

        #expect(appenderWaited)
        try await appender.value
        let records = try await store.loadActiveRecords(for: Self.projectID)
        #expect(Set(records.keys) == ["kept", "appended"])
    }
    #endif

    // MARK: - Project folder deletion

    @Test func aDeletedProjectFolderStaysDeletedOnEveryDevice() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let graphB = try environment.graphURL("device-b")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        _ = try await storeA.writeDetailed(content: "first project fact", category: .fact, tags: [])
        _ = try await storeA.writeDetailed(content: "second project fact", category: .fact, tags: [])
        let storeB = try await Self.openStore(graphB, config: environment.config("device-b"))
        _ = try await storeB.writeDetailed(content: "fact added by device B", category: .fact, tags: [])

        let item = ZenCODESetupRunner.MemoryGraphInventoryItem(
            directoryURL: graphA.deletingLastPathComponent(),
            graphURL: graphA,
            directoryName: "device-a",
            isGlobal: false,
            isCurrent: false,
            fileSize: nil,
            modifiedAt: nil
        )
        let recorded = try await MemoryDirectorySync.withConfig(environment.config("device-a")) {
            try await ZenCODESetupRunner.deleteMemoryFolder(item, fileManager: .default)
        }
        #expect(recorded == 3)
        #expect(!FileManager.default.fileExists(atPath: item.directoryURL.path))

        // Neither this project's next open nor the other device brings it back.
        let reopenedA = try await Self.openStore(
            try environment.graphURL("device-a"),
            config: environment.config("device-a")
        )
        #expect(try await Self.contents(of: reopenedA).isEmpty)
        let reopenedB = try await Self.openStore(graphB, config: environment.config("device-b"))
        #expect(try await Self.contents(of: reopenedB).isEmpty)
    }

    @Test func aProjectFolderIsKeptWhenItsDeletionCannotBeRecorded() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let graphB = try environment.graphURL("device-b")
        let storeB = try await Self.openStore(graphB, config: environment.config("device-b"))
        _ = try await storeB.writeDetailed(content: "shared by device B", category: .fact, tags: [])
        _ = try await Self.openStore(graphA, config: environment.config("device-a"))

        // A's log cannot be written, so no tombstone can be recorded.
        let logA = environment.logURL("device-a")
        try? FileManager.default.removeItem(at: logA)
        try FileManager.default.createDirectory(at: logA, withIntermediateDirectories: true)

        let item = ZenCODESetupRunner.MemoryGraphInventoryItem(
            directoryURL: graphA.deletingLastPathComponent(),
            graphURL: graphA,
            directoryName: "device-a",
            isGlobal: false,
            isCurrent: false,
            fileSize: nil,
            modifiedAt: nil
        )
        await #expect(throws: ZenCODESetupError.self) {
            try await MemoryDirectorySync.withConfig(environment.config("device-a")) {
                try await ZenCODESetupRunner.deleteMemoryFolder(item, fileManager: .default)
            }
        }
        #expect(FileManager.default.fileExists(atPath: graphA.path))
    }

    @Test func onlyASynchronizedGraphReportsItsSharedDirectory() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        _ = try await Self.openStore(graphA, config: environment.config("device-a"))
        let neverSynchronized = try environment.graphURL("plain")

        let shared = await MemoryDirectorySync.withConfig(environment.config("device-a")) {
            MemoryDirectorySync.sharedDirectory(forGraphAt: graphA)?.path
        }
        #expect(shared == environment.shared.path)
        let plain = await MemoryDirectorySync.withConfig(environment.config("device-a")) {
            MemoryDirectorySync.sharedDirectory(forGraphAt: neverSynchronized)
        }
        #expect(plain == nil)
        let disabled = try await MemoryDirectorySync.withConfig(nil) {
            try await MemoryDirectorySync.recordDeletion(ofGraphAt: graphA)
        }
        #expect(disabled == 0)
    }

    // MARK: - Project identity

    @Test func aDisabledDirectoryNeverDerivesTheProjectIdentity() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let counter = EvaluationCounter(projectID: Self.projectID)
        let graphURL = try environment.graphURL("lazy")
        _ = try await MemoryDirectorySync.withConfig(nil) {
            try await MemoryGraphStore.open(graphURL: graphURL, projectID: counter.next())
        }
        #expect(counter.count == 0)

        _ = try await MemoryDirectorySync.withConfig(environment.config("device-a")) {
            try await MemoryGraphStore.open(graphURL: graphURL, projectID: counter.next())
        }
        #expect(counter.count == 1)
    }

    @Test func theRootCommitIsAskedForOnlyWithoutANetworkRemote() throws {
        let environment = try Environment()
        defer { environment.remove() }

        var commands: [String] = []
        let fromRemote = MemoryProjectIdentifier.projectID(
            forWorkspaceRootURL: environment.root,
            fileManager: .default
        ) { arguments in
            commands.append(arguments.joined(separator: " "))
            return arguments.contains("remote") ? "git@github.com:Owner/Repo.git\n" : "unused\n"
        }
        #expect(commands.count == 1)
        #expect(commands.first?.hasSuffix("remote get-url origin") == true)
        #expect(
            fromRemote == MemoryProjectIdentifier.identity(
                gitRemote: "https://github.com/owner/repo",
                rootCommit: nil,
                folderName: nil
            )
        )

        // A local remote is not a network remote: the root commit decides.
        commands = []
        let fromCommit = MemoryProjectIdentifier.projectID(
            forWorkspaceRootURL: environment.root,
            fileManager: .default
        ) { arguments in
            commands.append(arguments.joined(separator: " "))
            return arguments.contains("remote") ? "/srv/git/repo.git\n" : "abc123\n"
        }
        #expect(commands.count == 2)
        #expect(
            fromCommit == MemoryProjectIdentifier.identity(
                gitRemote: nil,
                rootCommit: "abc123",
                folderName: nil
            )
        )

        // A root that is not a directory never runs git.
        commands = []
        _ = MemoryProjectIdentifier.projectID(
            forWorkspaceRootURL: environment.root.appendingPathComponent("missing-\(UUID().uuidString)"),
            fileManager: .default
        ) { arguments in
            commands.append(arguments.joined(separator: " "))
            return nil
        }
        #expect(commands.isEmpty)
    }
}

// MARK: - Helpers

/// Counts how many times the project identity was asked for.
private final class EvaluationCounter: Sendable {
    private let projectID: String
    private let evaluations = Mutex(0)

    init(projectID: String) {
        self.projectID = projectID
    }

    func next() -> String {
        evaluations.withLock { $0 += 1 }
        return projectID
    }

    var count: Int {
        evaluations.withLock { $0 }
    }
}

#if canImport(Darwin) || canImport(Glibc)
/// Observes that the code under test opened a file the test holds locked.
private enum LockProbe {
    /// Polls, for up to 30 seconds, until a descriptor of this process other
    /// than `descriptor` refers to the same file: the code under test opened
    /// it and is now waiting for its lock.
    static func waitForAnotherDescriptor(sharingFileWith descriptor: Int32) -> Bool {
        var reference = stat()
        guard fstat(descriptor, &reference) == 0 else { return false }
        let limit = min(getdtablesize(), 16_384)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            for candidate in 0..<limit where candidate != descriptor {
                var status = stat()
                if fstat(candidate, &status) == 0,
                   status.st_dev == reference.st_dev,
                   status.st_ino == reference.st_ino {
                    return true
                }
            }
            usleep(5_000)
        }
        return false
    }
}
#endif
