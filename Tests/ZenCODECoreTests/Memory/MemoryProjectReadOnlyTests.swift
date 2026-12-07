//
//  MemoryProjectReadOnlyTests.swift
//  ZenCODECoreTests
//
//  Reading the memory of a project changes nothing on disk: not the bytes or
//  the modification time of its graph and vectors, not their permissions, not
//  the folder that holds them, and no graph appears for a project that has
//  none. Every proof compares a byte-exact snapshot of the tree before and
//  after the reads.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryProjectReadOnlyTests {
    typealias Tools = MemoryProjectReadTools

    /// A long-gone modification time: a rewrite or a touch would replace it
    /// with the current one, whatever the resolution of the file system.
    private static let pastDate = Date(timeIntervalSince1970: 1_700_000_000)

    /// Every read tool, every way it is told to read, against `project`.
    private static func readEverything(of project: MemoryProjectFixture, ids: [String]) async throws {
        let context = Tools.organizer()
        let name = JSONValue.string(project.name)
        for arguments in [
            ["project": name],
            ["project": name, "detail": .string("index")],
            ["project": name, "includeArchived": .bool(true), "limit": .number(1)],
            ["project": name, "offset": .number(1), "tags": .array([.string("release")])],
        ] as [[String: JSONValue]] {
            _ = try await Tools.run("memory.read", arguments, context: context)
        }
        for query in ["canary", "invoices", "milestone pipeline", "nothing matches this"] {
            for includeArchived in [false, true] {
                _ = try await Tools.run(
                    "memory.search",
                    ["project": name, "query": .string(query), "includeArchived": .bool(includeArchived)],
                    context: context
                )
            }
        }
        for id in ids {
            // An id the graph does not have is an answer, not a failure.
            do {
                _ = try await Tools.run("memory.get", ["project": name, "id": .string(id)], context: context)
            } catch let error as MemoryServiceError {
                guard case .entryNotFound = error else { throw error }
            }
        }
    }

    /// Fills the graph of `project` with entries of several authors, an
    /// archived one, and one without an author.
    private static func fill(_ project: MemoryProjectFixture) async throws -> [String] {
        let entries = [
            try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer", tags: ["release"]),
            try await project.write("Summary: the review checklist covers invoices.", author: "Reviewer"),
            try await project.write("Summary: milestone two of the pipeline shipped.", author: "Developer", archived: true),
            try await project.write("Summary: the legacy importer reads invoices nightly.", author: nil),
        ]
        return entries.map(\.id.uuidString)
    }

    // MARK: - The graph and its vectors

    @Test
    func readSearchAndGetLeaveTheGraphAndTheVectorsByteAndTimeIdentical() async throws {
        try await MemoryProjectFixture.run(provider: ProjectReadEmbeddingProvider()) { project in
            let ids = try await Self.fill(project)
            #expect(FileManager.default.fileExists(atPath: project.graphURL.path))
            #expect(FileManager.default.fileExists(atPath: project.vectorsURL.path))
            for url in [project.graphURL, project.vectorsURL] {
                try FileManager.default.setAttributes([.modificationDate: Self.pastDate], ofItemAtPath: url.path)
            }
            try FileManager.default.setAttributes([.modificationDate: Self.pastDate], ofItemAtPath: project.graphDirectory.path)
            let graphBefore = try Data(contentsOf: project.graphURL)
            let vectorsBefore = try Data(contentsOf: project.vectorsURL)
            let before = try TreeSnapshot(project.memoryRoot)

            try await Self.readEverything(of: project, ids: ids)

            #expect(try Data(contentsOf: project.graphURL) == graphBefore)
            #expect(try Data(contentsOf: project.vectorsURL) == vectorsBefore)
            for url in [project.graphURL, project.vectorsURL, project.graphDirectory] {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                #expect(attributes[.modificationDate] as? Date == Self.pastDate, "\(url.lastPathComponent)")
            }
            // Nothing else changed either: no file appeared, none was replaced.
            #expect(try TreeSnapshot(project.memoryRoot) == before)
        }
    }

    @Test
    func aGraphWithoutVectorsIsReadWithoutWritingEither() async throws {
        try await MemoryProjectFixture.run { project in
            let ids = try await Self.fill(project)
            try FileManager.default.setAttributes([.modificationDate: Self.pastDate], ofItemAtPath: project.graphURL.path)
            let before = try TreeSnapshot(project.memoryRoot)

            try await Self.readEverything(of: project, ids: ids)

            #expect(try TreeSnapshot(project.memoryRoot) == before)
        }
    }

    @Test
    func aReadDoesNotEvenTightenThePermissionsOfAGraphAnOlderBuildLeftOpen() async throws {
        try await MemoryProjectFixture.run(provider: ProjectReadEmbeddingProvider()) { project in
            // Written through a store the registry does not hold, so that the
            // read below is the first thing to open this graph in the process.
            try await project.writeWithoutRegistry([
                ("Summary: the billing pipeline deploys canary builds.", "Developer"),
                ("Summary: the review checklist covers invoices.", "Reviewer"),
                ("Summary: the legacy importer reads invoices nightly.", nil),
            ])
            // What opening a store for writing hardens: the graph, its vectors,
            // its lock, and the folder.
            let open: [(URL, Int)] = [
                (project.graphURL, 0o644),
                (project.vectorsURL, 0o644),
                (project.graphURL.appendingPathExtension("lock"), 0o644),
                (project.graphDirectory, 0o755),
            ]
            for (url, mode) in open {
                #expect(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent)")
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            }
            let before = try TreeSnapshot(project.memoryRoot)
            let graphKey = project.graphDirectory.lastPathComponent
            #expect(before.items["\(graphKey)/memory.graph.json"]?.permissions == 0o644)
            #expect(before.items["\(graphKey)/memory.graph.json.vectors"]?.permissions == 0o644)
            #expect(before.items[graphKey]?.permissions == 0o755)

            try await Self.readEverything(of: project, ids: [UUID().uuidString])

            #expect(try TreeSnapshot(project.memoryRoot) == before)
        }
    }

    @Test
    func aGraphWrittenAfterAReadIsReadFresh() async throws {
        try await MemoryProjectFixture.run { project in
            let first = try await project.write("Summary: the billing pipeline deploys canary builds.", author: "Developer")
            let context = Tools.organizer()
            let arguments: [String: JSONValue] = ["project": .string(project.name)]

            let before = try await Tools.run("memory.read", arguments, context: context)
            let second = try await project.write("Summary: the review checklist covers invoices.", author: "Reviewer")
            let after = try await Tools.run("memory.read", arguments, context: context)

            #expect(Tools.entries(of: before).map(\.id) == [first.id.uuidString])
            #expect(Set(Tools.entries(of: after).map(\.id)) == [first.id.uuidString, second.id.uuidString])
        }
    }

    @Test
    func aGraphThatCannotBeReadFailsAndStaysAsItIs() async throws {
        try await MemoryProjectFixture.run { project in
            try FileManager.default.createDirectory(at: project.graphDirectory, withIntermediateDirectories: true)
            try Data("{ this is not a graph".utf8).write(to: project.graphURL)
            let before = try TreeSnapshot(project.memoryRoot)

            let failure = await Tools.failure("memory.read", ["project": .string(project.name)], context: Tools.organizer())

            #expect(failure != nil)
            #expect(try TreeSnapshot(project.memoryRoot) == before)
        }
    }

    // MARK: - A project without a graph

    @Test
    func aProjectWithoutAGraphGetsNoFileNoFolderAndNoGraph() async throws {
        try await MemoryProjectFixture.run(provider: ProjectReadEmbeddingProvider()) { project in
            let before = try TreeSnapshot(project.environment.support)
            #expect(!FileManager.default.fileExists(atPath: project.memoryRoot.path))

            try await Self.readEverything(of: project, ids: [UUID().uuidString])

            #expect(!FileManager.default.fileExists(atPath: project.graphURL.path))
            #expect(!FileManager.default.fileExists(atPath: project.vectorsURL.path))
            #expect(!FileManager.default.fileExists(atPath: project.graphDirectory.path))
            #expect(!FileManager.default.fileExists(atPath: project.memoryRoot.path))
            #expect(try TreeSnapshot(project.environment.support) == before)
        }
    }

    @Test
    func aProjectWithAnEmptyFolderButNoGraphStaysAsItIs() async throws {
        try await MemoryProjectFixture.run { project in
            try FileManager.default.createDirectory(at: project.graphDirectory, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755, .modificationDate: Self.pastDate],
                ofItemAtPath: project.graphDirectory.path
            )
            let before = try TreeSnapshot(project.memoryRoot)

            try await Self.readEverything(of: project, ids: [UUID().uuidString])

            #expect(try TreeSnapshot(project.memoryRoot) == before)
            #expect(try FileManager.default.contentsOfDirectory(atPath: project.graphDirectory.path).isEmpty)
        }
    }

    // MARK: - The memory of the Organizer

    @Test
    func readingAProjectLeavesTheGlobalJournalAsItIs() async throws {
        try await MemoryProjectFixture.run { project in
            let ids = try await Self.fill(project)
            try await MemoryService().writeEntry(
                content: "Summary: the dentist appointment is on Monday.",
                target: .global,
                author: "Organizer"
            )
            let globalDirectory = MemoryGraphLocation.globalGraphURL().deletingLastPathComponent()
            let before = try TreeSnapshot(globalDirectory)
            #expect(before.items["memory.graph.json"] != nil)

            try await Self.readEverything(of: project, ids: ids)

            #expect(try TreeSnapshot(globalDirectory) == before)
        }
    }
}
