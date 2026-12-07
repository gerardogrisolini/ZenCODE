//
//  AgentStandaloneSystemPrompt.swift
//  ZenCODE
//
//  Composition of the system prompt of a standalone agent session.
//

import ToolCore
import Foundation

public enum AgentStandaloneSystemPrompt {
    /// Composes the stable system prefix and the session's dynamic context.
    ///
    /// - Parameter knownProjects: Only read when `selectedAgentRole` works
    ///   across projects (``AgentProfileRole/worksAcrossProjects``); other
    ///   roles never get the listing and never read the registry of known
    ///   projects. The listing is a snapshot of ``KnownProjects``. A `nil`
    ///   value loads it now, so callers that compose once per session (ACP
    ///   `newSession`/load/agent mention, through `AgentCoreAppSessionFactory`)
    ///   read it at selection time, while callers that recompose the prompt per
    ///   turn must pass the snapshot they took at selection time.
    /// - Parameter worktreeSection: The Git worktree section of a session
    ///   whose `cwd` is a `--worktree` worktree
    ///   (``SystemPromptBuilder/worktreeSection(name:path:)``), placed right
    ///   after the working-directory section; `nil` otherwise.
    public static func promptSections(
        cwd: String,
        memoryToolEnabled: Bool = false,
        allowedToolNames: Set<String>? = nil,
        locksModelToSession: Bool = false,
        fileManager: FileManager = .default,
        globalAgentsDirectoryURL: URL? = nil,
        selectedAgentSection: String? = nil,
        selectedAgentRole: AgentProfileRole? = nil,
        knownProjects: KnownProjects? = nil,
        selectedSkillSection: String? = nil,
        responseLanguageSection: String? = nil,
        worktreeSection: String? = nil
    ) -> SystemPromptSections {
        let workingDirectory = URL(fileURLWithPath: cwd)
        let agentsNotice = AgentsContextService(
            fileManager: fileManager,
            globalAgentsDirectoryURL: globalAgentsDirectoryURL
        )
        .promptSection(workingDirectory: workingDirectory)
        // An organizer delegates by role, so it gets the role guidance instead
        // of the project roster: the runtime resolves the role per project.
        let delegatesByRole = selectedAgentRole?.delegatesByRole == true
        let worksAcrossProjects = selectedAgentRole?.worksAcrossProjects == true
        let delegatableSection: String? = locksModelToSession
            ? nil
            : {
                  let liveConfiguration = AgentDelegationCatalog.liveConfiguration(
                      fileManager: fileManager
                  )
                  // Only the profiles visible to this project are delegatable:
                  // the saved selection, or the system profiles when the
                  // project has none.
                  let projectProfiles = ProjectAgentSelectionStore.filter(
                      liveConfiguration.profiles,
                      workspaceRootURL: workingDirectory,
                      fileManager: fileManager
                  )
                  guard delegatesByRole else {
                      guard !projectProfiles.isEmpty else {
                          return SystemPromptBuilder.noProjectAgentsSection(
                              allowedToolNames: allowedToolNames
                          )
                      }
                      return SystemPromptBuilder.delegatableAgentsSection(
                          agents: projectProfiles,
                          allowedToolNames: allowedToolNames,
                          snapshot: liveConfiguration.catalog
                      )
                  }
                  // The organizer lists the roles of the profiles that can be
                  // delegated to. One that works across projects delegates to
                  // projects other than its own folder, and each sub-agent
                  // resolves the role among the profiles of its own project,
                  // so every configured profile counts.
                  let roleProfiles = worksAcrossProjects
                      ? liveConfiguration.profiles
                      : projectProfiles
                  guard !roleProfiles.isEmpty else {
                      return SystemPromptBuilder.noProjectAgentsSection(
                          allowedToolNames: allowedToolNames
                      )
                  }
                  return SystemPromptBuilder.roleDelegationSection(
                      allowedToolNames: allowedToolNames,
                      roles: AgentProfileRole.allCases.filter { role in
                          roleProfiles.contains { $0.role == role }
                      },
                      worksAcrossProjects: worksAcrossProjects,
                      // A Builder works in the coordinator's own folder, so the
                      // offer to build a missing tool follows the profiles
                      // visible to it.
                      missingToolDevelopment: projectProfiles.contains { $0.role == .builder }
                  )
              }()
        // The known-projects listing is independent of the model lock and of
        // the tool grant: it only tells the organizer which projects exist.
        let knownProjectsSection: String? = worksAcrossProjects
            ? SystemPromptBuilder.knownProjectsSection(
                knownProjects ?? KnownProjects.load(fileManager: fileManager)
            )
            : nil
        let agentsSection = [
            selectedAgentSection,
            agentsNotice,
            delegatableSection,
            knownProjectsSection
        ]
            .compactMap { $0?.nilIfBlank }
            .joined(separator: "\n\n")
            .nilIfBlank
        return SystemPromptBuilder.standalonePromptSections(
            cwd: cwd,
            agentsSection: agentsSection,
            memorySection: memoryToolEnabled
                ? MemoryService.toolUsagePromptSection(
                    readOnly: AgentSessionComposition.memoryToolsAreReadOnly(allowedToolNames),
                    worksAcrossProjects: worksAcrossProjects
                )
                : nil,
            allowedToolNames: allowedToolNames,
            selectedSkillSection: selectedSkillSection,
            responseLanguageSection: responseLanguageSection,
            delegatesByRole: delegatesByRole,
            worksAcrossProjects: worksAcrossProjects,
            worktreeSection: worktreeSection
        )
    }

    /// The signature that took the folders of the launch folder, which an
    /// Organizer session no longer lists. Both values are ignored: the session
    /// context lists the known projects (``KnownProjects``), as
    /// ``promptSections(cwd:memoryToolEnabled:allowedToolNames:locksModelToSession:fileManager:globalAgentsDirectoryURL:selectedAgentSection:selectedAgentRole:knownProjects:selectedSkillSection:responseLanguageSection:worktreeSection:)``
    /// composes it.
    @available(
        *,
        deprecated,
        message: "The launch folder is no longer listed: a session that works across projects lists its known projects. Pass knownProjects: instead of launchFolderProjects: and listLaunchFolder:, which are ignored."
    )
    @_disfavoredOverload
    public static func promptSections(
        cwd: String,
        memoryToolEnabled: Bool = false,
        allowedToolNames: Set<String>? = nil,
        locksModelToSession: Bool = false,
        fileManager: FileManager = .default,
        globalAgentsDirectoryURL: URL? = nil,
        selectedAgentSection: String? = nil,
        selectedAgentRole: AgentProfileRole? = nil,
        launchFolderProjects: LaunchFolderProjects? = nil,
        listLaunchFolder: (String) throws -> [String] = LaunchFolderProjects.defaultListDirectory,
        selectedSkillSection: String? = nil,
        responseLanguageSection: String? = nil,
        worktreeSection: String? = nil
    ) -> SystemPromptSections {
        promptSections(
            cwd: cwd,
            memoryToolEnabled: memoryToolEnabled,
            allowedToolNames: allowedToolNames,
            locksModelToSession: locksModelToSession,
            fileManager: fileManager,
            globalAgentsDirectoryURL: globalAgentsDirectoryURL,
            selectedAgentSection: selectedAgentSection,
            selectedAgentRole: selectedAgentRole,
            knownProjects: nil,
            selectedSkillSection: selectedSkillSection,
            responseLanguageSection: responseLanguageSection,
            worktreeSection: worktreeSection
        )
    }
}
