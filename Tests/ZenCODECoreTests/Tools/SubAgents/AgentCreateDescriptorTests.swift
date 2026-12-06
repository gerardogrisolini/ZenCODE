//
//  AgentCreateDescriptorTests.swift
//  ZenCODE
//
//  Characterization of the `agent.create` descriptor the model sees: the
//  catalog text and schema as literals, and the descriptor an executor offers
//  to a session without a role or with a role that does not work across
//  projects, which is the catalog one unchanged.
//

import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The `agent.create` text and schema, spelled out. The catalog descriptor
/// must equal them; the Organizer descriptor differs from them only in the
/// description of the `workingDirectory` property.
enum AgentCreateDescriptorLiterals {
    static let description = "Creates one or more delegated sub-agents. Each agents item uses exactly one of profile or profileRole. With a named roster, send profile and omit profileRole; model is required only if that profile lists bindings, otherwise omit it to inherit the session model and provider. When delegating by role, send profileRole, omit profile and model, and supply complexity unless taskID supplies it. Independent items run in parallel. A task-bound item (taskID) claims its task atomically, and the child receives tasks.list, tasks.get, and tasks.update for attempt reporting. Different profiles retain their own tool grant; a child resolved to the coordinator's same profile inherits the coordinator's effective session allowlist, including session-local additions and removals. Child-intrinsic skills, collaboration, and applicable task-reporting tools are added automatically."

    static let workingDirectoryDescription = "Optional. Directory the sub-agent works in: absolute or relative to the coordinator's working directory; must be an existing directory inside it. Omit to inherit the coordinator's working directory. Files, shell, git, project memory, and project-agent association follow this directory."

    /// The input schema with `workingDirectoryDescription` as the description
    /// of the `workingDirectory` property.
    static func inputSchema(workingDirectoryDescription: String = workingDirectoryDescription) -> String {
        #"{"type":"object","properties":{"agents":{"type":"array","minItems":1,"items":{"type":"object","properties":{"profile":{"type":"string","description":"Named-profile delegation only. Copy the exact profile name from the roster; omit profileRole."},"model":{"type":"string","description":"With profile, copy its exact binding:... reference if it has bindings; otherwise omit model to inherit the session model. Never send model with profileRole."},"taskID":{"type":"string","description":"Task ID returned by tasks.create/tasks.list. Put it in this agents item, never at the agent.create root."},"prompt":{"type":"string"},"name":{"type":"string"},"profileRole":{"type":"string","enum":["developer","builder","generic","planner","reviewer","reporter","organizer","tester"],"description":"Role-based delegation only. The runtime selects the profile and binding. Omit this field when naming a profile; when sending profileRole, omit both profile and model."},"complexity":{"type":"integer","minimum":1,"maximum":10,"description":"Difficulty 1-10. \#(TaskRecord.complexityRubric). Send only with profileRole and no taskID; otherwise omit. A task supplies its own complexity."},"workingDirectory":{"type":"string","description":"\#(workingDirectoryDescription)"}},"additionalProperties":false}}},"required":["agents"],"additionalProperties":false}"#
    }
}

@Suite
struct AgentCreateDescriptorTests {
    static func createDescriptor(
        in descriptors: [DirectToolDescriptor]
    ) throws -> DirectToolDescriptor {
        try #require(descriptors.first { $0.name == "agent.create" })
    }

    /// The `agent.create` descriptor an executor whose session runs `role`
    /// offers.
    static func offeredDescriptor(role: AgentProfileRole?) async throws -> DirectToolDescriptor {
        let executor = DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolExecutionContext: ToolExecutionContext(profileRole: role),
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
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
        names: Set<String>
    ) async -> [String: DirectToolDescriptor] {
        let executor = DirectToolExecutor(
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolExecutionContext: ToolExecutionContext(profileRole: role),
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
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

    /// `schema` with the description of the `workingDirectory` property
    /// blanked, to compare what is left of two schemas.
    private static func schemaWithoutWorkingDirectoryDescription(_ schema: String) throws -> NSDictionary {
        var root = try #require(
            JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any]
        )
        var properties = try #require(root["properties"] as? [String: Any])
        var agents = try #require(properties["agents"] as? [String: Any])
        var items = try #require(agents["items"] as? [String: Any])
        var itemProperties = try #require(items["properties"] as? [String: Any])
        var workingDirectory = try #require(itemProperties["workingDirectory"] as? [String: Any])
        workingDirectory["description"] = ""
        itemProperties["workingDirectory"] = workingDirectory
        items["properties"] = itemProperties
        agents["items"] = items
        properties["agents"] = agents
        root["properties"] = properties
        return root as NSDictionary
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
            try Self.schemaWithoutWorkingDirectoryDescription(offered.inputSchema)
                == Self.schemaWithoutWorkingDirectoryDescription(catalog.inputSchema)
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
}
