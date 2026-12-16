//
//  MemoryServiceTests+GraphTargets.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Memory service tests for the workspace graph target, recall
//  without an embedder, and the category, tags, and provenance of written
//  entries.
//

import Foundation
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

extension MemoryServiceTests {
    // MARK: - Graph targets

    @Test
    func workspaceTargetPersistsTheGraphOfItsProject() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let graphURL = MemoryGraphLocation.graphURL(for: target)
            let expectedGraphURL = workspace.supportDirectoryURL
                .appendingPathComponent("memory", isDirectory: true)
                .appendingPathComponent(ProjectStorageKey.key(for: workspace.workspaceURL), isDirectory: true)
                .appendingPathComponent("memory.graph.json", isDirectory: false)
            #expect(graphURL.standardizedFileURL.path == expectedGraphURL.standardizedFileURL.path)
            #expect(graphURL == workspace.graphURL())
            #expect(!FileManager.default.fileExists(atPath: graphURL.path))

            let outcome = try await service.writeEntryOutcome(
                content: "Summary: the workspace keeps its own project notes.",
                target: target
            )
            #expect(outcome.created)
            #expect(FileManager.default.fileExists(atPath: graphURL.path))
            let persisted = try String(contentsOf: graphURL, encoding: .utf8)
            #expect(persisted.contains("its own project notes"))

            let entries = try await service.readEntries(
                target: target,
                includeArchived: false,
                offset: 0,
                limit: 10,
                filter: .none
            )
            #expect(entries.map(\.id) == [outcome.entry.id])
            #expect(
                try await service.entry(id: outcome.entry.id.uuidString, target: target)?.id == outcome.entry.id
            )
        }
    }

    @Test
    func missingTargetReportsScopeUnavailableForEveryOperation() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        await workspace.withIsolatedSupport {
            let service = MemoryService()
            let id = UUID().uuidString

            await #expect(throws: MemoryServiceError.self) {
                try await service.readEntries(
                    target: nil,
                    includeArchived: false,
                    offset: 0,
                    limit: 10,
                    filter: .none
                )
            }
            await #expect(throws: MemoryServiceError.self) {
                try await service.searchEntries(
                    query: "anything",
                    target: nil,
                    includeArchived: false,
                    limit: 10,
                    filter: .none
                )
            }
            await #expect(throws: MemoryServiceError.self) {
                try await service.entry(id: id, target: nil)
            }
            await #expect(throws: MemoryServiceError.self) {
                try await service.writeEntryOutcome(content: "Summary: x.", target: nil)
            }
            await #expect(throws: MemoryServiceError.self) {
                try await service.updateEntry(id: id, content: "Summary: x.", target: nil)
            }
            await #expect(throws: MemoryServiceError.self) {
                try await service.setArchived(true, id: id, target: nil)
            }
            await #expect(throws: MemoryServiceError.self) {
                try await service.deleteEntry(id: id, target: nil)
            }
            // The same `nil` resolution backs the `workspaceRootURL:` wrappers.
            await #expect(throws: MemoryServiceError.self) {
                try await service.readEntries(target: nil, limit: 10)
            }
            // No graph was opened or created.
            #expect(!FileManager.default.fileExists(
                atPath: workspace.supportDirectoryURL
                    .appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true).path
            ))
        }
    }
}
