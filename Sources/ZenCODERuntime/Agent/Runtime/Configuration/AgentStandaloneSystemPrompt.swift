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
    /// - Parameter selectedAgentRole: The role of the selected profile. No
    ///   role changes the composition: every session lists the profiles
    ///   delegatable in its project.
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
              }()
        let agentsSection = [
            selectedAgentSection,
            agentsNotice,
            delegatableSection
        ]
            .compactMap { $0?.nilIfBlank }
            .joined(separator: "\n\n")
            .nilIfBlank
        return SystemPromptBuilder.standalonePromptSections(
            cwd: cwd,
            agentsSection: agentsSection,
            memorySection: memoryToolEnabled
                ? MemoryService.toolUsagePromptSection(
                    readOnly: AgentSessionComposition.memoryToolsAreReadOnly(allowedToolNames)
                )
                : nil,
            allowedToolNames: allowedToolNames,
            selectedSkillSection: selectedSkillSection,
            responseLanguageSection: responseLanguageSection,
            worktreeSection: worktreeSection
        )
    }
}
