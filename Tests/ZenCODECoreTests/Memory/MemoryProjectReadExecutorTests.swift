//
//  MemoryProjectReadExecutorTests.swift
//  ZenCODECoreTests
//
//  End to end through `DirectToolExecutor`: the agents that work in a project
//  write its memory, the Organizer reads it from above with `project`, and the
//  same argument from any other role, or on a tool that writes, is refused.
//

import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryProjectReadExecutorTests {
    private static func executor(role: AgentProfileRole, name: String) -> DirectToolExecutor {
        DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolExecutionContext: ToolExecutionContext(profileName: name, profileRole: role),
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    private static func call(_ name: String, _ arguments: [String: JSONValue]) -> DirectAgentToolCall {
        DirectAgentToolCall(
            id: UUID().uuidString,
            name: name,
            argumentsObject: arguments.mapValues(\.jsonObject),
            argumentsJSON: "{}"
        )
    }

    /// The result of `tool` run by a session of `role`, named `name`, in `folder`.
    @discardableResult
    private static func run(
        _ tool: String,
        _ arguments: [String: JSONValue],
        role: AgentProfileRole,
        name: String,
        in folder: URL,
        allowedToolNames: Set<String>? = nil
    ) async -> DirectAgentToolResult {
        let executor = executor(role: role, name: name)
        let result = await executor.execute(
            sessionID: "session-\(UUID().uuidString)",
            toolCall: call(tool, arguments),
            workingDirectory: folder,
            allowedToolNames: allowedToolNames
        )
        await executor.shutdown()
        return result
    }

    @Test
    func theOrganizerReadsTheGraphOfARegisteredProjectWrittenByDeveloper() async throws {
        try await MemoryProjectFixture.run { project in
            let launch = try project.environment.folder("launch")
            // The agents that work in the project write its memory, in their name.
            let written = await Self.run(
                "memory.write",
                ["content": .string("Summary: the billing pipeline deploys canary builds.")],
                role: .developer,
                name: "Developer",
                in: project.folder
            )
            let reviewed = await Self.run(
                "memory.write",
                ["content": .string("Summary: the review checklist covers invoices.")],
                role: .reviewer,
                name: "Reviewer",
                in: project.folder
            )
            #expect(written.status == .completed)
            #expect(reviewed.status == .completed)
            let graphBefore = try Data(contentsOf: project.graphURL)

            // The Organizer works above the projects: its folder is not one.
            let read = await Self.run(
                "memory.read",
                ["project": .string(project.name)],
                role: .organizer,
                name: "Organizer",
                in: launch
            )
            let search = await Self.run(
                "memory.search",
                ["project": .string(project.path), "query": .string("invoices")],
                role: .organizer,
                name: "Organizer",
                in: launch
            )

            #expect(read.status == .completed)
            #expect(read.output.hasPrefix("Memory of project \(project.name) (\(project.path)): read-only, entries of all authors."))
            #expect(read.output.contains("billing pipeline deploys canary builds"))
            #expect(read.output.contains("review checklist covers invoices"))
            #expect(read.output.contains("Author: Developer"))
            #expect(read.output.contains("Author: Reviewer"))
            #expect(search.status == .completed)
            #expect(search.output.contains("review checklist covers invoices"))
            #expect(!search.output.contains("canary"))
            // The read changed nothing in the graph.
            #expect(try Data(contentsOf: project.graphURL) == graphBefore)

            // Without `project` the Organizer reads its own journal, which holds
            // nothing of the project.
            let own = await Self.run("memory.read", [:], role: .organizer, name: "Organizer", in: launch)
            #expect(own.status == .completed)
            #expect(own.output.contains("No memory entries matched."))
            #expect(!own.output.contains("canary"))
        }
    }

    @Test
    func theSameArgumentFromAnyOtherRoleIsRefused() async throws {
        try await MemoryProjectFixture.run { project in
            await Self.run(
                "memory.write",
                ["content": .string("Summary: the billing pipeline deploys canary builds.")],
                role: .developer,
                name: "Developer",
                in: project.folder
            )

            for role in AgentProfileRole.allCases where !role.worksAcrossProjects {
                for (tool, arguments) in [
                    ("memory.read", ["project": JSONValue.string(project.name)]),
                    ("memory.search", ["project": .string(project.name), "query": .string("canary")]),
                    ("memory.get", ["project": .string(project.name), "id": .string(UUID().uuidString)]),
                ] as [(String, [String: JSONValue])] {
                    let result = await Self.run(tool, arguments, role: role, name: role.title, in: project.folder)

                    #expect(result.status == .failed, "\(role) \(tool)")
                    #expect(
                        result.output == "Tool error: \(tool) project: the project argument is only available "
                            + "to the Organizer. Omit it to use the memory of your own project.",
                        "\(role) \(tool)"
                    )
                }
            }
        }
    }

    @Test
    func theOrganizerCannotWriteAProjectAndItsOwnJournalStaysTheTargetOfItsWrites() async throws {
        try await MemoryProjectFixture.run { project in
            let launch = try project.environment.folder("launch")
            await Self.run(
                "memory.write",
                ["content": .string("Summary: the billing pipeline deploys canary builds.")],
                role: .developer,
                name: "Developer",
                in: project.folder
            )
            let before = try TreeSnapshot(project.environment.support)

            let refused = await Self.run(
                "memory.write",
                ["project": .string(project.name), "content": .string("Summary: the Organizer writes here.")],
                role: .organizer,
                name: "Organizer",
                in: launch
            )

            #expect(refused.status == .failed)
            #expect(
                refused.output == "Tool error: memory.write does not accept project: the memory of another "
                    + "project is read-only. Omit project to change your own memory."
            )
            #expect(try TreeSnapshot(project.environment.support) == before)

            // Without `project` the write goes to the journal, never the project.
            let accepted = await Self.run(
                "memory.write",
                ["content": .string("Summary: the user prefers morning meetings.")],
                role: .organizer,
                name: "Organizer",
                in: launch
            )
            #expect(accepted.status == .completed)
            let globalGraph = MemoryGraphLocation.globalGraphURL()
            #expect(FileManager.default.fileExists(atPath: globalGraph.path))
            #expect(try String(contentsOf: project.graphURL, encoding: .utf8).contains("morning meetings") == false)
            #expect(try String(contentsOf: globalGraph, encoding: .utf8).contains("morning meetings"))
        }
    }

    @Test
    func aReadOnlyGrantOfTheMemoryToolsIsEnoughToReadAProject() async throws {
        try await MemoryProjectFixture.run { project in
            let launch = try project.environment.folder("launch")
            await Self.run(
                "memory.write",
                ["content": .string("Summary: the billing pipeline deploys canary builds.")],
                role: .developer,
                name: "Developer",
                in: project.folder
            )
            let grant: Set<String> = ["memory.read", "memory.search", "memory.get"]

            let read = await Self.run(
                "memory.read",
                ["project": .string(project.name)],
                role: .organizer,
                name: "Organizer",
                in: launch,
                allowedToolNames: grant
            )
            let write = await Self.run(
                "memory.write",
                ["content": .string("Summary: not allowed.")],
                role: .organizer,
                name: "Organizer",
                in: launch,
                allowedToolNames: grant
            )

            #expect(read.status == .completed)
            #expect(read.output.contains("canary"))
            #expect(write.status != .completed)
        }
    }
}
