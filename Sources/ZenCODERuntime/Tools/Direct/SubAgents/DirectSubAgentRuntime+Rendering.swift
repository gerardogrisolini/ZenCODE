//
//  DirectSubAgentRuntime+Rendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    /// The feature workflow of a Builder created by `agent.create`, which
    /// mirrors the `/feature` wizard prompt
    /// (`TerminalChat.featureImplementationPrompt`) without its operator
    /// hand-offs. The `id` and `toolName` rules of step 2 are those enforced by
    /// `feature.scaffold` (`SwiftFeatureRuntime.isValidFeatureID`,
    /// `validationErrorsForToolNames`, `validateMCPBridgeToolPrefix`), and the
    /// namespace rule is the one a delegated Builder's scaffold, build,
    /// install, and enable enforce
    /// (`SwiftFeatureRuntime.ensureDelegatedFeatureNamespace`). Step 1 follows
    /// the exposure rule: only a generated, non-catalog feature this Builder
    /// built is exposed (`SwiftFeatureRuntime.recordBuilderOutcome`), and
    /// names the `feature.list` fields that mark a catalog feature
    /// (`SwiftFeatureStatus.source`, and `adoptedFrom`, which the manifest
    /// written for an installed optional feature or a local copy carries).
    static let delegatedFeatureDevelopmentSection = """
    Delegated feature development:
    The agent that created you needs a Swift feature built or changed. No /feature wizard and no operator are at your prompt, so run the whole workflow yourself with the feature.* tools; this section takes precedence over any profile instruction that tells you to hand a step to the operator or to /tools.
    1. Call feature.list first. When a generated feature already provides the capability, reuse it instead of creating a duplicate: change it with feature.edit if needed, then run feature.validate and feature.build on it and make sure it is enabled, because only a feature you built in this delegation is exposed. A bundled or optional catalog feature is never exposed this way: when one of them provides the capability, do not rebuild it and report that the operator has to select it with /tools. feature.list marks a catalog feature with `source` set to `bundled` or, once installed or copied locally, with an `adoptedFrom` value.
    2. For a new tool, call feature.scaffold with `id`, `displayName`, `description`, and `toolName`, and leave the scaffold disabled. The `id` must be new, start with a letter or digit, and contain only letters, digits, `.`, `_`, and `-` (never `..`); the `toolName` must not start with `feature.` or equal the name of a core tool. Give the tool a namespace of its own: `toolName` must not start with a namespace of the core tools (\(coreToolNamespaceList)), and the part of it up to its last dot must not be a namespace of another feature that feature.list reports; a scaffold or build that breaks this rule is refused. Pass `template: "mcp-bridge"` only when you were asked to bridge an MCP server, and only on macOS, the only platform where that template is available: it takes `toolPrefix` in place of `toolName`, and the prefix must not start with `feature.`, `local.`, `search.`, or `text.` and must be a namespace of its own too.
    3. Implement the real behavior in the generated package: tool description, input schema, output contract, and presentation metadata. Keep Swift tools 6.4 and the feature id. Never embed credentials, API keys, tokens, or passwords.
    4. Run feature.validate and fix every error, then feature.build and fix every failure. Only after both succeed, call feature.enable.
    5. A feature you built and enabled is exposed automatically to the session that delegated you, so for it do not tell anyone to use /tools or /feature. End with a report that names the feature id and, for each tool, its name, arguments, and one example call. If you cannot finish, leave the feature disabled and report the blocker.
    """

    /// The namespaces of the core catalog tools, as step 2 of
    /// ``delegatedFeatureDevelopmentSection`` lists them: the namespaces the
    /// delegated namespace check enforces
    /// (`SwiftFeatureRuntime.coreToolNamespaces`, each tool name up to and
    /// including its first dot), sorted, in backticks.
    static let coreToolNamespaceList: String = SwiftFeatureRuntime.coreToolNamespaces
        .map { "`\($0)`" }
        .joined(separator: ", ")

    /// The line that tells a delegated coordinator (a sub-agent created with
    /// `agent.create` `coordinator: true`) what it is: it owns the session task
    /// graph, including the one the session already had when it was created,
    /// and delegates by role, while the session that created it supervises it.
    /// It follows the `Shared chat` line, which it qualifies: the
    /// `coordinator` that line names is that supervising session.
    static let delegatedCoordinatorRoleLine = "Delegated coordinator: you are the delegated coordinator of this session. You own its task graph, and you create, wait for, and close sub-agents by role. A task graph the session already has is yours too: read it with tasks.list and assign its runnable tasks with agent.create and taskID before you create another. The session that created you supervises you and is reachable with agent.message to=\"coordinator\". Before you end a turn, wait for your own sub-agents with agent.wait: once the turn ends you stay idle until a message arrives in the chat."

    /// The prompt sections a delegated coordinator reads, in the order
    /// ``systemPrompt(name:taskID:taskAttemptID:allowedToolNames:selectedProfile:workingDirectory:responseLanguageSection:coordinatorSections:)``
    /// appends them: the task workflow policy (by role), the collaboration
    /// policy, and the role delegation. A section is left out when the tool
    /// grant (`allowedToolNames`) cannot use it; `nil` grants everything.
    ///
    /// - Parameter projectProfiles: The profiles visible to the coordinator's
    ///   working directory, which is where it delegates. Their roles (in
    ///   `AgentProfileRole.allCases` order) are the ones the role delegation
    ///   lists, and a Builder among them offers the development of a missing
    ///   tool, as ``AgentStandaloneSystemPrompt/promptSections(cwd:memoryToolEnabled:allowedToolNames:locksModelToSession:fileManager:globalAgentsDirectoryURL:selectedAgentSection:selectedAgentRole:knownProjects:selectedSkillSection:responseLanguageSection:worktreeSection:)``
    ///   does for an Organizer that stays in its project. With none, the
    ///   notice that no profile is associated with the project replaces the
    ///   role delegation. The response language is not a section here: it
    ///   stays the `responseLanguageSection` of `systemPrompt`.
    public static func coordinatorPromptSections(
        allowedToolNames: Set<String>?,
        projectProfiles: [AgentProfile]
    ) -> [String] {
        let delegationSection: String?
        if projectProfiles.isEmpty {
            delegationSection = SystemPromptBuilder.noProjectAgentsSection(
                allowedToolNames: allowedToolNames
            )
        } else {
            delegationSection = SystemPromptBuilder.roleDelegationSection(
                allowedToolNames: allowedToolNames,
                roles: AgentProfileRole.allCases.filter { role in
                    projectProfiles.contains { $0.role == role }
                },
                worksAcrossProjects: false,
                missingToolDevelopment: projectProfiles.contains { $0.role == .builder }
            )
        }
        return [
            SystemPromptBuilder.taskOrchestrationSection(
                allowedToolNames: allowedToolNames,
                delegatesByRole: true,
                worksAcrossProjects: false
            ),
            SystemPromptBuilder.collaborationSection(allowedToolNames: allowedToolNames),
            delegationSection
        ].compactMap { $0 }
    }

    /// - Parameter responseLanguageSection: The coordinator's locked
    ///   response-language section; `nil` keeps the generic rule.
    /// - Parameter coordinatorSections: Makes the sub-agent a delegated
    ///   coordinator (see ``delegatedCoordinatorRoleLine``) when it has no
    ///   `taskID`: the role line follows the `Shared chat` line and precedes
    ///   the working-directory section, and the sections (see
    ///   ``coordinatorPromptSections(allowedToolNames:projectProfiles:)``)
    ///   follow that section in the order received, ahead of the Builder
    ///   workflow and of the profile section, which stays last. They come
    ///   after the working directory because the role delegation refers to
    ///   "your working directory". `nil` (the default) leaves the prompt
    ///   unchanged, as does a `taskID`: a task-bound agent never coordinates.
    public static func systemPrompt(
        name: String,
        taskID: String? = nil,
        taskAttemptID: String? = nil,
        allowedToolNames: Set<String>? = nil,
        selectedProfile: AgentProfile? = nil,
        workingDirectory: URL? = nil,
        responseLanguageSection: String? = nil,
        coordinatorSections: [String]? = nil
    ) -> String {
        var lines = [
            "You are ZenCODE delegated sub-agent \(name).",
            responseLanguageSection?.nilIfBlank
                ?? SystemPromptBuilder.responseLanguageSection(),
            "You are running inside ZenCODE and receive the complete direct toolset available to this process, including local, shell, git, MCP, and sub-agent tools when exposed.",
            "Work only on the delegated scope. Be concise, concrete, and report blockers clearly.",
            "Briefly narrate progress at each meaningful step — what you are inspecting, deciding, building, or validating — rather than working silently. Your intermediate output is streamed to the coordinator, so short status updates let progress be observed incrementally instead of only seeing your final result."
        ]
        if let taskID {
            lines.append("Assigned task: \(taskID)")
            if let taskAttemptID {
                lines.append("Execution attempt: \(taskAttemptID)")
            }
            lines.append("You may use tasks.get/tasks.list to read only this task and its dependencies, and tasks.update only to append progress output to this active attempt.")
            lines.append("You must not change dependencies, reassign work, create nested sub-agents, mutate another task, or validate your own implementation. Final task state is recorded automatically from your outcome.")
            lines.append("After your turn completes you remain in standby while the task graph is active: you can receive and reply to messages from the coordinator and peers in the chat, but you cannot mutate the task graph or resume implementation. For new implementation work the coordinator will open a new attempt.")
        }
        lines.append("Shared chat: when you hit an ambiguity, a decision outside your brief, or a conflict with it, stop and ask with agent.message to=\"coordinator\" and awaitReply=true, and do not proceed on assumptions until the reply arrives. Do not use the chat for progress reports. Unless your role or profile defines its own protocol for questions, follow this rule.")
        // A delegated coordinator (never a task-bound agent) learns its role
        // right after the chat rule it qualifies.
        let delegatedCoordinatorSections = taskID == nil ? coordinatorSections : nil
        if delegatedCoordinatorSections != nil {
            lines.append(delegatedCoordinatorRoleLine)
        }
        // Only an explicit `agent.create` workingDirectory is announced; an
        // inherited directory leaves the prompt unchanged.
        if let workingDirectory {
            lines.append(SystemPromptBuilder.workingDirectorySection(path: workingDirectory.path))
        }
        for section in delegatedCoordinatorSections ?? [] {
            if let section = section.nilIfBlank {
                lines.append(section)
            }
        }
        // A Builder delegated by another agent has no /feature wizard and no
        // operator at its prompt: it gets the whole workflow, right before its
        // profile section so that it takes precedence over it. Only when its
        // grant admits `feature.scaffold`, since otherwise it cannot follow it.
        if selectedProfile?.role == .builder,
           DirectToolExecutor.isAllowed("feature.scaffold", allowedToolNames: allowedToolNames) {
            lines.append(delegatedFeatureDevelopmentSection)
        }
        if let profileSection = selectedProfile?.promptSection,
           !lines.contains(profileSection) {
            lines.append(profileSection)
        }
        return lines.joined(separator: "\n")
    }

    /// Renders one summary line per agent, in order:
    /// `- <id> name=<name> status=<status> pending=<bool>`, then, each one only
    /// when present, ` profile=<name>`, ` coordinator=true` (a delegated
    /// coordinator), ` parent=<agent id>` (an agent created by another agent),
    /// ` task=<id>`, ` attempt=<n>`, ` model=<id>`, and ` tool=<name>`. The
    /// identity fields (profile, coordinator, parent) come before the work
    /// fields; an ordinary agent, with neither coordinator nor parent, renders
    /// exactly as it always has.
    public static func renderSnapshots(
        _ snapshots: [AgentSnapshot],
        includeLatestOutput: Bool = false
    ) -> String {
        guard !snapshots.isEmpty else {
            return "No delegated sub-agents."
        }

        var lines = ["Sub-agents:"]
        for snapshot in snapshots {
            var summary = "- \(snapshot.id) name=\(snapshot.name) status=\(snapshot.status.rawValue) pending=\(snapshot.pending)"
            if let profileName = snapshot.profileName?.nilIfBlank {
                summary += " profile=\(profileName)"
            }
            if snapshot.isDelegatedCoordinator {
                summary += " coordinator=true"
            }
            if let parentAgentID = snapshot.parentAgentID?.nilIfBlank {
                summary += " parent=\(parentAgentID)"
            }
            if let taskID = snapshot.taskID?.nilIfBlank {
                summary += " task=\(taskID)"
            }
            if let ordinal = snapshot.taskAttemptOrdinal {
                summary += " attempt=\(ordinal)"
            }
            if let modelID = snapshot.modelID?.nilIfBlank {
                summary += " model=\(modelID)"
            }
            if let currentToolName = snapshot.currentToolName?.nilIfBlank {
                summary += " tool=\(currentToolName)"
            }
            lines.append(summary)
            if let activity = snapshot.currentActivity?.nilIfBlank {
                lines.append("  activity: \(activity)")
            }
            if includeLatestOutput,
               let latestError = snapshot.latestError?.nilIfBlank {
                lines.append("  latest_error: \(latestError)")
            }
            if includeLatestOutput,
               let latestOutput = snapshot.latestOutput?.nilIfBlank {
                lines.append("  latest_output:")
                lines.append(Self.indented(latestOutput))
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func indented(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { "    \($0)" }
            .joined(separator: "\n")
    }

    static func agentSortOrder(
        lhs: AgentRecord,
        rhs: AgentRecord
    ) -> Bool {
        if lhs.createdAt == rhs.createdAt {
            return lhs.id < rhs.id
        }
        return lhs.createdAt < rhs.createdAt
    }
}
