//
//  ChatSessionNoticeText+Selection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension ChatSessionNoticeText {
    // MARK: - Models and thinking

    static func modelTitle(_ model: AgentSettingsModelManifest) -> String {
        AgentModelCatalogPresentation.modelTitle(for: model)
    }

    /// ` (thinking: <level>)`, or nothing without a level.
    static func thinkingSuffix(_ selection: AgentThinkingSelection?) -> String {
        guard let selection else {
            return ""
        }
        return " (thinking: \(selection.displayTitle))"
    }

    /// The `/models` list, the model `selectedModelID` names flagged.
    static func modelListText(
        _ models: [AgentSettingsModelManifest],
        selectedModelID: String?
    ) -> String {
        var text = "\nAvailable models:\n"
        var offset = 1
        for group in AgentModelCatalogPresentation.groupedByProvider(models) {
            text += "  \(group.title):\n"
            for model in group.models {
                let marker = selectedModelID.map(model.matches) == true ? " *" : ""
                let title = AgentModelCatalogPresentation.modelTitle(for: model, in: group)
                text += "    \(offset). \(title)\(marker)\n"
                offset += 1
            }
        }
        return text + "\n"
    }

    /// The `/think` list of `model`'s levels, `selected` flagged.
    static func thinkingListText(
        model: AgentSettingsModelManifest,
        options: [AgentThinkingSelection],
        selected: AgentThinkingSelection?
    ) -> String {
        var text = "\nThinking levels for \(modelTitle(model)):\n"
        for (offset, option) in options.enumerated() {
            let marker = option == selected ? " *" : ""
            text += "  \(offset + 1). \(option.menuTitle)\(marker)\n"
        }
        return text + "\n"
    }

    // MARK: - Agents

    static let agentSelectionUsage = "Usage: /agents [list|<agent name>|<number>]\n"

    static func selectedAgentText(_ agent: AgentProfile?) -> String {
        guard let agent else {
            return "Selected agent: unavailable\n"
        }
        return "Selected agent: \(agent.displayName)\n"
    }

    static func agentListText(
        _ agents: [AgentProfile],
        selected: AgentProfile?,
        manifestPath: String
    ) -> String {
        guard !agents.isEmpty else {
            return "No agents configured in \(manifestPath).\n"
        }

        var text = "\nAvailable agents:\n"
        for (offset, agent) in agents.enumerated() {
            let marker = selected == agent ? " *" : ""
            text += "  \(offset + 1). \(agent.displayName) - \(agentDetail(agent))\(marker)\n"
        }
        return text + "\n"
    }

    /// The detail of an agent in the agent list and the agent menus.
    static func agentDetail(_ agent: AgentProfile) -> String {
        var parts = [agent.role.summary]
        if let modelID = agent.modelID {
            let prefix = agent.modelBindings.count > 1 ? "default model" : "model"
            parts.append("\(prefix): \(modelID)")
        }
        if let thinkingSelection = agent.thinkingSelection {
            parts.append("thinking: \(thinkingSelection.displayTitle)")
        }
        if agent.modelBindings.count > 1 {
            parts.append("bindings: \(agent.modelBindings.count)")
        }
        if !agent.skills.isEmpty {
            parts.append("skills: \(agent.skills.count)")
        }
        return parts.joined(separator: " · ")
    }

    static func projectAgentAssociationText(
        _ agents: [AgentProfile],
        projectName: String
    ) -> String {
        guard !agents.isEmpty else {
            return "No agent profile is associated with project \(projectName); "
                + "the sub-agents tool cannot delegate until some are associated with /agents.\n"
        }
        return "Project agents for \(projectName): "
            + "\(agents.map(\.displayName).joined(separator: ", ")).\n"
    }

    // MARK: - Tools and skills

    static let toolSelectionUsage = "Usage: /tools [all|none|tool-name|package-name|tool-number|logs]\n"

    static let skillSelectionUsage =
        "Usage: /skills [all|none|skill-name|skill-number|install <github-url|local-path>|uninstall|<github-url|local-path>]\n"

    static func activeToolsText(_ summary: ChatActiveToolsSummary) -> String {
        guard !summary.groups.isEmpty else {
            return "Active tools: none\n"
        }
        let groups = summary.groups.map { "\($0.title) (\($0.toolCount))" }
        return "Active tools: \(groups.joined(separator: ", "))\n"
    }

    static func selectedSkillsText(_ skills: [PromptSkill]) -> String {
        guard !skills.isEmpty else {
            return "Selected skills: none\n"
        }
        return "Selected skills: \(skills.map(\.title).joined(separator: ", "))\n"
    }

    /// A heading, then one line for each file, folder, or link the skill
    /// catalog left out.
    static func skillCatalogIssuesText(_ issues: [PromptSkillCatalogIssue]) -> String {
        var text = "Skills not loaded:\n"
        for issue in issues {
            let reason = switch issue.reason {
            case let .unreadable(description):
                description
            case let .duplicate(usedPath):
                "same skill as \(usedPath), which is the one used."
            case .symbolicLink:
                "symbolic link to a folder without a SKILL.md, which is not searched."
            case .brokenSymbolicLink:
                "broken symbolic link."
            }
            text += "- \(issue.path): \(reason)\n"
        }
        return text
    }
}
