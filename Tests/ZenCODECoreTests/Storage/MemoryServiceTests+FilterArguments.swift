//
//  MemoryServiceTests+FilterArguments.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  The `tags` and `category` arguments of the memory tools: a malformed one is
//  refused before the graph is opened, the ways a client leaves an optional out
//  are accepted.
//

import Foundation
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

extension MemoryServiceTests {
    static let malformedTags: [JSONValue] = [
        .array([.string(" ")]),
        .array([.string("")]),
        .array([.string("release"), .string("\n")]),
        .array([.number(1), .number(2)]),
        .array([.string("release"), .null]),
        .string("release"),
        .number(1),
        .bool(false),
        .object([:]),
    ]

    static let malformedCategories: [JSONValue] = [
        .string("decision"),
        .array([.string("fact")]),
        .number(1),
        .bool(true),
        .object([:]),
    ]

    private static func execute(
        _ name: String,
        _ arguments: [String: JSONValue],
        workspace: MemoryTestWorkspace,
        service: MemoryService = MemoryService()
    ) async throws -> ToolExecutionOutput {
        var arguments = arguments
        switch name {
        case "memory.search":
            arguments["query"] = .string("release")
        case "memory.write":
            arguments["content"] = arguments["content"] ?? .string("Summary: release written.")
        default:
            break
        }
        return try await MemoryTool.executeAsync(
            ToolRequest(name: name, arguments: arguments),
            context: MemoryToolContext(graphTarget: .workspace(workspace.workspaceURL)),
            memoryService: service
        )
    }

    @Test(arguments: ["memory.read", "memory.search", "memory.write"])
    func malformedTagsAndCategoriesAreRefusedWithoutCreatingAGraph(toolName: String) async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        await workspace.withIsolatedSupport {
            for tags in Self.malformedTags {
                await #expect(throws: MemoryTool.ArgumentError.invalidTags(tool: toolName), "\(tags)") {
                    try await Self.execute(toolName, ["tags": tags], workspace: workspace)
                }
            }
            for category in Self.malformedCategories {
                await #expect(throws: MemoryTool.ArgumentError.invalidCategory(tool: toolName), "\(category)") {
                    try await Self.execute(toolName, ["category": category], workspace: workspace)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: workspace.graphURL().path))
        }
    }

    @Test
    func updateWithMalformedTagsLeavesTheEntryUnchanged() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let target = MemoryGraphTarget.workspace(workspace.workspaceURL)
            let entry = try await service.writeEntry(
                content: "Summary: tagged.",
                target: target,
                tags: ["release", "linux"]
            )
            let id = entry.id.uuidString
            let before = try await service.entry(id: id, target: target)
            for tags in Self.malformedTags {
                await #expect(throws: MemoryTool.ArgumentError.invalidTags(tool: "memory.update"), "\(tags)") {
                    try await Self.execute(
                        "memory.update",
                        ["id": .string(id), "content": .string("Summary: changed."), "tags": tags],
                        workspace: workspace,
                        service: service
                    )
                }
            }
            #expect(try await service.entry(id: id, target: target) == before)
        }
    }

    /// Absent and `null` keep the tags, a list replaces them (trimmed,
    /// lowercased, without repetitions), an explicit empty array clears them.
    @Test
    func updateKeepsReplacesOrClearsTags() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let entry = try await service.writeEntry(
                content: "Summary: tagged.",
                target: .workspace(workspace.workspaceURL),
                tags: ["release"]
            )
            let steps: [(tags: JSONValue?, expected: [String])] = [
                (nil, ["release"]),
                (.null, ["release"]),
                (.array([.string(" Linux "), .string("linux"), .string("ci")]), ["linux", "ci"]),
                (.array([]), []),
            ]
            for (index, step) in steps.enumerated() {
                var arguments: [String: JSONValue] = [
                    "id": .string(entry.id.uuidString),
                    "content": .string("Summary: change \(index)."),
                ]
                arguments["tags"] = step.tags
                _ = try await Self.execute("memory.update", arguments, workspace: workspace, service: service)
                let stored = try await service.entry(
                    id: entry.id.uuidString,
                    target: .workspace(workspace.workspaceURL)
                )
                #expect(stored?.tags == step.expected, "\(index)")
            }
        }
    }

    @Test
    func optionalsAClientLeavesOutAreAccepted() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let service = MemoryService()
            let omissions: [[String: JSONValue]] = [
                [:],
                ["tags": .null, "category": .null],
                ["tags": .array([]), "category": .string("")],
                ["category": .string("  ")],
            ]
            for (index, omission) in omissions.enumerated() {
                let content = JSONValue.string("Summary: release number \(index).")
                let written = try await Self.execute(
                    "memory.write",
                    omission.merging(["content": content]) { first, _ in first },
                    workspace: workspace,
                    service: service
                )
                let entry = written.rawResult?.objectValue?["entry"]?.objectValue
                #expect(entry?["category"] == .string("fact"), "\(index)")
                #expect(entry?["tags"] == .array([]), "\(index)")
                for toolName in ["memory.read", "memory.search"] {
                    let output = try await Self.execute(toolName, omission, workspace: workspace, service: service)
                    #expect(output.rawResult?.objectValue?["count"] == .number(Double(index + 1)), "\(toolName) \(index)")
                }
            }
            let corrected = try await Self.execute(
                "memory.write",
                ["content": .string("Summary: another release."), "category": .string(" Correction ")],
                workspace: workspace,
                service: service
            )
            #expect(corrected.rawResult?.objectValue?["entry"]?.objectValue?["category"] == .string("correction"))
        }
    }

    @Test
    func malformedArgumentErrorsNameTheToolAndTheAcceptedValues() throws {
        let tags = try #require(MemoryTool.ArgumentError.invalidTags(tool: "memory.update").errorDescription)
        #expect(tags.hasPrefix("memory.update: tags must be an array of non-blank strings"))
        let category = try #require(MemoryTool.ArgumentError.invalidCategory(tool: "memory.read").errorDescription)
        #expect(category.contains("fact, preference, entity, correction"))
    }
}
