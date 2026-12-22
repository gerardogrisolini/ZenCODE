//
//  MemoryWorkStateGitTests+Tools.swift
//  ZenCODECoreTests (memory)
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension MemoryWorkStateGitTests {
    // MARK: - memory.read, memory.search, memory.get

    private static let toolContent = """
    Summary: cache invalidation.
    State: Sources/Cache.swift changed, non committato; Sources/Removed.swift is gone.
    Next: commit it.
    """

    private static func request(_ name: String, _ arguments: [String: JSONValue]) -> ToolRequest {
        ToolRequest(name: name, arguments: arguments)
    }

    private static func run(
        _ name: String,
        _ arguments: [String: JSONValue],
        target: MemoryGraphTarget,
        service: MemoryService
    ) async throws -> ToolExecutionOutput {
        try await MemoryTool.executeAsync(
            request(name, arguments),
            context: MemoryToolContext(graphTarget: target),
            memoryService: service
        )
    }

    /// A workspace with a repository holding `Sources/Cache.swift`, committed
    /// at `date`, and an entry that cites it.
    private static func prepare(
        _ workspace: MemoryTestWorkspace,
        service: MemoryService,
        commitAt date: String
    ) async throws -> (repository: MemoryWorkStateGitFixture, entry: MemoryEntry, hash: String) {
        let repository = MemoryWorkStateGitFixture(directory: workspace.workspaceURL)
        try await repository.initialize()
        try repository.write("Sources/Cache.swift", "// first\n")
        let hash = try await repository.commitAll("Add the cache", at: date)
        let entry = try await service.writeEntry(
            content: toolContent,
            target: .workspace(workspace.workspaceURL)
        )
        return (repository, entry, hash)
    }

    @Test
    func fullReadSearchAndGetNameTheCommitBeforeTheID() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            // The entry is written now; the commit is dated far after it.
            let (_, entry, hash) = try await Self.prepare(workspace, service: service, commitAt: "2099-01-02T03:04:05+0000")
            let note = MemoryWorkState.note(for: .init(shortHash: hash, date: "2099-01-02"))

            let read = try await Self.run("memory.read", [:], target: target, service: service)
            let search = try await Self.run("memory.search", ["query": .string("cache invalidation")], target: target, service: service)
            let get = try await Self.run("memory.get", ["id": .string(entry.id.uuidString)], target: target, service: service)

            for (name, output) in [("read", read), ("search", search), ("get", get)] {
                let lines = output.text.components(separatedBy: "\n")
                let missing = try #require(lines.firstIndex { $0.hasPrefix("Not found in the current checkout") }, "\(name)")
                let state = try #require(lines.firstIndex(of: note), "\(name): \(output.text)")
                let id = try #require(lines.firstIndex { $0.hasPrefix("ID: ") }, "\(name)")
                // The content, the missing-paths note, the Git-state note, then
                // the ID line.
                #expect(lines[missing - 1] == "Next: commit it.", "\(name)")
                #expect(state == missing + 1, "\(name)")
                #expect(id == state + 1, "\(name)")
                #expect(output.text.components(separatedBy: "Described as uncommitted").count == 2, "\(name)")
            }
        }
    }

    @Test
    func indexDetailRawResultAndMutationsKeepTheirText() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let (_, entry, _) = try await Self.prepare(workspace, service: service, commitAt: "2099-01-02T03:04:05+0000")

            // Same note-free text for the index detail, and the structured
            // result carries the entry's own content, never the note.
            let full = try await Self.run("memory.read", [:], target: target, service: service)
            let index = try await Self.run("memory.read", ["detail": .string("index")], target: target, service: service)
            #expect(full.text.contains("Described as uncommitted"))
            #expect(!index.text.contains("Described as uncommitted"))
            #expect(!index.text.contains("Not found in the current checkout"))
            #expect(index.text.hasPrefix("Project memory index:"))
            for output in [full, index] {
                guard case let .object(result)? = output.rawResult,
                      case let .array(entries)? = result["entries"],
                      case let .object(first)? = entries.first else {
                    Issue.record("Expected a JSON result from memory.read.")
                    return
                }
                #expect(!String(describing: first).contains("Described as uncommitted"))
            }
            guard case let .object(fullResult)? = full.rawResult,
                  case let .array(fullEntries)? = fullResult["entries"],
                  case let .object(fullEntry)? = fullEntries.first else {
                Issue.record("Expected a JSON result from memory.read.")
                return
            }
            #expect(fullEntry["content"] == .string(entry.content))

            // The mutating tools render the entry as before, without notes.
            for (name, arguments) in [
                ("memory.update", ["id": .string(entry.id.uuidString), "content": .string(Self.toolContent)]),
                ("memory.archive", ["id": .string(entry.id.uuidString)]),
                ("memory.restore", ["id": .string(entry.id.uuidString)]),
            ] as [(String, [String: JSONValue])] {
                let output = try await Self.run(name, arguments, target: target, service: service)
                #expect(output.text.contains("ID: \(entry.id.uuidString)"), "\(name)")
                #expect(!output.text.contains("Described as uncommitted"), "\(name)")
                #expect(!output.text.contains("Not found in the current checkout"), "\(name)")
            }
        }
    }

    @Test
    func renderingPlacesTheNoteOnlyInFullEntries() {
        let entry = MemoryEntry(content: "Summary: s.\nState: non committato.")
        let note = "NOTE"

        let full = MemoryTool.renderEntries([entry], detail: .full, workStateNotes: [entry.id: note])
        #expect(full == """
        Project memory:
        1. [project] \(entry.content)
        NOTE
        ID: \(entry.id)
        """)
        let index = MemoryTool.renderEntries([entry], detail: .index, workStateNotes: [entry.id: note])
        #expect(!index.contains(note))
        #expect(MemoryTool.renderEntry(entry) == MemoryTool.renderEntry(entry, workspaceRoot: nil, workStateNote: nil))
        #expect(!MemoryTool.renderEntry(entry).contains(note))
        // The note of another entry does not leak.
        #expect(!MemoryTool.renderEntries([entry], detail: .full, workStateNotes: [UUID(): note]).contains(note))
    }

    @Test
    func noToolNoteForEarlierCommitsPendingChangesOrANonGitDirectory() async throws {
        // Only commits dated before the entry was written.
        let earlier = try MemoryTestWorkspace()
        defer { earlier.remove() }
        try await earlier.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(earlier.workspaceURL)
            _ = try await Self.prepare(earlier, service: service, commitAt: "2000-01-02T03:04:05+0000")
            let read = try await Self.run("memory.read", [:], target: target, service: service)
            #expect(read.text.contains("ID: "))
            #expect(!read.text.contains("Described as uncommitted"))
        }

        // A later commit, but the cited path has a pending change again.
        let pending = try MemoryTestWorkspace()
        defer { pending.remove() }
        try await pending.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(pending.workspaceURL)
            let (repository, _, _) = try await Self.prepare(pending, service: service, commitAt: "2099-01-02T03:04:05+0000")
            try repository.write("Sources/Cache.swift", "// edited\n")
            let read = try await Self.run("memory.read", [:], target: target, service: service)
            #expect(read.text.contains("Not found in the current checkout"))
            #expect(!read.text.contains("Described as uncommitted"))
        }

        // Not a Git work tree at all.
        let plain = try MemoryTestWorkspace()
        defer { plain.remove() }
        try await plain.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(plain.workspaceURL)
            let directory = MemoryWorkStateGitFixture(directory: plain.workspaceURL)
            try directory.write("Sources/Cache.swift", "// first\n")
            let entry = try await service.writeEntry(content: Self.toolContent, target: target)
            let get = try await Self.run("memory.get", ["id": .string(entry.id.uuidString)], target: target, service: service)
            #expect(get.text.contains("Not found in the current checkout"))
            #expect(!get.text.contains("Described as uncommitted"))
        }
    }

    @Test
    func theGlobalGraphIsNeverAnnotatedByTheTools() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let entry = try await service.writeEntry(content: Self.toolContent, target: .global)

            let read = try await Self.run("memory.read", [:], target: .global, service: service)
            let get = try await Self.run("memory.get", ["id": .string(entry.id.uuidString)], target: .global, service: service)
            for output in [read, get] {
                #expect(output.text.contains("ID: \(entry.id.uuidString)"))
                #expect(!output.text.contains("Described as uncommitted"))
                #expect(!output.text.contains("Not found in the current checkout"))
            }
        }
    }
}
