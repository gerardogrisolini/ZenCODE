//
//  MemoryServiceTests+GraphTargets.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Memory service tests for the global and workspace graph targets, recall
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
    func globalTargetPersistsItsOwnGraphIsolatedFromTheWorkspace() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let globalURL = MemoryGraphLocation.graphURL(for: .global)
            let expectedGlobalURL = workspace.supportDirectoryURL
                .appendingPathComponent("memory", isDirectory: true)
                .appendingPathComponent("global", isDirectory: true)
                .appendingPathComponent("memory.graph.json", isDirectory: false)
            #expect(globalURL.standardizedFileURL.path == expectedGlobalURL.standardizedFileURL.path)
            #expect(globalURL == MemoryGraphLocation.globalGraphURL())
            #expect(globalURL != workspace.graphURL())
            #expect(workspace.graphURL().deletingLastPathComponent().lastPathComponent != MemoryGraphLocation.globalDirectoryName)
            #expect(MemoryGraphLocation.graphURL(for: .workspace(workspace.workspaceURL)) == workspace.graphURL())
            #expect(!FileManager.default.fileExists(atPath: globalURL.path))

            let globalOutcome = try await service.writeEntryOutcome(
                content: "Summary: the global graph keeps one machine-wide memory graph.",
                target: .global
            )
            #expect(globalOutcome.created)
            #expect(FileManager.default.fileExists(atPath: globalURL.path))
            let persisted = try String(contentsOf: globalURL, encoding: .utf8)
            #expect(persisted.contains("one machine-wide memory graph"))
            // The workspace graph was never created by a global write.
            #expect(!FileManager.default.fileExists(atPath: workspace.graphURL().path))

            let workspaceOutcome = try await service.writeEntryOutcome(
                content: "Summary: the workspace keeps its own project notes.",
                target: .workspace(workspace.workspaceURL)
            )
            #expect(workspaceOutcome.created)
            #expect(FileManager.default.fileExists(atPath: workspace.graphURL().path))

            let globalEntries = try await service.readEntries(
                target: .global,
                includeArchived: false,
                offset: 0,
                limit: 10,
                filter: .none
            )
            #expect(globalEntries.map(\.id) == [globalOutcome.entry.id])

            let workspaceEntries = try await service.readEntries(
                target: .workspace(workspace.workspaceURL),
                includeArchived: false,
                offset: 0,
                limit: 10,
                filter: .none
            )
            #expect(workspaceEntries.map(\.id) == [workspaceOutcome.entry.id])

            // Neither graph can resolve the other's entry.
            #expect(
                try await service.entry(id: globalOutcome.entry.id.uuidString, target: .workspace(workspace.workspaceURL)) == nil
            )
            #expect(
                try await service.entry(id: workspaceOutcome.entry.id.uuidString, target: .global) == nil
            )
            #expect(
                try await service.entry(id: globalOutcome.entry.id.uuidString, target: .global)?.id == globalOutcome.entry.id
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
            #expect(!FileManager.default.fileExists(atPath: MemoryGraphLocation.globalGraphURL().path))
        }
    }
}
