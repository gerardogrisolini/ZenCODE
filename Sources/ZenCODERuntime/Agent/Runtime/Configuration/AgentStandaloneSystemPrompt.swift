//
//  AgentStandaloneSystemPrompt.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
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
    /// - Parameter promptFiles: The files already read for the session
    ///   (``AgentStandalonePromptFiles``, loaded with the same
    ///   `locksModelToSession`), so the composition reads nothing from disk;
    ///   with `nil` they are read now.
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
        worktreeSection: String? = nil,
        promptFiles: AgentStandalonePromptFiles? = nil
    ) -> SystemPromptSections {
        let promptFiles = promptFiles ?? AgentStandalonePromptFiles.load(
            cwd: cwd,
            locksModelToSession: locksModelToSession,
            fileManager: fileManager,
            globalAgentsDirectoryURL: globalAgentsDirectoryURL
        )
        // Composed at each call: it depends on this call's tool grant.
        let delegatableSection: String?
        if locksModelToSession {
            delegatableSection = nil
        } else if let catalog = promptFiles.catalog,
                  !promptFiles.projectProfiles.isEmpty {
            delegatableSection = SystemPromptBuilder.delegatableAgentsSection(
                agents: promptFiles.projectProfiles,
                allowedToolNames: allowedToolNames,
                snapshot: catalog
            )
        } else {
            delegatableSection = SystemPromptBuilder.noProjectAgentsSection(
                allowedToolNames: allowedToolNames
            )
        }
        let agentsSection = [
            selectedAgentSection,
            promptFiles.agentsSection,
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
