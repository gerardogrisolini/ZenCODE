//
//  SystemPromptBuilder.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

/// The cacheable system instruction prefix and the mutable context that must
/// instead travel as the first user message of a session.
public struct SystemPromptSections: Sendable, Equatable {
    public let systemPrompt: String
    public let dynamicContext: String

    public init(systemPrompt: String, dynamicContext: String) {
        self.systemPrompt = systemPrompt
        self.dynamicContext = dynamicContext
    }

    public var combinedPrompt: String {
        [systemPrompt, dynamicContext]
            .compactMap(\.nilIfBlank)
            .joined(separator: "\n\n")
    }
}

public enum SystemPromptBuilder {
    public static func defaultAgentInstructions() -> String {
        joined([
            standaloneStaticPrompt(),
            taskOrchestrationSection(allowedToolNames: nil),
            standaloneLanguageSection
        ])
    }

    /// Splits the standard standalone prompt into its stable system prefix and
    /// session-specific context. Memory availability belongs to dynamic
    /// context only, through `memorySection`.
    /// `worktreeSection` (see ``worktreeSection(name:path:)``) follows the
    /// working-directory section when the session works in a worktree.
    /// Without `includesTaskOrchestration` the task workflow policy is left
    /// out: the Assistant hands its work to a delegated coordinator and never
    /// coordinates a task graph.
    public static func standalonePromptSections(
        cwd: String,
        agentsSection: String?,
        memorySection: String?,
        allowedToolNames: Set<String>? = nil,
        selectedSkillSection: String? = nil,
        responseLanguageSection: String? = nil,
        worktreeSection: String? = nil,
        includesTaskOrchestration: Bool = true
    ) -> SystemPromptSections {
        SystemPromptSections(
            systemPrompt: joined([
                standaloneBaseSection(),
                staticSkillSection,
                workingDirectorySection(path: cwd),
                worktreeSection,
                responseLanguageSection ?? standaloneLanguageSection,
                turnClosingSection(instruction: standaloneTurnClosingInstruction)
            ]),
            dynamicContext: joined([
                includesTaskOrchestration
                    ? taskOrchestrationSection(allowedToolNames: allowedToolNames)
                    : nil,
                collaborationSection(allowedToolNames: allowedToolNames),
                agentsSection,
                memorySection,
                selectedSkillSection == staticSkillSection ? nil : selectedSkillSection
            ])
        )
    }

    /// Stable across the workspace, tool selection, agent/profile, language,
    /// plan, and memory state. This is the complete context-independent
    /// standalone prompt retained for compatibility callers.
    public static func standaloneStaticPrompt() -> String {
        joined([
            standaloneBaseSection(),
            staticSkillSection,
            turnClosingSection(instruction: standaloneTurnClosingInstruction)
        ])
    }

    /// Returns guidance for deliberately using the session task graph only when the
    /// current tool surface can create, inspect, and update that graph.
    public static func taskOrchestrationSection(
        allowedToolNames: Set<String>?
    ) -> String? {
        guard taskWorkflowToolsAreAvailable(allowedToolNames) else {
            return nil
        }

        let delegationInstruction = agentDelegationIsAvailable(allowedToolNames)
            ? """
            Delegation policy:
            \(TaskRecord.agentSelectionPolicy)
            \(TaskRecord.delegationCostPolicy)
            While a task graph is active, every agent.create item needs its `taskID`. Delegate \
            independent runnable tasks together and serialize work on the same files. Validate each \
            delegated result; if it is not good, record the task as failed and call tasks.retry.
            """
            : "You cannot delegate in this session: do the graph work directly."

        return """
        Task workflow policy:
        Before work with several units, dependencies, concurrent delegation, or a need for durable \
        progress, retry, or review, create the session task graph with tasks.create, with all the \
        tasks in one call. Outside `/goal`, a single self-contained delegation or a short lookup \
        needs no graph. Pick work with tasks.list runnableOnly=true and record progress, outcomes, \
        blockers, and validation with tasks.update.
        For direct work set execution.executor to coordinator, move the task to in_progress before \
        you start, and mark it completed only after validating the result. Call tasks.retry before \
        a new attempt at failed or blocked work.
        Add a dependency only for a real prerequisite, a validation order, or files that cannot be \
        changed safely in parallel, never because of numbering. Do not split trivial work just to \
        create parallelism.

        \(delegationInstruction)
        """
    }

    /// Coordinator guidance for the shared chat, included whenever the tool
    /// surface can both delegate (`agent.create`) and message (`agent.message`),
    /// with or without a task graph.
    public static func collaborationSection(
        allowedToolNames: Set<String>?
    ) -> String? {
        if let allowedToolNames,
           !tool("agent.create", isAllowedBy: allowedToolNames)
            || !tool("agent.message", isAllowedBy: allowedToolNames) {
            return nil
        }
        return TaskRecord.collaborationPolicy
    }

    public static func taskWorkflowToolsAreAvailable(
        _ allowedToolNames: Set<String>?
    ) -> Bool {
        guard let allowedToolNames else {
            return true
        }
        return ["tasks.create", "tasks.list", "tasks.update"].allSatisfy {
            tool($0, isAllowedBy: allowedToolNames)
        }
    }

    /// Generates the exact provider-safe roster accepted by `agent.create`.
    /// The Assistant (``AgentProfile/isAssistant``) is never listed: it is
    /// never delegated to. When it is the only profile left, the notice that
    /// no profile is associated with the project replaces the roster.
    public static func delegatableAgentsSection(
        agents: [AgentProfile],
        allowedToolNames: Set<String>?,
        snapshot: AgentDelegationCatalogSnapshot
    ) -> String? {
        guard agentDelegationIsAvailable(allowedToolNames) else {
            return nil
        }
        let agents = agents.filter { !$0.isAssistant }
        guard !agents.isEmpty else {
            return noProjectAgentsSection(allowedToolNames: allowedToolNames)
        }
        let roster = AgentDelegationCatalog.roster(agents: agents, snapshot: snapshot)
            .filter {
                !$0.hasDeclaredBindings || !$0.delegatableBindings.isEmpty
            }
            .sorted {
                AgentDelegationCatalog.lookupKey($0.profile.displayName)
                    < AgentDelegationCatalog.lookupKey($1.profile.displayName)
            }
        guard !roster.isEmpty else {
            let reason = snapshot.unavailableReason.map { " Catalog unavailable: \($0)." } ?? ""
            return """
            Delegatable agent profiles and model bindings:
            No configured profile currently has a routable model binding.\(reason)
            Do not call agent.create until providers and agent bindings are reconfigured.
            """
        }

        let lines = roster.flatMap { resolved -> [String] in
            let roleSummary = delegationRoleSummary(for: resolved.profile)
            let tools = resolved.profile.tools.compactMap(\.nilIfBlank)
            let access = resolved.profile.readOnly ? "read-only" : "read-write"
            let role = "; role: \(resolved.profile.role.rawValue)"
            let toolsSummary = tools.isEmpty ? "none configured" : tools.joined(separator: ", ")
            let profileLine = "- \(resolved.profile.displayName) [\(access)\(role); tools: \(toolsSummary)]: \(roleSummary)"
            guard resolved.hasDeclaredBindings else {
                return [
                    profileLine,
                    "  - no configured bindings: inherits the main session model and provider; omit `model`."
                ]
            }
            let bindingLines = resolved.delegatableBindings.map { binding -> String in
                let capability = binding.capability ?? 1
                let provider = binding.providerTitle ?? "Unknown provider"
                let profileDefault = resolved.isDefault(binding) ? " | profile default" : ""
                return "  - provider: \(provider) | model: \(binding.modelTitle) "
                    + "| pass model: \(binding.selectionReference) "
                    + "| capability: \(capability)/10\(profileDefault)"
            }
            return [profileLine] + bindingLines
        }

        let selectionPolicy: String
        if taskWorkflowToolsAreAvailable(allowedToolNames) {
            selectionPolicy = ""
        } else {
            selectionPolicy = "\n\(TaskRecord.agentSelectionPolicy) \(TaskRecord.delegationCostPolicy)"
        }

        let rosterSection = """
        Delegatable agent profiles and model bindings:
        \(lines.joined(separator: "\n"))
        \(selectionPolicy)
        In every agent.create item pass the exact profile name as `profile` and, for a profile with \
        bindings, one of its exact `binding:...` values as `model`, never another name. Give each \
        sub-agent an explicit scope.
        """
        // The paragraph is offered only when a builder is actually delegatable:
        // `roster` already dropped the profiles with no routable binding.
        guard roster.contains(where: { $0.profile.role == .builder }) else {
            return rosterSection
        }
        return rosterSection + "\n\n" + missingToolDevelopmentSection
    }

    /// Roster replacement for a project that sees no agent profile: its saved
    /// association is empty (or names only profiles that no longer exist), or
    /// it has no saved association and no system profile exists. It is
    /// distinct from the "no routable model binding" notice because
    /// reconfiguring providers would not help: the operator has to associate
    /// profiles with the project.
    public static func noProjectAgentsSection(
        allowedToolNames: Set<String>?
    ) -> String? {
        guard agentDelegationIsAvailable(allowedToolNames) else {
            return nil
        }
        return """
        Delegatable agent profiles and model bindings:
        No agent profile is associated with this project, so none can be delegated.
        Do not call agent.create. The operator can associate profiles with this project using /agents.
        """
    }

    /// Roster replacement for the Assistant (``AgentProfile/isAssistant``):
    /// it never coordinates sub-agents or a task graph
    /// and names no profile or model; it hands the work it delegates to one
    /// delegated coordinator per project, created by role, and supervises it.
    /// `nil` when the tool grant cannot delegate.
    public static func delegatedCoordinatorHandoffSection(
        allowedToolNames: Set<String>?
    ) -> String? {
        guard agentDelegationIsAvailable(allowedToolNames) else {
            return nil
        }
        return """
        Delegation through a delegated coordinator:
        You never coordinate sub-agents or a task graph yourself: hand all the project work you \
        delegate to one delegated coordinator, created with agent.create, and supervise it. While \
        it is active, send it every new request or correction with agent.message, wait for it with \
        agent.wait, and answer its questions. Do not close it before it has finished; close it with \
        agent.close when its work is done and the next request concerns another project.
        """
    }

    /// Asks a coordinator to offer the operator the development of a new
    /// feature when it lacks a capability that none of its tools provides, or
    /// the change of an existing tool of a generated feature when that tool
    /// lacks something or could be improved, and to delegate the build or the
    /// change to a Builder once the operator agrees (or at once when the
    /// operator already asked for it). It opens with the rule that only a
    /// Builder creates, changes, or deletes a feature, so the features
    /// directory is read-only for everyone else.
    private static let missingToolDevelopmentSection = """
    Developing a missing tool:
    Only a Builder creates, changes, or deletes a feature, however small the change. For you \
    `~/.zencode/features` is read-only, with file tools and shell commands alike, and you never \
    have another role write there, unless you have the feature.* tools yourself.
    When none of your tools can do what a request needs, even in more steps, do not just say so: \
    end your reply with one short question offering to have a new feature developed. Offer in \
    the same way to change an existing tool that lacks something or could be improved; only \
    tools of generated features can be changed, not core or catalog ones. Delegate only after \
    the operator agrees, or at once when they already asked for it; as a sub-agent, ask your \
    coordinator with agent.message. Never have a feature deleted unless the operator asked.
    Delegate it with agent.create to a profile listed above whose role is `builder`. State the \
    capability, the tool name in a namespace no existing tool uses (for example \
    `changelog.build`), its inputs and outputs, and every constraint; for a change, the \
    existing tool and what to change. Never ask for credentials to be embedded. Then call \
    agent.wait: the tools the Builder enables join your tool list by themselves, so call them \
    directly. An installed feature that is only not selected needs the operator to select it \
    with /tools.
    """

    private static func delegationRoleSummary(for agent: AgentProfile) -> String {
        guard let instructions = agent.instructions?.nilIfBlank else {
            return "No role constraints declared."
        }
        return instructions
            .components(separatedBy: .newlines)
            .compactMap(\.nilIfBlank)
            .first
            ?? "No role constraints declared."
    }

    /// Stable, selection-independent instruction that advertises the skill
    /// tools. It is always identical regardless of which skills are selected,
    /// so changing the selection never alters the system prompt or the remote
    /// cache prefix. The model discovers the current selection at runtime via
    /// `skills.list` and loads guidance via `skills.read`.
    public static let staticSkillSection = """
    Prompt skills may change during this session. When a skill could be relevant, call `skills.list` to see the ones currently selected, then load its guidance with `skills.read` before following it.
    """

    /// Stable opening phrase of `staticSkillSection`, used to detect an already
    /// present skill instruction without matching the whole section.
    public static let staticSkillSectionMarker = "Prompt skills may change during this session."

    /// Normalizes a persisted prompt so its skill section is the stable,
    /// selection-independent instruction. Replaces both the current lazy-skill
    /// catalog and the legacy eager-skill section (and is idempotent), so
    /// restoring a session never replays obsolete, selection-derived guidance.
    ///
    /// The skill section ends where the next section of the prompt starts:
    /// the working directory, the response language or the turn-closing rule,
    /// whichever comes first after it. Everything from there on is kept as it
    /// is, so a prompt that already holds the stable instruction is returned
    /// unchanged and a restored session sends the system prompt it was saved
    /// with (the prefix a provider cached, the DS4 KV checkpoint).
    public static func replacingSelectedSkillSection(
        in prompt: String
    ) -> String {
        let markers = [
            staticSkillSectionMarker,
            "Selected prompt skills are available as supplemental context.",
            "Selected skill guidance for this task is supplemental context."
        ]
        guard let startRange = markers.compactMap({ prompt.range(of: $0) })
            .min(by: { $0.lowerBound < $1.lowerBound }) else {
            return prompt
        }

        let suffixMarkers = [
            "\n\n" + workingDirectorySectionHeading,
            "\n\nResponse language:",
            "\n\nTurn-closing rule:"
        ]
        let suffixStart = suffixMarkers.compactMap { marker in
            prompt.range(
                of: marker,
                range: startRange.lowerBound..<prompt.endIndex
            ).map(\.lowerBound)
        }
        .min()
            ?? prompt.endIndex

        let prefix = String(prompt[..<startRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = String(prompt[suffixStart...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let sections: [String?] = [
            prefix,
            staticSkillSection,
            suffix
        ]
        return sections
            .compactMap { $0?.nilIfBlank }
            .joined(separator: "\n\n")
    }

    public static func responseLanguageSection(languageName: String? = nil) -> String {
        if let languageName = languageName?.nilIfBlank {
            return """
            Response language:
            The response language for this session is locked to \(languageName): use it for all natural-language text, whatever the language of the current prompt or of an internal slash-command prompt. \(responseLanguageScope)
            """
        }

        return """
        Response language:
        Use the operating system language for all natural-language text. If it cannot be determined, use the language of the user's first visible prompt in this session, ignoring hidden prompts generated by slash commands. Keep that language for later turns, whatever the language of a later prompt. \(responseLanguageScope)
        """
    }

    /// What the response language applies to, shared by both variants of
    /// ``responseLanguageSection(languageName:)``.
    private static let responseLanguageScope = "This includes the text you write for other agents: agent.create prompts, task descriptions and acceptance criteria, and agent.message messages. Change it only if the user explicitly asks. Keep code, file paths, API names, tool names, and literal command output unchanged unless translation is requested."

    /// First line of ``workingDirectorySection(path:)``.
    static let workingDirectorySectionHeading = "Current task working directory for local tools:"

    public static func workingDirectorySection(path: String) -> String {
        """
        \(workingDirectorySectionHeading)
        - Working directory path: \(path)
        Resolve relative paths from this directory, and do not use another root unless the user asks.
        """
    }

    /// The section of a session whose working directory is the Git worktree
    /// `name` (`zen --worktree NAME`), whose branch has the same name. It
    /// follows ``workingDirectorySection(path:)`` in the stable system prefix.
    /// `path` is the worktree directory, which that section already names.
    public static func worktreeSection(name: String, path: String) -> String {
        """
        Git worktree:
        - This working directory is the Git worktree "\(name)" on branch "\(name)" of the project repository. Commit on this branch; do not switch branches, do not run git worktree commands, and do not touch the main working tree.
        """
    }

    public static func turnClosingSection(instruction: String) -> String {
        """
        Turn-closing rule:
        \(instruction)
        """
    }

    private static func agentDelegationIsAvailable(
        _ allowedToolNames: Set<String>?
    ) -> Bool {
        guard let allowedToolNames else {
            return true
        }
        return tool("agent.create", isAllowedBy: allowedToolNames)
    }

    private static func tool(
        _ name: String,
        isAllowedBy allowedToolNames: Set<String>
    ) -> Bool {
        ToolAllowlist.matches(name, in: allowedToolNames)
    }

    private static func standaloneBaseSection() -> String {
        """
        You are ZenCODE running as an autonomous CLI/ACP coding agent on the user's machine.

        Preserve unrelated user changes and do not revert work you did not make.
        """
    }
}
