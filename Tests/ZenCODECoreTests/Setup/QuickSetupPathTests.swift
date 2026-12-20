//
//  QuickSetupPathTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The shorter path of Quick setup and the shared steps it uses, which must
/// ask what they always asked everywhere else (Custom setup, the sections of
/// the main menu, a reconfiguration). Fixtures are synthetic and the terminal,
/// the network and the system language are replaced by closures: nothing here
/// reads the real configuration, a terminal or a server.
@Suite
struct QuickSetupPathTests {
    private enum Fixture: Error, Equatable {
        case modelListUnavailable
    }

    private static func isCancelled(_ error: (any Error)?) -> Bool {
        if case .cancelled? = error as? ZenCODESetupError {
            return true
        }
        return false
    }

    private static let modelListQuestion = "Load the model list from the server /models endpoint?"
    private static let manualModelsQuestion = "Enter models manually?"
    private static let addProviderQuestion = "Add another provider?"
    private static let editAgentsQuestion = "Edit the agent list?"
    private static var createAgentsQuestion: String {
        "Create the \(ZenCODEAgentProfileSetupRunner.recommendedAgentCount) recommended agents?"
    }
    private static var regenerateAgentsQuestion: String {
        "Regenerate the \(ZenCODEAgentProfileSetupRunner.recommendedAgentCount) recommended agents?"
    }

    // MARK: Fixtures

    private static func model(providerID: String, modelID: String) -> AgentSettingsModelManifest {
        let provider = AgentRemoteProvider(
            id: providerID,
            name: providerID,
            baseURL: "https://\(providerID).example.invalid/v1",
            modelID: modelID
        )
        return AgentSettingsModelManifest(
            id: "\(providerID):\(modelID)",
            kind: .remoteAPI,
            modelID: modelID,
            provider: provider
        )
    }

    private static func providerInput(id: String, modelID: String = "model-1") -> SetupProviderInput {
        SetupProviderInput(
            id: id,
            name: id,
            baseURL: "https://\(id).example.invalid/v1",
            chatEndpoint: .chatCompletions,
            apiKey: "synthetic-key",
            models: [model(providerID: id, modelID: modelID)]
        )
    }

    private static func manifest(responseLanguage: String? = nil) -> AgentSettingsManifest {
        AgentSettingsManifest(
            models: [model(providerID: "fixture", modelID: "model-1")],
            responseLanguage: responseLanguage
        )
    }

    /// Runs `body` in its own UUID-named support directory, which the provider
    /// step reads (credentials of a saved configuration) and never writes.
    private func withTemporarySupportDirectory(_ body: () async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODE-quick-setup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await AppStorageDirectory.withSupportDirectoryURL(directory) {
            try await body()
        }
    }

    // MARK: Providers

    @Test
    func quickSetupReadsOneProviderAndDoesNotAskForAnother() async throws {
        try await withTemporarySupportDirectory {
            var questions: [String] = []
            var reads: [(configured: Set<String>, quickSetup: Bool)] = []

            let manifest = try await ZenCODESetupRunner.configureProvidersAndModels(
                existingManifest: nil,
                quickSetup: true,
                readNewProvider: { configured, quickSetup in
                    reads.append((configured, quickSetup))
                    return Self.providerInput(id: "alpha")
                },
                confirm: { question, _ in
                    // A regression must fail the expectations, not loop.
                    questions.append(question)
                    return false
                }
            )

            #expect(questions.isEmpty, "Quick setup configures one provider without asking for more.")
            #expect(reads.count == 1)
            #expect(reads.first?.configured == [])
            #expect(reads.first?.quickSetup == true)
            #expect(manifest.providers.map(\.id) == ["alpha"])
            #expect(manifest.models.map(\.modelID) == ["model-1"])
        }
    }

    @Test
    func customSetupStillAsksForAnotherProviderAfterEachOne() async throws {
        try await withTemporarySupportDirectory {
            var questions: [(text: String, defaultValue: Bool)] = []
            var answers = [true, false]
            var providers = [Self.providerInput(id: "alpha"), Self.providerInput(id: "beta")]
            var reads: [(configured: Set<String>, quickSetup: Bool)] = []

            let manifest = try await ZenCODESetupRunner.configureProvidersAndModels(
                existingManifest: nil,
                readNewProvider: { configured, quickSetup in
                    reads.append((configured, quickSetup))
                    return providers.removeFirst()
                },
                confirm: { question, defaultValue in
                    questions.append((question, defaultValue))
                    return answers.removeFirst()
                }
            )

            #expect(questions.map(\.text) == [Self.addProviderQuestion, Self.addProviderQuestion])
            #expect(questions.map(\.defaultValue) == [false, false])
            #expect(reads.map(\.configured) == [[], ["alpha"]])
            #expect(reads.map(\.quickSetup) == [false, false])
            #expect(manifest.providers.map(\.id) == ["alpha", "beta"])
        }
    }

    // MARK: Model list

    @Test
    func quickSetupLoadsTheModelListWithoutAskingAndAFailureOffersTheManualEntry() async throws {
        var questions: [String] = []
        var output: [String] = []
        var fetched: [(baseURL: String, apiKey: String?)] = []
        var thrown: (any Error)?

        do {
            _ = try await ZenCODESetupRunner.readModels(
                providerID: "alpha",
                providerName: "Alpha",
                baseURL: "https://alpha.example.invalid/v1",
                chatEndpoint: .chatCompletions,
                apiKey: "synthetic-key",
                loadsModelListWithoutAsking: true,
                write: { output.append($0) },
                confirm: { question, _ in
                    questions.append(question)
                    return false
                },
                fetchModels: { baseURL, apiKey in
                    fetched.append((baseURL, apiKey))
                    throw Fixture.modelListUnavailable
                }
            )
        } catch {
            thrown = error
        }

        // The list is requested without a question; the failure falls back to
        // the manual-entry question, and declining it ends with the error.
        #expect(fetched.count == 1)
        #expect(fetched.first?.baseURL == "https://alpha.example.invalid/v1")
        #expect(fetched.first?.apiKey == "synthetic-key")
        #expect(questions == [Self.manualModelsQuestion])
        #expect(thrown as? Fixture == .modelListUnavailable)
        #expect(output.first == ZenCODESetupRunner.quickSetupModelListNotice)
        #expect(output.contains { $0.hasPrefix("Unable to load /models:") })
    }

    @Test
    func theModelListQuestionIsStillAskedOutsideQuickSetup() async throws {
        var questions: [(text: String, defaultValue: Bool)] = []
        var answers = [true, false]
        var output: [String] = []
        var thrown: (any Error)?

        do {
            _ = try await ZenCODESetupRunner.readModels(
                providerID: "alpha",
                providerName: "Alpha",
                baseURL: "https://alpha.example.invalid/v1",
                chatEndpoint: .chatCompletions,
                apiKey: nil,
                write: { output.append($0) },
                confirm: { question, defaultValue in
                    questions.append((question, defaultValue))
                    return answers.removeFirst()
                },
                fetchModels: { _, _ in throw Fixture.modelListUnavailable }
            )
        } catch {
            thrown = error
        }

        #expect(questions.map(\.text) == [Self.modelListQuestion, Self.manualModelsQuestion])
        #expect(questions.map(\.defaultValue) == [true, true])
        #expect(thrown as? Fixture == .modelListUnavailable)
        #expect(output.contains(ZenCODESetupRunner.quickSetupModelListNotice) == false)
    }

    @Test
    func escOnTheManualEntryQuestionStillCancelsTheStep() async {
        var thrown: (any Error)?

        do {
            _ = try await ZenCODESetupRunner.readModels(
                providerID: "alpha",
                providerName: "Alpha",
                baseURL: "https://alpha.example.invalid/v1",
                chatEndpoint: .chatCompletions,
                apiKey: nil,
                loadsModelListWithoutAsking: true,
                write: { _ in },
                confirm: { _, _ in throw ZenCODESetupError.cancelled },
                fetchModels: { _, _ in throw Fixture.modelListUnavailable }
            )
        } catch {
            thrown = error
        }

        #expect(Self.isCancelled(thrown))
    }

    // MARK: Response language

    @Test(arguments: ["it", "en", "de"])
    func quickSetupUsesARecognizedSystemLanguageWithoutAsking(code: String) throws {
        var output: [String] = []
        let name = try #require(ResponseLanguageResolver.displayNames[code])
        let existing = Self.manifest()

        let updated = try ZenCODESetupRunner.configureResponseLanguage(
            existingManifest: existing,
            usesSystemLanguageWithoutAsking: true,
            systemLanguageCode: code,
            write: { output.append($0) },
            choose: { _, _, _ in
                Issue.record("A recognized system language must not be asked.")
                return 0
            }
        )

        #expect(updated.responseLanguage == code)
        #expect(updated.models == existing.models)
        #expect(output == [ZenCODESetupRunner.quickSetupLanguageNotice(name)])
        #expect(output.first?.contains("zen --setup › Response language") == true)
    }

    @Test(arguments: [nil, "xx", "nb"] as [String?])
    func quickSetupAsksWhenTheSystemLanguageIsNotOneOfTheOffered(systemCode: String?) throws {
        var asked: [(title: String, items: [String], selected: Int)] = []
        var output: [String] = []
        let languages = ResponseLanguageResolver.selectableLanguages

        let updated = try ZenCODESetupRunner.configureResponseLanguage(
            existingManifest: Self.manifest(),
            usesSystemLanguageWithoutAsking: true,
            systemLanguageCode: systemCode,
            write: { output.append($0) },
            choose: { title, items, selected in
                asked.append((title, items.map(\.title), selected))
                return 2
            }
        )

        #expect(asked.count == 1)
        #expect(asked.first?.title == "Response language")
        #expect(asked.first?.items == languages.map(\.displayName))
        #expect(asked.first?.selected == 0)
        #expect(updated.responseLanguage == languages[2].code)
        #expect(output.isEmpty)
    }

    @Test
    func quickSetupKeepsTheQuestionWhenALanguageIsAlreadySaved() throws {
        var selectedIndexes: [Int] = []
        let languages = ResponseLanguageResolver.selectableLanguages
        let frenchIndex = try #require(languages.firstIndex { $0.code == "fr" })

        let updated = try ZenCODESetupRunner.configureResponseLanguage(
            existingManifest: Self.manifest(responseLanguage: "fr"),
            usesSystemLanguageWithoutAsking: true,
            systemLanguageCode: "it",
            write: { _ in Issue.record("Nothing is chosen for the operator here.") },
            choose: { _, _, selected in
                selectedIndexes.append(selected)
                return selected
            }
        )

        #expect(selectedIndexes == [frenchIndex])
        #expect(updated.responseLanguage == "fr")
    }

    @Test
    func theResponseLanguageSectionStillAsksEvenWhenTheSystemLanguageIsOffered() throws {
        var asked: [(items: [TerminalCheckboxMenuItem<Int>], selected: Int)] = []
        var output: [String] = []
        let languages = ResponseLanguageResolver.selectableLanguages
        let italianIndex = try #require(languages.firstIndex { $0.code == "it" })

        let updated = try ZenCODESetupRunner.configureResponseLanguage(
            existingManifest: Self.manifest(),
            systemLanguageCode: "it",
            write: { output.append($0) },
            choose: { _, items, selected in
                asked.append((items, selected))
                return 1
            }
        )

        #expect(asked.count == 1)
        #expect(asked.first?.selected == italianIndex)
        #expect(asked.first?.items.map(\.title) == languages.map(\.displayName))
        #expect(asked.first?.items.map(\.detail) == languages.map { $0.code == "it" ? "system" : nil })
        #expect(updated.responseLanguage == languages[1].code)
        #expect(output.isEmpty)
    }

    // MARK: Agents

    @Test
    func quickSetupCreatesTheRecommendedAgentsWithoutAsking() throws {
        var questions: [String] = []
        var output: [String] = []
        var edits = 0
        let recommended = AgentProfileStore.defaultProfiles()

        let agents = try ZenCODEAgentProfileSetupRunner.startingAgents(
            existingAgents: nil,
            createsRecommendedAgentsWithoutAsking: true,
            write: { output.append($0) },
            confirm: { question, _ in
                questions.append(question)
                return true
            },
            edit: { agents in
                edits += 1
                return agents
            }
        )

        #expect(agents == recommended)
        #expect(questions.isEmpty, "Neither the creation nor the edit of the agents is asked.")
        #expect(edits == 0)
        #expect(output == [ZenCODEAgentProfileSetupRunner.quickSetupAgentsNotice(count: recommended.count)])
        #expect(output.first?.contains("zen --setup › Agents") == true)
    }

    @Test
    func quickSetupDoesNotOverwriteOrRecreateSavedAgents() throws {
        let recommended = AgentProfileStore.defaultProfiles()
        let saved = Array(recommended.dropLast())
        try #require(saved.isEmpty == false)
        try #require(saved != recommended)
        var questions: [(text: String, defaultValue: Bool)] = []
        var output: [String] = []

        let agents = try ZenCODEAgentProfileSetupRunner.startingAgents(
            existingAgents: saved,
            createsRecommendedAgentsWithoutAsking: true,
            write: { output.append($0) },
            confirm: { question, defaultValue in
                questions.append((question, defaultValue))
                return false
            },
            edit: { _ in
                Issue.record("The agents were not edited.")
                return []
            }
        )

        // Today's questions for this step, with today's defaults: the saved
        // list is kept unless the operator asks otherwise.
        #expect(agents == saved)
        #expect(questions.map(\.text) == [Self.regenerateAgentsQuestion, Self.editAgentsQuestion])
        #expect(questions.map(\.defaultValue) == [false, false])
        #expect(output.isEmpty)
    }

    @Test
    func theAgentsSectionStillAsksToCreateAndToEditTheRecommendedAgents() throws {
        var questions: [(text: String, defaultValue: Bool)] = []
        var answers = [true, true]
        var edited: [[AgentProfile]] = []
        let recommended = AgentProfileStore.defaultProfiles()
        let edit = Array(recommended.dropFirst())

        let agents = try ZenCODEAgentProfileSetupRunner.startingAgents(
            existingAgents: nil,
            write: { _ in Issue.record("Nothing is chosen for the operator here.") },
            confirm: { question, defaultValue in
                questions.append((question, defaultValue))
                return answers.removeFirst()
            },
            edit: { agents in
                edited.append(agents)
                return edit
            }
        )

        #expect(questions.map(\.text) == [Self.createAgentsQuestion, Self.editAgentsQuestion])
        #expect(questions.map(\.defaultValue) == [true, false])
        #expect(edited == [recommended])
        #expect(agents == edit)
    }

    @Test
    func escOnTheAgentQuestionsStillCancelsTheStep() {
        var thrown: (any Error)?

        do {
            _ = try ZenCODEAgentProfileSetupRunner.startingAgents(
                existingAgents: AgentProfileStore.defaultProfiles(),
                createsRecommendedAgentsWithoutAsking: true,
                write: { _ in },
                confirm: { _, _ in throw ZenCODESetupError.cancelled }
            )
        } catch {
            thrown = error
        }

        #expect(Self.isCancelled(thrown))
    }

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
