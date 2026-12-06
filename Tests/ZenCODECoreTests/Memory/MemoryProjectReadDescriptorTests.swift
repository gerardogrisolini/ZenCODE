//
//  MemoryProjectReadDescriptorTests.swift
//  ZenCODECoreTests
//
//  What the model of each role is told about reading the memory of a project:
//  the optional `project` property of `memory.read`, `memory.search`, and
//  `memory.get`, only for a role that works across projects, and the memory
//  section of its prompt. The descriptors and the section of every other role
//  are characterized in `MemoryToolCharacterizationTests`.
//

import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct MemoryProjectReadDescriptorTests {
    typealias Literals = MemoryToolCharacterizationTests

    static let propertyDescription = "Optional. Name or absolute path of a known project (see Known projects). Reads that project's memory instead of yours: read-only, with the entries of all authors."

    static let descriptionSentence = "With project (the name or absolute path of a known project; see Known projects) it reads that project's memory instead of yours: read-only, with the entries of all authors."

    private static let mutatingNames: Set<String> = ["memory.write", "memory.update", "memory.archive", "memory.restore"]

    private static func properties(of descriptor: DirectToolDescriptor) throws -> [String: Any] {
        let schema = try #require(descriptor.schemaObject as? [String: Any], "\(descriptor.name)")
        return try #require(schema["properties"] as? [String: Any], "\(descriptor.name)")
    }

    // MARK: - The role that works across projects

    @Test
    func theOrganizerSeesAnOptionalProjectPropertyOnTheThreeReadTools() async throws {
        let offered = await AgentCreateDescriptorTests.offeredDescriptors(
            role: .organizer,
            names: Literals.readToolNames
        )

        #expect(Set(offered.keys) == Literals.readToolNames)
        for literal in Literals.literals {
            let descriptor = try #require(offered[literal.name], "\(literal.name)")
            let catalog = try #require(DirectToolCatalog.memoryDescriptors.first { $0.name == literal.name })

            let properties = try Self.properties(of: descriptor)
            let project = try #require(properties["project"] as? [String: Any], "\(literal.name)")
            #expect(project["type"] as? String == "string", "\(literal.name)")
            #expect(project["description"] as? String == Self.propertyDescription, "\(literal.name)")
            #expect(Set(project.keys) == ["type", "description"], "\(literal.name)")

            // The description gains one sentence.
            #expect(descriptor.description == "\(literal.description) \(Self.descriptionSentence)", "\(literal.name)")
            // Nothing else of the schema moves: the properties of the catalog
            // are the same, and `required` is the same.
            var withoutProject = properties
            withoutProject["project"] = nil
            #expect(
                NSDictionary(dictionary: withoutProject)
                    == NSDictionary(dictionary: try Self.properties(of: catalog)),
                "\(literal.name)"
            )
            let schema = try #require(descriptor.schemaObject as? [String: Any])
            let catalogSchema = try #require(catalog.schemaObject as? [String: Any])
            #expect(schema["required"] as? [String] == catalogSchema["required"] as? [String], "\(literal.name)")
            #expect(schema["type"] as? String == "object", "\(literal.name)")
            #expect((schema["required"] as? [String])?.contains("project") != true, "\(literal.name)")
            #expect(descriptor.name == catalog.name)
            #expect(descriptor.title == catalog.title)
            #expect(descriptor.outputSchema == catalog.outputSchema)
            #expect(String(describing: descriptor.presentation) == String(describing: catalog.presentation))
        }
    }

    @Test
    func theMemoryToolsThatWriteAreTheSameForTheOrganizerAsForEveryRole() async throws {
        let reference = await AgentCreateDescriptorTests.offeredDescriptors(role: nil, names: Self.mutatingNames)
        #expect(Set(reference.keys) == Self.mutatingNames)

        for role in AgentProfileRole.allCases {
            let offered = await AgentCreateDescriptorTests.offeredDescriptors(role: role, names: Self.mutatingNames)
            #expect(Set(offered.keys) == Self.mutatingNames, "\(role)")
            for name in Self.mutatingNames {
                let descriptor = try #require(offered[name], "\(role) \(name)")
                #expect(descriptor.description == reference[name]?.description, "\(role) \(name)")
                #expect(descriptor.inputSchema == reference[name]?.inputSchema, "\(role) \(name)")
                #expect(try Self.properties(of: descriptor)["project"] == nil, "\(role) \(name)")
            }
        }
    }

    @Test
    func projectIsOnlyThereForTheRolesThatWorkAcrossProjects() async throws {
        let roles: [AgentProfileRole?] = [nil] + AgentProfileRole.allCases

        for role in roles {
            let offered = await AgentCreateDescriptorTests.offeredDescriptors(
                role: role,
                names: Literals.readToolNames.union(Self.mutatingNames)
            )
            let label = role?.rawValue ?? "no role"
            #expect(Set(offered.keys) == Literals.readToolNames.union(Self.mutatingNames), "\(label)")
            for (name, descriptor) in offered {
                let hasProject = try Self.properties(of: descriptor)["project"] != nil
                let expected = role?.worksAcrossProjects == true && Literals.readToolNames.contains(name)
                #expect(hasProject == expected, "\(label) \(name)")
                #expect(descriptor.description.contains("Known projects") == expected, "\(label) \(name)")
            }
        }
    }

    @Test
    func theDescriptorsOfTheCatalogAreNotChangedByTheRoleRewrite() async throws {
        let before = DirectToolCatalog.memoryDescriptors.map { ($0.name, $0.description, $0.inputSchema) }

        _ = await AgentCreateDescriptorTests.offeredDescriptors(
            role: .organizer,
            names: Literals.readToolNames
        )

        let after = DirectToolCatalog.memoryDescriptors.map { ($0.name, $0.description, $0.inputSchema) }
        #expect(before.map(\.0) == after.map(\.0))
        #expect(before.map(\.1) == after.map(\.1))
        #expect(before.map(\.2) == after.map(\.2))
    }

    // MARK: - The memory section of the prompt

    private static let organizer = AgentProfile(id: "organizer", name: "Organizer", role: .organizer)

    @Test
    func theOrganizerMemorySectionIsTheGlobalJournalAndPointsToProjectForTheRest() {
        let section = MemoryService.toolUsagePromptSection(readOnly: false, worksAcrossProjects: true)

        // The journal of the user: the only memory it writes and recalls.
        #expect(section.hasPrefix("Memory tools:\n"))
        #expect(section.contains("Your memory is the user's global journal: the only memory you write and the only one ZenCODE recalls automatically."))
        #expect(section.contains("`<project-memory>`"))
        // What goes in it.
        #expect(section.contains("the user's preferences, people, agenda, and commitments across more than one project"))
        // Where the state of a project lives, and how to read it.
        #expect(section.contains("The state of a project lives in that project's memory, written by the agents that work in it."))
        #expect(section.contains("`project` argument of `memory.search`, `memory.get`, and `memory.read`"))
        #expect(section.contains("read-only and covers the entries of all authors"))
        #expect(section.contains("Do not copy the state of a project into the journal."))
        #expect(section.contains("Entries about a project that the journal already holds are history: archive them when they are superseded."))
        // The general rules stay.
        #expect(section.contains("Before writing, search for an active entry about the same fact."))
        #expect(section.contains("Use `memory.update` when that entry should be brought current instead of appending a duplicate"))
        #expect(section.contains("Add `tags` when writing"))
        #expect(section.contains("fresh evidence wins when it conflicts with memory"))
        #expect(section.contains("Without a configured embedding endpoint"))
        // What the other roles are told about preferences does not hold here.
        #expect(!section.contains("Do not write user preferences or operating rules to memory"))
        #expect(section != MemoryService.toolUsagePromptSection(readOnly: false))
    }

    @Test
    func theReadOnlyVariantOfTheOrganizerSectionStaysCoherent() {
        let section = MemoryService.toolUsagePromptSection(readOnly: true, worksAcrossProjects: true)

        #expect(section.hasPrefix("Memory tools (read-only):\n"))
        #expect(section.contains("Your memory is the user's global journal, the only one ZenCODE recalls automatically"))
        #expect(section.contains("`project` argument of `memory.search`, `memory.get`, and `memory.read`"))
        #expect(section.contains("read-only and covers the entries of all authors"))
        #expect(section.contains("This tool surface is read-only: do not claim to create, update, archive, or publish durable memory."))
        #expect(section.contains("fresh evidence wins when it conflicts with memory"))
        // It suggests no mutation that the surface does not have.
        #expect(!section.contains("memory.write"))
        #expect(!section.contains("memory.update"))
        #expect(!section.contains("Add `tags` when writing"))
        #expect(section != MemoryService.toolUsagePromptSection(readOnly: true))
    }

    @Test
    func theDefaultArgumentKeepsTheHistoricalSectionForEveryoneElse() {
        for readOnly in [false, true] {
            #expect(
                MemoryService.toolUsagePromptSection(readOnly: readOnly)
                    == MemoryService.toolUsagePromptSection(readOnly: readOnly, worksAcrossProjects: false)
            )
        }
    }

    @Test
    func theOrganizerSessionIsComposedWithItsOwnMemorySectionAndAnotherRoleWithTheHistoricalOne() async throws {
        try await KnownProjectsTestEnvironment.run { environment in
            try AgentProfileStore.save([ProjectAgentSelectionTestSupport.developer, Self.organizer])
            let launch = try environment.folder("launch")
            let writable = MemoryService.toolUsagePromptSection(readOnly: false, worksAcrossProjects: true)
            let readOnly = MemoryService.toolUsagePromptSection(readOnly: true, worksAcrossProjects: true)
            let grant: Set<String> = ["memory.read", "memory.search", "memory.get"]

            let contexts = [
                AgentStandaloneSystemPrompt.promptSections(
                    cwd: launch.path,
                    memoryToolEnabled: true,
                    allowedToolNames: nil,
                    selectedAgentRole: .organizer
                ).dynamicContext,
                AgentSessionComposition.standardPromptSections(
                    cwd: launch.path,
                    allowedToolNames: nil,
                    selectedAgent: Self.organizer
                ).dynamicContext,
                AgentSessionComposition.appProvidedPromptSections(
                    "Provided instructions.",
                    cwd: launch.path,
                    allowedToolNames: nil,
                    selectedAgent: Self.organizer
                ).dynamicContext,
                // Without a folder there is no roster, and the memory section stays.
                AgentSessionComposition.appProvidedPromptSections(
                    "Provided instructions.",
                    allowedToolNames: nil,
                    selectedAgent: Self.organizer
                ).dynamicContext,
            ]
            for context in contexts {
                #expect(context.contains(writable))
                #expect(!context.contains(Literals.writableSection))
            }
            let restricted = AgentStandaloneSystemPrompt.promptSections(
                cwd: launch.path,
                memoryToolEnabled: true,
                allowedToolNames: grant,
                selectedAgentRole: .organizer
            ).dynamicContext
            #expect(restricted.contains(readOnly))
            #expect(!restricted.contains(Literals.readOnlySection))

            let developer = AgentStandaloneSystemPrompt.promptSections(
                cwd: launch.path,
                memoryToolEnabled: true,
                allowedToolNames: nil,
                selectedAgentRole: .developer
            ).dynamicContext
            #expect(developer.contains(Literals.writableSection))
            #expect(!developer.contains(writable))
        }
    }
}
