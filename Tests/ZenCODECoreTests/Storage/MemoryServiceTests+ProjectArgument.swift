//
//  MemoryServiceTests+ProjectArgument.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The removed `project` argument of the memory tools: every tool refuses it,
//  for every author, before any graph is opened or created.
//

import Foundation
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

extension MemoryServiceTests {
    // MARK: - The removed project argument

    /// The name of every memory tool (see
    /// ``everyMemoryToolIsCoveredByTheProjectArgumentTests()``).
    static let memoryToolNames = [
        "memory.read",
        "memory.search",
        "memory.get",
        "memory.write",
        "memory.update",
        "memory.archive",
        "memory.restore",
    ]

    @Test
    func everyMemoryToolIsCoveredByTheProjectArgumentTests() {
        #expect(Set(Self.memoryToolNames) == Set(MemoryTool.toolDescriptors.map { $0.name }))
    }

    /// Every memory tool, with the arguments it needs to run plus `project`,
    /// so only `project` can make it fail.
    private static func projectArguments(for toolName: String) -> [String: JSONValue] {
        var arguments: [String: JSONValue] = ["project": .string("Other")]
        switch toolName {
        case "memory.search":
            arguments["query"] = .string("release")
        case "memory.get", "memory.archive", "memory.restore":
            arguments["id"] = .string(UUID().uuidString)
        case "memory.write":
            arguments["content"] = .string("Summary: written through the removed project argument.")
        case "memory.update":
            arguments["id"] = .string(UUID().uuidString)
            arguments["content"] = .string("Summary: updated through the removed project argument.")
        default:
            break
        }
        return arguments
    }

    @Test(arguments: MemoryServiceTests.memoryToolNames)
    func everyMemoryToolRejectsTheRemovedProjectArgumentWithoutCreatingAGraph(
        toolName: String
    ) async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        await workspace.withIsolatedSupport {
            let memoryDirectoryURL = workspace.supportDirectoryURL
                .appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true)
            await #expect(throws: MemoryTool.ProjectArgumentError.removed(tool: toolName)) {
                try await MemoryTool.executeAsync(
                    ToolRequest(name: toolName, arguments: Self.projectArguments(for: toolName)),
                    context: MemoryToolContext(
                        graphTarget: .workspace(workspace.workspaceURL),
                        author: "Generic"
                    ),
                    memoryService: MemoryService()
                )
            }
            // Refused before anything is read or written: no graph, not even
            // the memory directory, exists afterwards.
            #expect(!FileManager.default.fileExists(atPath: workspace.graphURL().path))
            #expect(!FileManager.default.fileExists(atPath: memoryDirectoryURL.path))
        }
    }

    @Test
    func removedProjectArgumentErrorTellsTheModelToOmitIt() {
        let error = MemoryTool.ProjectArgumentError.removed(tool: "memory.search")
        #expect(
            error.errorDescription
                == "memory.search does not accept project: reading another project's memory was removed. "
                + "Omit project to use the memory of your working directory."
        )
    }

    @Test
    func nullProjectArgumentIsTreatedAsAbsent() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let written = try await service.writeEntry(
                content: "Summary: a null project reads the working directory's memory.",
                target: .workspace(workspace.workspaceURL),
                author: "Generic"
            )
            let output = try await MemoryTool.executeAsync(
                ToolRequest(name: "memory.read", arguments: ["project": .null]),
                context: MemoryToolContext(
                    graphTarget: .workspace(workspace.workspaceURL),
                    author: "Generic"
                ),
                memoryService: service
            )
            guard case let .object(result)? = output.rawResult,
                  case let .array(entries)? = result["entries"] else {
                Issue.record("Expected a memory.read JSON result with entries.")
                return
            }
            #expect(entries.count == 1)
            #expect(result["project"] == nil)
            #expect(output.text.contains(written.id.uuidString))
        }
    }
}
