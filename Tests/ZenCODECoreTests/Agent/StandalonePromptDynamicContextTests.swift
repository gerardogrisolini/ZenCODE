//
//  StandalonePromptDynamicContextTests.swift
//  ZenCODE
//
//  Characterization of the dynamic context `AgentStandaloneSystemPrompt`
//  composes for a session without a role or with a role that neither
//  delegates by role nor works across projects: the sections of the prompt
//  builder, in their order, and nothing about projects.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct StandalonePromptDynamicContextTests {
    private static let planner = AgentProfile(id: "planner", name: "Planner", role: .planner)

    /// What the context of a session in `workspace` is made of, in order, for
    /// a role that gets the roster of the profiles visible to the project.
    private static func expectedContext(
        workspace: URL,
        selectedAgentSection: String? = nil,
        allowedToolNames: Set<String>? = nil,
        includesMemory: Bool = true
    ) -> String {
        let configuration = AgentDelegationCatalog.liveConfiguration()
        let projectProfiles = ProjectAgentSelectionStore.filter(
            configuration.profiles,
            workspaceRootURL: workspace
        )
        return [
            SystemPromptBuilder.taskOrchestrationSection(allowedToolNames: allowedToolNames),
            SystemPromptBuilder.collaborationSection(allowedToolNames: allowedToolNames),
            selectedAgentSection,
            AgentsContextService().promptSection(workingDirectory: workspace),
            SystemPromptBuilder.delegatableAgentsSection(
                agents: projectProfiles,
                allowedToolNames: allowedToolNames,
                snapshot: configuration.catalog
            ),
            includesMemory ? MemoryService.toolUsagePromptSection(readOnly: false) : nil
        ]
        .compactMap { $0?.nilIfBlank }
        .joined(separator: "\n\n")
    }

    @Test
    func theContextOfARoleThatDoesNotWorkAcrossProjectsIsTheRosterOfTheProject() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            try AgentProfileStore.save(ProjectAgentSelectionTestSupport.systemProfiles + [Self.planner])
            let roles: [AgentProfileRole?] = [nil, .developer, .planner]

            for role in roles {
                let context = AgentStandaloneSystemPrompt.promptSections(
                    cwd: workspace.path,
                    memoryToolEnabled: true,
                    allowedToolNames: nil,
                    selectedAgentRole: role
                ).dynamicContext

                let label = role?.rawValue ?? "no role"
                #expect(context == Self.expectedContext(workspace: workspace), "\(label)")
                #expect(context.contains("Delegatable agent profiles and model bindings:"), "\(label)")
                #expect(context.contains("- Developer ["), "\(label)")
                #expect(context.contains("- Planner ["), "\(label)")
                #expect(!context.contains("Delegation by role:"), "\(label)")
                #expect(!context.contains("Projects in the launch folder:"), "\(label)")
                #expect(!context.contains("Known projects:"), "\(label)")
            }
        }
    }

    @Test
    func theSelectedAgentSectionPrecedesTheRosterAndTheToolGrantNarrowsTheContext() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            try AgentProfileStore.save(ProjectAgentSelectionTestSupport.systemProfiles)
            let granted: Set<String> = ["local.read", "agent.create", "agent.message"]

            for role in [AgentProfileRole.developer, .planner] {
                let context = AgentStandaloneSystemPrompt.promptSections(
                    cwd: workspace.path,
                    allowedToolNames: granted,
                    selectedAgentSection: "Selected agent: Test",
                    selectedAgentRole: role
                ).dynamicContext

                #expect(
                    context == Self.expectedContext(
                        workspace: workspace,
                        selectedAgentSection: "Selected agent: Test",
                        allowedToolNames: granted,
                        includesMemory: false
                    ),
                    "\(role)"
                )
                #expect(!context.contains("Known projects:"), "\(role)")
            }
        }
    }

    @Test
    func theSystemPromptDoesNotDependOnTheRole() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            try AgentProfileStore.save(ProjectAgentSelectionTestSupport.systemProfiles + [Self.planner])
            let reference = AgentStandaloneSystemPrompt.promptSections(
                cwd: workspace.path,
                allowedToolNames: nil
            ).systemPrompt

            for role in [AgentProfileRole.developer, .planner] {
                let prompt = AgentStandaloneSystemPrompt.promptSections(
                    cwd: workspace.path,
                    allowedToolNames: nil,
                    selectedAgentRole: role
                ).systemPrompt
                #expect(prompt == reference, "\(role)")
            }
        }
    }
}
