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
    /// The copy `zen --setup` keeps of a settings manifest it could not load,
    /// before rewriting it.
    package static let invalidManifestCopyFilename = settingsFilename + ".invalid"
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

    /// Where ``keepInvalidManifestCopy(fileManager:)`` puts its copy: next to
    /// the settings manifest.
    package static func invalidManifestCopyURL(fileManager: FileManager = .default) -> URL {
        settingsURL(fileManager: fileManager)
            .deletingLastPathComponent()
            .appendingPathComponent(invalidManifestCopyFilename)
            .standardizedFileURL
    }

    /// Copies the current bytes of the settings manifest, whatever they
    /// contain, to ``invalidManifestCopyURL(fileManager:)``, replacing an
    /// earlier copy. Nothing is decoded. Returns the URL of the copy, or `nil`
    /// when there is no settings manifest. The copy may hold API keys and
    /// tokens, so it is written with the permissions of a sensitive file, under
    /// the same locks the store writes the settings manifest with.
    package static func keepInvalidManifestCopy(
        fileManager: FileManager = .default
    ) throws -> URL? {
        let url = settingsURL(fileManager: fileManager)
        let copyURL = invalidManifestCopyURL(fileManager: fileManager)
        var keptURL: URL?
        try withManifestMutation(
            supportDirectoryURL: url.deletingLastPathComponent(),
            fileManager: fileManager
        ) {
            guard fileManager.fileExists(atPath: url.path) else {
                return
            }
            try SensitiveFilePermissions.write(
                Data(contentsOf: url),
                to: copyURL,
                fileManager: fileManager
            )
            keptURL = copyURL
        }
        return keptURL
    }

    private static func withManifestMutation(
        supportDirectoryURL: URL? = nil,
        fileManager: FileManager = .default,
        _ operation: () throws -> Void
    ) throws {
        try manifestMutationLock.withLock { _ in
            try SensitiveManifestCoordination.withExclusiveLock(
                supportDirectoryURL: supportDirectoryURL,
                fileManager: fileManager,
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
                current.updating {
                    $0.selectedModelID = modelID
                    $0.selectedThinkingSelection = thinkingSelection
                },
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
                current.updating { $0.selectedThinkingSelection = thinkingSelection },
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
            try saveUnlocked(current.updating { $0.telegram = updated }, to: settingsURL())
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
                updated = current.updating {
                    $0.subscriptionAccounts = AgentSubscriptionAccountsManifest(
                        chatGPT: replaced,
                        anthropic: current.subscriptionAccounts?.anthropic
                    )
                }
            } else {
                updated = current.updating { $0.chatGPTSubscriptionCredentials = credentials }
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
                updated = current.updating {
                    $0.subscriptionAccounts = AgentSubscriptionAccountsManifest(
                        chatGPT: current.subscriptionAccounts?.chatGPT,
                        anthropic: replaced
                    )
                }
            } else {
                updated = current.updating { $0.anthropicSubscriptionCredentials = credentials }
            }
            try saveUnlocked(updated, to: settingsURL())
        }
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
