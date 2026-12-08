//
//  OrganizerTaskOrchestrationPromptTests+DelegatedCoordinator.swift
//  ZenCODE
//
//  The system prompt of a delegated coordinator: a sub-agent created with
//  `agent.create` `coordinator: true`, which owns the session task graph and
//  delegates by role while the session that created it supervises it. The
//  prompt is composed from pure functions of the tool grant and of the
//  profiles visible to the project, so nothing here reads the support
//  directory.
//

import Foundation
import Testing
@testable import ZenCODERuntime

extension OrganizerTaskOrchestrationPromptTests {
    private static let coordinatorLanguageSection = SystemPromptBuilder.responseLanguageSection(
        languageName: "Italian"
    )
    private static let developerProfile = AgentProfile(id: "developer", name: "Developer", role: .developer)
    private static let builderProfile = AgentProfile(id: "builder", name: "Builder", role: .builder)
    private static let reviewerProfile = AgentProfile(id: "reviewer", name: "Reviewer", role: .reviewer)

    /// A grant that can delegate and chat but cannot create a task graph.
    private static let grantWithoutTasksCreate: Set<String> = [
        "agent.create", "agent.wait", "agent.close", "agent.message", "tasks.list", "tasks.update"
    ]

    private static let taskWorkflowTitle = "Task workflow policy:"
    private static let roleSelectionClause = "Delegate by role:"
    private static let roleDelegationTitle = "Delegation by role:"
    private static let missingToolTitle = "Developing a missing tool:"
    private static let noProjectAgentsNotice =
        "No agent profile is associated with this project, so none can be delegated."

    /// The lines of the prompt that a sub-agent without a task, a working
    /// directory, or a profile has always read, as the prompt composes them.
    private static let basePromptLines = [
        "You are ZenCODE delegated sub-agent coordinator-agent.",
        coordinatorLanguageSection,
        "You are running inside ZenCODE and receive the complete direct toolset available to this process, including local, shell, git, MCP, and sub-agent tools when exposed.",
        "Work only on the delegated scope. Be concise, concrete, and report blockers clearly.",
        "Briefly narrate progress at each meaningful step \u{2014} what you are inspecting, deciding, building, or validating \u{2014} rather than working silently. Your intermediate output is streamed to the coordinator, so short status updates let progress be observed incrementally instead of only seeing your final result.",
        "Shared chat: when you hit an ambiguity, a decision outside your brief, or a conflict with it, stop and ask with agent.message to=\"coordinator\" and awaitReply=true, and do not proceed on assumptions until the reply arrives. Do not use the chat for progress reports. Unless your role or profile defines its own protocol for questions, follow this rule."
    ]

    private static func coordinatorSections(
        allowedToolNames: Set<String>? = nil,
        projectProfiles: [AgentProfile]
    ) -> [String] {
        DirectSubAgentRuntime.coordinatorPromptSections(
            allowedToolNames: allowedToolNames,
            projectProfiles: projectProfiles
        )
    }

    private static func delegatedCoordinatorPrompt(
        allowedToolNames: Set<String>? = nil,
        projectProfiles: [AgentProfile],
        taskID: String? = nil,
        selectedProfile: AgentProfile? = nil,
        workingDirectory: URL? = nil
    ) -> String {
        DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            taskID: taskID,
            allowedToolNames: allowedToolNames,
            selectedProfile: selectedProfile,
            workingDirectory: workingDirectory,
            responseLanguageSection: coordinatorLanguageSection,
            coordinatorSections: coordinatorSections(
                allowedToolNames: allowedToolNames,
                projectProfiles: projectProfiles
            )
        )
    }

    private static func position(of fragment: String, in prompt: String) throws -> String.Index {
        try #require(prompt.range(of: fragment), "\(fragment)").lowerBound
    }

    // MARK: - The sections

    @Test
    func aDelegatedCoordinatorWithoutAGrantLimitReadsEveryCoordinatorSection() {
        let prompt = Self.delegatedCoordinatorPrompt(
            projectProfiles: [Self.developerProfile, Self.builderProfile]
        )

        #expect(prompt.contains(Self.taskWorkflowTitle))
        #expect(prompt.contains(Self.roleSelectionClause))
        #expect(prompt.contains(Self.roleDelegationTitle))
        #expect(prompt.contains(TaskRecord.collaborationPolicy))
        #expect(prompt.contains(Self.missingToolTitle))
        #expect(prompt.contains(Self.coordinatorLanguageSection))
        // The role line is there, and the roster is the roles of the project,
        // never a list of profiles.
        #expect(prompt.contains(DirectSubAgentRuntime.delegatedCoordinatorRoleLine))
        #expect(prompt.contains("- developer: \(AgentProfileRole.developer.summary)"))
        #expect(prompt.contains("- builder: \(AgentProfileRole.builder.summary)"))
        #expect(!prompt.contains("- reviewer:"))
        #expect(!prompt.contains("Delegatable agent profiles and model bindings:"))
        // The project folder wording: a delegated coordinator does not work
        // across projects.
        #expect(prompt.contains("`workingDirectory` to the project folder, and `taskID`"))
        #expect(!prompt.contains("Known projects"))
    }

    @Test
    func theDelegatedCoordinatorSectionsAreTheTaskCollaborationAndRoleSectionsInThatOrder() throws {
        let sections = Self.coordinatorSections(
            projectProfiles: [Self.builderProfile, Self.developerProfile]
        )

        #expect(sections == [
            try #require(SystemPromptBuilder.taskOrchestrationSection(
                allowedToolNames: nil,
                delegatesByRole: true,
                worksAcrossProjects: false
            )),
            try #require(SystemPromptBuilder.collaborationSection(allowedToolNames: nil)),
            // The roles follow `AgentProfileRole.allCases`, not the order of
            // the profiles.
            try #require(SystemPromptBuilder.roleDelegationSection(
                allowedToolNames: nil,
                roles: [.developer, .builder],
                worksAcrossProjects: false,
                missingToolDevelopment: true
            ))
        ])
    }

    @Test
    func theRolesAreListedInTheOrderOfTheRolesWhateverTheOrderOfTheProfiles() throws {
        let prompt = Self.delegatedCoordinatorPrompt(
            projectProfiles: [Self.reviewerProfile, Self.builderProfile, Self.developerProfile]
        )

        let developer = try Self.position(of: "- developer:", in: prompt)
        let builder = try Self.position(of: "- builder:", in: prompt)
        let reviewer = try Self.position(of: "- reviewer:", in: prompt)
        #expect(developer < builder)
        #expect(builder < reviewer)
    }

    @Test
    func aGrantWithoutTasksCreateDropsTheTaskWorkflowAndKeepsTheRoleDelegation() {
        let grant = Self.grantWithoutTasksCreate
        let prompt = Self.delegatedCoordinatorPrompt(
            allowedToolNames: grant,
            projectProfiles: [Self.developerProfile, Self.builderProfile]
        )

        #expect(!prompt.contains(Self.taskWorkflowTitle))
        #expect(!prompt.contains(Self.roleSelectionClause))
        #expect(prompt.contains(Self.roleDelegationTitle))
        #expect(prompt.contains(TaskRecord.collaborationPolicy))
        #expect(prompt.contains(Self.missingToolTitle))
        #expect(prompt.contains(Self.coordinatorLanguageSection))
        #expect(prompt.contains(DirectSubAgentRuntime.delegatedCoordinatorRoleLine))
    }

    @Test
    func aGrantThatCannotDelegateLeavesOnlyTheRoleLine() {
        let readOnly: Set<String> = ["local.read"]
        #expect(Self.coordinatorSections(
            allowedToolNames: readOnly,
            projectProfiles: [Self.developerProfile]
        ).isEmpty)

        let prompt = Self.delegatedCoordinatorPrompt(
            allowedToolNames: readOnly,
            projectProfiles: [Self.developerProfile]
        )
        #expect(prompt == (Self.basePromptLines + [DirectSubAgentRuntime.delegatedCoordinatorRoleLine])
            .joined(separator: "\n"))
    }

    @Test
    func aGrantWithoutAgentCreateKeepsTheTaskWorkflowWithoutTheDelegationWording() {
        // Without `agent.create` the task graph is still the coordinator's:
        // only the delegation wording and the role delegation fall away.
        let tasksOnly: Set<String> = ["tasks.create", "tasks.list", "tasks.update"]
        let sections = Self.coordinatorSections(
            allowedToolNames: tasksOnly,
            projectProfiles: [Self.developerProfile]
        )

        #expect(sections.count == 1)
        #expect(sections.first?.hasPrefix(Self.taskWorkflowTitle) == true)
        #expect(sections.first?.contains(Self.roleSelectionClause) == false)
    }

    @Test
    func aProjectWithoutProfilesGetsTheNoAgentsNoticeInsteadOfTheRoleDelegation() {
        let prompt = Self.delegatedCoordinatorPrompt(projectProfiles: [])

        #expect(prompt.contains(Self.noProjectAgentsNotice))
        #expect(!prompt.contains(Self.roleDelegationTitle))
        #expect(!prompt.contains(Self.missingToolTitle))
        // The rest of the sections is there.
        #expect(prompt.contains(Self.taskWorkflowTitle))
        #expect(prompt.contains(TaskRecord.collaborationPolicy))
        #expect(prompt.contains(Self.coordinatorLanguageSection))
        // The notice is the last section, where the roles would be.
        let sections = Self.coordinatorSections(projectProfiles: [])
        #expect(sections.count == 3)
        #expect(sections.last == SystemPromptBuilder.noProjectAgentsSection(allowedToolNames: nil))
    }

    @Test
    func theNoAgentsNoticeNeedsTheAgentCreateGrantLikeTheRoleDelegation() {
        let grant: Set<String> = ["tasks.create", "tasks.list", "tasks.update"]
        let prompt = Self.delegatedCoordinatorPrompt(allowedToolNames: grant, projectProfiles: [])

        #expect(!prompt.contains(Self.noProjectAgentsNotice))
        #expect(!prompt.contains(Self.roleDelegationTitle))
    }

    @Test
    func aProjectWithoutABuilderDoesNotOfferToDevelopAMissingTool() {
        let prompt = Self.delegatedCoordinatorPrompt(
            projectProfiles: [Self.developerProfile, Self.reviewerProfile]
        )

        #expect(prompt.contains(Self.roleDelegationTitle))
        #expect(!prompt.contains(Self.missingToolTitle))
        #expect(!prompt.contains("- builder:"))
    }

    @Test
    func theMissingToolParagraphOffersTheFeatureAndDelegatesAfterTheOperatorAgrees() throws {
        let rosterSection = try #require(SystemPromptBuilder.delegatableAgentsSection(
            agents: [Self.builderProfile],
            allowedToolNames: nil,
            snapshot: .available(models: [])
        ))
        let roleSection = try #require(SystemPromptBuilder.roleDelegationSection(
            allowedToolNames: nil,
            roles: [.builder]
        ))
        let paragraphs = [
            (
                path: "roster",
                section: rosterSection,
                instruction: "To have it built, delegate it with agent.create to a profile listed above whose role is `builder`."
            ),
            (
                path: "role",
                section: roleSection,
                instruction: "To have it built, delegate it with agent.create using `profileRole: \"builder\"`."
            )
        ]

        for (path, section, instruction) in paragraphs {
            let paragraph = try #require(
                section.range(of: Self.missingToolTitle).map { String(section[$0.lowerBound...]) },
                "\(path)"
            )

            #expect(paragraph.contains("do not just answer that you cannot do it"), "\(path)")
            #expect(paragraph.contains("delegate only after the operator agrees"), "\(path)")
            #expect(
                paragraph.contains("When the operator has already asked you for such a tool, delegate without asking."),
                "\(path)"
            )
            #expect(paragraph.contains(instruction), "\(path)")
            #expect(!paragraph.contains("you may have it built"), "\(path)")
        }
    }

    // MARK: - The role line

    @Test
    func theRoleLineSaysWhoTheDelegatedCoordinatorIsAndWhoSupervisesIt() {
        let line = DirectSubAgentRuntime.delegatedCoordinatorRoleLine

        #expect(line.hasPrefix("Delegated coordinator: you are the delegated coordinator of this session."))
        #expect(line.contains("You own its task graph"))
        #expect(line.contains("create, wait for, and close sub-agents by role"))
        #expect(line.contains("The session that created you supervises you"))
        #expect(line.contains("agent.message to=\"coordinator\""))
        #expect(line.contains("Before you end a turn, wait for your own sub-agents with agent.wait"))
        #expect(line.contains("you stay idle until a message arrives in the chat"))
        // One line, like the other lines of the prompt.
        #expect(!line.contains("\n"))
    }

    @Test
    func theRoleLineFollowsTheSharedChatLineAndTheSectionsFollowTheWorkingDirectory() throws {
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-coordinator-prompt-\(UUID().uuidString)", isDirectory: true)
        let profile = AgentProfile(
            id: "organizer",
            name: "Organizer",
            instructions: "Coordinate the work.",
            role: .organizer
        )
        let prompt = Self.delegatedCoordinatorPrompt(
            projectProfiles: [Self.developerProfile, Self.builderProfile],
            selectedProfile: profile,
            workingDirectory: workingDirectory
        )

        let sharedChat = try Self.position(of: "Shared chat:", in: prompt)
        let roleLine = try Self.position(of: DirectSubAgentRuntime.delegatedCoordinatorRoleLine, in: prompt)
        let directory = try Self.position(of: SystemPromptBuilder.workingDirectorySectionHeading, in: prompt)
        let taskWorkflow = try Self.position(of: Self.taskWorkflowTitle, in: prompt)
        let collaboration = try Self.position(of: TaskRecord.collaborationPolicy, in: prompt)
        let roleDelegation = try Self.position(of: Self.roleDelegationTitle, in: prompt)
        let missingTool = try Self.position(of: Self.missingToolTitle, in: prompt)
        let profileSection = try Self.position(of: "Selected agent: Organizer", in: prompt)

        #expect(sharedChat < roleLine)
        #expect(roleLine < directory)
        #expect(directory < taskWorkflow)
        #expect(taskWorkflow < collaboration)
        #expect(collaboration < roleDelegation)
        #expect(roleDelegation < missingTool)
        // The profile section stays last, so it takes precedence.
        #expect(missingTool < profileSection)
        #expect(prompt.hasSuffix(try #require(profile.promptSection)))
        // The role line is the line right after the Shared chat line.
        #expect(prompt.contains("follow this rule.\n\(DirectSubAgentRuntime.delegatedCoordinatorRoleLine)\n"))
    }

    // MARK: - What does not change

    @Test
    func withoutCoordinatorSectionsThePromptIsTheOneProducedToday() {
        let reference = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            responseLanguageSection: Self.coordinatorLanguageSection
        )
        let withTheDefault = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            responseLanguageSection: Self.coordinatorLanguageSection,
            coordinatorSections: nil
        )

        #expect(withTheDefault == reference)
        // The expected string, composed line by line.
        #expect(reference == Self.basePromptLines.joined(separator: "\n"))
        #expect(!reference.contains("Delegated coordinator:"))
        #expect(!reference.contains(Self.taskWorkflowTitle))
    }

    @Test
    func withoutCoordinatorSectionsAWorkingDirectoryAndAProfileKeepTheirPlaceInThePrompt() throws {
        let workingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-coordinator-prompt-\(UUID().uuidString)", isDirectory: true)
        let profile = AgentProfile(
            id: "organizer",
            name: "Organizer",
            instructions: "Coordinate the work.",
            role: .organizer
        )

        let prompt = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            selectedProfile: profile,
            workingDirectory: workingDirectory,
            responseLanguageSection: Self.coordinatorLanguageSection,
            coordinatorSections: nil
        )

        #expect(prompt == (Self.basePromptLines + [
            SystemPromptBuilder.workingDirectorySection(path: workingDirectory.path),
            try #require(profile.promptSection)
        ]).joined(separator: "\n"))
    }

    @Test
    func aTaskBoundAgentNeverBecomesACoordinatorWhateverSectionsItIsGiven() {
        let sections = Self.coordinatorSections(projectProfiles: [Self.developerProfile])
        let reference = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            taskID: "task-1",
            taskAttemptID: "attempt-1",
            responseLanguageSection: Self.coordinatorLanguageSection
        )
        let withSections = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            taskID: "task-1",
            taskAttemptID: "attempt-1",
            responseLanguageSection: Self.coordinatorLanguageSection,
            coordinatorSections: sections
        )

        #expect(withSections == reference)
        #expect(!withSections.contains("Delegated coordinator:"))
        #expect(!withSections.contains(Self.roleDelegationTitle))
    }

    // MARK: - The sections received

    @Test
    func theSectionsReceivedAreAppendedInTheOrderReceivedWithoutTheBlankOnes() {
        let prompt = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            responseLanguageSection: Self.coordinatorLanguageSection,
            coordinatorSections: ["Second section.", " \n ", "First section."]
        )

        #expect(prompt == (Self.basePromptLines + [
            DirectSubAgentRuntime.delegatedCoordinatorRoleLine,
            "Second section.",
            "First section."
        ]).joined(separator: "\n"))
    }

    @Test
    func noSectionsAtAllStillMakesTheAgentAnAnnouncedCoordinator() {
        let prompt = DirectSubAgentRuntime.systemPrompt(
            name: "coordinator-agent",
            responseLanguageSection: Self.coordinatorLanguageSection,
            coordinatorSections: []
        )

        #expect(prompt == (Self.basePromptLines + [DirectSubAgentRuntime.delegatedCoordinatorRoleLine])
            .joined(separator: "\n"))
    }
}
