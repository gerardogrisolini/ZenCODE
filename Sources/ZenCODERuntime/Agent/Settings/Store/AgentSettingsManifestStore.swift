//
//  AgentSettingsManifest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import Synchronization

public enum AgentSettingsManifestStore {
    public static let settingsFilename = "settings.json"
    /// Serializes in-process settings writes and read-modify-write updates;
    /// `SensitiveManifestCoordination` supplies the cross-process boundary.
    private static let manifestMutationLock = Mutex<Void>(())

    public static func load() -> AgentSettingsManifest? {
        try? loadRequired()
    }

    public static func loadRequired() throws -> AgentSettingsManifest {
        try loadRequired(from: settingsURL())
    }

    public static func loadRequired(
        from url: URL
    ) throws -> AgentSettingsManifest {
        return try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: url.deletingLastPathComponent()
        ) {
            try loadRequiredUnlocked(from: url)
        }
    }

    static func loadRequiredUnlocked(
        from url: URL
    ) throws -> AgentSettingsManifest {
        try SensitiveManifestFile.loadUnlocked(
            AgentSettingsManifest.self,
            from: url,
            failure: AgentSettingsManifestStoreError.self
        )
    }

    public static func save(
        _ manifest: AgentSettingsManifest,
        to url: URL = settingsURL()
    ) throws {
        try withManifestMutation(
            supportDirectoryURL: url.deletingLastPathComponent()
        ) {
            try saveUnlocked(manifest, to: url)
        }
    }

    private static func withManifestMutation(
        supportDirectoryURL: URL? = nil,
        _ operation: () throws -> Void
    ) throws {
        try manifestMutationLock.withLock { _ in
            try SensitiveManifestCoordination.withExclusiveLock(
                supportDirectoryURL: supportDirectoryURL,
                operation: operation
            )
        }
    }

    private static func saveUnlocked(
        _ manifest: AgentSettingsManifest,
        to url: URL
    ) throws {
        let data = try encodedData(for: manifest)
        try SensitiveFilePermissions.write(data, to: url)
    }

    static func encodedData(
        for manifest: AgentSettingsManifest
    ) throws -> Data {
        try SensitiveManifestFile.encodedData(manifest)
    }

    public static func saveSelectedModel(
        modelID: String,
        thinkingSelection: AgentThinkingSelection?
    ) throws {
        try withManifestMutation {
            let current = try loadRequiredUnlocked(from: settingsURL())
            try saveUnlocked(
                applying(
                    current,
                    selectedModelID: .some(modelID),
                    selectedThinkingSelection: .some(thinkingSelection)
                ),
                to: settingsURL()
            )
        }
    }

    public static func saveSelectedThinkingSelection(
        _ thinkingSelection: AgentThinkingSelection?
    ) throws {
        try withManifestMutation {
            let current = try loadRequiredUnlocked(from: settingsURL())
            try saveUnlocked(
                applying(current, selectedThinkingSelection: .some(thinkingSelection)),
                to: settingsURL()
            )
        }
    }

    /// Atomically replaces only Telegram routing state while preserving tokens,
    /// provider credentials and every unrelated setting. Used by the session
    /// router's commit-before-publish transaction.
    public static func saveTelegramRoutes(
        _ routes: [AgentTelegramRouteManifest],
        ownerUserID: Int64
    ) throws {
        try withManifestMutation {
            let current = try loadRequiredUnlocked(from: settingsURL())
            guard let telegram = current.telegram, telegram.isConfigured else {
                throw AgentSettingsManifestStoreError.invalidFile(
                    settingsURL(), TerminalTelegramControlError.missingConfiguration
                )
            }
            let updated = AgentTelegramSettingsManifest(
                enabled: telegram.enabled,
                botToken: telegram.botToken,
                linkedChatID: telegram.linkedChatID,
                linkedChatTitle: telegram.linkedChatTitle,
                ownerUserID: ownerUserID,
                routingVersion: AgentTelegramSettingsManifest.currentRoutingVersion,
                routes: routes
            )
            try saveUnlocked(applying(current, telegram: .some(updated)), to: settingsURL())
        }
    }

    /// Saves the ChatGPT credentials of the account `accountID`: the primary
    /// account (`nil` or ``AgentSubscriptionAccountsManifest/primaryAccountID``)
    /// in its single field, any other account in its own registration only. An
    /// id that names no account changes nothing, so a refresh never lands on
    /// another account.
    public static func saveChatGPTSubscriptionCredentials(
        _ credentials: CodexAgentCredentials?,
        accountID: UUID? = nil
    ) throws {
        try withManifestMutation {
            let current = try manifestForCredentialUpdate()
            let updated: AgentSettingsManifest
            if let accountID, accountID != AgentSubscriptionAccountsManifest.primaryAccountID {
                guard let credentials,
                      let accounts = current.subscriptionAccounts?.chatGPT,
                      case let replaced = accounts.replacingCredentials(credentials, accountID: accountID),
                      replaced != accounts else {
                    return
                }
                updated = applying(current, subscriptionAccounts: .some(AgentSubscriptionAccountsManifest(
                    chatGPT: replaced,
                    anthropic: current.subscriptionAccounts?.anthropic
                )))
            } else {
                updated = applying(current, chatGPTSubscriptionCredentials: .some(credentials))
            }
            try saveUnlocked(updated, to: settingsURL())
        }
    }

    /// Saves the Claude credentials of the account `accountID`, like
    /// ``saveChatGPTSubscriptionCredentials(_:accountID:)``.
    public static func saveAnthropicSubscriptionCredentials(
        _ credentials: AnthropicSubscriptionCredentials?,
        accountID: UUID? = nil
    ) throws {
        try withManifestMutation {
            let current = try manifestForCredentialUpdate()
            let updated: AgentSettingsManifest
            if let accountID, accountID != AgentSubscriptionAccountsManifest.primaryAccountID {
                guard let credentials,
                      let accounts = current.subscriptionAccounts?.anthropic,
                      case let replaced = accounts.replacingCredentials(credentials, accountID: accountID),
                      replaced != accounts else {
                    return
                }
                updated = applying(current, subscriptionAccounts: .some(AgentSubscriptionAccountsManifest(
                    chatGPT: current.subscriptionAccounts?.chatGPT,
                    anthropic: replaced
                )))
            } else {
                updated = applying(current, anthropicSubscriptionCredentials: .some(credentials))
            }
            try saveUnlocked(updated, to: settingsURL())
        }
    }

    private static func applying(
        _ current: AgentSettingsManifest,
        selectedModelID: String?? = nil,
        selectedThinkingSelection: AgentThinkingSelection?? = nil,
        telegram: AgentTelegramSettingsManifest?? = nil,
        chatGPTSubscriptionCredentials: CodexAgentCredentials?? = nil,
        anthropicSubscriptionCredentials: AnthropicSubscriptionCredentials?? = nil,
        subscriptionAccounts: AgentSubscriptionAccountsManifest?? = nil
    ) -> AgentSettingsManifest {
        AgentSettingsManifest(
            version: current.version,
            providers: current.providers,
            models: current.models,
            selectedModelID: selectedModelID ?? current.selectedModelID,
            selectedThinkingSelection: selectedThinkingSelection ?? current.selectedThinkingSelection,
            telegram: telegram ?? current.telegram,
            voice: current.voice,
            remoteAPIKeysByProviderID: current.remoteAPIKeysByProviderID,
            localExecAllowedCommands: current.localExecAllowedCommands,
            chatGPTSubscriptionCredentials: chatGPTSubscriptionCredentials ?? current.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: anthropicSubscriptionCredentials ?? current.anthropicSubscriptionCredentials,
            subscriptionAccounts: subscriptionAccounts ?? current.subscriptionAccounts,
            responseLanguage: current.responseLanguage,
            memoryEmbedding: current.memoryEmbedding,
            usageStatisticsEnabled: current.usageStatisticsEnabled,
            diagnosticLogLevel: current.diagnosticLogLevel
        )
    }

    private static func manifestForCredentialUpdate() throws -> AgentSettingsManifest {
        do {
            return try loadRequiredUnlocked(from: settingsURL())
        } catch AgentSettingsManifestStoreError.missingFile(_) {
            return AgentSettingsManifest(models: [])
        }
    }

    public static func settingsURL(fileManager: FileManager = .default) -> URL {
        AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(settingsFilename)
            .standardizedFileURL
    }
}

public enum AgentSettingsManifestStoreError: LocalizedError, SensitiveManifestStoreError {
    case missingFile(URL)
    case unreadableFile(URL, Error)
    case invalidFile(URL, Error)
    case unsupportedVersion(URL, Int, Int)

    public var errorDescription: String? {
        switch self {
        case let .missingFile(url):
            return "Missing ZenCODE settings file: \(url.path)"
        case let .unreadableFile(url, error):
            return "Unable to read ZenCODE settings file \(url.path): \(error.localizedDescription)"
        case let .invalidFile(url, error):
            return "Invalid ZenCODE settings file \(url.path): \(error.localizedDescription)"
        case let .unsupportedVersion(url, found, expected):
            return "Unsupported ZenCODE settings file \(url.path): version \(found), expected \(expected)"
        }
    }
}
