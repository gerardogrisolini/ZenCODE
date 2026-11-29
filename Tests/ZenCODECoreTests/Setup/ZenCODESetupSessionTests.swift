//
//  ZenCODESetupSessionTests.swift
//  ZenCODE
//

import Foundation
import Synchronization
@testable import ZenCODECore
import Testing

@Suite
struct ZenCODESetupSessionTests {
    private static func manifest(
        models: [AgentSettingsModelManifest],
        commands: [String] = []
    ) -> AgentSettingsManifest {
        AgentSettingsManifest(
            models: models,
            localExecAllowedCommands: commands
        )
    }

    private static func emptyManifest(commands: [String] = []) -> AgentSettingsManifest {
        manifest(models: [], commands: commands)
    }

    private static func remoteManifest(commands: [String] = []) -> AgentSettingsManifest {
        let providerID = "custom"
        let modelID = "test-model"
        let provider = AgentRemoteProvider(
            id: providerID,
            name: "Test provider",
            baseURL: "https://example.invalid/v1",
            modelID: modelID
        )
        let model = AgentSettingsModelManifest(
            id: "remote:test-model",
            kind: .remoteAPI,
            modelID: modelID,
            providerID: providerID,
            provider: provider
        )
        return manifest(models: [model], commands: commands)
    }

    @Test
    func startupSetupRequirementRejectsMissingInvalidAndModelFreeConfiguration() {
        let settingsURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings.json")

        #expect(
            ZenCODESetupRequirement.isRequired(
                manifest: nil,
                status: .missingSettings(settingsFileURL: settingsURL)
            )
        )
        #expect(
            ZenCODESetupRequirement.isRequired(
                manifest: Self.emptyManifest(),
                status: .ready(settingsFileURL: settingsURL)
            )
        )
        #expect(
            ZenCODESetupRequirement.isRequired(
                manifest: Self.remoteManifest(),
                status: .invalidSettings(
                    settingsFileURL: settingsURL,
                    message: "invalid"
                )
            )
        )
        #expect(
            !ZenCODESetupRequirement.isRequired(
                manifest: Self.remoteManifest(),
                status: .ready(settingsFileURL: settingsURL)
            )
        )
    }

    @Test
    func stagedSubscriptionCredentialsSurviveASecondProviderPass() {
        let oldCredentials = CodexAgentCredentials(
            accessToken: "old-access",
            refreshToken: "old-refresh",
            expiresAt: Date(timeIntervalSince1970: 1),
            accountID: "old-account"
        )
        let stagedCredentials = CodexAgentCredentials(
            accessToken: "staged-access",
            refreshToken: "staged-refresh",
            expiresAt: Date(timeIntervalSince1970: 2),
            accountID: "staged-account"
        )
        let provider = AgentSettingsProviderManifest(
            id: AgentRemoteProvider.chatGPTSubscriptionProviderID,
            name: "ChatGPT Subscription",
            baseURL: AgentRemoteProvider.chatGPTSubscriptionBaseURL,
            chatEndpoint: .responses
        )
        let preservedInput = ZenCODESetupRunner.preserveProviderInput(
            provider: provider,
            models: [],
            apiKey: nil,
            chatGPTSubscriptionCredentials: stagedCredentials
        )
        let resolved = ZenCODESetupRunner.subscriptionCredentials(
            from: [preservedInput],
            fallback: (chatGPT: oldCredentials, anthropic: nil)
        )

        #expect(preservedInput.chatGPTSubscriptionCredentials?.accessToken == "staged-access")
        #expect(resolved.chatGPT?.accessToken == "staged-access")
        #expect(resolved.chatGPT?.refreshToken == "staged-refresh")
    }

    @Test
    func remoteResetRestoresEarlierRemovalsWhenALaterStepFails() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let settingsURL = directory.appendingPathComponent("settings.json")
        let profilesURL = directory.appendingPathComponent("agents.json")
        let settingsData = Data("settings".utf8)
        let profilesData = Data("profiles".utf8)
        try settingsData.write(to: settingsURL)
        try profilesData.write(to: profilesURL)

        #expect(throws: CancellationError.self) {
            try ZenCODESetupRunner.resetRemoteConfiguration(
                fileManager: fileManager,
                configurationURLs: [settingsURL, profilesURL],
                removalCheckpoint: { completedRemovals in
                    if completedRemovals == 1 { throw CancellationError() }
                }
            )
        }

        #expect(try Data(contentsOf: settingsURL) == settingsData)
        #expect(try Data(contentsOf: profilesURL) == profilesData)
    }
}
