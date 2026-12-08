//
//  AgentCreateDescriptorTests.swift
//  ZenCODE
//
//  Characterization of the `agent.create` descriptor the model sees: the
//  catalog text and schema as literals, the descriptor an executor offers
//  to a session without a role or with a role that does not work across
//  projects, which is the catalog one unchanged, and the one the delegated
//  coordinator of a session offers: the catalog properties with rewritten
//  descriptions, whatever its role.
//

import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The `agent.create` text and schema, spelled out. The catalog descriptor
/// must equal them; the Organizer descriptor differs from them only in the
/// description of the `workingDirectory` property, and the delegated
/// coordinator's only in the description of the tool and of the `profile`,
/// `model`, and `coordinator` properties.
enum AgentCreateDescriptorLiterals {
    static let description = "Creates one or more delegated sub-agents. Each agents item uses exactly one of profile or profileRole. With a named roster, send profile and omit profileRole; model is required only if that profile lists bindings, otherwise omit it to inherit the session model and provider. When delegating by role, send profileRole, omit profile and model, and supply complexity unless taskID supplies it. Independent items run in parallel. A task-bound item (taskID) claims its task atomically, and the child receives tasks.list, tasks.get, and tasks.update for attempt reporting. Different profiles retain their own tool grant; a child resolved to the coordinator's same profile inherits the coordinator's effective session allowlist, including session-local additions and removals. Child-intrinsic skills, collaboration, and applicable task-reporting tools are added automatically. Only the root coordinator may send coordinator true, as the only agents item and without taskID: it makes that sub-agent the delegated coordinator of the session, which owns the task graph, including one the session already has, and creates, waits for, and closes sub-agents by role while the caller supervises; otherwise omit coordinator."

    static let workingDirectoryDescription = "Optional. Directory the sub-agent works in: absolute or relative to the coordinator's working directory; must be an existing directory inside it. Omit to inherit the coordinator's working directory. Files, shell, git, project memory, and project-agent association follow this directory."

    static let profileDescription = "Named-profile delegation only. Copy the exact profile name from the roster; omit profileRole."

    static let modelDescription = "With profile, copy its exact binding:... reference if it has bindings; otherwise omit model to inherit the session model. Never send model with profileRole."

    static let coordinatorDescription = "Root coordinator only. true makes this sub-agent the delegated coordinator of the session: it owns the task graph, including one the session already has, and creates, waits for, and closes sub-agents by role while the caller supervises. It must be the only agents item and carry no taskID, and no task attempt may be in progress. Otherwise omit."

    /// What the delegated coordinator reads in place of the descriptions above
    /// and after the description of the tool.
    static let delegatedCoordinatorSentence = "As the delegated coordinator, delegate with profileRole and complexity only: profile, model, and coordinator are not available to you, and the runtime selects the profile and binding."

    static let delegatedCoordinatorProfileDescription = "Not available to the delegated coordinator: delegate with profileRole and complexity, and the runtime selects the profile and binding. Omit."

    static let delegatedCoordinatorModelDescription = "Not available to the delegated coordinator: delegate with profileRole and complexity, and the runtime selects the binding. Omit."

    static let delegatedCoordinatorCoordinatorDescription = "Not available to the delegated coordinator: only the root coordinator may make a sub-agent the delegated coordinator. Omit."

    /// The input schema with the given descriptions of the `workingDirectory`,
    /// `profile`, `model`, and `coordinator` properties.
    static func inputSchema(
        workingDirectoryDescription: String = workingDirectoryDescription,
        profileDescription: String = profileDescription,
        modelDescription: String = modelDescription,
        coordinatorDescription: String = coordinatorDescription
    ) -> String {
        #"{"type":"object","properties":{"agents":{"type":"array","minItems":1,"items":{"type":"object","properties":{"profile":{"type":"string","description":"\#(profileDescription)"},"model":{"type":"string","description":"\#(modelDescription)"},"taskID":{"type":"string","description":"Task ID returned by tasks.create/tasks.list. Put it in this agents item, never at the agent.create root."},"prompt":{"type":"string"},"name":{"type":"string"},"profileRole":{"type":"string","enum":["developer","builder","generic","planner","reviewer","reporter","organizer","tester"],"description":"Role-based delegation only. The runtime selects the profile and binding. Omit this field when naming a profile; when sending profileRole, omit both profile and model."},"complexity":{"type":"integer","minimum":1,"maximum":10,"description":"Difficulty 1-10. \#(TaskRecord.complexityRubric). Send only with profileRole and no taskID; otherwise omit. A task supplies its own complexity."},"workingDirectory":{"type":"string","description":"\#(workingDirectoryDescription)"},"coordinator":{"type":"boolean","description":"\#(coordinatorDescription)"}},"additionalProperties":false}}},"required":["agents"],"additionalProperties":false}"#
    }
}

@Suite
struct AgentCreateDescriptorTests {
    static func createDescriptor(
        in descriptors: [DirectToolDescriptor]
    ) throws -> DirectToolDescriptor {
        try #require(descriptors.first { $0.name == "agent.create" })
    }

    /// An executor whose session runs `role`. With `isDelegatedCoordinator` it
    /// is the one of a delegated coordinator, a sub-agent that runs its
    /// delegation tools through the agent-runtime executor it borrows from its
    /// parent: without one `agent.create` is not even offered.
    private static func makeExecutor(
        role: AgentProfileRole?,
        isDelegatedCoordinator: Bool
    ) -> DirectToolExecutor {
        var borrowedExecutor: AgentBorrowedToolExecutor?
        if isDelegatedCoordinator {
            borrowedExecutor = { toolCall in "borrowed:\(toolCall.name)" }
        }
        return DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            borrowedSubAgentToolExecutor: borrowedExecutor,
            toolExecutionContext: ToolExecutionContext(
                profileRole: role,
                isSubAgent: isDelegatedCoordinator,
                isDelegatedCoordinator: isDelegatedCoordinator
            ),
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    /// The `agent.create` descriptor an executor whose session runs `role`
    /// offers.
    static func offeredDescriptor(
        role: AgentProfileRole?,
        isDelegatedCoordinator: Bool = false
    ) async throws -> DirectToolDescriptor {
        let executor = makeExecutor(role: role, isDelegatedCoordinator: isDelegatedCoordinator)
        let descriptors = await executor.descriptors(
            allowedToolNames: ["agent.create"],
            discoversFeatureTools: false
        )
        await executor.shutdown()
        return try createDescriptor(in: descriptors)
    }

    /// Every descriptor an executor whose session runs `role` offers for the
    /// tools of `names`, by name.
    static func offeredDescriptors(
        role: AgentProfileRole?,
        names: Set<String>,
        isDelegatedCoordinator: Bool = false
    ) async -> [String: DirectToolDescriptor] {
        let executor = makeExecutor(role: role, isDelegatedCoordinator: isDelegatedCoordinator)
        let descriptors = await executor.descriptors(
            allowedToolNames: names,
            discoversFeatureTools: false
        )
        await executor.shutdown()
        return Dictionary(descriptors.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test
    func theCatalogDescriptorIsTheDocumentedOne() throws {
        let descriptor = try Self.createDescriptor(in: DirectToolCatalog.subAgentDescriptors)

        #expect(descriptor.description == AgentCreateDescriptorLiterals.description)
        #expect(descriptor.inputSchema == AgentCreateDescriptorLiterals.inputSchema())
        #expect(descriptor.title == nil)
    }

    @Test
    func theSchemaStaysAValidObjectWhoseOnlyRequiredPropertyIsAgents() throws {
        let descriptor = try Self.createDescriptor(in: DirectToolCatalog.subAgentDescriptors)
        let schema = try #require(descriptor.schemaObject as? [String: Any])

        #expect(schema["required"] as? [String] == ["agents"])
        #expect(schema["additionalProperties"] as? Bool == false)
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["agents"])
    }

    @Test
    func aSessionWithoutARoleOrWithAnotherRoleThanTheOrganizerGetsTheCatalogDescriptor() async throws {
        let catalog = try Self.createDescriptor(in: DirectToolCatalog.subAgentDescriptors)
        let roles: [AgentProfileRole?] = [nil]
            + AgentProfileRole.allCases.filter { !$0.worksAcrossProjects }

        for role in roles {
            let offered = try await Self.offeredDescriptor(role: role)
            let label = role?.rawValue ?? "no role"
            #expect(offered.description == catalog.description, "\(label)")
            #expect(offered.inputSchema == catalog.inputSchema, "\(label)")
            #expect(offered.title == catalog.title, "\(label)")
        }
    }

    // MARK: - A role that works across projects

    private static let knownProjectsWorkingDirectoryDescription = "Name or absolute path of a known project (see Known projects); the sub-agent works in that project's folder. Required, except with profileRole builder, which omits it to work in the coordinator's working directory. Files, shell, git, project memory, and project-agent association follow this directory."

    /// `schema` with the descriptions of the item properties named `names`
    /// blanked, to compare what is left of two schemas.
    private static func schemaWithoutDescriptions(
        _ schema: String,
        of names: [String]
    ) throws -> NSDictionary {
        var root = try #require(
            JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any]
        )
        var properties = try #require(root["properties"] as? [String: Any])
        var agents = try #require(properties["agents"] as? [String: Any])
        var items = try #require(agents["items"] as? [String: Any])
        var itemProperties = try #require(items["properties"] as? [String: Any])
        for name in names {
            var property = try #require(itemProperties[name] as? [String: Any])
            property["description"] = ""
            itemProperties[name] = property
        }
        items["properties"] = itemProperties
        agents["items"] = items
        properties["agents"] = agents
        root["properties"] = properties
        return root as NSDictionary
    }

    /// The description of the item property `name` of the `agent.create`
    /// `schema`.
    private static func itemPropertyDescription(
        _ name: String,
        in schema: String
    ) throws -> String {
        let root = try #require(
            JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any]
        )
        let properties = try #require(root["properties"] as? [String: Any])
        let agents = try #require(properties["agents"] as? [String: Any])
        let items = try #require(agents["items"] as? [String: Any])
        let itemProperties = try #require(items["properties"] as? [String: Any])
        let property = try #require(itemProperties[name] as? [String: Any])
        return try #require(property["description"] as? String)
    }

    @Test
    func anOrganizerSessionDescribesTheWorkingDirectoryAsAKnownProject() async throws {
        let catalog = try Self.createDescriptor(in: DirectToolCatalog.subAgentDescriptors)

        let offered = try await Self.offeredDescriptor(role: .organizer)

        #expect(offered.inputSchema == AgentCreateDescriptorLiterals.inputSchema(
            workingDirectoryDescription: Self.knownProjectsWorkingDirectoryDescription
        ))
        #expect(offered.inputSchema != catalog.inputSchema)
        // Nothing but that description differs from the catalog.
        #expect(offered.description == catalog.description)
        #expect(offered.name == catalog.name)
        #expect(offered.title == catalog.title)
        #expect(offered.outputSchema == catalog.outputSchema)
        #expect(String(describing: offered.presentation) == String(describing: catalog.presentation))
        #expect(
            try Self.schemaWithoutDescriptions(offered.inputSchema, of: ["workingDirectory"])
                == Self.schemaWithoutDescriptions(catalog.inputSchema, of: ["workingDirectory"])
        )
        // The schema still decodes: the new description is valid JSON text.
        let schema = try #require(offered.schemaObject as? [String: Any])
        #expect(schema["required"] as? [String] == ["agents"])
    }

    @Test
    func onlyTheAgentCreateDescriptorOfAnOrganizerDiffersAmongTheCoordinationAndFileTools() async throws {
        let names = Set(
            (DirectToolCatalog.coreLocalFileAndTextDescriptors
                + DirectToolCatalog.subAgentDescriptors
                + DirectToolCatalog.todoTaskDescriptors).map(\.name)
        )
        let reference = await Self.offeredDescriptors(role: nil, names: names)
        #expect(reference["agent.create"] != nil)
        #expect(reference["agent.list"] != nil)
        #expect(reference["tasks.create"] != nil)

        for role in AgentProfileRole.allCases {
            let offered = await Self.offeredDescriptors(role: role, names: names)
            #expect(Set(offered.keys) == Set(reference.keys), "\(role)")
            for (name, descriptor) in offered {
                let plain = try #require(reference[name])
                let differs = descriptor.description != plain.description
                    || descriptor.inputSchema != plain.inputSchema
                #expect(
                    differs == (role.worksAcrossProjects && name == "agent.create"),
                    "\(role) \(name)"
                )
            }
        }
    }

    // MARK: - The delegated coordinator

    /// The item properties whose description the delegated coordinator reads
    /// rewritten.
    private static let delegatedCoordinatorRewrittenProperties = ["profile", "model", "coordinator"]

    /// The three descriptions as the delegated coordinator reads them, by
    /// property.
    private static let delegatedCoordinatorDescriptions: [(property: String, description: String)] = [
        ("profile", AgentCreateDescriptorLiterals.delegatedCoordinatorProfileDescription),
        ("model", AgentCreateDescriptorLiterals.delegatedCoordinatorModelDescription),
        ("coordinator", AgentCreateDescriptorLiterals.delegatedCoordinatorCoordinatorDescription),
    ]

    @Test
    func aDelegatedCoordinatorGetsTheCatalogPropertiesWithRewrittenDescriptionsWhateverItsRole() async throws {
        let catalog = try Self.createDescriptor(in: DirectToolCatalog.subAgentDescriptors)
        let roles: [AgentProfileRole?] = [nil] + AgentProfileRole.allCases

        for role in roles {
            let label = role?.rawValue ?? "no role"
            let offered = try await Self.offeredDescriptor(role: role, isDelegatedCoordinator: true)

            // The same schema as the catalog but for the three descriptions:
            // the working directory is the one of a coordinator that stays in
            // its own directory, never the known projects of an Organizer.
            #expect(
                offered.inputSchema == AgentCreateDescriptorLiterals.inputSchema(
                    profileDescription: AgentCreateDescriptorLiterals.delegatedCoordinatorProfileDescription,
                    modelDescription: AgentCreateDescriptorLiterals.delegatedCoordinatorModelDescription,
                    coordinatorDescription: AgentCreateDescriptorLiterals.delegatedCoordinatorCoordinatorDescription
                ),
                "\(label)"
            )
            #expect(offered.inputSchema != catalog.inputSchema, "\(label)")
            #expect(offered.inputSchema != DirectSubAgentRuntime.knownProjectsCreateSchema, "\(label)")
            #expect(!offered.inputSchema.contains("known project"), "\(label)")
            #expect(
                try Self.schemaWithoutDescriptions(
                    offered.inputSchema,
                    of: Self.delegatedCoordinatorRewrittenProperties
                ) == Self.schemaWithoutDescriptions(
                    catalog.inputSchema,
                    of: Self.delegatedCoordinatorRewrittenProperties
                ),
                "\(label)"
            )
            // The descriptions read back as written, and need no escaping.
            for (property, expected) in Self.delegatedCoordinatorDescriptions {
                #expect(
                    try Self.itemPropertyDescription(property, in: offered.inputSchema) == expected,
                    "\(label) \(property)"
                )
                #expect(!expected.contains("\"") && !expected.contains("\\"), "\(label) \(property)")
            }
            #expect(
                try Self.itemPropertyDescription("workingDirectory", in: offered.inputSchema)
                    == AgentCreateDescriptorLiterals.workingDirectoryDescription,
                "\(label)"
            )
            let schema = try #require(offered.schemaObject as? [String: Any])
            #expect(schema["required"] as? [String] == ["agents"], "\(label)")

            // The tool says the same in a sentence, and nothing else changes.
            #expect(
                offered.description
                    == "\(catalog.description) \(AgentCreateDescriptorLiterals.delegatedCoordinatorSentence)",
                "\(label)"
            )
            #expect(offered.name == catalog.name, "\(label)")
            #expect(offered.title == catalog.title, "\(label)")
            #expect(offered.outputSchema == catalog.outputSchema, "\(label)")
            #expect(
                String(describing: offered.presentation) == String(describing: catalog.presentation),
                "\(label)"
            )
        }
    }

    @Test
    func theRootOrganizerKeepsItsDescriptorWhileTheDelegatedOrganizerGetsTheRewrittenOne() async throws {
        let catalog = try Self.createDescriptor(in: DirectToolCatalog.subAgentDescriptors)

        let root = try await Self.offeredDescriptor(role: .organizer)
        let delegated = try await Self.offeredDescriptor(role: .organizer, isDelegatedCoordinator: true)

        // The ordinary Organizer is the one of the known projects, unchanged.
        #expect(root.inputSchema == AgentCreateDescriptorLiterals.inputSchema(
            workingDirectoryDescription: Self.knownProjectsWorkingDirectoryDescription
        ))
        #expect(root.inputSchema == DirectSubAgentRuntime.knownProjectsCreateSchema)
        #expect(root.description == catalog.description)
        for property in Self.delegatedCoordinatorRewrittenProperties {
            #expect(
                try Self.itemPropertyDescription(property, in: root.inputSchema)
                    == Self.itemPropertyDescription(property, in: catalog.inputSchema),
                "\(property)"
            )
        }
        // The delegated one is neither, though it has the same role.
        #expect(delegated.inputSchema != root.inputSchema)
        #expect(delegated.description != root.description)
        #expect(
            try Self.itemPropertyDescription("workingDirectory", in: delegated.inputSchema)
                == AgentCreateDescriptorLiterals.workingDirectoryDescription
        )
    }

    @Test
    func aDelegatedCoordinatorKeepsTheRoleRewritesOfTheMemoryTools() async throws {
        let names: Set<String> = ["memory.read", "memory.search", "memory.get"]
        let plain = await Self.offeredDescriptors(role: nil, names: names)
        let root = await Self.offeredDescriptors(role: .organizer, names: names)
        let delegatedOrganizer = await Self.offeredDescriptors(
            role: .organizer,
            names: names,
            isDelegatedCoordinator: true
        )
        let delegatedDeveloper = await Self.offeredDescriptors(
            role: .developer,
            names: names,
            isDelegatedCoordinator: true
        )

        for name in names {
            let plainDescriptor = try #require(plain[name], "\(name)")
            let rootDescriptor = try #require(root[name], "\(name)")
            let organizerDescriptor = try #require(delegatedOrganizer[name], "\(name)")
            let developerDescriptor = try #require(delegatedDeveloper[name], "\(name)")
            // The Organizer reads the memory of a known project, whether or
            // not it is the delegated coordinator of its session.
            #expect(rootDescriptor.inputSchema != plainDescriptor.inputSchema, "\(name)")
            #expect(organizerDescriptor.description == rootDescriptor.description, "\(name)")
            #expect(organizerDescriptor.inputSchema == rootDescriptor.inputSchema, "\(name)")
            // Another role does not, as for any session.
            #expect(developerDescriptor.description == plainDescriptor.description, "\(name)")
            #expect(developerDescriptor.inputSchema == plainDescriptor.inputSchema, "\(name)")
        }
    }

    @Test
    func onlyTheAgentCreateDescriptorOfADelegatedCoordinatorDiffersAmongTheCoordinationAndFileTools() async throws {
        let names = Set(
            (DirectToolCatalog.coreLocalFileAndTextDescriptors
                + DirectToolCatalog.subAgentDescriptors
                + DirectToolCatalog.todoTaskDescriptors).map(\.name)
        )
        let reference = await Self.offeredDescriptors(role: nil, names: names)

        for role in AgentProfileRole.allCases {
            let offered = await Self.offeredDescriptors(
                role: role,
                names: names,
                isDelegatedCoordinator: true
            )
            #expect(Set(offered.keys) == Set(reference.keys), "\(role)")
            for (name, descriptor) in offered {
                let plain = try #require(reference[name])
                let differs = descriptor.description != plain.description
                    || descriptor.inputSchema != plain.inputSchema
                #expect(differs == (name == "agent.create"), "\(role) \(name)")
            }
        }
    }
}
