//
//  MemorySearchFilterTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  The filter of `memory.search` acts before the ranking is cut to the limit:
//  better ranked entries it excludes must not hide the ones it asks for.
//

import Foundation
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite
struct MemorySearchFilterTests {
    private static let query = "release notes"

    /// Twelve entries made of the words of the query: more than the engine
    /// keeps per ranking by default (10), all ranked above ``weakContent``. Each
    /// is one word longer than the one before, so relevance alone orders them:
    /// between equally relevant entries the age discount decides, and the order
    /// can change from one search to the next.
    private static func writeStrongEntries(
        service: MemoryService,
        target: MemoryGraphTarget,
        author: String? = nil,
        tags: [String] = []
    ) async throws {
        for index in 0..<12 {
            _ = try await service.writeEntry(
                content: "Release notes, release notes \(index)." + String(repeating: " Padding", count: index),
                target: target,
                author: author,
                tags: tags
            )
        }
    }

    private static let weakContent = """
    Summary: the installer checks the archive it downloads against its published checksum.
    State: verified on both platforms before the notes of the first release went out.
    """

    private static func search(
        _ extra: [String: JSONValue],
        workspace: MemoryTestWorkspace,
        author: String? = nil,
        service: MemoryService
    ) async throws -> [String] {
        let output = try await MemoryTool.executeAsync(
            ToolRequest(
                name: "memory.search",
                arguments: extra.merging(["query": .string(query)]) { first, _ in first }
            ),
            context: MemoryToolContext(graphTarget: .workspace(workspace.workspaceURL), author: author),
            memoryService: service
        )
        let entries = try #require(output.rawResult?.objectValue?["entries"]?.arrayValue)
        return entries.compactMap { $0.objectValue?["id"]?.stringValue }
    }

    @Test
    func aTagOrCategoryFindsAnEntryRankedBelowTheLimit() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(nil) {
                let service = MemoryService()
                let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
                try await Self.writeStrongEntries(service: service, target: target)
                let weak = try await service.writeEntry(
                    content: Self.weakContent,
                    target: target,
                    category: .correction,
                    tags: ["installer"]
                )
                let id = weak.id.uuidString

                let unfiltered = try await Self.search([:], workspace: workspace, service: service)
                #expect(unfiltered.count == 8)
                #expect(!unfiltered.contains(id))

                for filter: [String: JSONValue] in [
                    ["tags": .array([.string("installer")])],
                    ["tags": .array([.string("Installer")]), "limit": .number(1)],
                    ["category": .string("correction")],
                    ["category": .string("correction"), "tags": .array([.string("installer")])],
                    ["tags": .array([.string("installer")]), "includeArchived": .bool(true)],
                ] {
                    #expect(try await Self.search(filter, workspace: workspace, service: service) == [id], "\(filter)")
                }
                #expect(
                    try await Self.search(
                        ["category": .string("fact"), "tags": .array([.string("installer")])],
                        workspace: workspace,
                        service: service
                    ).isEmpty
                )
            }
        }
    }

    /// The limit still caps the entries that match, in the order of the
    /// unfiltered ranking.
    @Test
    func theLimitCapsTheMatchingEntriesInRankingOrder() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(nil) {
                let service = MemoryService()
                let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
                try await Self.writeStrongEntries(service: service, target: target, tags: ["notes"])
                let weak = try await service.writeEntry(content: Self.weakContent, target: target, tags: ["notes"])

                let everything = try await Self.search(["limit": .number(50)], workspace: workspace, service: service)
                #expect(everything.count == 13)
                #expect(everything.last == weak.id.uuidString)
                let filtered = try await Self.search(
                    ["tags": .array([.string("notes")]), "limit": .number(5)],
                    workspace: workspace,
                    service: service
                )
                #expect(filtered == Array(everything.prefix(5)))
            }
        }
    }

    @Test
    func theFilterNeverReachesAnotherAuthorsEntries() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(nil) {
                let service = MemoryService()
                let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
                try await Self.writeStrongEntries(
                    service: service,
                    target: target,
                    author: "Builder",
                    tags: ["installer"]
                )
                let own = try await service.writeEntry(
                    content: Self.weakContent,
                    target: target,
                    author: "Tester",
                    tags: ["installer"]
                )

                let filter: [String: JSONValue] = ["tags": .array([.string("installer")])]
                #expect(
                    try await Self.search(filter, workspace: workspace, author: "Tester", service: service)
                        == [own.id.uuidString]
                )
                #expect(
                    try await Self.search(filter, workspace: workspace, author: "Reviewer", service: service).isEmpty
                )
            }
        }
    }
}
