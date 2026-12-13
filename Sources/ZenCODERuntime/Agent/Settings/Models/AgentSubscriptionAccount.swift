//
//  AgentSubscriptionAccount.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  Named sign-ins of the ChatGPT and Claude subscription providers.
//

import Foundation
import ToolCore

/// A named sign-in of a subscription provider (ChatGPT or Claude).
///
/// The models belong to the provider, not to the account: every account of a
/// provider serves the provider's configured models with its own credentials.
public struct AgentSubscriptionAccount<Credentials: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let credentials: Credentials

    public init(id: UUID, name: String, credentials: Credentials) {
        self.id = id
        self.name = name
        self.credentials = credentials
    }
}

/// The accounts of one subscription provider besides its primary tokens.
///
/// The primary account keeps its tokens in the provider's single settings
/// field (`chatGPTSubscriptionCredentials`, `anthropicSubscriptionCredentials`),
/// so existing configurations keep working unchanged; it is identified by
/// ``primaryAccountID``. This record only adds the primary account's name and
/// the further accounts, each with its own tokens, so no token is duplicated.
public struct AgentSubscriptionAccounts<Credentials: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    /// Stable identifier of the primary account of every subscription provider.
    public static var primaryAccountID: UUID { AgentSubscriptionAccountsManifest.primaryAccountID }

    public let primaryName: String?
    public let additional: [AgentSubscriptionAccount<Credentials>]

    public init(primaryName: String? = nil, additional: [AgentSubscriptionAccount<Credentials>] = []) {
        self.primaryName = primaryName?.nilIfBlank
        var seenIDs: Set<UUID> = [Self.primaryAccountID]
        self.additional = additional.filter { seenIDs.insert($0.id).inserted }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            primaryName: try container.decodeIfPresent(String.self, forKey: .primaryName),
            additional: try container.decodeIfPresent(
                [AgentSubscriptionAccount<Credentials>].self,
                forKey: .additional
            ) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(primaryName, forKey: .primaryName)
        if !additional.isEmpty {
            try container.encode(additional, forKey: .additional)
        }
    }

    var isEmpty: Bool {
        primaryName == nil && additional.isEmpty
    }

    /// Every account, the primary first when it has credentials.
    func accounts(primaryCredentials: Credentials?) -> [AgentSubscriptionAccount<Credentials>] {
        let primary = primaryCredentials.map {
            AgentSubscriptionAccount(
                id: Self.primaryAccountID,
                name: primaryName ?? AgentSubscriptionAccountsManifest.defaultPrimaryName,
                credentials: $0
            )
        }
        return (primary.map { [$0] } ?? []) + additional
    }

    /// The same accounts with `credentials` replacing those of the additional
    /// account `id`; unchanged when no additional account has that id (the
    /// primary account keeps its tokens in the provider's single field).
    public func replacingCredentials(_ credentials: Credentials, accountID id: UUID?) -> Self {
        Self(
            primaryName: primaryName,
            additional: additional.map {
                $0.id == id ? AgentSubscriptionAccount(id: $0.id, name: $0.name, credentials: credentials) : $0
            }
        )
    }

    private enum CodingKeys: String, CodingKey {
        case primaryName
        case additional
    }
}

/// Identity of a subscription account, without its credentials.
public struct AgentSubscriptionAccountIdentity: Equatable, Hashable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// The subscription accounts of `settings.json` (additive `subscriptionAccounts`
/// key, keyed by provider key; settings stay at version 15).
public struct AgentSubscriptionAccountsManifest: Codable, Equatable, Sendable {
    /// Identifier of the primary account, whose tokens live in the provider's
    /// single credentials field. Constant, so configurations written before
    /// accounts existed have a stable identity without being rewritten.
    public static let primaryAccountID = UUID(uuidString: "00000000-0000-0000-0001-000000000001")!
    /// Name of a primary account saved without one.
    public static let defaultPrimaryName = "Default"

    public let chatGPT: AgentSubscriptionAccounts<CodexAgentCredentials>?
    public let anthropic: AgentSubscriptionAccounts<AnthropicSubscriptionCredentials>?

    public init(
        chatGPT: AgentSubscriptionAccounts<CodexAgentCredentials>? = nil,
        anthropic: AgentSubscriptionAccounts<AnthropicSubscriptionCredentials>? = nil
    ) {
        self.chatGPT = chatGPT?.isEmpty == false ? chatGPT : nil
        self.anthropic = anthropic?.isEmpty == false ? anthropic : nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            chatGPT: try container.decodeIfPresent(AgentSubscriptionAccounts.self, forKey: .chatGPT),
            anthropic: try container.decodeIfPresent(AgentSubscriptionAccounts.self, forKey: .anthropic)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(chatGPT, forKey: .chatGPT)
        try container.encodeIfPresent(anthropic, forKey: .anthropic)
    }

    var isEmpty: Bool {
        chatGPT == nil && anthropic == nil
    }

    private enum CodingKeys: String, CodingKey {
        case chatGPT = "chatgpt"
        case anthropic = "claude"
    }
}

extension AgentSettingsManifest {
    /// Every ChatGPT subscription account, the primary first.
    public var chatGPTSubscriptionAccounts: [AgentSubscriptionAccount<CodexAgentCredentials>] {
        (subscriptionAccounts?.chatGPT ?? AgentSubscriptionAccounts())
            .accounts(primaryCredentials: chatGPTSubscriptionCredentials)
    }

    /// Every Claude subscription account, the primary first.
    public var anthropicSubscriptionAccounts: [AgentSubscriptionAccount<AnthropicSubscriptionCredentials>] {
        (subscriptionAccounts?.anthropic ?? AgentSubscriptionAccounts())
            .accounts(primaryCredentials: anthropicSubscriptionCredentials)
    }

    /// Identities of the accounts of the subscription provider `providerID`
    /// (`chatgpt` or `claude`), the primary first; empty for other providers.
    public func subscriptionAccountIdentities(providerID: String) -> [AgentSubscriptionAccountIdentity] {
        switch AgentRemoteProvider.normalizedProviderID(providerID) {
        case AgentRemoteProvider.chatGPTSubscriptionProviderID:
            return chatGPTSubscriptionAccounts.map { AgentSubscriptionAccountIdentity(id: $0.id, name: $0.name) }
        case AgentRemoteProvider.anthropicSubscriptionProviderID:
            return anthropicSubscriptionAccounts.map { AgentSubscriptionAccountIdentity(id: $0.id, name: $0.name) }
        default:
            return []
        }
    }
}
