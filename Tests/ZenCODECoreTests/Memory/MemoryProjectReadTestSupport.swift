//
//  MemoryProjectReadTestSupport.swift
//  ZenCODECoreTests
//
//  Fixtures of the suites that read the memory of a project: a throwaway
//  support directory, a registered project in a folder named with a UUID, the
//  entries of several authors written into its graph, and a byte-exact
//  snapshot of a directory tree to prove that a read changed nothing. Nothing
//  here touches the real `~/.zencode`: the support directory is scoped to the
//  running task, and the store registry is keyed by graph URL, which a UUID
//  folder makes unique to the test.
//

import Foundation
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// A deterministic embedding provider: a vector per text, so that a graph
/// written under it has a vectors file next to its JSON.
struct ProjectReadEmbeddingProvider: EmbeddingProvider {
    let modelID = "project-read-test-model"

    func embed(_ text: String) async throws -> [Float] {
        var buckets = [Float](repeating: 0, count: 8)
        for (index, byte) in text.utf8.enumerated() {
            buckets[(Int(byte) + index) % buckets.count] += 1
        }
        return buckets
    }
}

/// Names, kinds, bytes, inodes, modification times, and permissions of
/// everything under a directory: two equal snapshots mean nothing was created,
/// removed, replaced, rewritten, touched, or had its mode changed. A directory
/// that does not exist is an empty snapshot.
struct TreeSnapshot: Equatable, CustomStringConvertible {
    struct Item: Equatable {
        let isDirectory: Bool
        let data: Data?
        let inode: UInt64?
        let modificationDate: Date?
        let permissions: Int?
    }

    let items: [String: Item]

    init(_ root: URL) throws {
        let fileManager = FileManager.default
        var items: [String: Item] = [:]
        guard fileManager.fileExists(atPath: root.path) else {
            self.items = [:]
            return
        }
        let paths = [""] + (fileManager.enumerator(atPath: root.path)?.allObjects as? [String] ?? [])
        for relativePath in paths {
            let url = relativePath.isEmpty
                ? root
                : root.appendingPathComponent(relativePath)
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            let isDirectory = (attributes[.type] as? FileAttributeType) == .typeDirectory
            items[relativePath.isEmpty ? "." : relativePath] = Item(
                isDirectory: isDirectory,
                data: isDirectory ? nil : try Data(contentsOf: url),
                inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                modificationDate: attributes[.modificationDate] as? Date,
                permissions: (attributes[.posixPermissions] as? NSNumber)?.intValue
            )
        }
        self.items = items
    }

    var names: [String] { items.keys.sorted() }

    var description: String {
        items.keys.sorted().map { name in
            let item = items[name]
            let mode = item?.permissions.map { String($0, radix: 8) } ?? "?"
            return "\(name) [\(item?.data?.count ?? 0) bytes, mode \(mode), \(item?.modificationDate.map { "\($0.timeIntervalSince1970)" } ?? "?")]"
        }.joined(separator: "\n")
    }
}

/// A registered project with a memory graph the tests fill in.
struct MemoryProjectFixture: Sendable {
    let environment: KnownProjectsTestEnvironment
    /// The folder of the project: a UUID names it, so its graph key is its own.
    let folder: URL

    var name: String { folder.lastPathComponent }
    var path: String { folder.standardizedFileURL.path }
    var graphDirectory: URL { MemoryGraphLocation.graphDirectoryURL(for: folder) }
    var graphURL: URL { MemoryGraphLocation.graphURL(for: folder) }
    var vectorsURL: URL { JSONMemoryPersistence.vectorsURL(forGraphAt: graphURL) }
    /// Everything the memory of every project and the global one keep.
    var memoryRoot: URL {
        environment.support.appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true)
    }

    /// Runs `body` in a fresh support directory with one registered project
    /// in a folder named with a UUID. `provider` is the embedding provider of
    /// the whole run: none by default, so retrieval is BM25.
    static func run(
        provider: (any EmbeddingProvider)? = nil,
        _ body: @escaping @Sendable (MemoryProjectFixture) async throws -> Void
    ) async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let folder = try environment.folder("projects/\(UUID().uuidString)")
            try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            let fixture = MemoryProjectFixture(environment: environment, folder: folder)
            try await MemoryEmbedding.withProvider(provider) {
                try await body(fixture)
            }
        }
    }

    /// Writes entries into the graph through a store of its own, which the
    /// registry never holds: the first time anything else opens this graph is
    /// then the read under test, and not a cache another test step filled.
    func writeWithoutRegistry(_ entries: [(content: String, author: String?)]) async throws {
        let store = try await MemoryGraphStore.open(graphURL: graphURL)
        for entry in entries {
            _ = try await store.writeDetailed(
                content: entry.content,
                category: .fact,
                tags: [],
                visibility: entry.author.map {
                    MemoryAuthorScope(profileName: $0, graphTarget: .workspace(folder))
                }
            )
        }
    }

    /// Writes an entry into the project's graph as `author`; `nil` writes one
    /// without an author, the way graphs written before authors existed have.
    @discardableResult
    func write(
        _ content: String,
        author: String?,
        tags: [String] = [],
        archived: Bool = false
    ) async throws -> MemoryEntry {
        let target = MemoryGraphTarget.workspace(folder)
        let service = MemoryService()
        let entry: MemoryEntry
        if let author {
            entry = try await service.writeEntry(
                content: content,
                target: target,
                author: author,
                tags: tags
            )
        } else {
            let store = try await MemoryGraphStoreRegistry.shared.store(graphURL: graphURL)
            entry = MemoryEntry(
                try await store.writeDetailed(content: content, category: .fact, tags: tags).entry
            )
        }
        guard archived else { return entry }
        return try await service.setArchived(
            true,
            id: entry.id.uuidString,
            target: target,
            author: author
        )
    }
}

enum MemoryProjectReadTools {
    /// The context of an Organizer session: its own memory is the global
    /// graph, and its role lets it read a project's.
    static func organizer() -> MemoryToolContext {
        MemoryToolContext(graphTarget: .global, author: "Organizer", profileRole: .organizer)
    }

    /// The context of a session of `role` working in `folder`.
    static func session(
        role: AgentProfileRole?,
        author: String?,
        folder: URL
    ) -> MemoryToolContext {
        MemoryToolContext(
            graphTarget: MemoryGraphTarget.resolved(profileRole: role, workingDirectory: folder),
            author: author,
            profileRole: role
        )
    }

    static func run(
        _ name: String,
        _ arguments: [String: JSONValue],
        context: MemoryToolContext
    ) async throws -> ToolExecutionOutput {
        try await MemoryTool.executeAsync(
            ToolRequest(name: name, arguments: arguments),
            context: context
        )
    }

    /// The message of the error `body` throws; `nil` when it does not throw.
    static func failure(
        _ name: String,
        _ arguments: [String: JSONValue],
        context: MemoryToolContext
    ) async -> String? {
        do {
            _ = try await run(name, arguments, context: context)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The entries of a `rawResult` as `(id, author)` pairs.
    static func entries(of output: ToolExecutionOutput) -> [(id: String, author: String?)] {
        guard case let .object(fields)? = output.rawResult,
              case let .array(entries)? = fields["entries"] else {
            return []
        }
        return entries.compactMap { entry in
            guard case let .object(entry) = entry, let id = entry["id"]?.stringValue else {
                return nil
            }
            return (id, entry["author"]?.stringValue)
        }
    }

    static func field(_ name: String, of output: ToolExecutionOutput) -> JSONValue? {
        guard case let .object(fields)? = output.rawResult else { return nil }
        return fields[name]
    }
}
