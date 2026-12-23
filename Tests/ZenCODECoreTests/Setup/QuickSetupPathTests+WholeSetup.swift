//
//  QuickSetupPathTests+WholeSetup.swift
//  ZenCODE
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

extension QuickSetupPathTests {
    // MARK: Quick setup as a whole

    @Test
    func theCommonCaseAsksNothingBeyondTheProviderAndItsModels() async throws {
        try await withTemporarySupportDirectory {
            var session = SetupSession(originalManifest: nil)
            var questions: [String] = []
            var output: [String] = []

            let outcome = try await ZenCODESetupRunner.runQuickSetup(
                session: &session,
                write: { output.append($0) },
                configureProviders: { existing in
                    try await ZenCODESetupRunner.configureProvidersAndModels(
                        existingManifest: existing,
                        quickSetup: true,
                        readNewProvider: { _, _ in Self.providerInput(id: "alpha") },
                        confirm: { question, _ in
                            questions.append(question)
                            return false
                        }
                    )
                },
                configureLanguage: { manifest in
                    try ZenCODESetupRunner.configureResponseLanguage(
                        existingManifest: manifest,
                        usesSystemLanguageWithoutAsking: true,
                        systemLanguageCode: "it",
                        write: { output.append($0) },
                        choose: { title, _, _ in
                            questions.append(title)
                            return 0
                        }
                    )
                },
                configureAgents: {
                    try ZenCODEAgentProfileSetupRunner.startingAgents(
                        existingAgents: nil,
                        createsRecommendedAgentsWithoutAsking: true,
                        write: { output.append($0) },
                        confirm: { question, _ in
                            questions.append(question)
                            return true
                        }
                    )
                }
            )

            #expect(outcome == .completed)
            #expect(questions.isEmpty)
            #expect(session.manifest?.providers.map(\.id) == ["alpha"])
            #expect(session.manifest?.responseLanguage == "it")
            #expect(session.agentProfiles == AgentProfileStore.defaultProfiles())
            // The intro says where more providers are added; each choice made
            // for the operator is told, with the place to change it.
            #expect(output.first?.contains("zen --setup › Providers and models") == true)
            #expect(output.contains { $0.contains("Response language: Italian") })
            #expect(output.contains { $0.contains("Agents: created the") })
        }
    }

    @Test
    func aCancelledAgentsStepAfterASilentLanguageKeepsTheLanguageAndStopsQuickSetup() async throws {
        var session = SetupSession(originalManifest: nil)
        var output: [String] = []

        let outcome = try await ZenCODESetupRunner.runQuickSetup(
            session: &session,
            write: { output.append($0) },
            configureProviders: { _ in Self.manifest() },
            configureLanguage: { manifest in
                try ZenCODESetupRunner.configureResponseLanguage(
                    existingManifest: manifest,
                    usesSystemLanguageWithoutAsking: true,
                    systemLanguageCode: "it",
                    write: { output.append($0) },
                    choose: { _, _, _ in
                        Issue.record("The language must not be asked.")
                        return 0
                    }
                )
            },
            configureAgents: { throw ZenCODESetupError.cancelled }
        )

        #expect(outcome == .incomplete)
        #expect(session.manifest?.responseLanguage == "it")
        #expect(session.agentProfiles == nil)
        #expect(output.contains { $0.contains("Agents cancelled; changes not saved.") })
        #expect(output.last == ZenCODESetupRunner.quickSetupIncompleteNotice)
    }

    @Test
    func aCancelledLanguageQuestionKeepsTheProvidersAndStopsQuickSetup() async throws {
        var session = SetupSession(originalManifest: nil)
        var output: [String] = []
        var agentSteps = 0

        let outcome = try await ZenCODESetupRunner.runQuickSetup(
            session: &session,
            write: { output.append($0) },
            configureProviders: { _ in Self.manifest() },
            configureLanguage: { manifest in
                try ZenCODESetupRunner.configureResponseLanguage(
                    existingManifest: manifest,
                    usesSystemLanguageWithoutAsking: true,
                    systemLanguageCode: nil,
                    write: { output.append($0) },
                    choose: { _, _, _ in throw ZenCODESetupError.cancelled }
                )
            },
            configureAgents: {
                agentSteps += 1
                return []
            }
        )

        #expect(outcome == .incomplete)
        #expect(agentSteps == 0)
        #expect(session.manifest == Self.manifest())
        #expect(output.contains { $0.contains("Response language cancelled; changes not saved.") })
        #expect(output.last == ZenCODESetupRunner.quickSetupIncompleteNotice)
    }

    @Test
    func aCancelledProvidersStepStagesNothingAndReturnsToTheModeMenu() async throws {
        var session = SetupSession(originalManifest: nil)
        var output: [String] = []

        let outcome = try await ZenCODESetupRunner.runQuickSetup(
            session: &session,
            write: { output.append($0) },
            configureProviders: { _ in throw ZenCODESetupError.cancelled },
            configureLanguage: { _ in
                Issue.record("No later step runs after a cancelled provider step.")
                return Self.manifest()
            },
            configureAgents: {
                Issue.record("No later step runs after a cancelled provider step.")
                return []
            }
        )

        #expect(outcome == .providersCancelled)
        #expect(session.manifest == nil)
        #expect(session.agentProfiles == nil)
        #expect(output.contains(ZenCODESetupRunner.quickSetupIncompleteNotice) == false)
    }

    // MARK: Completion

    @Test
    func theNextStepFollowsSetupCompletedOnlyAfterACompletedQuickSetup() {
        let completed = ZenCODESetupRunner.completionText(after: .completed)

        #expect(completed.hasPrefix("\nSetup completed.\n"))
        #expect(completed.hasSuffix(ZenCODESetupRunner.quickSetupNextStepNotice))
        #expect(ZenCODESetupRunner.quickSetupNextStepNotice.contains("run zen"))
        #expect(ZenCODESetupRunner.quickSetupNextStepNotice.contains("zen --setup"))
    }

    @Test(arguments: [nil, .providersCancelled, .incomplete] as [ZenCODESetupRunner.QuickSetupOutcome?])
    func everyOtherEndingKeepsTheUnchangedCompletionText(
        quickSetup: ZenCODESetupRunner.QuickSetupOutcome?
    ) {
        // Custom setup, a Quick setup that stopped, a reset and an imported
        // backup: the text is the one printed before this change.
        #expect(ZenCODESetupRunner.completionText(after: quickSetup) == "\nSetup completed.\n\n")
        #expect(ZenCODESetupRunner.completionText() == "\nSetup completed.\n\n")
    }
}
