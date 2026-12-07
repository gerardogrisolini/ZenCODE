//
//  OrganizerTaskOrchestrationPromptTests.swift
//  ZenCODE
//
//  The task workflow guidance a coordinator that delegates by role reads: the
//  one that also works across projects (the Organizer) names a known project
//  in `workingDirectory`, every other coordinator keeps the project folder
//  wording.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct OrganizerTaskOrchestrationPromptTests {
    typealias Environment = KnownProjectsTestEnvironment

    private static let projectFolderClause = "`workingDirectory` to the project folder, and `taskID`"
    private static let knownProjectClause =
        "`workingDirectory` to a known project (its name or absolute path, see Known projects), and `taskID`"

    private static let organizer = AgentProfile(id: "organizer", name: "Organizer", role: .organizer)
    private static let profiles = [
        ProjectAgentSelectionTestSupport.developer,
        organizer
    ]

    private static func section(
        allowedToolNames: Set<String>? = nil,
        delegatesByRole: Bool,
        worksAcrossProjects: Bool
    ) throws -> String {
        try #require(SystemPromptBuilder.taskOrchestrationSection(
            allowedToolNames: allowedToolNames,
            delegatesByRole: delegatesByRole,
            worksAcrossProjects: worksAcrossProjects
        ))
    }

    // MARK: - The section

    @Test
    func aCoordinatorThatDelegatesByRoleButStaysInItsProjectKeepsTheProjectFolderWording() throws {
        let section = try Self.section(delegatesByRole: true, worksAcrossProjects: false)

        #expect(section.contains(Self.projectFolderClause))
        #expect(!section.contains(Self.knownProjectClause))
        #expect(!section.contains("Known projects"))
    }

    @Test
    func aCoordinatorThatWorksAcrossProjectsNamesAKnownProjectAndNothingElseChanges() throws {
        let acrossProjects = try Self.section(delegatesByRole: true, worksAcrossProjects: true)
        let inItsProject = try Self.section(delegatesByRole: true, worksAcrossProjects: false)

        #expect(acrossProjects.contains(Self.knownProjectClause))
        #expect(!acrossProjects.contains(Self.projectFolderClause))
        #expect(!acrossProjects.contains("to the project folder"))
        // The clause is the only difference.
        #expect(
            acrossProjects.replacingOccurrences(of: Self.knownProjectClause, with: Self.projectFolderClause)
                == inItsProject
        )
    }

    @Test
    func theWordingOfACoordinatorThatDoesNotDelegateByRoleIsUnchanged() throws {
        let reference = try #require(SystemPromptBuilder.taskOrchestrationSection(allowedToolNames: nil))
        let withTheFlag = try Self.section(delegatesByRole: false, worksAcrossProjects: true)

        #expect(withTheFlag == reference)
        #expect(!reference.contains(Self.projectFolderClause))
        #expect(!reference.contains(Self.knownProjectClause))

        // Without `agent.create` there is no delegation to word.
        let tasksOnly: Set<String> = ["tasks.create", "tasks.list", "tasks.update"]
        let direct = try Self.section(allowedToolNames: tasksOnly, delegatesByRole: true, worksAcrossProjects: false)
        let directAcrossProjects = try Self.section(
            allowedToolNames: tasksOnly,
            delegatesByRole: true,
            worksAcrossProjects: true
        )
        #expect(directAcrossProjects == direct)
    }

    // MARK: - Compositions

    @Test
    func theOrganizerContextNamesAKnownProjectWhereverItDelegates() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.profiles)
            let launch = try environment.folder("launch")

            let standalone = AgentStandaloneSystemPrompt.promptSections(
                cwd: launch.path,
                selectedAgentRole: .organizer
            )
            let standard = AgentSessionComposition.standardPromptSections(
                cwd: launch.path,
                allowedToolNames: nil,
                selectedAgent: Self.organizer
            )
            let provided = AgentSessionComposition.appProvidedPromptSections(
                "Provided instructions.",
                cwd: launch.path,
                allowedToolNames: nil,
                selectedAgent: Self.organizer
            )
            // Without a working directory the roster is not composed, but the
            // task workflow guidance still is.
            let withoutDirectory = AgentSessionComposition.appProvidedPromptSections(
                "Provided instructions.",
                allowedToolNames: nil,
                selectedAgent: Self.organizer
            )

            for (label, sections) in [
                ("standalone", standalone),
                ("standard", standard),
                ("provided", provided),
                ("without a working directory", withoutDirectory)
            ] {
                #expect(sections.dynamicContext.contains(Self.knownProjectClause), "\(label)")
                // Nothing the Organizer reads points at its own folder.
                for phrase in [
                    Self.projectFolderClause,
                    "to the project folder",
                    "inside your working directory",
                    "Projects in the launch folder"
                ] {
                    #expect(!sections.combinedPrompt.contains(phrase), "\(label): \(phrase)")
                }
            }
        }
    }

    @Test
    func theContextOfEveryOtherRoleDoesNotMentionKnownProjectsInTheWorkflowGuidance() async throws {
        try await Environment.run { environment in
            try AgentProfileStore.save(Self.profiles)
            let launch = try environment.folder("launch")
            let others: [AgentProfileRole?] = [nil] + AgentProfileRole.allCases.filter { !$0.worksAcrossProjects }
            let reference = try #require(SystemPromptBuilder.taskOrchestrationSection(allowedToolNames: nil))

            for role in others {
                let context = AgentStandaloneSystemPrompt.promptSections(
                    cwd: launch.path,
                    selectedAgentRole: role
                ).dynamicContext

                let label = role?.rawValue ?? "no role"
                #expect(context.contains(reference), "\(label)")
                #expect(!context.contains(Self.knownProjectClause), "\(label)")
                #expect(!context.contains("Known projects"), "\(label)")
            }
        }
    }
}
