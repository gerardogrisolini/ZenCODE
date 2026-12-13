//
//  ProjectSubscriptionSelectionStore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  Per-project choice of the account each subscription provider uses.
//

import Foundation

/// Persists, per project, which account of each subscription provider (ChatGPT,
/// Claude) the project uses, and resolves the account a project uses now.
///
/// The choice lives in the support directory, never in the working tree:
/// `<support>/projects/<project key>/subscriptions.json`, next to the project's
/// agent selection and keyed by the same name-based ``ProjectStorageKey``. It
/// holds only provider keys and account identifiers, never names or
/// credentials. Projects are independent: a choice made in one never changes
/// another.
public enum ProjectSubscriptionSelectionStore {
    public static let currentVersion = 1
    public static let manifestFilename = "subscriptions.json"

    /// On-disk representation: account identifier by provider key.
    struct Manifest: Codable, Equatable {
        var version: Int
        var subscriptions: [String: UUID]
    }

    public static func manifestURL(
        workspaceRootURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspaceRootURL, fileManager: fileManager)
            .deletingLastPathComponent()
            .appendingPathComponent(manifestFilename, isDirectory: false)
    }

    /// The account identifier saved for each provider key. Empty when nothing
    /// is saved or the file is unreadable, corrupt, or of another version.
    public static func load(
        workspaceRootURL: URL,
        fileManager: FileManager = .default
    ) -> [String: UUID] {
        loadManifest(at: manifestURL(workspaceRootURL: workspaceRootURL, fileManager: fileManager), fileManager: fileManager)?
            .subscriptions ?? [:]
    }

    /// Makes `subscriptionID` the project's account of `providerID`, keeping
    /// the choices of the other providers. The read-modify-write runs under
    /// the support directory's manifest lock and replaces the file atomically,
    /// so concurrent processes never lose each other's choice.
    public static func save(
        subscriptionID: UUID,
        providerID: String,
        workspaceRootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        guard let providerKey = AgentRemoteProvider.normalizedProviderID(providerID) else {
            return
        }
        let url = manifestURL(workspaceRootURL: workspaceRootURL, fileManager: fileManager)
        try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager),
            fileManager: fileManager
        ) {
            var subscriptions = loadManifest(at: url, fileManager: fileManager)?.subscriptions ?? [:]
            subscriptions[providerKey] = subscriptionID
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(Manifest(version: currentVersion, subscriptions: subscriptions))
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    /// The account of `providerID` the project uses, resolved in order:
    /// environment credentials (`nil`: they replace every configured account),
    /// the project's saved choice while it still names an account, the first
    /// account. `nil` as well when the provider has no account.
    public static func activeSubscriptionID(
        providerID: String,
        manifest: AgentSettingsManifest?,
        workspaceRootURL: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> UUID? {
        guard !environmentProvidesCredentials(providerID: providerID, environment: environment),
              let providerKey = AgentRemoteProvider.normalizedProviderID(providerID),
              let accountIDs = manifest?.subscriptionAccountIdentities(providerID: providerKey).map(\.id),
              let firstAccountID = accountIDs.first else {
            return nil
        }
        let savedID = load(workspaceRootURL: workspaceRootURL, fileManager: fileManager)[providerKey]
        return savedID.flatMap { accountIDs.contains($0) ? $0 : nil } ?? firstAccountID
    }

    /// Whether the environment supplies the credentials of `providerID`,
    /// which then replace every configured account.
    public static func environmentProvidesCredentials(
        providerID: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        switch AgentRemoteProvider.normalizedProviderID(providerID) {
        case AgentRemoteProvider.chatGPTSubscriptionProviderID:
            return ChatGPTSubscriptionAuthService.environmentAccessToken(environment) != nil
        case AgentRemoteProvider.anthropicSubscriptionProviderID:
            return AnthropicSubscriptionAuthService.environmentAccessToken(environment) != nil
        default:
            return false
        }
    }

    private static func loadManifest(at url: URL, fileManager: FileManager) -> Manifest? {
        guard let data = fileManager.contents(atPath: url.path),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == currentVersion else {
            return nil
        }
        return manifest
    }
}
