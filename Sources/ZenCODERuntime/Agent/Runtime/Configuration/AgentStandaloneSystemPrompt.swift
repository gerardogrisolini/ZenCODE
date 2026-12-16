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
    ///   role changes the composition: a custom `generic` profile lists the
    ///   profiles delegatable in its project like any other.
    /// - Parameter selectedAgentIsAssistant: Whether the selected profile is
    ///   the Assistant (``AgentProfile/isAssistant``). The Assistant reads the
    ///   hand-off to a delegated coordinator
    ///   (``SystemPromptBuilder/delegatedCoordinatorHandoffSection(allowedToolNames:)``)
    ///   in place of the roster, and no task workflow policy.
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
        selectedAgentIsAssistant: Bool = false,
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
        let handsOffToDelegatedCoordinator = selectedAgentIsAssistant
        let delegatableSection: String?
        if locksModelToSession {
            delegatableSection = nil
        } else if handsOffToDelegatedCoordinator {
            delegatableSection = SystemPromptBuilder.delegatedCoordinatorHandoffSection(
                allowedToolNames: allowedToolNames
            )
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
            worktreeSection: worktreeSection,
            includesTaskOrchestration: !handsOffToDelegatedCoordinator
        )
    }
}
