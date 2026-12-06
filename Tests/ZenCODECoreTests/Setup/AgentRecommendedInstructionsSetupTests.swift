//
//  AgentRecommendedInstructionsSetupTests.swift
//  ZenCODE
//
//  `zen --setup`, Agents: a recommended (system) profile whose instructions
//  differ from the recommended ones offers `Use recommended instructions`
//  when its instructions are edited. The offer shows the recommended text and
//  asks for a confirmation that defaults to No; nothing is replaced without
//  it, and the agents menu marks the profiles it applies to. No test here
//  touches the terminal or the real `~/.zencode`: the menus are injected and
//  the recommended text is read from the built-in profiles.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct AgentRecommendedInstructionsSetupTests {
    private typealias Runner = ZenCODEAgentProfileSetupRunner
    private typealias Choice = ZenCODEAgentProfileSetupRunner.AgentInstructionsEditChoice

    private static let current = "Old instructions of the profile."
    private static let recommended = "Recommended instructions of the profile."
    private static let confirmationTitle = "Replace the current instructions with the recommended ones?"

    /// What one `promptInstructions` call showed and asked.
    private struct Interaction {
        var result: String?
        var written: [String] = []
        var menuTitles: [String] = []
        var menuChoices: [[Choice]] = []
        var menuPreselections: [Choice] = []
        var confirmationTitles: [String] = []
        var confirmationDefaults: [Bool] = []
        var confirmationOptions: [[String]] = []
    }

    /// Runs `promptInstructions` with a scripted menu and confirmation.
    /// `confirmation` is `nil` for Esc.
    private static func prompt(
        current: String? = current,
        recommended: String? = recommended,
        choice: Choice?,
        confirmation: Bool?
    ) throws -> Interaction {
        var interaction = Interaction()
        let result = try Runner.promptInstructions(
            defaultValue: current,
            recommendedInstructions: recommended,
            write: { interaction.written.append($0) },
            selectChoice: { title, items, selected in
                interaction.menuTitles.append(title)
                interaction.menuChoices.append(items.map(\.value))
                interaction.menuPreselections.append(selected)
                return choice
            },
            confirmReplacement: { title, items, selected in
                interaction.confirmationTitles.append(title)
                interaction.confirmationDefaults.append(selected)
                interaction.confirmationOptions.append(items.map(\.title))
                return confirmation
            }
        )
        interaction.result = result
        return interaction
    }

    // MARK: - The choice

    @Test
    func theChoiceIsOfferedOnlyWhenTheInstructionsDiffer() throws {
        let differing = try Self.prompt(choice: .keep, confirmation: nil)
        #expect(differing.menuChoices == [[.keep, .editInEditor, .useRecommended]])
        #expect(differing.menuTitles == ["Agent instructions"])
        #expect(differing.menuPreselections == [.keep])

        // The same text, up to the whitespace around it.
        let matching = try Self.prompt(
            current: "  \(Self.recommended)\n\n",
            choice: .keep,
            confirmation: nil
        )
        #expect(matching.menuChoices == [[.keep, .editInEditor]])

        // A profile without recommended instructions.
        let none = try Self.prompt(recommended: nil, choice: .keep, confirmation: nil)
        #expect(none.menuChoices == [[.keep, .editInEditor]])
        let blank = try Self.prompt(recommended: " \n ", choice: .keep, confirmation: nil)
        #expect(blank.menuChoices == [[.keep, .editInEditor]])
    }

    @Test
    func theChoiceIsTitledUseRecommendedInstructions() {
        let withOffer = Runner.instructionEditChoiceItems(
            hasExistingInstructions: true,
            offersRecommendedInstructions: true
        )
        let without = Runner.instructionEditChoiceItems(hasExistingInstructions: true)

        #expect(withOffer.map(\.value) == [.keep, .editInEditor, .useRecommended])
        #expect(withOffer.last?.title == "Use recommended instructions")
        #expect(without.map(\.value) == [.keep, .editInEditor])
        // The first two entries do not change with the offer.
        #expect(Array(withOffer.prefix(2)).map(\.title) == without.map(\.title))
        // There is nothing to replace without existing instructions.
        #expect(
            Runner.instructionEditChoiceItems(
                hasExistingInstructions: false,
                offersRecommendedInstructions: true
            ).map(\.value) == [.editInEditor]
        )
    }

    // MARK: - Confirmation

    @Test
    func theConfirmationReplacesTheInstructions() throws {
        let interaction = try Self.prompt(choice: .useRecommended, confirmation: true)

        #expect(interaction.result == Self.recommended)
        // The recommended text was shown before asking.
        let shown = interaction.written.joined()
        #expect(shown.contains("Current agent instructions:"))
        #expect(shown.contains("Recommended agent instructions:"))
        #expect(shown.contains(Self.recommended))
    }

    @Test
    func theConfirmationDefaultsToNoAndAsksOnce() throws {
        let interaction = try Self.prompt(choice: .useRecommended, confirmation: true)

        #expect(interaction.confirmationTitles == [Self.confirmationTitle])
        #expect(interaction.confirmationDefaults == [false])
        #expect(interaction.confirmationOptions == [["Yes", "No"]])
    }

    @Test
    func theRefusalKeepsTheCurrentInstructions() throws {
        let interaction = try Self.prompt(choice: .useRecommended, confirmation: false)

        #expect(interaction.result == Self.current)
        #expect(interaction.confirmationTitles == [Self.confirmationTitle])
    }

    @Test
    func escOnTheConfirmationCancelsTheEditAndReplacesNothing() {
        do {
            _ = try Self.prompt(choice: .useRecommended, confirmation: nil)
            Issue.record("Esc must throw ZenCODESetupError.cancelled")
        } catch ZenCODESetupError.cancelled {
            // The agent is left as it was, like Esc on any other setup prompt.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func escOnTheMenuCancelsWithoutAskingForConfirmation() {
        var asked = false
        do {
            _ = try Runner.promptInstructions(
                defaultValue: Self.current,
                recommendedInstructions: Self.recommended,
                write: { _ in },
                selectChoice: { _, _, _ in nil },
                confirmReplacement: { _, _, _ in
                    asked = true
                    return true
                }
            )
            Issue.record("Esc must throw ZenCODESetupError.cancelled")
        } catch ZenCODESetupError.cancelled {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(!asked)
    }

    @Test
    func keepingTheInstructionsNeverAsksForAConfirmation() throws {
        let interaction = try Self.prompt(choice: .keep, confirmation: true)

        #expect(interaction.result == Self.current)
        #expect(interaction.confirmationTitles.isEmpty)
        #expect(!interaction.written.joined().contains("Recommended agent instructions:"))
    }

    // MARK: - Which profiles

    @Test
    func aSystemProfileWithDifferentInstructionsReceivesTheRecommendedOnes() throws {
        for role in [AgentProfileRole.developer, .reviewer, .planner, .reporter, .tester, .builder] {
            let profile = AgentProfile(
                id: role.rawValue,
                name: role.title,
                instructions: Self.current,
                role: role
            )
            let expected = try #require(
                AgentProfileStore.defaultProfiles().first { $0.id == role.rawValue }?.instructions
            )

            #expect(Runner.recommendedInstructions(for: profile) == expected, "\(role)")
            #expect(Runner.hasNonRecommendedInstructions(profile), "\(role)")
        }
    }

    @Test
    func aSystemProfileWithTheRecommendedInstructionsIsNotOffered() {
        for recommended in AgentProfileStore.defaultProfiles() {
            // Up to the whitespace around the text.
            let profile = AgentProfile(
                id: recommended.id,
                name: recommended.name,
                instructions: "\n  \(recommended.instructions ?? "")  \n",
                role: recommended.role
            )

            #expect(!Runner.hasNonRecommendedInstructions(profile), "\(recommended.id)")
            #expect(!Runner.agentSummary(profile).contains("differ"), "\(recommended.id)")
        }
    }

    @Test
    func aCustomProfileIsNeverOffered() {
        let customs = [
            // A custom profile of a role that has a recommended profile.
            AgentProfile(
                id: "BBBBBBBB-0000-0000-0000-000000000001",
                name: "Developer",
                instructions: Self.current,
                role: .developer
            ),
            AgentProfile(
                id: "BBBBBBBB-0000-0000-0000-000000000002",
                name: "Organizer",
                instructions: Self.current,
                role: .organizer
            ),
            // A role with no recommended profile, named like a system one.
            AgentProfile(id: "generic", name: "Generic", instructions: Self.current, role: .generic),
            // The ID of a system profile of another role is not the role's.
            AgentProfile(id: "reviewer", name: "Reviewer", instructions: Self.current, role: .developer)
        ]

        for profile in customs {
            #expect(Runner.recommendedInstructions(for: profile) == nil, "\(profile.id)")
            #expect(!Runner.hasNonRecommendedInstructions(profile), "\(profile.id)")
            #expect(!Runner.agentSummary(profile).contains("differ"), "\(profile.id)")
        }
    }

    @Test
    func aSystemProfileWithoutInstructionsIsNotOffered() {
        let profile = AgentProfile(id: "developer", name: "Developer", instructions: nil, role: .developer)

        #expect(Runner.recommendedInstructions(for: profile) != nil)
        #expect(!Runner.hasNonRecommendedInstructions(profile))
    }

    @Test
    func theOrganizersRecommendedInstructionsAreAvailableWhereThePlatformFiltersTheProfile() throws {
        let profile = AgentProfile(
            id: "organizer",
            name: "Organizer",
            instructions: Self.current,
            role: .organizer
        )
        let expected = try #require(
            AgentProfileStore.recommendedProfile(withID: "organizer")?.instructions
        )

        // On macOS and on Linux alike, whether or not `defaultProfiles()`
        // lists the Organizer.
        #expect(Runner.recommendedInstructions(for: profile) == expected)
        #expect(expected.contains("Known projects"))
        #expect(Runner.hasNonRecommendedInstructions(profile))
        #expect(Runner.agentSummary(profile).contains("instructions differ from the recommended ones"))

        let interaction = try Self.prompt(
            recommended: Runner.recommendedInstructions(for: profile),
            choice: .useRecommended,
            confirmation: true
        )
        #expect(interaction.result == expected)
    }

    // MARK: - The summary

    @Test
    func theSummaryMarksOnlyTheProfilesWithDifferentInstructions() {
        let developer = AgentProfileStore.defaultProfiles().first { $0.role == .developer }!
        let edited = AgentProfile(
            id: developer.id,
            name: developer.name,
            instructions: Self.current,
            role: .developer,
            tools: developer.tools
        )

        #expect(!Runner.agentSummary(developer).contains("instructions differ"))
        #expect(Runner.agentSummary(edited).hasSuffix(" | instructions differ from the recommended ones"))
        #expect(Runner.agentSummary(edited).hasPrefix(Runner.agentSummary(developer)))
    }
}
