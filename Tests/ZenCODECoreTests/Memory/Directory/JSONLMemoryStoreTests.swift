//
//  JSONLMemoryStoreTests.swift
//  ZenCODECoreTests (memory directory)
//
//  Unit tests of the shared memory directory: the append-only JSONL store with
//  its last-write-wins merge and compaction, the project and device identity,
//  and the `memory` section of the settings manifest.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite struct JSONLMemoryStoreTests {
    // MARK: - Fixtures

    /// A throwaway directory tree: no test ever reads or writes the real
    /// `~/.zencode` memory or support directory.
    private struct Sandbox {
        let root: URL
        let shared: URL

        init() throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "JSONLMemoryStoreTests-\(UUID().uuidString)",
                    isDirectory: true
                )
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.root = root
            self.shared = root.appendingPathComponent("shared", isDirectory: true)
            try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        }

        func config(_ deviceID: String) -> MemoryDirectoryConfig {
            MemoryDirectoryConfig(directory: shared.path, deviceId: deviceID)
        }

        func projectDirectory(_ projectID: String) -> URL {
            shared
                .appendingPathComponent("projects", isDirectory: true)
                .appendingPathComponent(projectID, isDirectory: true)
        }

        func logURL(_ projectID: String, device deviceID: String) -> URL {
            projectDirectory(projectID).appendingPathComponent("log-\(deviceID).jsonl")
        }

        func files(inProject projectID: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(
                atPath: projectDirectory(projectID).path
            )) ?? []).sorted()
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private enum FixtureError: Error {
        case notAJSONObject
    }

    /// A project directory name as ``MemoryProjectIdentifier`` produces it.
    private static let projectID = "0123456789abcdef0123456789abcdef"

    /// Whole-second timestamps: they round-trip exactly through the nanosecond
    /// ISO-8601 coding of the store, so equality assertions stay meaningful.
    private static let base = Date(timeIntervalSince1970: 1_700_000_000)

    private static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FixtureError.notAJSONObject
        }
        return object
    }

    /// The encoded manifest without its `memory` key, so the transition can be
    /// checked against every other field at once.
    private static func jsonWithoutMemory(_ manifest: AgentSettingsManifest) throws -> Data {
        var object = try jsonObject(try JSONEncoder().encode(manifest))
        object.removeValue(forKey: "memory")
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// A manifest carrying a non-default value in every field this test can
    /// build without inventing credentials: what the setup transition must
    /// preserve untouched.
    private static func populatedManifest() -> AgentSettingsManifest {
        // A remote model survives normalization only with a resolvable
        // provider, which the manifest then derives from the model itself.
        let provider = AgentRemoteProvider(
            id: "openrouter",
            name: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1",
            chatEndpoint: .chatCompletions,
            providerProfileID: .openRouter
        )
        return AgentSettingsManifest(
            models: [
                AgentSettingsModelManifest(
                    kind: .remoteAPI,
                    title: "GPT-4o mini",
                    modelID: "openai/gpt-4o-mini",
                    provider: provider
                )
            ],
            selectedModelID: "openai/gpt-4o-mini",
            remoteAPIKeysByProviderID: ["openrouter": "sk-or-test-key"],
            localExecAllowedCommands: ["swift test", "git status"],
            responseLanguage: "it",
            memoryEmbedding: AgentMemoryEmbeddingSettingsManifest(
                endpoint: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsEndpoint,
                model: AgentMemoryEmbeddingSettingsManifest.openRouterEmbeddingsModel,
                providerID: "openrouter"
            ),
            memory: AgentMemoryDirectorySettingsManifest(
                directory: "/tmp/old-shared-memory",
                deviceId: "mac-a"
            )
        )
    }

    // MARK: - Append and read

    @Test func nodesAndEdgesAreAppendedWithTheirPayloadAndTheLastUpdateWins() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let store = JSONLMemoryStore(config: sandbox.config("mac-a"))
        let nodePayload = Data(#"{"content":"shared node","category":"fact"}"#.utf8)
        let edgePayload = Data(#"{"from":"n1","to":"n2","relation":"supports"}"#.utf8)

        try await store.append(
            op: .upsert,
            type: .node,
            id: "n1",
            data: nodePayload,
            ts: Self.base,
            for: Self.projectID
        )
        try await store.append(
            op: .upsert,
            type: .edge,
            id: "e1",
            data: edgePayload,
            ts: Self.base.addingTimeInterval(1),
            for: Self.projectID
        )

        let first = try await store.loadActiveRecords(for: Self.projectID)
        #expect(first.count == 2)
        #expect(first["n1"]?.op == .upsert)
        #expect(first["n1"]?.type == .node)
        #expect(first["n1"]?.id == "n1")
        #expect(first["n1"]?.dev == "mac-a")
        #expect(first["n1"]?.ts == Self.base)
        #expect(first["n1"]?.data == nodePayload)
        #expect(first["e1"]?.type == .edge)
        #expect(first["e1"]?.data == edgePayload)
        #expect(first["e1"]?.ts == Self.base.addingTimeInterval(1))

        // The log of this device holds one line per append and lives in the
        // project directory of the shared folder.
        #expect(sandbox.files(inProject: Self.projectID) == ["log-mac-a.jsonl"])
        #expect(await store.localLogExists(for: Self.projectID))
        #expect(await store.localLogLineCount(for: Self.projectID) == 2)

        // A second update of the node is appended, never rewritten: the whole
        // state read back returns the newest payload for that id.
        let updatedPayload = Data(#"{"content":"shared node, revised","category":"fact"}"#.utf8)
        try await store.append(
            op: .upsert,
            type: .node,
            id: "n1",
            data: updatedPayload,
            ts: Self.base.addingTimeInterval(10),
            for: Self.projectID
        )

        let reread = try await store.loadActiveRecords(for: Self.projectID)
        #expect(reread.count == 2)
        #expect(reread["n1"]?.data == updatedPayload)
        #expect(reread["n1"]?.ts == Self.base.addingTimeInterval(10))
        #expect(reread["e1"]?.data == edgePayload)
        #expect(await store.localLogLineCount(for: Self.projectID) == 3)

        // A further read is stable: the store always replays the same state.
        #expect(try await store.loadActiveRecords(for: Self.projectID) == reread)
        #expect(try await store.loadMergedEvents(for: Self.projectID) == reread)
    }

    // MARK: - Last write wins across devices

    @Test func theNewestEventWinsAndTheGreaterDeviceIDBreaksTies() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let mac = JSONLMemoryStore(config: sandbox.config("mac-a"))
        let linux = JSONLMemoryStore(config: sandbox.config("linux-b"))
        let olderPayload = Data(#"{"content":"written first on the mac"}"#.utf8)
        let newerPayload = Data(#"{"content":"written later on the linux"}"#.utf8)

        // The same id, two devices, two device logs and two timestamps.
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "shared",
            data: olderPayload,
            ts: Self.base,
            for: Self.projectID
        )
        try await linux.append(
            op: .upsert,
            type: .node,
            id: "shared",
            data: newerPayload,
            ts: Self.base.addingTimeInterval(60),
            for: Self.projectID
        )

        #expect(sandbox.files(inProject: Self.projectID) == ["log-linux-b.jsonl", "log-mac-a.jsonl"])
        for store in [mac, linux] {
            let merged = try await store.loadActiveRecords(for: Self.projectID)
            #expect(merged.count == 1)
            #expect(merged["shared"]?.data == newerPayload)
            #expect(merged["shared"]?.dev == "linux-b")
        }

        // The same nanosecond on both devices: the greater device id wins, on
        // every reader, whatever the append order.
        let tieTimestamp = Self.base.addingTimeInterval(120)
        try await linux.append(
            op: .upsert,
            type: .node,
            id: "tie",
            data: Data(#"{"content":"tie from linux"}"#.utf8),
            ts: tieTimestamp,
            for: Self.projectID
        )
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "tie",
            data: Data(#"{"content":"tie from mac"}"#.utf8),
            ts: tieTimestamp,
            for: Self.projectID
        )

        let fromMac = try await mac.loadMergedEvents(for: Self.projectID)
        let fromLinux = try await linux.loadMergedEvents(for: Self.projectID)
        #expect(fromMac["tie"]?.dev == "mac-a")
        #expect(fromLinux["tie"]?.dev == "mac-a")
        #expect(fromMac["tie"]?.data == Data(#"{"content":"tie from mac"}"#.utf8))
        #expect(fromLinux["tie"]?.data == Data(#"{"content":"tie from mac"}"#.utf8))

        // The tie-break stays decided after a fresh store instance reads the
        // same directory again.
        let reopened = JSONLMemoryStore(config: sandbox.config("linux-b"))
        let reopenedActive = try await reopened.loadActiveRecords(for: Self.projectID)
        #expect(reopenedActive["tie"]?.dev == "mac-a")
    }

    // MARK: - Deletion

    @Test func aNewerDeleteWinsOverAnOlderUpsertAndAStaleDeleteDoesNot() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let mac = JSONLMemoryStore(config: sandbox.config("mac-a"))
        let linux = JSONLMemoryStore(config: sandbox.config("linux-b"))
        let payload = Data(#"{"content":"a record that will be deleted"}"#.utf8)

        // Device A upserts first, device B deletes later: the tombstone wins.
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "gone",
            data: payload,
            ts: Self.base,
            for: Self.projectID
        )
        try await linux.append(
            op: .delete,
            type: .node,
            id: "gone",
            ts: Self.base.addingTimeInterval(30),
            for: Self.projectID
        )

        let merged = try await mac.loadMergedEvents(for: Self.projectID)
        #expect(merged["gone"]?.op == .delete)
        #expect(merged["gone"]?.dev == "linux-b")
        #expect(merged["gone"]?.data == nil)
        // The tombstone stays in the merged view so it keeps propagating.
        #expect(merged.count == 1)
        // Active records exclude the deleted id on both devices.
        #expect(try await mac.loadActiveRecords(for: Self.projectID).isEmpty)
        #expect(try await linux.loadActiveRecords(for: Self.projectID).isEmpty)

        // Device B deletes first, device A upserts later: the newer upsert
        // survives and the older delete removes nothing.
        let survivorPayload = Data(#"{"content":"a record that survives"}"#.utf8)
        try await linux.append(
            op: .delete,
            type: .node,
            id: "kept",
            ts: Self.base.addingTimeInterval(60),
            for: Self.projectID
        )
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "kept",
            data: survivorPayload,
            ts: Self.base.addingTimeInterval(90),
            for: Self.projectID
        )

        let active = try await linux.loadActiveRecords(for: Self.projectID)
        #expect(Set(active.keys) == Set(["kept"]))
        #expect(active["kept"]?.op == .upsert)
        #expect(active["kept"]?.dev == "mac-a")
        #expect(active["kept"]?.data == survivorPayload)

        let mergedAfterUpsert = try await mac.loadMergedEvents(for: Self.projectID)
        #expect(mergedAfterUpsert["kept"]?.op == .upsert)
        #expect(mergedAfterUpsert["gone"]?.op == .delete)
        #expect(mergedAfterUpsert.count == 2)
    }

    // MARK: - Resilience

    @Test func aTruncatedTrailingLineIsSkippedAndEarlierLinesStillLoad() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let store = JSONLMemoryStore(config: sandbox.config("mac-a"))
        let firstPayload = Data(#"{"content":"first"}"#.utf8)
        let secondPayload = Data(#"{"content":"second"}"#.utf8)

        try await store.append(
            op: .upsert,
            type: .node,
            id: "n1",
            data: firstPayload,
            ts: Self.base,
            for: Self.projectID
        )
        try await store.append(
            op: .upsert,
            type: .node,
            id: "n2",
            data: secondPayload,
            ts: Self.base.addingTimeInterval(1),
            for: Self.projectID
        )

        // A corrupted line and a line truncated mid-write, both at the end and
        // without the trailing newline the store always writes.
        let logURL = sandbox.logURL(Self.projectID, device: "mac-a")
        var contents = try Data(contentsOf: logURL)
        contents.append(Data("not-a-memory-event\n".utf8))
        contents.append(Data(#"{"op":"upsert","type":"node","id":"truncated""#.utf8))
        try contents.write(to: logURL)

        // Reading never throws and never loses the valid lines before the
        // damage; the corrupt lines are counted but not decoded.
        let records = try await store.loadActiveRecords(for: Self.projectID)
        #expect(records.count == 2)
        #expect(records["n1"]?.data == firstPayload)
        #expect(records["n2"]?.data == secondPayload)
        #expect(try await store.loadMergedEvents(for: Self.projectID).count == 2)
        #expect(await store.localLogLineCount(for: Self.projectID) == 4)

        // Appending after the damage: the store starts a fresh line instead of
        // gluing the new event to the truncated fragment, so the event survives
        // the next read even though the damaged line before it is skipped.
        let recoveryPayload = Data(#"{"content":"after the damage"}"#.utf8)
        try await store.append(
            op: .upsert,
            type: .node,
            id: "n3",
            data: recoveryPayload,
            ts: Self.base.addingTimeInterval(2),
            for: Self.projectID
        )
        let afterRecovery = try await store.loadActiveRecords(for: Self.projectID)
        #expect(Set(afterRecovery.keys) == Set(["n1", "n2", "n3"]))
        #expect(afterRecovery["n3"]?.data == recoveryPayload)
        // The damaged trailing fragment becomes its own (still invalid) line.
        #expect(await store.localLogLineCount(for: Self.projectID) == 5)

        let healedPayload = Data(#"{"content":"the log heals on the next append"}"#.utf8)
        try await store.append(
            op: .upsert,
            type: .node,
            id: "n4",
            data: healedPayload,
            ts: Self.base.addingTimeInterval(3),
            for: Self.projectID
        )
        let recovered = try await store.loadActiveRecords(for: Self.projectID)
        #expect(Set(recovered.keys) == Set(["n1", "n2", "n3", "n4"]))
        #expect(recovered["n4"]?.data == healedPayload)
        #expect(await store.localLogLineCount(for: Self.projectID) == 6)
    }

    // MARK: - Compaction

    @Test func compactionKeepsTheLastEventPerIDAndLeavesOtherDevicesAlone() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let mac = JSONLMemoryStore(config: sandbox.config("mac-a"))
        let linux = JSONLMemoryStore(config: sandbox.config("linux-b"))
        let threshold = 4

        // Below the threshold nothing is rewritten.
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "n1",
            data: Data(#"{"content":"n1 v1"}"#.utf8),
            ts: Self.base,
            for: Self.projectID
        )
        #expect(try await mac.compactLocalLog(for: Self.projectID, lineThreshold: threshold) == false)
        #expect(await mac.localLogLineCount(for: Self.projectID) == 1)

        // Six lines: three versions of n1, one n2, and an upsert plus a delete
        // of n3.
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "n1",
            data: Data(#"{"content":"n1 v2"}"#.utf8),
            ts: Self.base.addingTimeInterval(1),
            for: Self.projectID
        )
        try await mac.append(
            op: .upsert,
            type: .edge,
            id: "edge-1",
            data: Data(#"{"from":"n1","to":"n2"}"#.utf8),
            ts: Self.base.addingTimeInterval(2),
            for: Self.projectID
        )
        let newestPayload = Data(#"{"content":"n1 v3"}"#.utf8)
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "n1",
            data: newestPayload,
            ts: Self.base.addingTimeInterval(3),
            for: Self.projectID
        )
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "n3",
            data: Data(#"{"content":"temporary"}"#.utf8),
            ts: Self.base.addingTimeInterval(4),
            for: Self.projectID
        )
        try await mac.append(
            op: .delete,
            type: .node,
            id: "n3",
            ts: Self.base.addingTimeInterval(5),
            for: Self.projectID
        )
        #expect(await mac.localLogLineCount(for: Self.projectID) == 6)

        // The other device log is a separate file and is not touched.
        try await linux.append(
            op: .upsert,
            type: .node,
            id: "n4",
            data: Data(#"{"content":"written on the linux"}"#.utf8),
            ts: Self.base.addingTimeInterval(6),
            for: Self.projectID
        )
        let linuxLogURL = sandbox.logURL(Self.projectID, device: "linux-b")
        let linuxLogBefore = try Data(contentsOf: linuxLogURL)

        #expect(try await mac.compactLocalLog(for: Self.projectID, lineThreshold: threshold))

        // One line per id, deletes included, and no temporary file is left.
        #expect(await mac.localLogLineCount(for: Self.projectID) == 3)
        #expect(try Data(contentsOf: linuxLogURL) == linuxLogBefore)
        #expect(sandbox.files(inProject: Self.projectID) == ["log-linux-b.jsonl", "log-mac-a.jsonl"])

        let merged = try await mac.loadMergedEvents(for: Self.projectID)
        #expect(merged.count == 4)
        #expect(merged["n1"]?.data == newestPayload)
        #expect(merged["n1"]?.ts == Self.base.addingTimeInterval(3))
        #expect(merged["edge-1"]?.type == .edge)
        #expect(merged["n3"]?.op == .delete)
        #expect(merged["n4"]?.data == Data(#"{"content":"written on the linux"}"#.utf8))
        let activeAfterCompaction = try await mac.loadActiveRecords(for: Self.projectID)
        #expect(Set(activeAfterCompaction.keys) == Set(["n1", "edge-1", "n4"]))

        // The compacted log stays a valid log: appending and reading continue.
        try await mac.append(
            op: .upsert,
            type: .node,
            id: "n5",
            data: Data(#"{"content":"after compaction"}"#.utf8),
            ts: Self.base.addingTimeInterval(7),
            for: Self.projectID
        )
        #expect(await mac.localLogLineCount(for: Self.projectID) == 4)
        let compressed = try await mac.loadActiveRecords(for: Self.projectID)
        #expect(Set(compressed.keys) == Set(["n1", "edge-1", "n4", "n5"]))
        #expect(compressed["n1"]?.data == newestPayload)

        // Another device reads the compacted log without losing the tombstone.
        let mergedFromLinux = try await linux.loadMergedEvents(for: Self.projectID)
        #expect(mergedFromLinux["n3"]?.op == .delete)
        #expect(mergedFromLinux["n1"]?.data == newestPayload)
    }

    // MARK: - Project identity

    @Test func everySpellingOfTheSameRemoteNormalizesToTheSameValue() {
        let expected = "github.com/owner/repo"

        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("https://user:token@GitHub.com/Owner/Repo.git/")
                == expected
        )
        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("https://github.com/Owner/Repo.git")
                == expected
        )
        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("https://github.com/Owner/Repo/")
                == expected
        )
        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("ssh://git@github.com:22/Owner/Repo.git")
                == expected
        )
        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("git@github.com:Owner/Repo.git")
                == expected
        )
        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("  git@github.com:Owner/Repo  ")
                == expected
        )

        // A different repository keeps its own identity.
        #expect(
            MemoryProjectIdentifier.canonicalRemoteURL("git@github.com:Owner/Other.git")
                == "github.com/owner/other"
        )

        // Anything that is not a network remote has no canonical form.
        #expect(MemoryProjectIdentifier.canonicalRemoteURL("/Users/gerardo/Projects/ZenCODE") == nil)
        #expect(MemoryProjectIdentifier.canonicalRemoteURL("../relative/repo") == nil)
        #expect(MemoryProjectIdentifier.canonicalRemoteURL("file:///tmp/repo.git") == nil)
        #expect(MemoryProjectIdentifier.canonicalRemoteURL("https://github.com") == nil)
        #expect(MemoryProjectIdentifier.canonicalRemoteURL("") == nil)
    }

    @Test func theProjectIdentityPrefersRemoteThenRootCommitThenFolderName() {
        let identity = MemoryProjectIdentifier.identity(gitRemote:rootCommit:folderName:)

        // The remote wins and is normalized, so https and ssh agree.
        let fromRemote = identity("git@github.com:Owner/Repo.git", "abc123", "workspace")
        #expect(fromRemote == identity("https://github.com/Owner/Repo.git", nil, "another folder"))
        #expect(fromRemote.count == 32)
        #expect(fromRemote.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(fromRemote != identity(nil, "abc123", "workspace"))
        #expect(fromRemote != identity(nil, nil, "workspace"))

        // Without a usable remote the root commit decides: the folder name and
        // the surrounding whitespace are irrelevant.
        let fromCommit = identity(nil, "  abc123\n", "workspace")
        #expect(fromCommit.count == 32)
        #expect(fromCommit.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(fromCommit == identity(nil, "abc123", "a different folder"))
        #expect(fromCommit != identity(nil, nil, "workspace"))
        #expect(fromCommit != fromRemote)

        // A local path or an unusable remote falls through to the folder name.
        let fromFolder = identity(nil, nil, "workspace")
        #expect(fromFolder.count == 32)
        #expect(fromFolder == identity(nil, "   ", "workspace"))
        #expect(fromFolder == identity("/Users/gerardo/workspace", nil, "workspace"))
        #expect(fromFolder != identity(nil, nil, "other-workspace"))

        // An empty folder name still yields a stable identifier.
        #expect(identity(nil, nil, nil).count == 32)
        #expect(identity(nil, nil, nil) == identity(nil, nil, "  "))
    }

    @Test func theProjectIDOfARealFolderIsDeterministic() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let firstRoot = sandbox.root.appendingPathComponent("first-parent", isDirectory: true)
        let secondRoot = sandbox.root.appendingPathComponent("second-parent", isDirectory: true)
        let folderName = "workspace-\(UUID().uuidString)"
        let first = firstRoot.appendingPathComponent(folderName, isDirectory: true)
        let second = secondRoot.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        let projectID = MemoryProjectIdentifier.projectID(forWorkspaceRootURL: first)
        #expect(projectID == MemoryProjectIdentifier.projectID(forWorkspaceRootURL: first))
        #expect(projectID.count == 32)
        #expect(projectID.allSatisfy { "0123456789abcdef".contains($0) })
        // The absolute path of the checkout never leaks into the identifier:
        // two clones with the same folder name share it.
        #expect(projectID == MemoryProjectIdentifier.projectID(forWorkspaceRootURL: second))

        // A missing folder is still identified by its name, not by a failure.
        let missing = sandbox.root.appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true)
        let missingID = MemoryProjectIdentifier.projectID(forWorkspaceRootURL: missing)
        #expect(missingID.count == 32)
        #expect(
            missingID == MemoryProjectIdentifier.identity(
                gitRemote: nil,
                rootCommit: nil,
                folderName: missing.lastPathComponent
            )
        )
    }

    // MARK: - Directory and device configuration

    @Test func theSharedDirectoryIsTrimmedAndExpandedAndTheDeviceIDIsSanitized() {
        let home = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Syncthing")
        #expect(
            MemoryDirectoryConfig.normalizedDirectory("  ~/Syncthing  ")
                == home
        )
        #expect(
            MemoryDirectoryConfig.normalizedDirectory("/tmp/zencode-memory")
                == "/tmp/zencode-memory"
        )
        #expect(
            MemoryDirectoryConfig.normalizedDirectory("  /tmp/zencode-memory\n")
                == "/tmp/zencode-memory"
        )
        #expect(MemoryDirectoryConfig.normalizedDirectory("") == nil)
        #expect(MemoryDirectoryConfig.normalizedDirectory("   \n\t ") == nil)

        // Device ids are reduced to the characters a log file name accepts.
        #expect(MemoryDirectoryConfig.sanitizedDeviceId("Mac.Book 1") == "MacBook1")
        #expect(MemoryDirectoryConfig.sanitizedDeviceId("  mac-a_1  ") == "mac-a_1")
        #expect(MemoryDirectoryConfig.sanitizedDeviceId("../etc/passwd") == "etcpasswd")
        #expect(MemoryDirectoryConfig.sanitizedDeviceId("..") == nil)
        #expect(MemoryDirectoryConfig.sanitizedDeviceId("") == nil)
        #expect(MemoryDirectoryConfig.sanitizedDeviceId("  ") == nil)
    }

    @Test func generatedDeviceIDsUseTheHostDashFourHexShape() throws {
        for _ in 0..<8 {
            let generated = MemoryDirectoryConfig.generateDeviceId()
            let separator = try #require(generated.lastIndex(of: "-"))
            let host = String(generated[..<separator])
            let suffix = String(generated[generated.index(after: separator)...])

            #expect(!host.isEmpty)
            #expect(host == host.lowercased())
            #expect(host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            #expect(suffix.count == 4)
            #expect(suffix.allSatisfy { "0123456789abcdef".contains($0) })
            // The generated value is already a valid file-name component.
            #expect(MemoryDirectoryConfig.sanitizedDeviceId(generated) == generated)
        }
    }

    // MARK: - Settings manifest

    @Test func aManifestWithoutTheMemoryKeyStaysWithoutIt() throws {
        let data = Data(#"{"version":15,"models":[]}"#.utf8)
        let manifest = try JSONDecoder().decode(AgentSettingsManifest.self, from: data)

        #expect(manifest.memory == nil)
        #expect(manifest.version == 15)

        let object = try Self.jsonObject(try JSONEncoder().encode(manifest))
        #expect(object["memory"] == nil)
        #expect(object["version"] as? Int == 15)
    }

    @Test func theMemorySectionRoundTripsWithItsDeviceID() throws {
        let manifest = AgentSettingsManifest(
            models: [],
            memory: AgentMemoryDirectorySettingsManifest(
                directory: "  /tmp/shared-memory  ",
                deviceId: " mac-a "
            )
        )
        // The initializer trims both values.
        #expect(manifest.memory?.directory == "/tmp/shared-memory")
        #expect(manifest.memory?.deviceId == "mac-a")
        #expect(manifest.version == AgentSettingsManifest.currentVersion)

        let encoded = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(AgentSettingsManifest.self, from: encoded)
        #expect(decoded == manifest)
        #expect(decoded.memory == manifest.memory)
        #expect(decoded.version == 15)

        let object = try Self.jsonObject(encoded)
        #expect(object["version"] as? Int == 15)
        let memory = try #require(object["memory"] as? [String: Any])
        #expect(memory["directory"] as? String == "/tmp/shared-memory")
        #expect(memory["deviceId"] as? String == "mac-a")
    }

    @Test func aBlankOrMissingMemoryDirectoryIsDroppedWithoutInvalidatingTheManifest() throws {
        let payloads = [
            #"{"version":15,"models":[],"responseLanguage":"Italian","memory":{"directory":"   "}}"#,
            #"{"version":15,"models":[],"responseLanguage":"Italian","memory":{}}"#,
            #"{"version":15,"models":[],"responseLanguage":"Italian","memory":{"deviceId":"x"}}"#,
        ]
        for payload in payloads {
            let manifest = try JSONDecoder().decode(
                AgentSettingsManifest.self,
                from: Data(payload.utf8)
            )
            // The unusable section is dropped; the rest of the manifest is not.
            #expect(manifest.memory == nil)
            #expect(manifest.responseLanguage == "Italian")
            #expect(manifest.version == 15)

            let object = try Self.jsonObject(try JSONEncoder().encode(manifest))
            #expect(object["memory"] == nil)
            #expect(object["responseLanguage"] as? String == "Italian")
            #expect(object["version"] as? Int == 15)
        }

        // A wrong JSON type still fails the decode, as for every other field.
        let wrongType = Data(#"{"version":15,"models":[],"memory":{"directory":42}}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(AgentSettingsManifest.self, from: wrongType)
        }
    }

    @Test func aBlankDeviceIDCollapsesToNilAndIsNotRewritten() throws {
        let data = Data(
            #"{"version":15,"models":[],"memory":{"directory":"/tmp/shared","deviceId":"   "}}"#.utf8
        )
        let manifest = try JSONDecoder().decode(AgentSettingsManifest.self, from: data)
        #expect(manifest.memory?.directory == "/tmp/shared")
        #expect(manifest.memory?.deviceId == nil)

        let object = try Self.jsonObject(try JSONEncoder().encode(manifest))
        let memory = try #require(object["memory"] as? [String: Any])
        #expect(memory["deviceId"] == nil)
        #expect(memory["directory"] as? String == "/tmp/shared")

        // The direct initializer collapses a blank device id too.
        #expect(AgentMemoryDirectorySettingsManifest(directory: "/tmp/shared", deviceId: "  ").deviceId == nil)
    }

    @Test func updatingTheMemorySectionPreservesEveryOtherField() throws {
        let original = Self.populatedManifest()
        #expect(original.memory?.directory == "/tmp/old-shared-memory")
        #expect(original.selectedModelID != nil)
        #expect(!original.models.isEmpty)

        let updated = ZenCODESetupRunner.manifestByUpdatingMemoryDirectory(
            original,
            directory: "  /tmp/new-shared-memory  ",
            deviceId: " linux-b "
        )

        #expect(updated.memory?.directory == "/tmp/new-shared-memory")
        #expect(updated.memory?.deviceId == "linux-b")
        #expect(updated.version == AgentSettingsManifest.currentVersion)
        #expect(updated.version == original.version)
        #expect(updated.providers == original.providers)
        #expect(updated.models == original.models)
        #expect(updated.selectedModelID == original.selectedModelID)
        #expect(updated.selectedThinkingSelection == original.selectedThinkingSelection)
        #expect(updated.remoteAPIKeysByProviderID == original.remoteAPIKeysByProviderID)
        #expect(updated.localExecAllowedCommands == original.localExecAllowedCommands)
        #expect(updated.responseLanguage == original.responseLanguage)
        #expect(updated.memoryEmbedding == original.memoryEmbedding)
        // Every other field survives, compared on the serialized form.
        #expect(try Self.jsonWithoutMemory(updated) == Self.jsonWithoutMemory(original))
    }

    @Test func clearingTheMemoryDirectoryRemovesOnlyThatKey() throws {
        let original = Self.populatedManifest()

        let cleared = ZenCODESetupRunner.manifestByUpdatingMemoryDirectory(
            original,
            directory: nil,
            deviceId: nil
        )
        #expect(cleared.memory == nil)
        #expect(cleared.version == original.version)
        #expect(try Self.jsonObject(try JSONEncoder().encode(cleared))["memory"] == nil)
        #expect(try Self.jsonWithoutMemory(cleared) == Self.jsonWithoutMemory(original))

        // A manifest that does not exist yet becomes a default one carrying
        // only the new memory section.
        let fresh = ZenCODESetupRunner.manifestByUpdatingMemoryDirectory(
            nil,
            directory: "/tmp/shared-memory",
            deviceId: "mac-a"
        )
        #expect(fresh.version == AgentSettingsManifest.currentVersion)
        #expect(fresh.models.isEmpty)
        #expect(fresh.providers.isEmpty)
        #expect(fresh.memory?.directory == "/tmp/shared-memory")
        #expect(fresh.memory?.deviceId == "mac-a")
        #expect(try Self.jsonObject(try JSONEncoder().encode(fresh))["memory"] != nil)
    }
}
