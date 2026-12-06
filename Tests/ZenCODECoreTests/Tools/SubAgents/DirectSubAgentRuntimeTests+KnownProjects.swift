//
//  DirectSubAgentRuntimeTests+KnownProjects.swift
//  ZenCODE
//
//  `agent.create` from a coordinator that works across projects: the
//  `workingDirectory` of every item names a known project, by name or by
//  absolute path, outside the coordinator's own folder; only a Builder item may
//  omit it; every other coordinator keeps the rule of its own folder.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension DirectSubAgentRuntimeTests {
    private static let projectsProviderID = "custom"

    private static func projectsCatalogSnapshot() -> AgentDelegationCatalogSnapshot {
        .available(
            models: ["fast-model", "deep-model"].map { modelID in
                AgentSettingsModelManifestFactory.remoteAPIModel(
                    title: nil,
                    modelID: modelID,
                    providerID: projectsProviderID,
                    providerName: "Projects Provider",
                    baseURL: "https://projects.example.com/v1",
                    chatEndpoint: .chatCompletions,
                    configuredContextWindowLimit: nil,
                    generationParameterOverrides: nil,
                    thinkingSupport: .effort()
                )
            }
        )
    }

    private static let projectsDeveloper = AgentProfile(
        id: AgentProfileRole.developer.rawValue,
        name: "Developer",
        role: .developer,
        tools: [],
        modelBindings: [AgentModelBinding(id: "fast", modelID: "fast-model", capability: 3)]
    )

    private static let projectsBuilder = AgentProfile(
        id: AgentProfileRole.builder.rawValue,
        name: "Builder",
        role: .builder,
        tools: [],
        modelBindings: [AgentModelBinding(id: "fast", modelID: "fast-model", capability: 3)]
    )

    /// A developer profile that only the projects that select it see.
    private static let projectsSeniorDeveloper = AgentProfile(
        id: "CCCCCCCC-0000-0000-0000-000000000001",
        name: "Senior Developer",
        role: .developer,
        tools: [],
        modelBindings: [AgentModelBinding(id: "deep", modelID: "deep-model", capability: 7)]
    )

    private static func makeProjectsRuntime(
        backend: CapturingSubAgentRuntimeBackend,
        coordinatorRole: AgentProfileRole?,
        recorder: SubAgentFactoryRecorder? = nil
    ) -> DirectSubAgentRuntime {
        let profiles = [projectsDeveloper, projectsBuilder, projectsSeniorDeveloper]
        return DirectSubAgentRuntime(
            contextualBackendFactory: { context in
                recorder?.append(context)
                return backend
            },
            profileResolver: { payload in
                DirectSubAgentRuntime.agentProfile(matching: payload, in: profiles)
            },
            modelCatalogProvider: { projectsCatalogSnapshot() },
            profileCatalogProvider: { profiles },
            parentProfileRole: coordinatorRole
        )
    }

    /// `agent.create` arguments with one item per entry of `workingDirectories`;
    /// `nil` leaves the field out.
    private static func projectItems(
        _ workingDirectories: [String?],
        profileRole: String = "developer"
    ) -> [String: JSONValue] {
        let items = workingDirectories.enumerated().map { index, workingDirectory -> JSONValue in
            var item: [String: JSONValue] = [
                "name": .string("worker-\(index)"),
                "profileRole": .string(profileRole),
                "complexity": .number(2)
            ]
            if let workingDirectory {
                item["workingDirectory"] = .string(workingDirectory)
            }
            return .object(item)
        }
        return ["agents": .array(items)]
    }

    private static func standardizedPath(_ folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    /// The `invalidArgument` message `createAgents` fails with, `nil` when it
    /// succeeds.
    private static func invalidArgumentMessage(
        of runtime: DirectSubAgentRuntime,
        _ arguments: [String: JSONValue],
        coordinator: URL
    ) async throws -> String? {
        do {
            _ = try await runtime.createAgents(
                arguments: arguments,
                workingDirectory: coordinator,
                parentAllowedToolNames: nil
            )
            return nil
        } catch DirectSubAgentRuntimeError.invalidArgument(let message) {
            return message
        }
    }

    // MARK: - By name and by path

    @Test
    func anOrganizerDelegatesToAKnownProjectByName() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("projects/alpha")
            try KnownProjectRegistry.register(workingDirectory: alpha, role: .developer)
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            let output = try await runtime.createAgents(
                arguments: Self.projectItems(["alpha"]),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )

            let session = try #require(await backend.createdSessions().first)
            #expect(session.cwd == Self.standardizedPath(alpha))
            #expect(output.contains("Created 1 delegated sub-agent."))
            // The sub-agent is told which folder it works in.
            let prompt = try #require(session.systemPrompt)
            #expect(prompt.contains(SystemPromptBuilder.workingDirectorySection(path: Self.standardizedPath(alpha))))
            await runtime.shutdown()
        }
    }

    @Test
    func anOrganizerDelegatesToAKnownProjectByAbsolutePathFromAnUnrelatedFolder() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            // The coordinator is nowhere near the project.
            let launch = try environment.folder("somewhere/else/launch")
            let beta = try environment.folder("elsewhere/beta")
            try KnownProjectRegistry.register(workingDirectory: beta, role: .developer)
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            _ = try await runtime.createAgents(
                arguments: Self.projectItems([Self.standardizedPath(beta)]),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )

            let session = try #require(await backend.createdSessions().first)
            #expect(session.cwd == Self.standardizedPath(beta))
            await runtime.shutdown()
        }
    }

    @Test
    func aBatchCanTargetSeveralProjects() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("projects/alpha")
            let beta = try environment.folder("other/beta")
            for folder in [alpha, beta] {
                try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            }
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            _ = try await runtime.createAgents(
                arguments: Self.projectItems(["alpha", Self.standardizedPath(beta)]),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )

            let created = await backend.createdSessions().map(\.cwd)
            #expect(Set(created) == [Self.standardizedPath(alpha), Self.standardizedPath(beta)])
            await runtime.shutdown()
        }
    }

    @Test
    func eachSubAgentResolvesTheRoleAmongTheProfilesOfItsOwnProject() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let plain = try environment.folder("projects/plain")
            let senior = try environment.folder("projects/senior")
            for folder in [plain, senior] {
                try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            }
            try AgentProfileStore.save([
                Self.projectsDeveloper,
                Self.projectsBuilder,
                Self.projectsSeniorDeveloper
            ])
            // Only the second project associates the custom developer.
            try ProjectAgentSelectionStore.save(
                agentIDs: [Self.projectsSeniorDeveloper.id],
                workspaceRootURL: senior
            )
            let backend = CapturingSubAgentRuntimeBackend()
            let recorder = SubAgentFactoryRecorder()
            let runtime = Self.makeProjectsRuntime(
                backend: backend,
                coordinatorRole: .organizer,
                recorder: recorder
            )

            _ = try await runtime.createAgents(
                arguments: Self.projectItems(["plain", "senior"]),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )

            // `projectItems` names the items worker-0 and worker-1, in order.
            let profileIDs = Dictionary(
                uniqueKeysWithValues: recorder.contexts.compactMap { context in
                    context.profile.map { (context.requestedName, $0.id) }
                }
            )
            #expect(profileIDs["worker-0"] == Self.projectsDeveloper.id)
            #expect(profileIDs["worker-1"] == Self.projectsSeniorDeveloper.id)
            #expect(Set(await backend.createdSessions().map(\.cwd)) == [
                Self.standardizedPath(plain),
                Self.standardizedPath(senior)
            ])
            await runtime.shutdown()
        }
    }

    // MARK: - Builder

    @Test
    func aBuilderItemWithoutAWorkingDirectoryWorksInTheCoordinatorFolder() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            _ = try await runtime.createAgents(
                arguments: Self.projectItems([nil], profileRole: "builder"),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )

            let session = try #require(await backend.createdSessions().first)
            #expect(session.cwd == launch.path)
            // An inherited directory is not announced in the sub-agent prompt.
            let prompt = try #require(session.systemPrompt)
            #expect(!prompt.contains(SystemPromptBuilder.workingDirectorySection(path: launch.path)))
            await runtime.shutdown()
        }
    }

    @Test
    func aBuilderItemMayStillNameAKnownProject() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("projects/alpha")
            try KnownProjectRegistry.register(workingDirectory: alpha, role: .developer)
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            _ = try await runtime.createAgents(
                arguments: Self.projectItems(["alpha"], profileRole: "builder"),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )

            #expect(await backend.createdSessions().map(\.cwd) == [Self.standardizedPath(alpha)])
            await runtime.shutdown()
        }
    }

    // MARK: - Errors

    @Test
    func aMissingWorkingDirectoryIsRejectedUnlessTheItemIsABuilder() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)
            let expected = "agent.create workingDirectory is required: pass the name or the absolute "
                + "path of a known project (see Known projects). Only an item with profileRole "
                + "\"builder\" may omit it."

            for missing in [nil, "", "   "] {
                let message = try await Self.invalidArgumentMessage(
                    of: runtime,
                    Self.projectItems([missing]),
                    coordinator: launch
                )
                #expect(message == expected, "\(String(describing: missing))")
            }
            #expect(await backend.createdSessions().isEmpty)
            await runtime.shutdown()
        }
    }

    @Test
    func anUnknownProjectIsRejectedWithAClearMessage() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            // A folder next to the coordinator that no session was opened in.
            try environment.folder("launch/sibling")
            let stranger = try environment.folder("elsewhere/stranger")
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            for value in ["ghost", "sibling", Self.standardizedPath(stranger)] {
                let message = try await Self.invalidArgumentMessage(
                    of: runtime,
                    Self.projectItems([value]),
                    coordinator: launch
                )
                #expect(message == "agent.create workingDirectory: '\(value)' is not a known project. "
                    + "Use the name or the absolute path of a folder in which a ZenCODE session "
                    + "was opened.", "\(value)")
            }
            #expect(await backend.createdSessions().isEmpty)
            await runtime.shutdown()
        }
    }

    @Test
    func aRelativePathIsRejected() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("launch/alpha")
            try KnownProjectRegistry.register(workingDirectory: alpha, role: .developer)
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            // `alpha` is known and inside the coordinator's folder, but only
            // its name or its absolute path name it.
            for value in ["./alpha", "launch/alpha", "../launch/alpha", "alpha/"] {
                let message = try await Self.invalidArgumentMessage(
                    of: runtime,
                    Self.projectItems([value]),
                    coordinator: launch
                )
                #expect(message?.hasPrefix("agent.create workingDirectory: '\(value)' is not a known project.") == true, "\(value)")
            }
            #expect(await backend.createdSessions().isEmpty)
            await runtime.shutdown()
        }
    }

    @Test
    func projectsThatShareANameAreRejectedUntilTheAbsolutePathIsGiven() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let first = try environment.folder("one/shared")
            let second = try environment.folder("two/shared")
            for folder in [first, second] {
                try KnownProjectRegistry.register(workingDirectory: folder, role: .developer)
            }
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            let message = try await Self.invalidArgumentMessage(
                of: runtime,
                Self.projectItems(["shared"]),
                coordinator: launch
            )
            let paths = [first, second].map(Self.standardizedPath).sorted()
            #expect(message == "agent.create workingDirectory: 'shared' matches more than one known "
                + "project: \(paths.joined(separator: ", ")). Use the absolute path of the one you mean.")
            #expect(await backend.createdSessions().isEmpty)

            _ = try await runtime.createAgents(
                arguments: Self.projectItems([Self.standardizedPath(second)]),
                workingDirectory: launch,
                parentAllowedToolNames: nil
            )
            #expect(await backend.createdSessions().map(\.cwd) == [Self.standardizedPath(second)])
            await runtime.shutdown()
        }
    }

    @Test
    func aFailingItemCreatesNoSessionAtAll() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let alpha = try environment.folder("projects/alpha")
            try KnownProjectRegistry.register(workingDirectory: alpha, role: .developer)
            let backend = CapturingSubAgentRuntimeBackend()
            let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: .organizer)

            // The first item is valid, the second is not, and so is a batch
            // whose last item has no folder.
            for batch: [String?] in [["alpha", "ghost"], ["alpha", nil]] {
                let message = try await Self.invalidArgumentMessage(
                    of: runtime,
                    Self.projectItems(batch),
                    coordinator: launch
                )
                #expect(message != nil, "\(batch)")
            }

            #expect(await backend.createdSessions().isEmpty)
            #expect(await runtime.snapshots().isEmpty)
            await runtime.shutdown()
        }
    }

    // MARK: - Every other coordinator

    @Test
    func aCoordinatorThatDoesNotWorkAcrossProjectsKeepsTheRuleOfItsOwnFolder() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            let launch = try environment.folder("launch")
            let inside = try environment.folder("launch/inside")
            let known = try environment.folder("projects/known")
            try KnownProjectRegistry.register(workingDirectory: known, role: .developer)
            let roles: [AgentProfileRole?] = [nil] + AgentProfileRole.allCases.filter { !$0.worksAcrossProjects }

            for role in roles {
                let backend = CapturingSubAgentRuntimeBackend()
                let runtime = Self.makeProjectsRuntime(backend: backend, coordinatorRole: role)
                let label = role?.rawValue ?? "no role"

                // A known project outside the coordinator's folder, by name or
                // by path, is outside the rule of its own folder.
                for value in ["known", Self.standardizedPath(known)] {
                    let message = try await Self.invalidArgumentMessage(
                        of: runtime,
                        Self.projectItems([value]),
                        coordinator: launch
                    )
                    #expect(message == "agent.create workingDirectory must be an existing directory "
                        + "inside \(launch.standardizedFileURL.path): \(value)", "\(label) \(value)")
                }

                // A folder inside it works, as ever, and omitting it inherits.
                _ = try await runtime.createAgents(
                    arguments: Self.projectItems(["inside", nil]),
                    workingDirectory: launch,
                    parentAllowedToolNames: nil
                )
                let created = await backend.createdSessions().map(\.cwd)
                #expect(Set(created) == [Self.standardizedPath(inside), launch.path], "\(label)")
                await runtime.shutdown()
            }
        }
    }
}
