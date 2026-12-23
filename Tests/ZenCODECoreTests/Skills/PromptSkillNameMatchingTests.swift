//
//  PromptSkillNameMatchingTests.swift
//  ZenCODE
//

import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct PromptSkillNameMatchingTests {
    private static let skill = PromptSkill(
        canonicalName: "pdf-tools",
        title: "PDF Tools",
        summary: "Works with PDF files.",
        promptBody: "Guidance.",
        sourceHash: "pdf-tools-hash"
    )

    @Test(arguments: ["pdf_tools", "PDF Tools", "Pdf-Tools"])
    func profileNameFindsTheSkill(name: String) {
        let entry = AgentProfileSkill(name: name)

        #expect(entry.matchingSkillName(in: [Self.skill]) == "pdf-tools")
    }

    @Test(arguments: ["pdftools", "pdf"])
    func profileNameWithOtherWordsFindsNothing(name: String) {
        let entry = AgentProfileSkill(name: name)

        #expect(entry.matchingSkillName(in: [Self.skill]) == nil)
    }

    @Test
    func skillsReadComparesNamesTheSameWay() throws {
        let selected = try PromptSkillToolProvider.selectedSkill(
            matching: "PDF_Tools",
            in: [Self.skill]
        )
        #expect(selected == Self.skill)

        let error = #expect(throws: PromptSkillToolProviderError.self) {
            try PromptSkillToolProvider.selectedSkill(matching: "pdftools", in: [Self.skill])
        }
        guard case .some(.skillNotSelected) = error else {
            Issue.record("Expected skillNotSelected, got \(String(describing: error))")
            return
        }
    }

    @Test
    func skillSelectionComparesNamesTheSameWay() throws {
        let selected = try ChatSessionController.parseSkillSelection(
            "PDF_tools",
            availableSkills: [Self.skill]
        )

        #expect(selected == ["pdf-tools"])
    }

    @Test
    func savedSessionNamesBecomeCanonicalNames() {
        let selected = ChatSessionController.canonicalSkillNames(
            ["PDF_Tools", "gone"],
            in: [Self.skill]
        )

        #expect(selected == ["pdf-tools", "gone"])
    }

    @Test
    func uninstalledSkillsAreTheDeclaredNamesNoSkillAnswersTo() {
        let profile = AgentProfile(
            id: "developer",
            name: "Developer",
            role: .developer,
            skills: [AgentProfileSkill(name: "pdf_tools"), AgentProfileSkill(name: "ghost")]
        )

        #expect(profile.uninstalledSkillNames(availableSkills: [Self.skill]) == ["ghost"])
        #expect(
            ChatSessionNoticeText.text(for: .skillsNotInstalled(["ghost", "other"]))
                == "Skills not installed: ghost, other\n"
        )
    }

    @Test
    func setupListsOnlyUninstalledSkillsAsMissing() {
        let items = ZenCODEAgentProfileSetupRunner.skillCheckboxItems(
            availableSkills: [Self.skill],
            selectedSkillNames: ["pdf_tools", "gone"]
        )

        #expect(items.map(\.value) == ["pdf-tools", "gone"])
    }
}
