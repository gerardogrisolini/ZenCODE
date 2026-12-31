//
//  AgentSettingsManifest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import Synchronization

/// The one way to the saved settings. Callers read and save them whole; the API
/// keys and sign-ins among them are in the secret store of the system, not in
/// `settings.json` (``AgentSettingsSecretsStore``).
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
        try AgentSettingsSecretsStore(settingsURL: url).manifest()
    }

    /// The first thing a process does with the settings, once, off the main
    /// actor and before it reads them: the secrets still in `settings.json` move
    /// to the secret store of the system.
    ///
    /// Only with `operatorIsPresent` may the system open a window, for example
    /// to ask for the password of the keychain after an update of a ZenCODE with
    /// an ad hoc signature, and this waits for the answer. Without somebody in
    /// front it throws instead.
    ///
    /// Secrets that cannot be read throw an ``AgentSettingsSecretsError``. When
    /// only the move fails nothing is lost: `warningSink` gets the reason, once
    /// in a process, the file keeps them, and the next start or save tries
    /// again. A missing or invalid `settings.json` is not reported here.
    public static func prepareSecrets(
        operatorIsPresent: Bool,
        warningSink: (String) -> Void = { AgentOutput.standardError.writeString("ZenCODE: \($0)\n") }
    ) throws {
        let url = settingsURL()
        let directoryURL = url.deletingLastPathComponent()
        let store = AgentSettingsSecretsStore(settingsURL: url)
        // Also without a file: the setup that is going to write it needs what an
        // earlier configuration left in the store, to replace it.
        if operatorIsPresent { store.requestAccess() }
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        var refusal: AgentSettingsSecretsError?
        var failure: (any Error)?
        try withManifestMutation(supportDirectoryURL: directoryURL) {
            SupportDirectoryArchive.removeAbandonedSettingsCopies(in: directoryURL)
            do {
                refusal = try store.settle()
            } catch let error as AgentSettingsSecretsError {
                throw error
            } catch {
                failure = error
            }
        }
        if let refusal {
            store.warnOnce(of: refusal, to: warningSink)
        }
        // Not the store: the file itself could not be read or replaced.
        if let failure {
            warningSink("\(url.path) could not be updated. \(failure.localizedDescription)")
        }
    }

    /// Throws unless a setup could save its API keys and sign-ins now: better
    /// before the user enters them than at the end.
    package static func checkSecretsCanBeSaved() throws {
        try withManifestMutation {
            try AgentSettingsSecretsStore(settingsURL: settingsURL()).checkAcceptsWrites()
        }
    }

    /// Deletes every secret from the secret store of the system, and returns how
    /// to put them back, or `nil` when the store had lost them and they cannot
    /// come back (``AgentSettingsSecretsStore/removeSecrets()``). The caller
    /// holds the lock of `SensitiveManifestCoordination`, and deletes
    /// `settings.json` too.
    package static func removeSecrets() throws -> (() throws -> Void)? {
        try AgentSettingsSecretsStore(settingsURL: settingsURL()).removeSecrets()
    }

    /// The settings that `settings.json` has without its secrets, for a user who
    /// starts over because the store lost them. Subscription accounts without
    /// tokens are left out, and so is Telegram, which is nothing without its
    /// token.
    package static func loadRequiredWithoutSecrets() throws -> AgentSettingsManifest {
        let url = settingsURL()
        return try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: url.deletingLastPathComponent()
        ) {
            try AgentSettingsSecretsStore(settingsURL: url).manifestWithoutStore()
        }
    }

    /// The saved settings before a sign-in is renewed, read again whatever this
    /// process knows; `nil` when there is no `settings.json`. A server may accept
    /// a refresh token once only, so this throws, and the token must not be
    /// used, unless its successor can be saved: the store has just taken a write,
    /// or the secrets are still in the file (``AgentSettingsSecretsStore``).
    static func loadBeforeCredentialRenewal() throws -> AgentSettingsManifest? {
        var manifest: AgentSettingsManifest?
        try withManifestMutation {
            let store = AgentSettingsSecretsStore(settingsURL: settingsURL())
            try store.checkAcceptsWrites()
            do {
                manifest = try store.manifest(fresh: true)
            } catch AgentSettingsManifestStoreError.missingFile {}
        }
        return manifest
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
        try AgentSettingsSecretsStore(settingsURL: url).save(encodedData(for: manifest))
    }

    /// `manifest` as JSON, with every secret in it. It must not reach a file by
    /// itself: see ``AgentSettingsSecretsStore``.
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
            return try AgentSettingsSecretsStore(settingsURL: settingsURL()).manifestOfMissingFile()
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
