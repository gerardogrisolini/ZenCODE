//
//  AgentCreateDelegationFormTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 16/12/26.
//
//  Every session delegates by name and coordinates its own task graph, and
//  every profile can be delegated to, the Assistant (the system profile of the
//  `generic` role) included.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

struct AgentCreateDelegationFormTests {
    private static func defaultProfile(_ role: AgentProfileRole) throws -> AgentProfile {
        try #require(AgentProfileStore.defaultProfiles().first { $0.role == role })
    }

    /// Runs `body` with a UUID-named support directory, removed afterwards.
    private static func withIsolatedSupportDirectory(
        _ body: () async throws -> Void
    ) async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentCreateDelegationFormTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try await AppStorageDirectory.withSupportDirectoryURL(support, operation: body)
    }

    @Test func everySessionDelegatesByNameAndHasTheTaskGraphTools() async throws {
        let catalog = try #require(DirectSubAgentRuntime.toolDescriptors.first { $0.name == "agent.create" })
        // Read as JSON, so a malformed schema fails here.
        let schema = try #require(
            JSONSerialization.jsonObject(with: Data(catalog.inputSchema.utf8)) as? [String: Any]
        )
        let agents = try #require((schema["properties"] as? [String: Any])?["agents"] as? [String: Any])
        let item = try #require(agents["items"] as? [String: Any])
        #expect(Set(try #require(item["properties"] as? [String: Any]).keys)
            == ["profile", "model", "taskID", "prompt", "name", "workingDirectory"])
        #expect(item["required"] as? [String] == ["profile"])

        try await Self.withIsolatedSupportDirectory {
            for profile in [try Self.defaultProfile(.generic), try Self.defaultProfile(.developer)] {
                let executor = DirectToolExecutor(
                    toolExecutionContext: ToolExecutionContext(
                        profileID: profile.id,
                        profileName: profile.name,
                        profileRole: profile.role
                    ),
                    subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
                )
                let descriptors = await executor.descriptors(
                    allowedToolNames: profile.allowedToolNames(),
                    discoversFeatureTools: false
                )
                #expect(descriptors.first { $0.name == "agent.create" } == catalog)
                #expect(Set(descriptors.map(\.name)).isSuperset(
                    of: DirectToolExecutor.delegatedSurfaceOwnerToolNames
                        .union(SubAgentToolGrant.taskReportingToolNames)
                ))
            }
        }
    }

    @Test func theAssistantReadsTheTaskPolicyAndARosterThatListsIt() async throws {
        let assistant = try Self.defaultProfile(.generic)
        let developer = try Self.defaultProfile(.developer)
        try await Self.withIsolatedSupportDirectory {
            let context = AgentSessionComposition.standardPromptSections(
                cwd: "/tmp/project",
                allowedToolNames: assistant.allowedToolNames(),
                selectedAgent: assistant,
                promptFiles: AgentStandalonePromptFiles(
                    agentsSection: nil,
                    projectProfiles: [assistant, developer],
                    catalog: .available(models: [])
                )
            ).dynamicContext
            #expect(context.contains("Task workflow policy:"))
            #expect(context.contains(TaskRecord.collaborationPolicy))
            #expect(context.contains("- \(assistant.displayName) ["))
            #expect(context.contains("- \(developer.displayName) ["))
        }
    }

    @Test func theAssistantIsDelegatedToByName() async throws {
        let assistant = try Self.defaultProfile(.generic)
        try await Self.withIsolatedSupportDirectory {
            let probe = BatchBackendProbe()
            let runtime = DirectSubAgentRuntime(
                contextualBackendFactory: { try probe.makeBackend($0) },
                profileResolver: { DirectSubAgentRuntime.agentProfile(matching: $0, in: [assistant]) },
                modelCatalogProvider: { .available(models: []) },
                coordinatesLiveManifestReads: false,
                parentProfileID: "developer"
            )
            _ = try await runtime.createAgents(
                arguments: ["agents": .array([.object(["profile": .string(assistant.name)])])],
                workingDirectory: FileManager.default.temporaryDirectory,
                parentAllowedToolNames: nil
            )
            #expect(await runtime.snapshots().map(\.profileID) == [assistant.id])
            await runtime.shutdown()
        }
    }

    @Test(arguments: ["coordinator", "profileRole", "profile_role"])
    func aRemovedParameterIsRefusedBeforeTheMissingProfile(_ key: String) async throws {
        let runtime = DirectSubAgentRuntime(
            contextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory,
            profileResolver: { _ in nil },
            modelCatalogProvider: { .available(models: []) },
            coordinatesLiveManifestReads: false
        )
        let item: [String: JSONValue] = ["prompt": .string("Do the work.")]
        let removed: [String: JSONValue] = [key: .string("developer")]
        for arguments in [
            ["agents": .array([.object(item.merging(removed) { $1 })])],
            removed.merging(["agents": .array([.object(item)])]) { $1 },
        ] {
            let error = await #expect(throws: DirectSubAgentRuntimeError.self) {
                _ = try await runtime.createAgents(
                    arguments: arguments,
                    workingDirectory: FileManager.default.temporaryDirectory,
                    parentAllowedToolNames: nil
                )
            }
            #expect(error?.localizedDescription
                == "Invalid argument: \(key) is not supported by agent.create; delegate by name, "
                    + "with profile set to an agent of the roster")
        }
    }
}
