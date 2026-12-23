//
//  ChatSessionController+SkillComposition.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension ChatSessionController {
    // MARK: - Skills

    public func availableSkills() -> [PromptSkill] {
        skillCatalog().skills
    }

    /// What the skill catalog could not load, as `/skills` reports it.
    package func skillCatalogIssues() -> [PromptSkillCatalogIssue] {
        skillCatalog().issues
    }

    private func skillCatalog() -> PromptSkillCatalogReport {
        if let skillCatalogCache {
            return skillCatalogCache
        }

        let report = PromptSkillCatalog.discover(
            searchRoots: PromptSkillCatalog.appCatalogSearchRoots()
        )
        skillCatalogCache = report
        return report
    }

    /// The installed skills the session selected, as the terminal's startup
    /// summary and `/skills` list them.
    public func selectedPromptSkills() -> [PromptSkill] {
        let skills = availableSkills()
        return Self.promptSkills(withNames: selection.skillNames, in: skills)
    }

    /// The selected names that no installed skill answers to, sorted: the
    /// skills the session runs without.
    public func uninstalledSelectedSkillNames() -> [String] {
        let skills = availableSkills()
        return selection.skillNames
            .filter { Self.skill(matching: $0, in: skills) == nil }
            .sorted()
    }

    /// The warning about ``uninstalledSelectedSkillNames()``; no notice when
    /// every selected skill is installed.
    func uninstalledSkillNotices() -> [ChatSessionNotice] {
        let names = uninstalledSelectedSkillNames()
        return names.isEmpty ? [] : [.skillsNotInstalled(names)]
    }

    /// The canonical names of the skills among `availableSkills` that `agent`
    /// declares. ACP derives an agent's skills with it.
    package nonisolated static func promptSkillNames(
        of agent: AgentProfile,
        in availableSkills: [PromptSkill]
    ) -> Set<String> {
        agent.selectedSkillNames(availableSkills: availableSkills)
    }

    /// The skills among `availableSkills` whose canonical name is in
    /// `skillNames`, in catalog order; empty for no name. Shared with ACP.
    package nonisolated static func promptSkills(
        withNames skillNames: Set<String>,
        in availableSkills: [PromptSkill]
    ) -> [PromptSkill] {
        guard !skillNames.isEmpty else {
            return []
        }

        return availableSkills.filter { skillNames.contains($0.canonicalName) }
    }

    /// The skills among `availableSkills` that `skillNames` names, compared as
    /// the selection compares them: with ``selectionKey(_:)``, so a name a
    /// saved session holds still matches an installed skill. A name matching no
    /// installed skill selects nothing. Shared with ACP, which adopts the
    /// selection a restored session was saved with.
    package nonisolated static func promptSkills(
        matching skillNames: some Sequence<String>,
        in availableSkills: [PromptSkill]
    ) -> [PromptSkill] {
        let tokens = Set(skillNames.map(selectionKey).filter { !$0.isEmpty })
        guard !tokens.isEmpty else {
            return []
        }
        return availableSkills.filter { tokens.contains(selectionKey($0.canonicalName)) }
    }

    /// The selection `skillNames` makes, as the canonical names it holds: a
    /// name an installed skill answers to (compared with ``selectionKey(_:)``)
    /// becomes that skill's canonical name, and a name no installed skill has
    /// is kept as it is, so the selection finds the skill again if it is
    /// reinstalled.
    package nonisolated static func canonicalSkillNames(
        _ skillNames: some Sequence<String>,
        in availableSkills: [PromptSkill]
    ) -> Set<String> {
        Set(skillNames.map { skillName in
            skill(matching: skillName, in: availableSkills)?.canonicalName ?? skillName
        })
    }

    public func applyInitialSkillSelectionIfNeeded() throws {
        guard let initialSkillSelection = environment.initialSkillSelection else {
            return
        }

        selection.skillNames = try Self.parseSkillSelection(
            initialSkillSelection,
            availableSkills: availableSkills()
        )
    }

    nonisolated static func parseSkillSelection(
        _ rawSelection: String,
        availableSkills: [PromptSkill]
    ) throws -> Set<String> {
        try TerminalSelection.parse(rawSelection, keys: availableSkills.map(\.canonicalName)) { token in
            guard let skill = skill(matching: token, in: availableSkills) else {
                throw TerminalSkillSelectionError.unknownToken(token)
            }
            return skill.canonicalName
        }
    }

    /// The skill whose canonical name `rawToken` names, compared with
    /// ``selectionKey(_:)``. The name is the only identifier: neither the
    /// title nor the content hash matches.
    nonisolated static func skill(
        matching rawToken: String,
        in availableSkills: [PromptSkill]
    ) -> PromptSkill? {
        let token = selectionKey(rawToken)
        guard !token.isEmpty else {
            return nil
        }

        return availableSkills.first { skill in
            token == selectionKey(skill.canonicalName)
        }
    }

    nonisolated static func selectionKey(_ value: String) -> String {
        PromptSkillCatalog.skillNameKey(value)
    }

    // MARK: - Agents

    public func availableAgents() throws -> [AgentProfile] {
        if let hostedAgentProfiles = environment.hostedAgentProfiles {
            return hostedAgentProfiles
        }
        return try AgentProfileStore.loadRequired()
    }

    /// Selects the tools and prompt skills `agent` declares. A declared skill
    /// that is not installed stays selected by name, as in a restored session:
    /// the turns run without it, and the session can say it is missing.
    func applyAgentProfile(_ agent: AgentProfile) async {
        let items = await toolSelectionItems()
        selection.toolKeys = Self.toolSelectionKeys(
            from: agent.tools,
            items: items
        )
        selection.skillNames = Self.canonicalSkillNames(
            agent.skills.map(\.name),
            in: availableSkills()
        )
    }

    /// Applies the profile of the agent the session starts with, if any.
    public func applyInitialAgentSelectionIfNeeded() async {
        guard let agent = selection.agent else {
            return
        }
        await applyAgentProfile(agent)
        refreshComposedModel()
        composedTools = nil
    }
}
