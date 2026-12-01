//
//  MemoryDirectorySyncTests.swift
//  ZenCODECoreTests (memory directory)
//
//  Integration of the shared memory directory with the real graph: a record
//  written on one device reaches the graph of another, a deletion propagates,
//  and nothing runs when the feature is not configured.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite struct MemoryDirectorySyncTests {
    // MARK: - Fixtures

    private struct Environment {
        let root: URL
        let support: URL
        let shared: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.root = root
            self.support = root.appendingPathComponent("support", isDirectory: true)
            self.shared = root.appendingPathComponent("shared", isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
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

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static let projectID = "0123456789abcdef0123456789abcdef"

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

    // MARK: - Cross-device merge

    @Test func recordsAndDeletionsPropagateBetweenDevices() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let graphB = try environment.graphURL("device-b")

        let written = try await Self.openStore(
            graphA,
            config: environment.config("device-a")
        )
        let result = try await written.writeDetailed(
            content: "Swift 6 strict concurrency is enforced",
            category: .fact,
            tags: ["swift"]
        )
        #expect(result.created)
        let entryID = result.entry.id

        // The local log exists and carries the record for the other devices.
        let logURL = environment.shared
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(Self.projectID, isDirectory: true)
            .appendingPathComponent("log-device-a.jsonl", isDirectory: false)
        #expect(FileManager.default.fileExists(atPath: logURL.path))

        // A second device opens its own graph with the same shared directory.
        let reader = try await Self.openStore(
            graphB,
            config: environment.config("device-b")
        )
        let imported = try await Self.contents(of: reader)
        #expect(imported.contains("Swift 6 strict concurrency is enforced"))

        // The imported entry is BM25-only: vectors never travel.
        let importedEntry = try await reader.entry(id: entryID)
        #expect(importedEntry?.embedding == nil)

        // An imported record is not copied into this device's own log: it is
        // already described by the log it came from.
        let logB = environment.shared
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(Self.projectID, isDirectory: true)
            .appendingPathComponent("log-device-b.jsonl", isDirectory: false)
        if let logBContents = try? String(contentsOf: logB, encoding: .utf8) {
            #expect(!logBContents.contains(entryID))
        }

        // A newer deletion on the second device removes the record from the
        // first device's graph on its next open.
        try await reader.delete(id: entryID)

        let reopened = try await Self.openStore(
            graphA,
            config: environment.config("device-a")
        )
        #expect(try await Self.contents(of: reopened).isEmpty)
    }

    // MARK: - Ordering

    @Test func anOlderRemoteRecordNeverOverwritesTheLocalOne() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        let result = try await storeA.writeDetailed(
            content: "local newer content",
            category: .fact,
            tags: []
        )
        let localEntry = result.entry

        // A remote device appends its record after a local change, but the
        // record itself is older: the append time must not win.
        let olderEntry = EngineMemoryEntry(
            id: localEntry.id,
            category: .fact,
            content: "remote older content",
            tags: [],
            source: nil,
            trust: .medium,
            scope: .project,
            createdAt: localEntry.createdAt.addingTimeInterval(-7_200),
            updatedAt: localEntry.updatedAt.addingTimeInterval(-3_600)
        )
        let payload = try #require(MemoryDirectorySync.encode(olderEntry))
        let remoteLog = JSONLMemoryStore(config: environment.config("device-b"))
        try await remoteLog.append(
            op: .upsert,
            type: .node,
            id: localEntry.id,
            data: payload,
            ts: Date(),
            for: Self.projectID
        )

        let reopened = try await Self.openStore(graphA, config: environment.config("device-a"))
        let entries = try await reopened.entries(
            includeArchived: true,
            offset: 0,
            limit: 50,
            filter: .none
        )
        #expect(entries.map(\.content) == ["local newer content"])
    }

    @Test func reopeningTheSameDeviceDoesNotRewriteTheLog() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        _ = try await storeA.writeDetailed(content: "recorded once", category: .fact, tags: [])

        let log = JSONLMemoryStore(config: environment.config("device-a"))
        #expect(await log.localLogLineCount(for: Self.projectID) == 1)

        let reopened = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: reopened) == ["recorded once"])
        #expect(await log.localLogLineCount(for: Self.projectID) == 1)
    }

    @Test func aLostAppendIsContributedAgainOnTheNextOpen() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphA = try environment.graphURL("device-a")
        let graphB = try environment.graphURL("device-b")
        let storeA = try await Self.openStore(graphA, config: environment.config("device-a"))
        _ = try await storeA.writeDetailed(
            content: "the append never landed",
            category: .fact,
            tags: []
        )

        // The log is lost — a crash between the graph save and the append, or a
        // folder that was not writable at that moment.
        let logA = environment.shared
            .appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent(Self.projectID, isDirectory: true)
            .appendingPathComponent("log-device-a.jsonl", isDirectory: false)
        try FileManager.default.removeItem(at: logA)

        // Opening again contributes the entry, and the other device imports it.
        let recovered = try await Self.openStore(graphA, config: environment.config("device-a"))
        #expect(try await Self.contents(of: recovered) == ["the append never landed"])
        #expect(FileManager.default.fileExists(atPath: logA.path))

        let reader = try await Self.openStore(graphB, config: environment.config("device-b"))
        #expect(try await Self.contents(of: reader) == ["the append never landed"])
    }

    // MARK: - Session close

    @Test func closingASessionCompactsTheLocalLog() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        // A log that already grew past the threshold: five records, each
        // rewritten many times.
        let log = JSONLMemoryStore(config: environment.config("device-a"))
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let payloads = try (0..<5).map { index in
            try #require(
                MemoryDirectorySync.encode(
                    EngineMemoryEntry(
                        id: "entry-\(index)",
                        category: .fact,
                        content: "repeated record \(index)",
                        tags: [],
                        createdAt: base,
                        updatedAt: base
                    )
                )
            )
        }
        var events: [MemoryEvent] = []
        for index in 0..<1_020 {
            events.append(
                MemoryEvent(
                    op: .upsert,
                    type: .node,
                    id: "entry-\(index % 5)",
                    ts: base.addingTimeInterval(Double(index)),
                    dev: "device-a",
                    data: payloads[index % 5]
                )
            )
        }
        try await log.append(events, for: Self.projectID)
        #expect(await log.localLogLineCount(for: Self.projectID) == 1_020)

        let graphURL = try environment.graphURL("device-a")
        let store = try await Self.openStore(graphURL, config: environment.config("device-a"))
        await store.flushDirectoryLog()

        #expect(await log.localLogLineCount(for: Self.projectID) == 5)
        #expect(try await log.loadActiveRecords(for: Self.projectID).count == 5)
    }

    // MARK: - Opt-in

    @Test func openingWithoutConfigurationStaysReadOnly() async throws {
        let environment = try Environment()
        defer { environment.remove() }

        let graphURL = try environment.graphURL("plain")
        let store = try await Self.openStore(graphURL, config: nil)
        #expect(try await Self.contents(of: store).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: graphURL.path))

        let sharedContents = (try? FileManager.default.contentsOfDirectory(
            atPath: environment.shared.path
        )) ?? []
        #expect(sharedContents.isEmpty)
    }

    // MARK: - Settings resolution

    @Test func configurationComesFromSettingsWithAStableDeviceID() throws {
        let environment = try Environment()
        defer { environment.remove() }

        let manifest = AgentSettingsManifest(
            models: [],
            memory: AgentMemoryDirectorySettingsManifest(directory: environment.shared.path)
        )
        let first = MemoryDirectorySync.resolvedConfig(
            isRunningUnderTestHarness: false,
            manifest: { manifest },
            supportDirectory: environment.support
        )
        #expect(first?.directory == environment.shared.path)
        let deviceID = try #require(first?.deviceId)
        #expect(MemoryDirectoryConfig.sanitizedDeviceId(deviceID) == deviceID)

        // A manifest without a device id resolves to the same persisted one.
        let second = MemoryDirectorySync.resolvedConfig(
            isRunningUnderTestHarness: false,
            manifest: { manifest },
            supportDirectory: environment.support
        )
        #expect(second?.deviceId == deviceID)

        // A configured device id wins and is sanitized for the file name.
        let configured = MemoryDirectorySync.resolvedConfig(
            isRunningUnderTestHarness: false,
            manifest: {
                AgentSettingsManifest(
                    models: [],
                    memory: AgentMemoryDirectorySettingsManifest(
                        directory: environment.shared.path,
                        deviceId: "Mac.Book 1"
                    )
                )
            },
            supportDirectory: environment.support
        )
        #expect(configured?.deviceId == "MacBook1")
    }

    @Test func resolutionWithoutConfigurationIsDisabled() throws {
        let environment = try Environment()
        defer { environment.remove() }

        let config = MemoryDirectorySync.resolvedConfig(
            isRunningUnderTestHarness: false,
            manifest: { AgentSettingsManifest(models: []) },
            supportDirectory: environment.support
        )
        #expect(config == nil)

        let harness = MemoryDirectorySync.resolvedConfig(
            isRunningUnderTestHarness: true,
            manifest: {
                AgentSettingsManifest(
                    models: [],
                    memory: AgentMemoryDirectorySettingsManifest(directory: environment.shared.path)
                )
            },
            supportDirectory: environment.support
        )
        #expect(harness == nil)
    }
}
