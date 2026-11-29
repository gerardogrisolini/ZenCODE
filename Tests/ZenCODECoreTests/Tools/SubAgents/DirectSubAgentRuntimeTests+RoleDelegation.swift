import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    private static let roleProviderID = "custom"

    private static func roleCatalogSnapshot(
        _ modelIDs: [String]
    ) -> AgentDelegationCatalogSnapshot {
        .available(
            models: modelIDs.map { modelID in
                AgentSettingsModelManifestFactory.remoteAPIModel(
                    title: nil,
                    modelID: modelID,
                    providerID: roleProviderID,
                    providerName: "Role Provider",
                    baseURL: "https://roles.example.com/v1",
                    chatEndpoint: .chatCompletions,
                    configuredContextWindowLimit: nil,
                    generationParameterOverrides: nil,
                    thinkingSupport: .effort()
                )
            }
        )
    }

    /// System developer profile with a low-capability binding.
    private static let systemDeveloper = AgentProfile(
        id: AgentProfileRole.developer.rawValue,
        name: "Developer",
        role: .developer,
        tools: [],
        modelBindings: [AgentModelBinding(id: "fast", modelID: "fast-model", capability: 3)]
    )

    /// Custom developer profile with a high-capability binding.
    private static let seniorDeveloper = AgentProfile(
        id: "BBBBBBBB-0000-0000-0000-000000000001",
        name: "Senior Developer",
        role: .developer,
        tools: [],
        modelBindings: [AgentModelBinding(id: "deep", modelID: "deep-model", capability: 7)]
    )

    private static let roleModels = ["fast-model", "deep-model"]

    private static func makeRoleRuntime(
        backend: CapturingSubAgentRuntimeBackend,
        profiles: [AgentProfile],
        models: [String] = roleModels,
        recorder: SubAgentFactoryRecorder? = nil
    ) -> DirectSubAgentRuntime {
        DirectSubAgentRuntime(
            contextualBackendFactory: { context in
                recorder?.append(context)
                return backend
            },
            profileResolver: { payload in
                DirectSubAgentRuntime.agentProfile(matching: payload, in: profiles)
            },
            modelCatalogProvider: { Self.roleCatalogSnapshot(models) },
            profileCatalogProvider: { profiles }
        )
    }

    private static func agentItem(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        var item: [String: JSONValue] = ["name": .string("worker")]
        item.merge(fields) { $1 }
        return ["agents": .array([.object(item)])]
    }

    // MARK: - Binding selection

    @Test
    func profileRoleSelectsTheLowestSufficientCapabilityOrTheHighestWithAGap() async throws {
        try await ProjectAgentSelectionTestSupport.withTemporaryProjectAsync { _, workspace in
            let profiles = [Self.systemDeveloper, Self.seniorDeveloper]
            try ProjectAgentSelectionStore.save(
                agentIDs: profiles.map(\.id),
                workspaceRootURL: workspace
            )
            let cases: [(complexity: Int, profile: AgentProfile, binding: String, capability: Int)] = [
                (5, Self.seniorDeveloper, "deep", 7),
                (2, Self.systemDeveloper, "fast", 3),
                (9, Self.seniorDeveloper, "deep", 7),
            ]
            for testCase in cases {
                let backend = CapturingSubAgentRuntimeBackend()
                let recorder = SubAgentFactoryRecorder()
                let runtime = Self.makeRoleRuntime(
                    backend: backend,
                    profiles: profiles,
                    recorder: recorder
                )

                let output = try await runtime.createAgents(
                    arguments: Self.agentItem([
                        "profileRole": .string("developer"),
                        "complexity": .number(Double(testCase.complexity)),
                    ]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )

                let context = try #require(recorder.contexts.first)
                #expect(context.profile == testCase.profile)
                #expect(context.modelBinding?.id == testCase.binding)
                #expect(context.modelBinding?.capability == testCase.capability)
                #expect(context.modelSelection != nil)
                #expect(output.contains(
                    "Resolved profileRole \"developer\" for agent \"worker\" "
                        + "(complexity \(testCase.complexity)) to profile "
                        + "\"\(testCase.profile.displayName)\" with model "
                        + "binding:\(testCase.binding) (capability \(testCase.capability)/10)."
                ))
                let gap = testCase.complexity - testCase.capability
                #expect(
                    output.contains("Warning: capability gap of \(gap);") == (gap > 0)
                )
                let snapshot = try #require(await runtime.snapshots().first)
                #expect(snapshot.profileID == testCase.profile.id)
                #expect(snapshot.profileRole == .developer)
                await runtime.shutdown()
            }
        }
    }

    @Test
    func profileRoleNotVisibleToTheProjectIsRejected() async throws {
        try await ProjectAgentSelectionTestSupport.withTemporaryProjectAsync { _, workspace in
            // The saved selection excludes every developer profile.
            try ProjectAgentSelectionStore.save(
                agentIDs: [ProjectAgentSelectionTestSupport.reviewer.id],
                workspaceRootURL: workspace
            )
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeRoleRuntime(
                backend: backend,
                profiles: [Self.systemDeveloper, Self.seniorDeveloper, ProjectAgentSelectionTestSupport.reviewer]
            )

            do {
                _ = try await runtime.createAgents(
                    arguments: Self.agentItem([
                        "profileRole": .string("developer"),
                        "complexity": .number(5),
                    ]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
                Issue.record("Expected a role outside the project selection to be rejected.")
            } catch let DirectSubAgentRuntimeError.agentProfileRoleNotAvailableForProject(role, path) {
                #expect(role == .developer)
                #expect(path == workspace.standardizedFileURL.path)
                let message = DirectSubAgentRuntimeError
                    .agentProfileRoleNotAvailableForProject(role, path)
                    .errorDescription
                // Addressed to the model, unlike the operator-facing TUI message.
                #expect(message == "No agent profile with the developer role is associated with "
                    + "this project (\(path)), so it cannot be delegated to; the operator can "
                    + "associate one using /agents.")
                #expect(message != AgentProfileStore.roleUnavailableForProjectMessage(.developer)
                    + " Project: \(path).")
            }
            #expect(await backend.createdSessions().isEmpty)
            await runtime.shutdown()
        }
    }

    // MARK: - Working directory

    @Test
    func workingDirectoryOutsideTheCoordinatorDirectoryOrMissingIsRejected() async throws {
        try await ProjectAgentSelectionTestSupport.withTemporaryProjectAsync { support, workspace in
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeRoleRuntime(backend: backend, profiles: [Self.systemDeveloper])
            let file = workspace.appendingPathComponent("file.txt")
            try Data("x".utf8).write(to: file)
            // A symlink inside the coordinator directory that leads outside it.
            try FileManager.default.createSymbolicLink(
                atPath: workspace.appendingPathComponent("escape").path,
                withDestinationPath: support.path
            )
            for value in ["missing", "..", support.path, "/", "file.txt", "escape", "escape/"] {
                do {
                    _ = try await runtime.createAgents(
                        arguments: Self.agentItem([
                            "profile": .string("Developer"),
                            "model": .string("binding:fast"),
                            "workingDirectory": .string(value),
                        ]),
                        workingDirectory: workspace,
                        parentAllowedToolNames: nil
                    )
                    Issue.record("Expected workingDirectory \(value) to be rejected.")
                } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
                    // The root is the path the coordinator knows, not its resolved form.
                    #expect(message == "agent.create workingDirectory must be an existing "
                        + "directory inside \(workspace.standardizedFileURL.path): \(value)")
                }
            }
            #expect(await backend.createdSessions().isEmpty)
            await runtime.shutdown()
        }
    }

    @Test
    func projectSelectionIsEvaluatedOnTheResolvedWorkingDirectory() async throws {
        try await ProjectAgentSelectionTestSupport.withTemporaryProjectAsync { _, workspace in
            let subdirectory = workspace.appendingPathComponent("package", isDirectory: true)
            try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
            let senior = Self.seniorDeveloper
            // Only the subdirectory's project associates the custom profile and
            // excludes the system one; the coordinator directory has no selection.
            try ProjectAgentSelectionStore.save(
                agentIDs: [senior.id],
                workspaceRootURL: subdirectory
            )
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeRoleRuntime(
                backend: backend,
                profiles: [Self.systemDeveloper, senior]
            )

            _ = try await runtime.createAgents(
                arguments: Self.agentItem([
                    "profile": .string("Senior Developer"),
                    "model": .string("binding:deep"),
                    "workingDirectory": .string("package"),
                ]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            let roleOutput = try await runtime.createAgents(
                arguments: Self.agentItem([
                    "profileRole": .string("developer"),
                    "complexity": .number(2),
                    "workingDirectory": .string("package"),
                ]),
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            #expect(roleOutput.contains("to profile \"Senior Developer\""))

            do {
                _ = try await runtime.createAgents(
                    arguments: Self.agentItem([
                        "profile": .string("Senior Developer"),
                        "model": .string("binding:deep"),
                    ]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
                Issue.record("Expected the coordinator directory to keep system-only visibility.")
            } catch let DirectSubAgentRuntimeError.agentProfileNotAssociatedWithProject(reference, path) {
                #expect(reference == "Senior Developer")
                #expect(path == workspace.standardizedFileURL.path)
            }
            do {
                _ = try await runtime.createAgents(
                    arguments: Self.agentItem([
                        "profile": .string("Developer"),
                        "model": .string("binding:fast"),
                        "workingDirectory": .string("package"),
                    ]),
                    workingDirectory: workspace,
                    parentAllowedToolNames: nil
                )
                Issue.record("Expected the subdirectory selection to exclude the system profile.")
            } catch let DirectSubAgentRuntimeError.agentProfileNotAssociatedWithProject(reference, path) {
                #expect(reference == "Developer")
                #expect(path == subdirectory.standardizedFileURL.path)
            }

            #expect(await backend.createdSessions().count == 2)
            await runtime.shutdown()
        }
    }
}
