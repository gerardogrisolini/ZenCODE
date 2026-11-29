//
//  MemoryAuthorScopeTests.swift
//  ZenCODECoreTests
//
//  Memory ownership: every entry records the name of the profile that wrote
//  it and a profile sees and changes only its own entries. Entries without an
//  author belong to Developer in a project graph and stay visible to every
//  profile in the global graph. The first two tests characterize the graph
//  file: a graph without authors decodes and saves back unchanged, and an
//  author round-trips.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryAuthorScopeTests {

    private static let recallEnvironment = [
        MemoryAutomationSettings.environmentAutoRecallKey: "1",
        MemoryAutomationSettings.environmentRecallTimeoutKey: "5000",
    ]

    /// Runs `body` with the support directory in a throwaway tree and no
    /// embedding provider, so recall and search are local BM25.
    private static func withIsolatedMemory(
        _ body: @escaping @Sendable (MemoryTestWorkspace) async throws -> Void
    ) async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(nil) {
                try await body(workspace)
            }
        }
    }

    /// The automatic recall block of one turn, as the session runner asks for it.
    private static func recall(
        _ prompt: String,
        target: MemoryGraphTarget,
        author: String?
    ) async -> String? {
        await MemoryAutomationSettings.withEnvironment(recallEnvironment) {
            await MemoryTurnCoordinator(visibleWarning: { _ in }).memoryBlock(
                sessionID: "author-scope-\(UUID().uuidString)",
                graphTarget: target,
                prompt: prompt,
                author: author
            )
        }
    }

    @Test
    func anEntryWithoutAnAuthorStaysVisibleToEveryProfileOfTheGlobalGraph() async throws {
        try await Self.withIsolatedMemory { _ in
            let store = try await MemoryGraphStoreRegistry.shared.store(graphURL: MemoryGraphLocation.globalGraphURL())
            let legacy = try await store.writeDetailed(
                content: "Summary: the machine-wide archive lives on the NAS.",
                category: .fact,
                tags: []
            ).entry
            let service = MemoryService()

            for organizer in ["Organizer", "Archivist"] {
                #expect(try await service.entry(id: legacy.id, target: .global, author: organizer)?.id.uuidString == legacy.id)
                #expect(try await service.searchEntries(query: "archive", target: .global, author: organizer, limit: 10)
                    .map(\.id.uuidString) == [legacy.id])
                #expect(await Self.recall("where does the machine-wide archive live", target: .global, author: organizer)?
                    .contains(legacy.id) == true)
            }

            // What an organizer writes there is its own.
            let written = try await service.writeEntryOutcome(
                content: "Summary: invoices are filed by quarter.",
                target: .global,
                author: "Organizer"
            ).entry
            #expect(written.author == "Organizer")
            #expect(try await service.entry(id: written.id.uuidString, target: .global, author: "Organizer") != nil)
            #expect(try await service.entry(id: written.id.uuidString, target: .global, author: "Archivist") == nil)
        }
    }
}
