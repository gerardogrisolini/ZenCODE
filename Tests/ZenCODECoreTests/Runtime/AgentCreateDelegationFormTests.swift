//
//  AgentCreateDelegationFormTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 16/12/26.
//
//  The form of `agent.create` follows the profile of the session that
//  delegates: the Assistant (the system profile of the `generic` role) creates
//  only its delegated coordinator, by role, coordinates no task graph, and is
//  never delegated to; every other session, custom `generic` profiles and the
//  delegated coordinator included, delegates by name.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

struct AgentCreateDelegationFormTests {
    private typealias Payload = DirectSubAgentRuntime.RequestedAgentPayload

    private static let assistant = AgentProfileStore.defaultProfiles().first { $0.isAssistant }
    private static let customGeneric = AgentProfile(
        id: "research-assistant",
        name: "Research Assistant",
        role: .generic,
        tools: ["sub-agents"]
    )

    /// The properties of an `agents` item, and the `profileRole` enum when the
    /// item has one, read from the schema as JSON so a malformed schema fails
    /// here.
    private static func itemSchema(
        _ descriptor: DirectToolDescriptor
    ) throws -> (properties: Set<String>, required: Set<String>, roles: [String]?) {
        let object = try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8))
        let schema = try #require(object as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let agents = try #require(properties["agents"] as? [String: Any])
        let items = try #require(agents["items"] as? [String: Any])
        let itemProperties = try #require(items["properties"] as? [String: [String: Any]])
        return (
            Set(itemProperties.keys),
            Set(items["required"] as? [String] ?? []),
            itemProperties["profileRole"]?["enum"] as? [String]
        )
    }

    private static func catalogCreateDescriptor() throws -> DirectToolDescriptor {
        try #require(DirectSubAgentRuntime.toolDescriptors.first { $0.name == "agent.create" })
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

    // MARK: - Identity

    @Test func theAssistantIsTheSystemProfileOfTheGenericRole() throws {
        let assistant = try #require(Self.assistant)
        #expect(assistant.id == AgentProfileRole.generic.rawValue)
        #expect(!Self.customGeneric.isAssistant)
        #expect(AgentProfileStore.defaultProfiles().filter(\.isAssistant).count == 1)
        #expect(ToolExecutionContext(profileID: "generic", profileRole: .generic).isAssistant)
        #expect(!ToolExecutionContext(profileID: "research-assistant", profileRole: .generic).isAssistant)
        #expect(!ToolExecutionContext(profileID: "generic", profileRole: .developer).isAssistant)
    }

    // MARK: - Descriptors

    @Test func everySessionButTheAssistantDelegatesByName() throws {
        let catalog = try Self.catalogCreateDescriptor()
        let schema = try Self.itemSchema(catalog)
        #expect(schema.properties == ["profile", "model", "taskID", "prompt", "name", "workingDirectory"])
        #expect(schema.required == ["profile"])
        #expect(DirectToolExecutor.descriptor(catalog, isAssistantRootSession: false) == catalog)
    }

    @Test func theAssistantCreatesOnlyItsDelegatedCoordinator() throws {
        let catalog = try Self.catalogCreateDescriptor()
        let descriptor = DirectToolExecutor.descriptor(catalog, isAssistantRootSession: true)
        #expect(descriptor == DirectSubAgentRuntime.delegatedCoordinatorCreateDescriptor)
        #expect(descriptor.name == catalog.name)
        #expect(descriptor.presentation == catalog.presentation)

        let schema = try Self.itemSchema(descriptor)
        #expect(schema.properties == ["coordinator", "profileRole", "prompt", "name", "workingDirectory"])
        #expect(schema.required == ["coordinator", "profileRole", "prompt"])
        let roles = try #require(schema.roles)
        #expect(roles == AgentProfileRole.allCases.map(\.rawValue))
    }

    @Test func otherToolsAreTheSameForTheAssistant() {
        for descriptor in DirectSubAgentRuntime.toolDescriptors where descriptor.name != "agent.create" {
            #expect(DirectToolExecutor.descriptor(descriptor, isAssistantRootSession: true) == descriptor)
        }
    }

    // MARK: - Runtime validation

    private static func coordinator(
        profileReference: String? = nil,
        modelID: String? = nil,
        profileRole: AgentProfileRole? = .developer,
        coordinator: Bool = true
    ) -> Payload {
        Payload(
            name: "project",
            profileReference: profileReference,
            prompt: "Do the work.",
            modelID: modelID,
            workingDirectory: "Project",
            profileRole: profileRole,
            coordinator: coordinator
        )
    }

    @Test func theAssistantAcceptsOnlyTheDelegatedCoordinatorByRole() throws {
        // Any role, `generic` included, can be the delegated coordinator.
        for role in AgentProfileRole.allCases {
            try DirectSubAgentRuntime.validateDelegationForm(
                [Self.coordinator(profileRole: role)],
                createsDelegatedCoordinatorOnly: true
            )
        }

        let refused: [Payload] = [
            // An ordinary sub-agent, by name.
            Payload(name: "dev", profileReference: "Developer"),
            // By role, but not as the delegated coordinator.
            Self.coordinator(coordinator: false),
            // The delegated coordinator by name, or with a model.
            Self.coordinator(profileReference: "Developer", profileRole: nil),
            Self.coordinator(modelID: "binding:claude:claude-opus-5-5"),
        ]
        for payload in refused {
            #expect(throws: DirectSubAgentRuntimeError.self) {
                try DirectSubAgentRuntime.validateDelegationForm(
                    [payload],
                    createsDelegatedCoordinatorOnly: true
                )
            }
        }
    }

    @Test func aComplexityStillSentByTheAssistantIsIgnored() throws {
        let payloads = try DirectSubAgentRuntime.requestedAgentPayloads(from: [
            "agents": .array([.object([
                "coordinator": .bool(true),
                "profileRole": .string("developer"),
                "complexity": .number(6),
                "prompt": .string("Do the work."),
            ])]),
        ])
        try DirectSubAgentRuntime.validateDelegationForm(
            payloads,
            createsDelegatedCoordinatorOnly: true
        )
        #expect(payloads.count == 1)
        #expect(payloads[0].profileRole == .developer)
        #expect(payloads[0].isCoordinator)
    }

    @Test func everyOtherSessionAcceptsOnlyItemsByName() throws {
        try DirectSubAgentRuntime.validateDelegationForm(
            [
                Payload(name: "dev", profileReference: "Developer", taskID: "task-1"),
                Payload(
                    name: "review",
                    profileReference: "Reviewer",
                    modelID: "binding:claude:claude-opus-5-5",
                    workingDirectory: "Sources"
                ),
            ],
            createsDelegatedCoordinatorOnly: false
        )

        let refused: [Payload] = [
            Payload(name: "dev", profileRole: .developer),
            Self.coordinator(),
            Self.coordinator(profileReference: "Developer", profileRole: nil),
        ]
        for payload in refused {
            #expect(throws: DirectSubAgentRuntimeError.self) {
                try DirectSubAgentRuntime.validateDelegationForm(
                    [payload],
                    createsDelegatedCoordinatorOnly: false
                )
            }
        }
    }

    @Test func aGenericRoleResolvesAmongTheCustomGenericProfilesOnly() throws {
        let assistant = try #require(Self.assistant)
        let selection: Set<String> = ["generic", "research-assistant"]
        let resolution = try DirectSubAgentRuntime.resolvingProfileRole(
            for: Self.coordinator(profileRole: .generic),
            role: .generic,
            profiles: [assistant, Self.customGeneric],
            projectSelection: selection,
            projectPath: "/tmp/project",
            snapshot: .available(models: [])
        )
        #expect(resolution.profile.id == Self.customGeneric.id)

        #expect(throws: DirectSubAgentRuntimeError.self) {
            try DirectSubAgentRuntime.resolvingProfileRole(
                for: Self.coordinator(profileRole: .generic),
                role: .generic,
                profiles: [assistant],
                projectSelection: selection,
                projectPath: "/tmp/project",
                snapshot: .available(models: [])
            )
        }
    }

    @Test func theDelegatedCoordinatorOpensTheModelOfItsProfileAsZenDoesAtLaunch() throws {
        let models = ["haiku", "opus", "fable"].map {
            AgentSettingsModelManifest(
                id: "claude:\($0)",
                kind: .remoteAPI,
                modelID: $0,
                provider: AgentRemoteProvider(id: "claude", modelID: $0)
            )
        }
        let bindings = [
            AgentModelBinding(id: "dev-haiku", modelID: "claude:haiku", capability: 3),
            AgentModelBinding(id: "dev-opus", modelID: "claude:opus", capability: 8),
            AgentModelBinding(id: "dev-fable", modelID: "claude:fable", capability: 10),
        ]
        func developer(id: String, defaultBindingID: String) -> AgentProfile {
            AgentProfile(
                id: id,
                name: id,
                role: .developer,
                tools: ["sub-agents"],
                modelBindings: bindings,
                defaultModelBindingID: defaultBindingID
            )
        }
        let custom = developer(id: "fast-developer", defaultBindingID: "dev-haiku")
        let system = developer(id: "developer", defaultBindingID: "dev-opus")

        // The role's system profile wins over a custom one listed first, and
        // runs on its default binding, neither the cheapest nor the strongest.
        let resolution = try DirectSubAgentRuntime.resolvingProfileRole(
            for: Self.coordinator(),
            role: .developer,
            profiles: [custom, system],
            projectSelection: ["fast-developer", "developer"],
            projectPath: "/tmp/project",
            snapshot: .available(models: models)
        )
        #expect(resolution.profile.id == "developer")
        #expect(resolution.payload.modelBinding?.id == "dev-opus")
        #expect(resolution.payload.modelSelection?.modelID == "opus")
        #expect(resolution.note.contains("default model binding:dev-opus"))

        // Without the system profile, the custom one runs on its own default.
        let customResolution = try DirectSubAgentRuntime.resolvingProfileRole(
            for: Self.coordinator(),
            role: .developer,
            profiles: [custom],
            projectSelection: ["fast-developer"],
            projectPath: "/tmp/project",
            snapshot: .available(models: models)
        )
        #expect(customResolution.profile.id == "fast-developer")
        #expect(customResolution.payload.modelBinding?.id == "dev-haiku")

        // A default binding that no longer resolves falls back to the last used
        // model, as at launch, never to another binding of the profile.
        let lastUsed = AgentDelegationCatalogSnapshot.catalogOnly(AgentSettingsManifest(
            models: models.filter { $0.modelID != "opus" },
            selectedModelID: "claude:fable"
        ))
        let fallback = try DirectSubAgentRuntime.resolvingProfileRole(
            for: Self.coordinator(),
            role: .developer,
            profiles: [system],
            projectSelection: ["developer"],
            projectPath: "/tmp/project",
            snapshot: lastUsed
        )
        #expect(fallback.payload.modelBinding?.modelID == "claude:fable")
        #expect(fallback.payload.modelSelection?.modelID == "fable")
        #expect(fallback.note.contains("the last used model claude:fable"))

        // A profile without bindings opens the last used model too.
        let unbound = AgentProfile(id: "developer", name: "developer", role: .developer, tools: ["sub-agents"])
        let unboundResolution = try DirectSubAgentRuntime.resolvingProfileRole(
            for: Self.coordinator(),
            role: .developer,
            profiles: [unbound],
            projectSelection: ["developer"],
            projectPath: "/tmp/project",
            snapshot: lastUsed
        )
        #expect(unboundResolution.payload.modelSelection?.modelID == "fable")

        // With nothing to open, it inherits the main session model, no error.
        let inherited = try DirectSubAgentRuntime.resolvingProfileRole(
            for: Self.coordinator(),
            role: .developer,
            profiles: [unbound],
            projectSelection: ["developer"],
            projectPath: "/tmp/project",
            snapshot: .available(models: models)
        )
        #expect(inherited.profile.id == "developer")
        #expect(inherited.payload.modelBinding == nil)
        #expect(inherited.payload.modelSelection == nil)
        #expect(inherited.note.contains("inheriting the main session model"))
    }

    @Test func noSessionDelegatesToTheAssistantByName() async throws {
        let assistant = try #require(Self.assistant)
        try await Self.withIsolatedSupportDirectory {
            let runtime = DirectSubAgentRuntime(
                contextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory,
                profileResolver: { _ in assistant },
                modelCatalogProvider: { .available(models: []) },
                coordinatesLiveManifestReads: false,
                parentProfileID: "developer",
                parentProfileRole: .developer
            )
            let arguments: [String: JSONValue] = [
                "agents": .array([.object([
                    "name": .string("assistant"),
                    "profile": .string(assistant.name),
                ])]),
            ]
            let error = await #expect(throws: DirectSubAgentRuntimeError.self) {
                _ = try await runtime.createAgents(
                    arguments: arguments,
                    workingDirectory: FileManager.default.temporaryDirectory,
                    parentAllowedToolNames: nil
                )
            }
            #expect(error?.errorDescription?.contains("cannot delegate to the Assistant") == true)
        }
    }

    // MARK: - Tool surface

    @Test func onlyTheAssistantRootLosesTheTaskGraphTools() async throws {
        try await Self.withIsolatedSupportDirectory {
            let catalog = try Self.catalogCreateDescriptor()
            let contexts: [(ToolExecutionContext, isAssistantRoot: Bool)] = [
                (ToolExecutionContext(profileID: "generic", profileRole: .generic), true),
                (ToolExecutionContext(profileID: "research-assistant", profileRole: .generic), false),
                (ToolExecutionContext(profileID: "developer", profileRole: .developer), false),
                // A delegated coordinator owns the task graph, whatever its role.
                (
                    ToolExecutionContext(
                        profileID: "research-assistant",
                        profileRole: .generic,
                        isSubAgent: true,
                        isDelegatedCoordinator: true
                    ),
                    false
                ),
            ]
            for (context, isAssistantRoot) in contexts {
                let executor = DirectToolExecutor(
                    toolExecutionContext: context,
                    subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
                )
                let descriptors = await executor.descriptors(discoversFeatureTools: false)
                let names = Set(descriptors.map(\.name))
                let create = descriptors.first { $0.name == "agent.create" }
                if isAssistantRoot {
                    #expect(names.isDisjoint(with: DirectToolExecutor.taskGraphToolNames))
                    #expect(create == DirectSubAgentRuntime.delegatedCoordinatorCreateDescriptor)
                    #expect(await executor.delegatedSurfaceDenies("tasks.create", sessionID: nil))
                    #expect(await executor.delegatedSurfaceDenies("tasks.list", sessionID: nil))
                } else {
                    #expect(names.isSuperset(of: DirectToolExecutor.taskGraphToolNames))
                    if !context.isSubAgent {
                        #expect(create == catalog)
                        #expect(await executor.delegatedSurfaceDenies("tasks.create", sessionID: nil) == false)
                    }
                }
            }
        }
    }

    // MARK: - Prompts

    private static let emptyPromptFiles = AgentStandalonePromptFiles(
        agentsSection: nil,
        projectProfiles: [],
        catalog: .available(models: [])
    )

    @Test func theAssistantReadsTheHandOffInsteadOfTheRosterAndTheTaskPolicy() {
        let assistant = AgentStandaloneSystemPrompt.promptSections(
            cwd: "/tmp/project",
            selectedAgentRole: .generic,
            selectedAgentIsAssistant: true,
            promptFiles: Self.emptyPromptFiles
        ).dynamicContext
        #expect(assistant.contains("Delegation through a delegated coordinator:"))
        #expect(assistant.contains("runs on its default model, or on the last used model"))
        #expect(!assistant.contains("`complexity`"))
        #expect(!assistant.contains("Task workflow policy:"))
        #expect(!assistant.contains("Delegatable agent profiles"))

        // A custom `generic` profile reads the roster like a Developer.
        for role in [AgentProfileRole.generic, .developer] {
            let other = AgentStandaloneSystemPrompt.promptSections(
                cwd: "/tmp/project",
                selectedAgentRole: role,
                promptFiles: Self.emptyPromptFiles
            ).dynamicContext
            #expect(!other.contains("Delegation through a delegated coordinator:"))
            #expect(other.contains("Task workflow policy:"))
            #expect(other.contains("Delegatable agent profiles"))
        }
    }

    @Test func noRosterListsTheAssistant() throws {
        let assistant = try #require(Self.assistant)
        let developer = try #require(AgentProfileStore.defaultProfiles().first { $0.role == .developer })
        let roster = try #require(SystemPromptBuilder.delegatableAgentsSection(
            agents: [assistant, developer, Self.customGeneric],
            allowedToolNames: nil,
            snapshot: .available(models: [])
        ))
        #expect(!roster.contains("- \(assistant.displayName) ["))
        #expect(roster.contains("- \(developer.displayName) ["))
        #expect(roster.contains("- \(Self.customGeneric.displayName) ["))

        let onlyAssistant = try #require(SystemPromptBuilder.delegatableAgentsSection(
            agents: [assistant],
            allowedToolNames: nil,
            snapshot: .available(models: [])
        ))
        #expect(onlyAssistant.contains("No agent profile is associated with this project"))
    }

    @Test func delegatedCoordinatorReadsTheRosterOfItsProject() {
        let profiles = AgentProfileStore.defaultProfiles().filter { $0.role == .developer || $0.role == .tester }
        let sections = DirectSubAgentRuntime.coordinatorPromptSections(
            allowedToolNames: nil,
            projectProfiles: profiles,
            snapshot: .available(models: [])
        ).joined(separator: "\n\n")
        #expect(sections.contains("Task workflow policy:"))
        #expect(sections.contains("Delegatable agent profiles and model bindings:"))
        #expect(sections.contains("- \(AgentProfileStore.developerAgentName) ["))
        #expect(sections.contains("- \(AgentProfileStore.testerAgentName) ["))
        #expect(!sections.contains("Delegation by role"))
        #expect(!sections.contains("profileRole"))

        let withoutProfiles = DirectSubAgentRuntime.coordinatorPromptSections(
            allowedToolNames: nil,
            projectProfiles: [],
            snapshot: .available(models: [])
        ).joined(separator: "\n\n")
        #expect(withoutProfiles.contains("No agent profile is associated with this project"))
    }
}
