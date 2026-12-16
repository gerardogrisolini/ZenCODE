//
//  AssistantGlobalMemoryTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 16/12/26.
//
//  The Assistant, the system profile of the `generic` role, has one memory in
//  every folder: the global graph under `<support>/memory/global/`. Every
//  other session, custom `generic` profiles included, keeps the graph of its
//  working directory.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

struct AssistantGlobalMemoryTests {
    private static let workingDirectory = URL(fileURLWithPath: "/tmp/AssistantGlobalMemoryTests/project")

    @Test func onlyTheAssistantAddressesTheGlobalGraph() throws {
        let assistantProfile = AgentProfileStore.defaultProfiles().first { $0.isAssistant }
        let assistant = try #require(assistantProfile)
        #expect(MemoryGraphTarget.forSession(agent: assistant, workingDirectory: Self.workingDirectory) == .global)
        #expect(MemoryGraphTarget.forSession(
            profileID: "generic",
            role: .generic,
            workingDirectory: Self.workingDirectory
        ) == .global)

        let workspace = MemoryGraphTarget.workspace(Self.workingDirectory.standardizedFileURL)
        let others: [(String?, AgentProfileRole?)] = [
            ("research-assistant", .generic),
            ("developer", .developer),
            ("generic", .developer),
            (nil, nil),
        ]
        for (profileID, role) in others {
            #expect(MemoryGraphTarget.forSession(
                profileID: profileID,
                role: role,
                workingDirectory: Self.workingDirectory
            ) == workspace)
        }
        #expect(MemoryGraphTarget.forSession(agent: nil, workingDirectory: Self.workingDirectory) == workspace)
    }

    @Test func theAssistantMemoryToolsWriteTheGlobalGraph() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }

        try await workspace.withIsolatedSupport {
            let contexts: [(ToolExecutionContext, writesGlobal: Bool)] = [
                (ToolExecutionContext(profileID: "generic", profileName: "Assistant", profileRole: .generic), true),
                (
                    ToolExecutionContext(
                        profileID: "research-assistant",
                        profileName: "Research Assistant",
                        profileRole: .generic
                    ),
                    false
                ),
            ]
            for (context, writesGlobal) in contexts {
                let executor = DirectToolExecutor(
                    toolExecutionContext: context,
                    subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
                )
                let content = "Summary: \(context.profileName ?? "") remembers the weekly briefing."
                let arguments = ["content": content]
                let json = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
                let result = await executor.execute(
                    sessionID: "session-\(UUID().uuidString)",
                    toolCall: DirectAgentToolCall(
                        id: "call-\(UUID().uuidString)",
                        name: "memory.write",
                        argumentsObject: arguments,
                        argumentsJSON: json
                    ),
                    workingDirectory: workspace.workspaceURL
                )
                #expect(result.status == .completed)

                let expected: MemoryGraphTarget = writesGlobal
                    ? .global
                    : .workspace(workspace.workspaceURL.standardizedFileURL)
                let entries = try await MemoryService().readEntries(
                    target: expected,
                    author: context.profileName,
                    limit: 10
                )
                // `memory.write` prepends its own `Timestamp:` line.
                #expect(entries.contains { $0.content.hasSuffix(content) })
            }
            // The Assistant wrote nothing in the project's graph.
            let projectEntries = try await MemoryService().readEntries(
                target: .workspace(workspace.workspaceURL.standardizedFileURL),
                author: "Assistant",
                limit: 10
            )
            #expect(projectEntries.isEmpty)
        }
    }

    @Test func cleanMemoryListsTheAssistantMemoryAfterTheCurrentProject() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AssistantGlobalMemoryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let current = root.appendingPathComponent("Current", isDirectory: true)
        let directories = [
            ProjectStorageKey.key(forProjectName: "Another"),
            MemoryGraphLocation.globalDirectoryName,
            ProjectStorageKey.key(for: current),
        ]
        for name in directories {
            let directory = support
                .appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true)
                .appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: directory.appendingPathComponent(MemoryGraphLocation.graphFilename))
        }

        let inventory = ZenCODESetupRunner.memoryGraphInventory(
            supportDirectoryURL: support,
            currentWorkspaceURL: current
        )
        #expect(inventory.map(\.isCurrent) == [true, false, false])
        #expect(inventory.map(\.isGlobal) == [false, true, false])
        #expect(ZenCODESetupRunner.memoryGraphMenuItems(inventory)[1].title == "Assistant memory")

        let globalItem = inventory.first { $0.isGlobal }
        let global = try #require(globalItem)
        let actions = ZenCODESetupRunner.memoryCleanupActionItems(for: [global])
        #expect(actions.map(\.value) == [.clean, .deleteFolder])
        #expect(actions.last?.title == "Delete Assistant memory folder")
    }
}
