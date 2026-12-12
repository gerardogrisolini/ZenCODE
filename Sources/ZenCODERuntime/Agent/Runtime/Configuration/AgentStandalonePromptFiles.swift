//
//  AgentStandalonePromptFiles.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The files the system prompt of a standalone session is composed from.
//

import Foundation

/// What a standalone session reads from disk to compose its system prompt: the
/// `AGENTS.md` context, the profiles delegatable in the project, and the model
/// catalog they resolve against. A channel that keeps a session alive loads it
/// once and passes it to every composition (`promptFiles` of
/// ``AgentStandaloneSystemPrompt``), so a changed file does not alter a running
/// session; the delegatable section itself is composed at each call.
public struct AgentStandalonePromptFiles: Sendable {
    /// The global and project `AGENTS.md` as
    /// ``AgentsContextService/promptSection(workingDirectory:)`` renders them;
    /// `nil` when neither adds anything.
    public let agentsSection: String?
    /// The delegatable profiles, filtered by the project's saved selection;
    /// empty when the project has none or the model is locked to the session.
    public let projectProfiles: [AgentProfile]
    /// The model catalog the profiles resolve against; `nil` when the model is
    /// locked to the session.
    public let catalog: AgentDelegationCatalogSnapshot?

    public init(
        agentsSection: String?,
        projectProfiles: [AgentProfile],
        catalog: AgentDelegationCatalogSnapshot?
    ) {
        self.agentsSection = agentsSection
        self.projectProfiles = projectProfiles
        self.catalog = catalog
    }

    /// Reads the files of a session working in `cwd`. With
    /// `locksModelToSession` (hosted runs, which list no delegatable profile)
    /// the manifests are not read. `globalAgentsDirectoryURL` is the folder of
    /// the global `AGENTS.md`, the support directory when `nil`.
    public static func load(
        cwd: String,
        locksModelToSession: Bool,
        fileManager: FileManager = .default,
        globalAgentsDirectoryURL: URL? = nil
    ) -> AgentStandalonePromptFiles {
        let workingDirectory = URL(fileURLWithPath: cwd)
        let agentsSection = AgentsContextService(
            fileManager: fileManager,
            globalAgentsDirectoryURL: globalAgentsDirectoryURL
        )
        .promptSection(workingDirectory: workingDirectory)
        guard !locksModelToSession else {
            return AgentStandalonePromptFiles(
                agentsSection: agentsSection,
                projectProfiles: [],
                catalog: nil
            )
        }
        let liveConfiguration = AgentDelegationCatalog.liveConfiguration(
            fileManager: fileManager
        )
        // Only the profiles visible to this project are delegatable: the
        // saved selection, or the system profiles when the project has none.
        let projectProfiles = ProjectAgentSelectionStore.filter(
            liveConfiguration.profiles,
            workspaceRootURL: workingDirectory,
            fileManager: fileManager
        )
        return AgentStandalonePromptFiles(
            agentsSection: agentsSection,
            projectProfiles: projectProfiles,
            catalog: liveConfiguration.catalog
        )
    }
}
