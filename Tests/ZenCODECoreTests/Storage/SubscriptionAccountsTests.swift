//
//  SubscriptionAccountsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//

import Foundation
@testable import ZenCODERuntime
import Testing

/// Named subscription accounts in `settings.json`. Every test works in its own
/// UUID-named temporary directory, scoped with a task-local support directory.
@Suite
struct SubscriptionAccountsTests {
    private static let workID = UUID()

    private static func chatGPT(_ name: String) -> CodexAgentCredentials {
        CodexAgentCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
            accountID: "account-\(name)"
        )
    }

    private static func claude(_ name: String) -> AnthropicSubscriptionCredentials {
        AnthropicSubscriptionCredentials(
            accessToken: "access-\(name)",
            refreshToken: "refresh-\(name)",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    private static let manifest = AgentSettingsManifest(
        models: [],
        chatGPTSubscriptionCredentials: chatGPT("personal"),
        anthropicSubscriptionCredentials: claude("personal"),
        subscriptionAccounts: AgentSubscriptionAccountsManifest(
            chatGPT: AgentSubscriptionAccounts(
                primaryName: "Personal",
                additional: [AgentSubscriptionAccount(id: workID, name: "Work", credentials: chatGPT("work"))]
            )
        )
    )

    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODE-subscription-accounts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try AppStorageDirectory.withSupportDirectoryURL(directory) { try body(directory) }
    }

    // MARK: - Settings

    @Test
    func legacySettingsKeepTheirSingleAccountWithoutNewKeys() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("settings.json")
            try AgentSettingsManifestStore.save(
                AgentSettingsManifest(models: [], chatGPTSubscriptionCredentials: Self.chatGPT("a")),
                to: url
            )
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            #expect(object["subscriptionAccounts"] == nil)
            #expect(object["version"] as? Int == 15)

            let loaded = try AgentSettingsManifestStore.loadRequired(from: url)
            #expect(loaded.chatGPTSubscriptionAccounts.map(\.id) == [AgentSubscriptionAccountsManifest.primaryAccountID])
            #expect(loaded.chatGPTSubscriptionAccounts.map(\.name) == [AgentSubscriptionAccountsManifest.defaultPrimaryName])
            #expect(loaded.chatGPTSubscriptionAccounts.first?.credentials == Self.chatGPT("a"))
            #expect(loaded.anthropicSubscriptionAccounts.isEmpty)
            #expect(loaded.subscriptionAccountIdentities(providerID: "openrouter").isEmpty)
        }
    }

    @Test
    func accountsRoundTripPrivatelyWithoutDuplicatingTokens() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("settings.json")
            try AgentSettingsManifestStore.save(Self.manifest, to: url)
            let loaded = try AgentSettingsManifestStore.loadRequired(from: url)

            #expect(loaded == Self.manifest)
            #expect(loaded.version == AgentSettingsManifest.currentVersion)
            #expect(loaded.chatGPTSubscriptionAccounts.map(\.name) == ["Personal", "Work"])
            #expect(loaded.chatGPTSubscriptionAccounts.map(\.id) == [AgentSubscriptionAccountsManifest.primaryAccountID, Self.workID])
            #expect(loaded.subscriptionAccountIdentities(providerID: "claude").map(\.name) == ["Default"])
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            #expect(text.components(separatedBy: "access-personal").count == 3) // ChatGPT and Claude, once each
            #expect(text.components(separatedBy: "access-work").count == 2)
            #if canImport(Darwin) || canImport(Glibc)
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            #expect(mode.map { $0.intValue & 0o777 } == 0o600)
            #endif
        }
    }

    @Test
    func savingCredentialsUpdatesOnlyTheNamedAccount() throws {
        try withTemporaryDirectory { _ in
            try AgentSettingsManifestStore.save(Self.manifest)

            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(Self.chatGPT("work-2"), accountID: Self.workID)
            let afterWork = try AgentSettingsManifestStore.loadRequired()
            #expect(afterWork.chatGPTSubscriptionCredentials == Self.chatGPT("personal"))
            #expect(afterWork.chatGPTSubscriptionAccounts.last?.credentials == Self.chatGPT("work-2"))

            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(Self.chatGPT("stale"), accountID: UUID())
            try AgentSettingsManifestStore.saveAnthropicSubscriptionCredentials(Self.claude("stale"), accountID: Self.workID)
            #expect(try AgentSettingsManifestStore.loadRequired() == afterWork)

            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(
                Self.chatGPT("personal-2"),
                accountID: AgentSubscriptionAccountsManifest.primaryAccountID
            )
            let afterPrimary = try AgentSettingsManifestStore.loadRequired()
            #expect(afterPrimary.chatGPTSubscriptionCredentials == Self.chatGPT("personal-2"))
            #expect(afterPrimary.chatGPTSubscriptionAccounts.last?.credentials == Self.chatGPT("work-2"))
            #expect(afterPrimary.subscriptionAccounts == afterWork.subscriptionAccounts)
        }
    }

    @Test
    func providerKeyMigrationKeepsTheAccounts() throws {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.manifest)) as? [String: Any]
        )
        object["version"] = 14
        let result = try #require(try AgentProviderKeyMigration.migratedData(
            settingsData: JSONSerialization.data(withJSONObject: object),
            agentsData: nil
        ))
        let migrated = try JSONDecoder().decode(AgentSettingsManifest.self, from: result.settingsData)
        #expect(migrated.subscriptionAccounts == Self.manifest.subscriptionAccounts)
        #expect(migrated.chatGPTSubscriptionCredentials == Self.manifest.chatGPTSubscriptionCredentials)
    }

    // MARK: - Project choice

    @Test
    func projectChoicesAreIndependentPerProjectAndProviderAndSurviveReloading() throws {
        try withTemporaryDirectory { directory in
            let alpha = directory.appendingPathComponent("alpha", isDirectory: true)
            let beta = directory.appendingPathComponent("beta", isDirectory: true)
            let claudeID = UUID()
            let primaryID = AgentSubscriptionAccountsManifest.primaryAccountID

            #expect(ProjectSubscriptionSelectionStore.load(workspaceRootURL: alpha).isEmpty)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.workID, providerID: "chatgpt", workspaceRootURL: alpha)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: claudeID, providerID: "claude", workspaceRootURL: alpha)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: primaryID, providerID: "chatgpt", workspaceRootURL: beta)

            #expect(ProjectSubscriptionSelectionStore.load(workspaceRootURL: alpha) == ["chatgpt": Self.workID, "claude": claudeID])
            #expect(ProjectSubscriptionSelectionStore.load(workspaceRootURL: beta) == ["chatgpt": primaryID])
            let url = ProjectSubscriptionSelectionStore.manifestURL(workspaceRootURL: alpha)
            #expect(url.path.hasPrefix(directory.appendingPathComponent("projects").path))
            #expect(url.lastPathComponent == "subscriptions.json")
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            #expect(!text.contains("Work") && !text.contains("access-"))
        }
    }

    @Test
    func resolutionPrefersEnvironmentThenProjectChoiceThenFirstAccount() throws {
        try withTemporaryDirectory { directory in
            let project = directory.appendingPathComponent("project", isDirectory: true)
            let primaryID = AgentSubscriptionAccountsManifest.primaryAccountID
            func active(_ providerID: String, environment: [String: String] = [:]) -> UUID? {
                ProjectSubscriptionSelectionStore.activeSubscriptionID(
                    providerID: providerID,
                    manifest: Self.manifest,
                    workspaceRootURL: project,
                    environment: environment
                )
            }

            #expect(active("chatgpt") == primaryID)
            try ProjectSubscriptionSelectionStore.save(subscriptionID: Self.workID, providerID: "chatgpt", workspaceRootURL: project)
            #expect(active("chatgpt") == Self.workID)
            #expect(active("chatgpt", environment: ["CHATGPT_ACCESS_TOKEN": "token"]) == nil)
            #expect(active("claude", environment: ["CHATGPT_ACCESS_TOKEN": "token"]) == primaryID)
            #expect(active("claude", environment: ["ANTHROPIC_ACCESS_TOKEN": "token"]) == nil)
            #expect(active("openrouter") == nil)

            try ProjectSubscriptionSelectionStore.save(subscriptionID: UUID(), providerID: "chatgpt", workspaceRootURL: project)
            #expect(active("chatgpt") == primaryID)
        }
    }

    @Test
    func credentialsLoadForTheNamedAccountOnly() throws {
        guard !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "chatgpt"),
              !ProjectSubscriptionSelectionStore.environmentProvidesCredentials(providerID: "claude") else {
            return // environment credentials replace every account by design
        }
        try withTemporaryDirectory { _ in
            try AgentSettingsManifestStore.save(Self.manifest)
            #expect(try ChatGPTSubscriptionAuthService.loadCredentials() == Self.chatGPT("personal"))
            #expect(try ChatGPTSubscriptionAuthService.loadCredentials(accountID: Self.workID) == Self.chatGPT("work"))
            #expect(throws: (any Error).self) { try ChatGPTSubscriptionAuthService.loadCredentials(accountID: UUID()) }
            #expect(throws: (any Error).self) { try AnthropicSubscriptionAuthService.loadCredentials(accountID: Self.workID) }
        }
    }
}
