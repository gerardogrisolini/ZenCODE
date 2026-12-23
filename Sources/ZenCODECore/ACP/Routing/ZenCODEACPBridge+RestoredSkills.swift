//
//  ZenCODEACPBridge+RestoredSkills.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The `/skills` selection a restored session keeps: the skills it was
    /// saved with, when they differ from the ones its agent declares. An empty
    /// selection counts only when the file says it was a choice (`isExplicit`,
    /// ``TerminalSavedSession/skillSelectionIsExplicit``), because a saved
    /// session written before ACP recorded the field decodes as empty, so
    /// emptiness alone is no evidence that the operator deselected everything.
    func restoredSkillOverride(
        savedSkillNames: [String],
        isExplicit: Bool,
        selectedAgent: AgentProfile?
    ) -> [PromptSkill]? {
        guard !savedSkillNames.isEmpty else {
            return isExplicit && !selectedAgentSkills(for: selectedAgent).isEmpty ? [] : nil
        }
        let availableSkills = PromptSkillCatalog.discoverSkills(
            searchRoots: PromptSkillCatalog.appCatalogSearchRoots()
        )
        let savedSkills = ChatSessionController.promptSkills(
            matching: savedSkillNames,
            in: availableSkills
        )
        // A selection of skills that are no longer installed is no selection:
        // the profile's own skills apply.
        guard !savedSkills.isEmpty,
              savedSkills != selectedAgentSkills(for: selectedAgent) else {
            return nil
        }
        return savedSkills
    }
}
