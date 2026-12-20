//
//  ZenCODEAgentProfileSetupRunner.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 27/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

public enum ZenCODEAgentProfileSetupRunner {
    enum AgentSetupModelChoice: Hashable {
        case noDedicatedModel
        case configuredModel(String)
    }

    struct AgentInstructionEditorCommand: Equatable {
        let executable: String
        let arguments: [String]

        /// The full command line, as it is launched.
        var displayText: String {
            ([executable] + arguments).joined(separator: " ")
        }

        /// The short label of the menus: the editor file name and its
        /// arguments, without the absolute directory resolved through `PATH`.
        var displayName: String {
            ([(executable as NSString).lastPathComponent] + arguments)
                .joined(separator: " ")
        }
    }

    enum AgentInstructionsEditChoice: Hashable {
        case keep
        case editInEditor
        case useRecommended
    }

    /// Configures the agent list. In Quick setup
    /// (`createsRecommendedAgentsWithoutAsking`) the recommended agents are
    /// created without asking, and without offering to edit them, when no
    /// agents are saved yet; saved agents are never replaced that way, and the
    /// usual questions follow.
    @discardableResult
    static func configureInteractively(
        currentAgents: [AgentProfile]?,
        persist: Bool,
        createsRecommendedAgentsWithoutAsking: Bool = false
    ) throws -> [AgentProfile] {
        guard TerminalRawInput.supportsInteractiveInput() else {
            throw ZenCODEAgentProfileSetupError.nonInteractiveTerminal
        }

        let globalAgentsResult = try ensureGlobalAgentsFile()
        let manifestURL = AgentProfileStore.agentsManifestURL()
        AgentOutput.standardError.writeString(
            """
            ZenCODE agents setup
            Global AGENTS.md:
            \(globalAgentsResult.url.path)
            \(globalAgentsResult.created ? "Created" : "Preserved"): AGENTS.md

            Configuring agents.json at:
            \(manifestURL.path)

            """
        )

        let existingAgents = try currentAgents
            ?? loadExistingAgentsIfPresent(at: manifestURL)
        let agents = try startingAgents(
            existingAgents: existingAgents,
            createsRecommendedAgentsWithoutAsking: createsRecommendedAgentsWithoutAsking
        )

        let normalizedAgents = preparedAgentsForSave(agents)
        if persist {
            try AgentProfileStore.save(normalizedAgents)
        }
        AgentOutput.standardError.writeString(
            persist
                ? "\nUpdated: agents.json (\(normalizedAgents.count) agents)\n\n"
                : "\nStaged: agents.json (\(normalizedAgents.count) agents)\n\n"
        )
        return normalizedAgents
    }

    private static func ensureGlobalAgentsFile() throws -> (url: URL, created: Bool) {
        let service = AgentsContextService()
        let url = service.globalAgentsFileURL()
        let existedBefore = FileManager.default.fileExists(atPath: url.path)
        guard let ensuredURL = service.ensureGlobalAgentsFileExists() else {
            throw ZenCODEAgentProfileSetupError.unableToCreateGlobalAgents(url)
        }
        return (ensuredURL, !existedBefore)
    }

    private static func loadExistingAgentsIfPresent(at url: URL) throws -> [AgentProfile]? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        do {
            let agents = try AgentProfileStore.loadRequired()
            AgentOutput.standardError.writeString("Configured agents:\n")
            printAgents(agents)
            AgentOutput.standardError.writeString("\n")
            return agents
        } catch {
            // Only corrupt JSON is safely recoverable by regenerating the
            // recommended agents. Structural problems (unsupported version,
            // missing developer agent, unreadable file) must surface instead of
            // being silently overwritten.
            guard let profileError = error as? AgentProfileStoreError,
                  case .invalidFile = profileError else {
                throw error
            }
            let shouldOverwrite = try promptYesNo(
                "agents.json exists but is invalid. Rewrite it?",
                defaultValue: true
            )
            guard shouldOverwrite else {
                throw error
            }
            return nil
        }
    }

    /// The agents the setup pass starts from, edited when the operator asks.
    /// When none are saved and `createsRecommendedAgentsWithoutAsking` is set
    /// (Quick setup) they are the recommended ones, with a note and no
    /// question. `write`, `confirm` and `edit` replace the terminal in tests.
    static func startingAgents(
        existingAgents: [AgentProfile]?,
        createsRecommendedAgentsWithoutAsking: Bool = false,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        confirm: (String, Bool) throws -> Bool = { try promptYesNo($0, defaultValue: $1) },
        edit: ([AgentProfile]) throws -> [AgentProfile] = { try editAgents($0) }
    ) throws -> [AgentProfile] {
        if existingAgents == nil, createsRecommendedAgentsWithoutAsking {
            write(quickSetupAgentsNotice(count: recommendedAgentCount))
            return AgentProfileStore.defaultProfiles()
        }
        var agents = try initialAgents(existingAgents: existingAgents, confirm: confirm)
        if try confirm("Edit the agent list?", false) {
            agents = try edit(agents)
        }
        return agents
    }

    /// What Quick setup tells when it creates the recommended agents itself.
    static func quickSetupAgentsNotice(count: Int) -> String {
        "Agents: created the \(count) recommended agents. Change them in zen --setup › Agents.\n"
    }

    private static func initialAgents(
        existingAgents: [AgentProfile]?,
        confirm: (String, Bool) throws -> Bool = { try promptYesNo($0, defaultValue: $1) }
    ) throws -> [AgentProfile] {
        if let existingAgents {
            let useRecommended = try confirm(
                "Regenerate the \(recommendedAgentCount) recommended agents?",
                false
            )
            return useRecommended ? AgentProfileStore.defaultProfiles() : existingAgents
        }

        let useRecommended = try confirm(
            "Create the \(recommendedAgentCount) recommended agents?",
            true
        )
        guard !useRecommended else {
            return AgentProfileStore.defaultProfiles()
        }

        return try readCustomAgents()
    }

    static var recommendedAgentCount: Int {
        AgentProfileStore.defaultProfiles().count
    }

    static func preparedAgentsForSave(_ agents: [AgentProfile]) -> [AgentProfile] {
        AgentProfileStore.normalizedAgentsForSave(
            ensureDeveloperAgent(
                in: uniqueAgents(agents)
            )
        )
    }

    private static func readCustomAgents() throws -> [AgentProfile] {
        var agents: [AgentProfile] = []
        repeat {
            agents.append(try readAgent(defaultAgent: nil))
        } while try promptYesNo("Add another agent?", defaultValue: false)
        return agents
    }

    /// The "Agents" menu. Done returns the edited list. Esc throws
    /// `ZenCODESetupError.cancelled`, which discards every change of this
    /// visit (the section ends without staging anything). Esc inside Add
    /// agent, an agent's edit or Delete configured agents returns to this
    /// menu with that step discarded. `selectChoice`, `readAgent` and
    /// `promptDeletion` replace the terminal in tests.
    static func editAgents(
        _ initialAgents: [AgentProfile],
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        selectChoice: (String, [TerminalCheckboxMenuItem<Int>], Int) -> Int? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        },
        readAgent: (AgentProfile?) throws -> AgentProfile = {
            try readAgent(defaultAgent: $0)
        },
        promptDeletion: ([AgentProfile]) throws -> Set<Int> = {
            try promptAgentIndexes($0)
        }
    ) throws -> [AgentProfile] {
        var agents = initialAgents
        while true {
            var items = [
                TerminalCheckboxMenuItem(
                    value: 0,
                    title: "Done",
                    detail: "save the current agent list"
                ),
                TerminalCheckboxMenuItem(
                    value: 1,
                    title: "Add agent",
                    detail: "create a custom agent"
                ),
                TerminalCheckboxMenuItem(
                    value: 2,
                    title: "Delete configured agents",
                    detail: "select agents to delete"
                )
            ]
            items.append(contentsOf: agents.enumerated().map { index, agent in
                TerminalCheckboxMenuItem(
                    value: index + 3,
                    title: agent.displayName,
                    detail: agentSummary(agent),
                    groupTitle: "Edit"
                )
            })

            guard let choice = selectChoice(
                "Agents",
                items,
                0
            ) else {
                throw ZenCODESetupError.cancelled
            }
            if choice == 0 {
                return agents
            }
            if choice == 1 {
                // What the chosen entry opens shows it in its top border.
                if let agent = try ZenCODESetupRunner.inSetupFrame(for: choice, in: items, {
                    try ZenCODESetupRunner.returningToMenuOnCancel(
                        "Add agent cancelled.",
                        write: write,
                        { try readAgent(nil) }
                    )
                }) {
                    agents.append(agent)
                }
                continue
            }
            if choice == 2 {
                let deletedAgentIndexes = try ZenCODESetupRunner.inSetupFrame(for: choice, in: items, {
                    try ZenCODESetupRunner.returningToMenuOnCancel(
                        "Deletion cancelled.",
                        write: write,
                        { try promptDeletion(agents) }
                    )
                }) ?? []
                if !deletedAgentIndexes.isEmpty {
                    agents = agents.enumerated()
                        .filter { !deletedAgentIndexes.contains($0.offset) }
                        .map(\.element)
                }
                continue
            }
            let index = choice - 3
            guard agents.indices.contains(index) else {
                continue
            }
            let editedAgent = agents[index]
            if let agent = try ZenCODESetupRunner.inSetupFrame(for: choice, in: items, {
                try ZenCODESetupRunner.returningToMenuOnCancel(
                    "Edit \(editedAgent.displayName) cancelled.",
                    write: write,
                    { try readAgent(editedAgent) }
                )
            }) {
                agents[index] = agent
            }
        }
    }

    static func promptAgentIndexes(_ agents: [AgentProfile]) throws -> Set<Int> {
        try ZenCODESetupRunner.promptSelectionIndexes(
            title: "Delete configured agents",
            items: agentDeletionItems(agents)
        )
    }

    static func agentDeletionItems(_ agents: [AgentProfile]) -> [TerminalCheckboxMenuItem<Int>] {
        agents.enumerated().compactMap { index, agent in
            guard !isRequiredDeveloperAgent(agent, in: agents) else {
                return nil
            }
            return TerminalCheckboxMenuItem(
                value: index,
                title: agent.displayName,
                detail: agentSummary(agent)
            )
        }
    }

    private static func readAgent(defaultAgent: AgentProfile?) throws -> AgentProfile {
        let name = try promptString(
            "Agent name",
            defaultValue: defaultAgent?.name,
            allowEmpty: false
        )
        let symbolName = try promptString(
            "SF Symbol",
            defaultValue: defaultAgent?.symbolName,
            allowEmpty: true
        ).nilIfBlank
        let readOnly = try promptYesNo(
            "Read-only agent?",
            defaultValue: defaultAgent?.readOnly ?? false
        )
        let role = try promptRole(defaultValue: defaultAgent?.role ?? .developer)
        let tools = try promptToolSelection(
            title: "Tools for \(name)",
            defaultTools: defaultAgent?.tools ?? AgentProfileStore.developerToolNames
        )
        let skills = try promptSkillSelection(
            title: "Prompt skills for \(name)",
            defaultSkills: defaultAgent?.skills ?? []
        )
        let instructions = try promptInstructions(
            defaultValue: defaultAgent?.instructions,
            recommendedInstructions: defaultAgent.flatMap(recommendedInstructions(for:))
        )

        return AgentProfileStore.normalizedAgentForSave(AgentProfile(
            id: defaultAgent?.id ?? UUID().uuidString,
            name: name,
            instructions: instructions,
            symbolName: symbolName,
            readOnly: readOnly,
            role: role,
            tools: tools,
            skills: skills,
            modelBindings: defaultAgent?.modelBindings ?? [],
            defaultModelBindingID: defaultAgent?.defaultModelBindingID
        ))
    }

}
