//
//  SubscriptionAccountSetupTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// Adding subscription accounts during setup, with the sign-in and the prompts
/// simulated. Every test works in its own UUID-named support directory and
/// checks that setup saved nothing: the accounts only reach `settings.json`
/// with the final transaction.
@Suite
struct SubscriptionAccountSetupTests {
    private static let existingID = UUID()
    private static let primaryID = AgentSubscriptionAccountsManifest.primaryAccountID

    private static func claude(_ name: String) -> AnthropicSubscriptionCredentials {
        AnthropicSubscriptionCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    private static let accounts = AgentSubscriptionAccounts(
        primaryName: "Personal",
        additional: [
            AgentSubscriptionAccount(id: existingID, name: "Existing", credentials: claude("existing")),
            AgentSubscriptionAccount(id: UUID(), name: "Other", credentials: claude("other"))
        ]
    )

    /// Runs `body` in a temporary support directory that holds a saved configuration.
    private func withSavedConfiguration(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODE-subscription-setup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await AppStorageDirectory.withSupportDirectoryURL(directory) {
            try AgentSettingsManifestStore.save(AgentSettingsManifest(models: []))
            try await body(directory)
        }
    }

    /// Every file under `directory` with its bytes: a catalog cache, a project
    /// choice or a rewritten settings.json would all change it.
    private static func snapshot(of directory: URL) throws -> [String: Data] {
        let paths = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        return Dictionary(uniqueKeysWithValues: paths.map {
            ($0, FileManager.default.contents(atPath: directory.appendingPathComponent($0).path) ?? Data())
        })
    }

    @Test
    func addedAccountsFollowTheExistingOnesAndNothingElseChanges() async throws {
        try await withSavedConfiguration { directory in
            let before = try Self.snapshot(of: directory)
            var answers = [true, true, false]
            var names = ["Work", "Home"]
            var offered: [[String]] = []
            var signIns = 0
            let added = try await ZenCODESetupRunner.addSubscriptionAccounts(
                to: Self.accounts,
                providerTitle: "Claude",
                signIn: {
                    signIns += 1
                    return Self.claude("new-\(signIns)")
                },
                confirm: { _ in answers.removeFirst() },
                promptName: {
                    offered.append($0)
                    return names.removeFirst()
                }
            )

            #expect(added.primaryName == "Personal")
            #expect(added.additional.prefix(2) == Self.accounts.additional[...])
            #expect(added.additional.dropFirst(2).map(\.name) == ["Work", "Home"])
            #expect(added.additional.dropFirst(2).map(\.credentials) == [Self.claude("new-1"), Self.claude("new-2")])
            #expect(Set(added.additional.map(\.id)).count == 4)
            #expect(signIns == 2)
            #expect(offered == [["Personal", "Existing", "Other"], ["Personal", "Existing", "Other", "Work"]])
            #expect(try Self.snapshot(of: directory) == before)

            // A primary account saved without a name is called "Default".
            answers = [true, false]
            _ = try await ZenCODESetupRunner.addSubscriptionAccounts(
                to: AgentSubscriptionAccounts<AnthropicSubscriptionCredentials>(),
                providerTitle: "Claude",
                signIn: { Self.claude("legacy") },
                confirm: { _ in answers.removeFirst() },
                promptName: {
                    offered = [$0]
                    return "Work"
                }
            )
            #expect(offered == [["Default"]])
        }
    }

    @Test
    func cancellingAnAccountSignInChangesNothing() async throws {
        try await withSavedConfiguration { directory in
            let before = try Self.snapshot(of: directory)
            var signIns = 0
            do {
                _ = try await ZenCODESetupRunner.addSubscriptionAccounts(
                    to: Self.accounts,
                    providerTitle: "Claude",
                    signIn: {
                        signIns += 1
                        if signIns == 2 { throw ZenCODESetupError.cancelled }
                        return Self.claude("new")
                    },
                    confirm: { _ in true },
                    promptName: { _ in "Work\(signIns)" }
                )
                Issue.record("The cancellation was swallowed")
            } catch ZenCODESetupError.cancelled {
                #expect(signIns == 2)
            }
            #expect(try Self.snapshot(of: directory) == before)
        }
    }

    @Test
    func aNameIsRequiredAndUniqueIgnoringCase() throws {
        var answers = [" ", "personal", "WORK", " Home "]
        var defaults: [String?] = []
        let name = try ZenCODESetupRunner.promptSubscriptionAccountName(
            defaultValue: "Default",
            existingNames: ["Personal", "Work"],
            prompt: {
                defaults.append($0)
                return answers.removeFirst()
            }
        )

        #expect(name == "Home")
        #expect(answers.isEmpty)
        #expect(defaults == Array(repeating: "Default", count: 4))
    }

    @Test
    func signingInAgainReplacesOnlyTheCredentialsOfTheActiveAdditionalAccount() {
        let replaced = Self.accounts.replacingCredentials(Self.claude("fresh"), accountID: Self.existingID)
        #expect(replaced.primaryName == "Personal")
        #expect(replaced.additional.map(\.name) == ["Existing", "Other"])
        #expect(replaced.additional.map(\.credentials) == [Self.claude("fresh"), Self.claude("other")])
        for accountID in [nil, Self.primaryID, UUID()] {
            #expect(Self.accounts.replacingCredentials(Self.claude("fresh"), accountID: accountID) == Self.accounts)
        }
        #expect(ZenCODESetupRunner.isAdditionalSubscriptionAccount(Self.existingID))
        #expect(!ZenCODESetupRunner.isAdditionalSubscriptionAccount(Self.primaryID))
        #expect(!ZenCODESetupRunner.isAdditionalSubscriptionAccount(nil))
    }

    @Test
    func theAccountsOfAReconfiguredProviderReplaceTheSavedOnesOfThatProviderOnly() {
        let input = SetupProviderInput(
            id: AgentRemoteProvider.anthropicSubscriptionProviderID,
            name: AgentRemoteProvider.anthropicSubscriptionDisplayTitle,
            baseURL: AgentRemoteProvider.anthropicSubscriptionBaseURL,
            chatEndpoint: .responses,
            apiKey: nil,
            models: [],
            anthropicSubscriptionAccounts: Self.accounts
        )
        let saved = AgentSubscriptionAccountsManifest(
            chatGPT: AgentSubscriptionAccounts(primaryName: "Home"),
            anthropic: AgentSubscriptionAccounts(primaryName: "Old")
        )

        let merged = ZenCODESetupRunner.subscriptionAccounts(from: [input], fallback: saved)

        #expect(merged.anthropic == Self.accounts)
        #expect(merged.chatGPT == saved.chatGPT)
        #expect(ZenCODESetupRunner.subscriptionAccounts(from: [], fallback: saved) == saved)
    }
}
