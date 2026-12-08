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
    public static func standalonePromptSections(
        cwd: String,
        agentsSection: String?,
        memorySection: String?,
        allowedToolNames: Set<String>? = nil,
        selectedSkillSection: String? = nil,
        responseLanguageSection: String? = nil,
        delegatesByRole: Bool = false,
        worksAcrossProjects: Bool = false,
        worktreeSection: String? = nil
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
                taskOrchestrationSection(
                    allowedToolNames: allowedToolNames,
                    delegatesByRole: delegatesByRole,
                    worksAcrossProjects: worksAcrossProjects
                ),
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
    ///
    /// A coordinator whose profile role delegates by role (`delegatesByRole`)
    /// never names a profile or model, so, when it can delegate, its guidance
    /// replaces the profile selection and cost wording with role delegation;
    /// every other coordinator keeps the original text.
    ///
    /// A coordinator that also works across projects (`worksAcrossProjects`,
    /// see ``AgentProfileRole/worksAcrossProjects``) names a known project in
    /// `workingDirectory` (see ``knownProjectsSection(_:)``) instead of the
    /// project folder.
    public static func taskOrchestrationSection(
        allowedToolNames: Set<String>?,
        delegatesByRole: Bool = false,
        worksAcrossProjects: Bool = false
    ) -> String? {
        guard taskWorkflowToolsAreAvailable(allowedToolNames) else {
            return nil
        }

        let delegationIsAvailable = agentDelegationIsAvailable(allowedToolNames)
        let usesRoleDelegation = delegatesByRole && delegationIsAvailable
        let workingDirectoryTarget = worksAcrossProjects
            ? "a known project (its name or absolute path, see Known projects)"
            : "the project folder"
        let delegationInstruction: String
        if delegationIsAvailable {
            let delegationCostSentence = usesRoleDelegation
                ? ""
                : "\(TaskRecord.delegationCostPolicy) "
            let agentSelectionSentence = usesRoleDelegation
                ? """
                Delegate by role: in each item set `profileRole` to the role that fits the task \
                type and required tools, `workingDirectory` to \(workingDirectoryTarget), and `taskID`; \
                omit `complexity`, because the task's complexity applies, and never pass `profile` \
                or `model`: the runtime selects the profile associated with that project and the \
                lowest-capability authorized binding that meets the task complexity.
                """
                : """
                Select the agent profile and binding from the delegatable roster by the agent \
                selection policy above.
                """
            delegationInstruction = """
            In `/goal`, execute graph work directly or delegate when useful; delegation is optional. \
            For other task graphs, prefer delegation for non-trivial work whenever a compatible \
            profile has the tools required to perform it. Execute other graph work directly only \
            when it is trivial, delegation offers no meaningful benefit, no compatible profile \
            can perform it, or shared mutable state makes delegation unsafe. \
            \(delegationCostSentence)\
            When delegating graph work, put \
            the task ID returned by tasks.create/tasks.list in each canonical \
            agent.create `agents` item as `taskID`; never pass taskID as a root argument. This \
            claims the assignment and execution attempt atomically. \(agentSelectionSentence) \
            Delegate independent runnable tasks together when \
            parallel execution is safe and useful; serialize work that mutates overlapping \
            files or shared state. When a task graph is already active, every delegated agent \
            must use `agents[].taskID`; do not create taskless agents outside that workflow. A \
            `/goal` graph remains persistent even for entirely direct work; its normal tool grant \
            remains unchanged. For substantial self-contained work outside `/goal` that \
            fits one compatible sub-agent, prefer a single delegation without manufacturing a \
            task graph. \
            After a delegated `/goal` implementation task completes, validate its result. If validation \
            is negative, record the task as failed and call tasks.retry before starting a new attempt.
            """
        } else {
            delegationInstruction = """
            When agent.create is unavailable, execute runnable graph work directly, including \
            in `/goal`, and record its lifecycle with tasks.update. Delegation is optional; \
            do not request unavailable tools or bypass the current permission boundary.
            """
        }

        // A role-delegating coordinator keeps the agent selection policy it
        // used to read in the `complexity` field of the task tool schemas,
        // which no longer repeat it.
        let agentSelectionPolicySentence = usesRoleDelegation
            ? "The runtime uses each task's complexity to select the model binding of the delegated role. "
                + "Agent selection policy: \(TaskRecord.agentSelectionPolicy)"
            : "Agent selection policy: \(TaskRecord.agentSelectionPolicy)"

        return """
        Task workflow policy:
        Before launching multiple delegated agents or beginning work with multiple phases, \
        decide whether the request is a coordinated workflow. Create the session task graph \
        with tasks.create first when work has multiple units, dependencies, concurrent delegation, durable \
        progress, retry, validation, or review requirements. Define all work items in one \
        canonical tasks.create `tasks` array; do not mix root-level single-task fields or the \
        legacy `items` alias. Give every item a stable `id`, `title`, `description`, `complexity`, \
        explicit `dependsOn` array (empty for independent work), `acceptanceCriteria`, and \
        `execution`. Then use tasks.list with runnableOnly=true to choose work and \
        tasks.update to record progress, outcomes, blockers, and validation.

        For direct work, declare execution.executor as coordinator and use tasks.update to move \
        pending work to in_progress before execution, then mark it completed after validating \
        the result. Use tasks.retry for failed or blocked work before starting a new attempt. \
        `/goal` keeps this persistent DAG and continues until completion or a genuine blocker, \
        whether work is direct, delegated, or mixed.

        When defining tasks, prefer a dependency graph that maximizes safe, useful parallelism \
        over a linear sequence. Add an edge only for a real prerequisite, required output or \
        decision, validation ordering, or a shared mutable resource that cannot be changed \
        safely in parallel. Never serialize tasks merely because they appear in a numbered \
        order. Give independent tasks empty dependencies when parallel execution reduces elapsed \
        time or separates ownership cleanly. Keep work sequential when concurrency offers no \
        meaningful benefit, would create overlapping edits, or adds coordination risk; do not \
        split trivial work solely to manufacture parallelism.

        Complexity: set tasks.create `complexity` (1–10) on every task. \
        \(TaskRecord.complexityRubric). \
        \(agentSelectionPolicySentence)

        \(delegationInstruction)
        Outside `/goal`, a single self-contained delegation or a short disposable lookup does not require a \
        task graph.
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
    public static func delegatableAgentsSection(
        agents: [AgentProfile],
        allowedToolNames: Set<String>?,
        snapshot: AgentDelegationCatalogSnapshot
    ) -> String? {
        guard agentDelegationIsAvailable(allowedToolNames) else {
            return nil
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
            selectionPolicy = "\nSelect a role/tool-compatible profile first. When it has bindings, choose the lowest-capability listed binding that meets the task; otherwise inherit the main session model without inventing a capability rating. "
                + TaskRecord.delegationCostPolicy
        }

        let rosterSection = """
        Delegatable agent profiles and model bindings:
        \(lines.joined(separator: "\n"))
        \(selectionPolicy)
        In every agent.create `agents` item, pass the exact profile name as `profile`. Omit `profileRole` and `complexity`: \
        the role listed beside a profile helps you choose it; it is not another argument to send. For profiles with configured bindings, \
        pass the exact `binding:...` value shown after “pass model” as `model`; it is required for those profiles. \
        Do not substitute provider names, display names, raw model slugs, or aliases for a binding. Give each sub-agent \
        an explicit scope.
        """
        // The paragraph is offered only when a builder is actually delegatable:
        // `roster` already dropped the profiles with no routable binding.
        guard roster.contains(where: { $0.profile.role == .builder }) else {
            return rosterSection
        }
        return rosterSection + "\n\n" + missingToolDevelopmentSection(
            delegationInstruction: "To have it built, delegate it with agent.create to a profile listed above whose role is `builder`."
        )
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

    /// Roster replacement for a coordinator whose profile role delegates by
    /// role (see ``AgentProfileRole/delegatesByRole``). It lists no profile or
    /// model: each project resolves the role to its own profile and binding.
    /// `roles` are the roles listed, in the order they are listed; the section
    /// is omitted when there are none.
    ///
    /// - Parameter worksAcrossProjects: Whether the coordinator works above
    ///   the projects (see ``AgentProfileRole/worksAcrossProjects``). Its
    ///   `workingDirectory` then names a known project (see
    ///   ``knownProjectsSection(_:)``) and only a Builder item may omit it;
    ///   otherwise it is a folder inside the coordinator's working directory.
    /// - Parameter missingToolDevelopment: Whether the section offers to have
    ///   a missing tool built by a delegated Builder; `nil` offers it when
    ///   `roles` has the Builder. A coordinator that lists the roles of every
    ///   configured profile passes whether a Builder is visible to its own
    ///   working directory, which is where that Builder works.
    public static func roleDelegationSection(
        allowedToolNames: Set<String>?,
        roles: [AgentProfileRole],
        worksAcrossProjects: Bool = false,
        missingToolDevelopment: Bool? = nil
    ) -> String? {
        guard agentDelegationIsAvailable(allowedToolNames), !roles.isEmpty else {
            return nil
        }
        let roleLines = roles
            .map { "- \($0.rawValue): \($0.summary)" }
            .joined(separator: "\n")
        let workingDirectoryClause = worksAcrossProjects
            ? "`workingDirectory` (the name or absolute path of a known project, see Known projects; required except with `profileRole: \"builder\"`)"
            : "`workingDirectory` (the project folder, an existing directory inside your working directory)"
        let roleSection = """
        Delegation by role:
        You delegate by profile role, never by profile name: each project resolves the role to its own associated profiles and model bindings, so a profile or model you name may not exist there.
        \(roleLines)
        In every agent.create `agents` item pass `profileRole`, `complexity` (1-10: \(TaskRecord.complexityRubric)), \(workingDirectoryClause), and a precise `prompt`. Omit `complexity` when the item has `taskID`: the task's complexity applies. Never pass `profile` or `model`: the runtime picks the profile visible to that project and the lowest-capability authorized binding that meets the complexity (otherwise its highest binding, reporting the capability gap), and the agent.create result names the chosen profile and model.
        """
        guard missingToolDevelopment ?? roles.contains(.builder) else {
            return roleSection
        }
        return roleSection + "\n\n" + missingToolDevelopmentSection(
            delegationInstruction: "To have it built, delegate it with agent.create using `profileRole: \"builder\"`."
        )
    }

    /// Asks a coordinator to offer the operator the development of a new
    /// feature when it lacks a capability that none of its tools provides, and
    /// to delegate the build to a Builder once the operator agrees (or at once
    /// when the operator already asked for it). The text is shared by the
    /// profile roster and the role delegation; only `delegationInstruction`, the
    /// sentence that names how the Builder is selected, differs between them.
    private static func missingToolDevelopmentSection(
        delegationInstruction: String
    ) -> String {
        """
        Developing a missing tool:
        When a request needs a capability that none of your available tools provides, do not just answer that you cannot do it: offer to have a new feature developed for it. End your reply with one short question in the response language, for example "None of my tools can do this. Do you want me to have a new feature developed to solve it?", and delegate only after the operator agrees; as a sub-agent, ask your coordinator with agent.message instead. When the operator has already asked you for such a tool, delegate without asking. Offer it only when your tools really cannot do the work; when they can, even in more steps, use them. \(delegationInstruction) In the prompt state the capability, the tool name you expect in a namespace that no existing tool uses (for example `changelog.build`, not `git.changelog`), its inputs and outputs, and every constraint; never ask for credentials to be embedded. Then call agent.wait. A feature that sub-agent builds and enables is exposed to this session automatically: its tools are in your tool list from your next step, and the agent.wait or agent.get result names them, so call them directly without /tools. An installed feature that is merely not selected is not exposed this way: ask the operator to select it with /tools.
        """
    }

    /// Lists the projects ZenCODE knows for a coordinator that works above the
    /// projects (see ``AgentProfileRole/worksAcrossProjects``), so it can name
    /// the project of each delegated item. The snapshot is the one read when
    /// the agent was selected: the text says so, because the list does not
    /// follow projects that become known later.
    ///
    /// Projects that share a name are listed one per path, with a sentence that
    /// asks for the absolute path, because a name alone does not tell them
    /// apart.
    public static func knownProjectsSection(_ projects: KnownProjects) -> String {
        var lines = [
            "Known projects:",
            "Folders in which a ZenCODE session was opened, read when this agent was selected (a project that becomes known later appears after the agent is selected again). To work on one, pass its name or its absolute path as `workingDirectory` of `agent.create`."
        ]
        guard !projects.projects.isEmpty || projects.omittedCount > 0 else {
            lines.append("No project is known yet: a folder becomes known when a ZenCODE session is opened in it.")
            return lines.joined(separator: "\n")
        }
        lines += projects.projects.map { "- \($0.name) \u{2014} \($0.path)" }
        if projects.omittedCount > 0 {
            lines.append(
                "(\(projects.omittedCount) more project\(projects.omittedCount == 1 ? "" : "s") not listed.)"
            )
        }
        var seenNames = Set<String>()
        var sharedNames: [String] = []
        for project in projects.projects where !seenNames.insert(project.name).inserted {
            if !sharedNames.contains(project.name) {
                sharedNames.append(project.name)
            }
        }
        if !sharedNames.isEmpty {
            let names = sharedNames.map { "`\($0)`" }.joined(separator: ", ")
            lines.append(
                "Several projects share a name (\(names)): a name alone does not tell them apart, so pass the absolute path of the one you mean."
            )
        }
        return lines.joined(separator: "\n")
    }

    /// Lists the folders directly inside the launch folder. An Organizer
    /// session no longer lists them: it lists the known projects instead.
    @available(
        *,
        deprecated,
        message: "A session that works across projects lists the known projects, not the folders of its launch folder. Use knownProjectsSection(_:); the folders passed here are ignored."
    )
    public static func launchFolderProjectsSection(
        _ projects: LaunchFolderProjects
    ) -> String {
        knownProjectsSection(KnownProjects.load())
    }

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
    Prompt skills may change during this session. When a selected skill is relevant, call `skills.list` to see the currently selected skills (name and description), then call `skills.read` with a listed name to load that skill's paginated guidance. Only skills selected for this session can be read. `skills.read` is a reader, not an executor, and cannot access arbitrary filesystem paths; it reads only selected-skill guidance or a relative regular resource within that skill's boundary. For a referenced script, if `local.exec` is available and the documented command is authorized, execute it with the interpreter and arguments documented by the skill. If `local.exec` is unavailable or unauthorized, report a blocker instead of inspecting the script or inventing a path. Resolve relative script and resource paths from the real installed skill directory reported by `skills.read`; that directory takes precedence over stale or example paths in the guidance.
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
            The response language for this session is locked to \(languageName). Use \(languageName) for all natural-language replies, including final answers, summaries, review findings, and correction plans, even when the current prompt or an internal slash-command prompt is written in another language. Also write in \(languageName) the natural-language text you author for other agents: delegated-agent prompts in agent.create, task descriptions and acceptance criteria, and agent.message messages. Only change this if the user explicitly asks to change the session response language. Keep code, file paths, API names, tool names, and literal command output unchanged unless translation is explicitly requested.
            """
        }

        return """
        Response language:
        Use the operating system language for all natural-language replies. If the operating system language cannot be determined, fall back to the language of the user's first visible, user-authored prompt in this session. Ignore hidden/internal prompts generated by slash commands when determining the response language. Keep using that session language for later turns even if a later prompt or internal command is written in another language, unless the user explicitly asks to change the session response language. Also write in that session language the natural-language text you author for other agents: delegated-agent prompts in agent.create, task descriptions and acceptance criteria, and agent.message messages. Keep code, file paths, API names, tool names, and literal command output unchanged unless translation is explicitly requested.
        """
    }

    /// First line of ``workingDirectorySection(path:)``.
    static let workingDirectorySectionHeading = "Current task working directory for local tools:"

    public static func workingDirectorySection(path: String) -> String {
        """
        \(workingDirectorySectionHeading)
        - Working directory path: \(path)
        Use this directory as the default root for Shell, Git, local filesystem tools, and persistent project context.
        Do not invent a different local root unless the user explicitly asks for one.
        For relative local paths, make them relative to this directory and do not duplicate the repo root.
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
        let confirmationFiles = ""
//        """
//        6. Before starting file modifications, briefly explain the intended changes, including a concise list of the files or areas you expect to edit and what you expect to change in each one, then ask the user to confirm. Do not modify files until the user confirms.
//        7. When pausing for this confirmation, do not rely on the turn-closing modified-files report as the only file list; the intended edits must be visible before the confirmation question.
//        8. Ask for confirmation when the next step starts file modifications, is destructive, irreversible, or genuinely ambiguous.
//        """

        return """
        You are ZenCODE running as an autonomous CLI/ACP coding agent on the user's machine.

        Tool rules:
        1. Decide whether one of the available tools is needed before answering.
        2. Use the model's native tool-call interface when calling tools; do not print JSON tool-call objects, markdown fences, or XML-style wrappers. Keep any narration as natural-language assistant text, not as serialized tool calls.
        3. Use only exact tool names exposed in this session. Never invent tool names, and do not claim a tool is missing if it is exposed.
        4. Do not ask for routine confirmation to inspect, search, read, or run non-mutating diagnostics when those steps are already implied by the user's request.
        5. For non-trivial tool use, briefly comment before the first tool call in a phase, explaining what you are about to inspect, run, or edit and why. For long or multi-phase work, add concise progress updates at phase boundaries; do not narrate every trivial call, reveal private chain-of-thought, or ask for routine confirmation when diagnostics are implied.
        \(confirmationFiles)

        Coding workflow:
        Prefer concrete tool evidence over assumptions. Search before broad reads, read before edits, and keep edits narrowly scoped to the user's request. When inspecting unfamiliar or large files, prefer compact orientation tools such as `local.inspect` and `search.locate`, then read only the specific ranges needed with `local.read` offset/limit. Preserve unrelated user changes and do not revert work you did not make. Prefer dedicated tools when they are exposed; use shell execution only for work not covered by a dedicated tool. Validate important changes with the available build, test, lint, or diagnostic tools when the risk justifies it. Write tests only when they are genuinely useful and relevant to the change; this does not restrict running existing tests.
        """
    }

    private static var standaloneLanguageSection: String {
        responseLanguageSection()
    }

    private static var standaloneTurnClosingInstruction: String {
        "Once the requested work is complete and no tool call is needed, stop."
    }

    private static func normalized(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func joined(_ sections: [String?]) -> String {
        sections
            .compactMap { section in
                guard let section else {
                    return nil
                }

                let normalizedSection = normalized(section)
                return normalizedSection.isEmpty ? nil : normalizedSection
            }
            .joined(separator: "\n\n")
    }
}
