//
//  AgentSettingsSecrets.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  Which values of settings.json are secrets, how they are taken out of it, and
//  how they are put back. Nothing here reads or writes anything.
//

import Foundation
import ToolCore

/// The secrets of `settings.json`, apart from the rest of the file.
///
/// They keep the keys and the shape they have in the file. A subscription
/// account and the Telegram link are kept whole, with their names and routes: a
/// `zen` that predates the secret store drops what it cannot read when it
/// rewrites the file, and they come back from here.
///
/// It works on JSON values, not on `AgentSettingsManifest`, whose decoding
/// drops a Telegram link without a token and rewrites the ids of old providers.
struct AgentSettingsSecrets: Codable, Equatable, Sendable {
    private enum Key {
        static let apiKeys = "remoteAPIKeysByProviderID"
        static let primaryCredentials = ["chatGPTSubscriptionCredentials", "anthropicSubscriptionCredentials"]
        static let accounts = "subscriptionAccounts"
        static let additionalAccounts = "additional"
        static let primaryName = "primaryName"
        static let credentials = "credentials"
        static let telegram = "telegram"
        static let botToken = "botToken"
        static let providers = "providers"
        static let baseURL = "baseURL"
        /// Only here, not in the file: the base URLs that hold a password, by
        /// provider.
        static let providerBaseURLs = "providerBaseURLs"
        static let id = "id"
    }

    typealias Object = [String: JSONValue]

    private var values: Object = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        values = try decoder.singleValueContainer().decode(Object.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(values)
    }

    var isEmpty: Bool { values.isEmpty }

    // MARK: - Taking the secrets out

    /// `settings` without its secrets, and the secrets. An account keeps its
    /// place in the file, with empty tokens: a `zen` that predates the secret
    /// store could not open the file without them.
    static func split(_ settings: Object) -> (open: Object, secrets: AgentSettingsSecrets) {
        var open = settings
        var secrets = AgentSettingsSecrets()

        if let apiKeys = settings[Key.apiKeys]?.objectValue {
            let kept = apiKeys.filter { isSecret($0.value) }
            if !kept.isEmpty {
                secrets.values[Key.apiKeys] = .object(kept)
                let rest = apiKeys.filter { !isSecret($0.value) }
                open[Key.apiKeys] = rest.isEmpty ? nil : .object(rest)
            }
        }

        for key in Key.primaryCredentials where holdsTokens(settings[key]) {
            secrets.values[key] = settings[key]
            open[key] = nil
        }

        if let accounts = settings[Key.accounts]?.objectValue,
           accounts.values.contains(where: { additionalAccounts(of: $0).contains { holdsTokens($0[Key.credentials]) } }) {
            secrets.values[Key.accounts] = .object(accounts)
            open[Key.accounts] = .object(accounts.mapValues { provider in
                replacingAdditionalAccounts(of: provider) { account in
                    guard holdsTokens(account[Key.credentials]) else { return account }
                    var account = account
                    account[Key.credentials] = emptyCredentials
                    return account
                }
            })
        }

        if var telegram = settings[Key.telegram]?.objectValue, isSecret(telegram[Key.botToken]) {
            secrets.values[Key.telegram] = .object(telegram)
            telegram[Key.botToken] = nil
            open[Key.telegram] = .object(telegram)
        }

        if let providers = settings[Key.providers]?.arrayValue {
            var baseURLs: Object = [:]
            let openProviders = providers.map { value -> JSONValue in
                guard var provider = value.objectValue,
                      let baseURL = provider[Key.baseURL]?.stringValue,
                      let openURL = withoutPassword(baseURL) else {
                    return value
                }
                baseURLs[providerKey(provider, openURL: openURL)] = .string(baseURL)
                provider[Key.baseURL] = .string(openURL)
                return .object(provider)
            }
            if !baseURLs.isEmpty {
                secrets.values[Key.providerBaseURLs] = .object(baseURLs)
                open[Key.providers] = .array(openProviders)
            }
        }
        return (open, secrets)
    }

    // MARK: - Putting them back

    /// `settings` with these secrets where it has none. A secret that is in
    /// `settings` always wins: something newer than the store wrote it.
    ///
    /// With `isLinked` these are the secrets of this very file, which then
    /// tells which accounts exist and whether Telegram is linked. Without it,
    /// something that knows nothing of the store wrote the file: the accounts
    /// and the Telegram link it does not mention come back too.
    func filling(_ settings: Object, isLinked: Bool) -> Object {
        var filled = settings

        if let stored = values[Key.apiKeys]?.objectValue {
            let present = settings[Key.apiKeys]?.objectValue ?? [:]
            // The file may spell a provider in another way than the store.
            let providers = Set(present.filter { Self.isSecret($0.value) }.keys.map(Self.normalized))
            let missing = stored.filter { !providers.contains(Self.normalized($0.key)) }
            if !missing.isEmpty {
                filled[Key.apiKeys] = .object(present.merging(missing) { $1 })
            }
        }

        for key in Key.primaryCredentials where !Self.holdsTokens(settings[key]) {
            if let stored = values[key] { filled[key] = stored }
        }

        if let stored = values[Key.accounts]?.objectValue {
            var accounts = settings[Key.accounts]?.objectValue ?? [:]
            for (provider, storedAccounts) in stored {
                if let present = accounts[provider] {
                    accounts[provider] = Self.filling(present, with: storedAccounts, isLinked: isLinked)
                } else if !isLinked {
                    accounts[provider] = storedAccounts
                }
            }
            if !accounts.isEmpty { filled[Key.accounts] = .object(accounts) }
        }

        if let stored = values[Key.telegram]?.objectValue {
            if var telegram = settings[Key.telegram]?.objectValue {
                if !Self.isSecret(telegram[Key.botToken]) {
                    telegram[Key.botToken] = stored[Key.botToken]
                    // The token and the chat of an unknown file may belong to
                    // two bots: the stored link is taken whole.
                    filled[Key.telegram] = .object(isLinked ? telegram : stored)
                }
            } else if !isLinked {
                filled[Key.telegram] = .object(stored)
            }
        }

        if let stored = values[Key.providerBaseURLs]?.objectValue,
           let providers = settings[Key.providers]?.arrayValue {
            filled[Key.providers] = .array(providers.map { value in
                guard var provider = value.objectValue,
                      let openURL = provider[Key.baseURL]?.stringValue,
                      let baseURL = stored[Self.providerKey(provider, openURL: openURL)]?.stringValue,
                      // Never the password of one server to another.
                      Self.withoutPassword(baseURL) == openURL else {
                    return value
                }
                provider[Key.baseURL] = .string(baseURL)
                return .object(provider)
            })
        }
        return filled
    }

    /// These secrets, and those of `older` that these do not have.
    func merged(over older: AgentSettingsSecrets) -> AgentSettingsSecrets {
        var merged = AgentSettingsSecrets()
        merged.values = older.filling(values, isLinked: false)
        if let stored = older.values[Key.providerBaseURLs]?.objectValue {
            merged.values[Key.providerBaseURLs] = .object(
                stored.merging(values[Key.providerBaseURLs]?.objectValue ?? [:]) { $1 }
            )
        }
        return merged
    }

    /// `settings` without the accounts that have no tokens, for when the store
    /// that had them is lost: nothing could sign them in again.
    static func droppingAccountsWithoutTokens(_ settings: Object) -> Object {
        guard let accounts = settings[Key.accounts]?.objectValue else { return settings }
        var settings = settings
        settings[Key.accounts] = .object(accounts.mapValues { provider in
            replacingAdditionalAccounts(of: provider) { holdsTokens($0[Key.credentials]) ? $0 : nil }
        })
        return settings
    }

    // MARK: - Values

    private static func isSecret(_ value: JSONValue?) -> Bool {
        value?.stringValue?.nilIfBlank != nil
    }

    private static func holdsTokens(_ credentials: JSONValue?) -> Bool {
        guard let credentials = credentials?.objectValue else { return false }
        return isSecret(credentials["accessToken"]) || isSecret(credentials["refreshToken"])
    }

    /// What both kinds of credentials decode from, without giving any access.
    private static let emptyCredentials = JSONValue.object([
        "accessToken": .string(""),
        "refreshToken": .string(""),
        "accountID": .string(""),
        "expiresAt": .number(0)
    ])

    private static func normalized(_ providerID: String) -> String {
        AgentRemoteProvider.normalizedProviderID(providerID) ?? ""
    }

    /// A provider of an old file may have no id: its address then names it.
    private static func providerKey(_ provider: Object, openURL: String) -> String {
        provider[Key.id]?.stringValue.flatMap(AgentRemoteProvider.normalizedProviderID) ?? openURL
    }

    /// `url` without its password, or `nil` when it has none.
    private static func withoutPassword(_ url: String) -> String? {
        guard var components = URLComponents(string: url), components.password?.isEmpty == false else {
            return nil
        }
        components.password = nil
        return components.string
    }

    // MARK: - Accounts

    private static func additionalAccounts(of provider: JSONValue) -> [Object] {
        provider.objectValue?[Key.additionalAccounts]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    private static func replacingAdditionalAccounts(
        of provider: JSONValue,
        _ transform: (Object) -> Object?
    ) -> JSONValue {
        guard var object = provider.objectValue,
              let accounts = object[Key.additionalAccounts]?.arrayValue else {
            return provider
        }
        object[Key.additionalAccounts] = .array(accounts.compactMap { account in
            account.objectValue.map { transform($0).map(JSONValue.object) } ?? account
        })
        return .object(object)
    }

    /// `present` with the tokens `stored` has for its accounts, matched by id
    /// only, and, unless the file `isLinked`, with the accounts it lacks.
    private static func filling(_ present: JSONValue, with stored: JSONValue, isLinked: Bool) -> JSONValue {
        func id(_ account: Object) -> String? { account[Key.id]?.stringValue?.uppercased() }
        let storedAccounts = additionalAccounts(of: stored)
        let filled = replacingAdditionalAccounts(of: present) { account in
            guard !holdsTokens(account[Key.credentials]),
                  let id = id(account),
                  let match = storedAccounts.first(where: { $0[Key.id]?.stringValue?.uppercased() == id }),
                  holdsTokens(match[Key.credentials]) else {
                return account
            }
            var account = account
            account[Key.credentials] = match[Key.credentials]
            return account
        }
        guard !isLinked, var object = filled.objectValue else { return filled }
        let presentIDs = Set(additionalAccounts(of: present).compactMap(id))
        let missing = storedAccounts.filter { account in id(account).map { !presentIDs.contains($0) } ?? false }
        if !missing.isEmpty {
            object[Key.additionalAccounts] = .array(
                (object[Key.additionalAccounts]?.arrayValue ?? []) + missing.map(JSONValue.object)
            )
        }
        if object[Key.primaryName] == nil {
            object[Key.primaryName] = stored.objectValue?[Key.primaryName]
        }
        return .object(object)
    }
}
