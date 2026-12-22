//
//  TerminalMemoryPanelController+Operations.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalMemoryPanelController {
    // MARK: - Reading and writing

    /// The read the panel is meant for: every entry the `author` owns in the
    /// memory graph `graphTarget` (`nil`: the workspace graph of `workspace`),
    /// archived ones included, newest first
    /// (`MemoryService.readEntries(includeArchived: true, limit: .max)`). The
    /// `author` is the name of the current agent profile; without one the
    /// service reads as its fallback author. Nothing is written, and the read
    /// throws what the service throws.
    nonisolated static func memoryRead(
        service: MemoryService = MemoryService(),
        workspace: URL,
        author: String?,
        graphTarget: MemoryGraphTarget? = nil
    ) -> @Sendable () async throws -> [MemoryEntry] {
        let target = graphTarget ?? .workspace(workspace.standardizedFileURL)
        return {
            try await service.readEntries(
                target: target,
                author: author,
                includeArchived: true,
                limit: .max
            )
        }
    }

    /// What the panel writes through: the existing `MemoryService` methods on
    /// the memory graph `graphTarget` (`nil`: the workspace graph of
    /// `workspace`) and as the `author`, the same ones the read
    /// (``memoryRead(service:workspace:author:graphTarget:)``) uses, which the
    /// caller captures once, when the panel opens. Every entry is addressed by
    /// its UUID.
    nonisolated static func memoryOperations(
        service: MemoryService = MemoryService(),
        workspace: URL,
        author: String?,
        graphTarget: MemoryGraphTarget? = nil
    ) -> Operations {
        let target = graphTarget ?? .workspace(workspace.standardizedFileURL)
        return Operations(
            setArchived: { isArchived, id in
                try await service.setArchived(isArchived, id: id.uuidString, target: target, author: author)
            },
            entry: { id in
                try await service.entry(id: id.uuidString, target: target, author: author)
            },
            delete: { id in
                try await service.deleteEntry(id: id.uuidString, target: target, author: author)
            }
        )
    }

    /// The search the panel's list runs (``Environment/search``): the search
    /// of `memory.search` through `ChatMemoryBrowser.search(_:)`, on the memory
    /// graph `graphTarget` (`nil`: the workspace graph of `workspace`) and as
    /// the `author`, the same ones the read
    /// (``memoryRead(service:workspace:author:graphTarget:)``) uses. It answers
    /// the entries found, most relevant first, archived ones included, at most
    /// `ChatMemorySearchQuery.resultLimit`; none for an empty query. It writes
    /// nothing, and throws what the service throws.
    nonisolated static func memorySearch(
        service: MemoryService = MemoryService(),
        workspace: URL,
        author: String?,
        graphTarget: MemoryGraphTarget? = nil
    ) -> @Sendable (ChatMemorySearchQuery) async throws -> [MemoryEntry] {
        let browser = ChatMemoryBrowser(
            workspace: workspace,
            author: author,
            actions: [],
            graphTarget: graphTarget,
            service: service
        )
        return { query in
            try await browser.search(query).entries
        }
    }
}
