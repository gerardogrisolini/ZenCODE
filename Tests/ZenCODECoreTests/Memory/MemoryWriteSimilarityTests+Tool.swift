//
//  MemoryWriteSimilarityTests+Tool.swift
//  ZenCODECoreTests (memory)
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

extension MemoryWriteSimilarityTests {
    @Test
    func withoutAnEmbedderTheToolReportsTheLexicalListAsBefore() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(nil) {
                let service = MemoryService()
                let first = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", target: target, service: service
                )
                _ = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", target: target, service: service
                )
                let third = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase revised", target: target, service: service
                )

                let firstTitle = try Self.entryField(first, "title")
                let firstID = try Self.entryField(first, "id")

                let similar = try Self.similarList(third)
                #expect(similar.count == 1)
                let item = try #require(similar.first)
                #expect(Set(item.keys) == ["id", "title", "similarity", "basis"])
                #expect(item["id"]?.stringValue == firstID)
                #expect(item["basis"]?.stringValue == "lexical")
                #expect(!third.text.contains("semantic"))
                #expect(third.text.contains("- \(firstTitle) (ID: \(firstID), overlap "))
                #expect(third.text.contains("%)"))
            }
        }
    }

    @Test
    func anUncalibratedModelIsNotComparedByTheTool() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(ChainEmbeddingProvider(modelID: "text-embedding-3-small")) {
                let service = MemoryService()
                _ = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", target: target, service: service
                )
                let second = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", target: target, service: service
                )

                #expect(try Self.similarList(second).isEmpty)
                #expect(!second.text.contains("Similar active entries"))
            }
        }
    }

    @Test
    func theToolComparesOnlyWithTheEntriesOfTheWritingProfile() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        let target = MemoryGraphTarget.workspace(workspace.workspaceURL)

        try await workspace.withIsolatedSupport {
            try await MemoryEmbedding.withProvider(ChainEmbeddingProvider(modelID: Self.calibratedModel)) {
                let service = MemoryService()
                let reviewers = try await Self.write(
                    "Summary: lighthouse keeper logbook zzbase", author: "Reviewer", target: target, service: service
                )

                // Another profile writes a close entry: it does not see the first.
                let developers = try await Self.write(
                    "Summary: mountain cabin firewood zzclose", author: "Developer", target: target, service: service
                )
                #expect(try Self.similarList(developers).isEmpty)

                // The author of the first does.
                let again = try await Self.write(
                    "Summary: desert caravan oasis zzclose", author: "Reviewer", target: target, service: service
                )
                let reviewerID = try Self.entryField(reviewers, "id")
                let similar = try Self.similarList(again)
                #expect(similar.map { $0["id"]?.stringValue } == [reviewerID])
                #expect(similar.first?["basis"]?.stringValue == "semantic")
            }
        }
    }
}
