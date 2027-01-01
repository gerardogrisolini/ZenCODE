//
//  AgentSettingsManifest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

public struct AgentSettingsManifest: Codable, Equatable, Sendable, SensitiveVersionedManifest {
    private enum CodingKeys: String, CodingKey {
        case version
        case providers
        case models
        case selected
        case telegram
        case voice
        case remoteAPIKeysByProviderID
        case localExecAllowedCommands
        case chatGPTSubscriptionCredentials
        case anthropicSubscriptionCredentials
        case subscriptionAccounts
        case responseLanguage
        case memoryEmbedding
        case usageStatisticsEnabled
        case diagnosticLogLevel
        case commandSandboxEnabled
    }

    /// v15: providers are identified by stable string keys (`openrouter`,
    /// `chatgpt`, ...) instead of UUIDs; remote API model ids are
    /// `<providerKey>:<modelID>` and API keys are keyed by provider key.
    /// ``AgentProviderKeyMigration`` rewrites older files at startup.
    public static let currentVersion = 15
    public static let minimumSupportedVersion = 4

    public package(set) var version: Int
    public package(set) var providers: [AgentSettingsProviderManifest]
    public package(set) var models: [AgentSettingsModelManifest]
    public package(set) var selectedModelID: String?
    public package(set) var selectedThinkingSelection: AgentThinkingSelection?
    public package(set) var telegram: AgentTelegramSettingsManifest?
    public package(set) var voice: AgentVoiceSettingsManifest?
    /// API keys by stable provider key (the JSON field name is unchanged).
    public package(set) var remoteAPIKeysByProviderID: [String: String]
    public package(set) var localExecAllowedCommands: [String]
    public package(set) var chatGPTSubscriptionCredentials: CodexAgentCredentials?
    public package(set) var anthropicSubscriptionCredentials: AnthropicSubscriptionCredentials?
    /// Names of the primary subscription accounts and the further accounts of
    /// the subscription providers (additive key; `nil` when there are none).
    /// The primary tokens stay in the two fields above.
    public package(set) var subscriptionAccounts: AgentSubscriptionAccountsManifest?
    /// ISO language code (e.g. "it", "en") for the model's natural-language
    /// responses. When nil, the operating system language is used at runtime.
    public package(set) var responseLanguage: String?
    /// Optional configuration for semantic memory embeddings. Legacy v11
    /// endpoint-only values decode unchanged (`model`/`providerID` nil). When
    /// the whole field is absent, the runtime may inherit the legacy endpoint
    /// environment variable; an explicit disabled value forces pure BM25
    /// retrieval.
    public package(set) var memoryEmbedding: AgentMemoryEmbeddingSettingsManifest?
    /// Opt-in usage statistics collection. Additive key, written only while `true`;
    /// a missing or mistyped value decodes as `false`.
    public package(set) var usageStatisticsEnabled: Bool
    /// Minimum level of the opt-in diagnostic log (`nil` is off). Additive key,
    /// written as the lowercase level name; an unknown value decodes as `nil`.
    public package(set) var diagnosticLogLevel: ZenLogLevel?
    /// Whether the commands of `local.exec` that nobody approved run in a sandbox;
    /// without it the user is asked for each of them. Additive key, written only
    /// while `false`; a missing or mistyped value decodes as `true`. It is read
    /// when a command starts.
    public package(set) var commandSandboxEnabled: Bool

    public init(
        version: Int = Self.currentVersion,
        providers: [AgentSettingsProviderManifest] = [],
        models: [AgentSettingsModelManifest],
        selectedModelID: String? = nil,
        selectedThinkingSelection: AgentThinkingSelection? = nil,
        telegram: AgentTelegramSettingsManifest? = nil,
        voice: AgentVoiceSettingsManifest? = nil,
        remoteAPIKeysByProviderID: [String: String] = [:],
        localExecAllowedCommands: [String] = [],
        chatGPTSubscriptionCredentials: CodexAgentCredentials? = nil,
        anthropicSubscriptionCredentials: AnthropicSubscriptionCredentials? = nil,
        subscriptionAccounts: AgentSubscriptionAccountsManifest? = nil,
        responseLanguage: String? = nil,
        memoryEmbedding: AgentMemoryEmbeddingSettingsManifest? = nil,
        usageStatisticsEnabled: Bool = false,
        diagnosticLogLevel: ZenLogLevel? = nil,
        commandSandboxEnabled: Bool = true
    ) {
        let normalizedProviders = Self.normalizedProviders(
            providers,
            models: models
        )
        let providersByID = Dictionary(
            normalizedProviders.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let normalizedModels = Self.normalizedModels(models, providersByID: providersByID)

        self.version = version
        self.providers = normalizedProviders
        self.models = normalizedModels
        self.selectedModelID = Self.normalizedSelectedModelID(
            selectedModelID,
            models: normalizedModels
        )
        self.selectedThinkingSelection = Self.normalizedSelectedThinkingSelection(
            selectedThinkingSelection,
            selectedModelID: self.selectedModelID,
            models: normalizedModels
        )
        self.telegram = telegram?.isConfigured == true ? telegram : nil
        // Kept while Telegram voice-message transcription is on.
        self.voice = voice?.isEmpty == false ? voice : nil
        self.remoteAPIKeysByProviderID = Self.normalizedRemoteAPIKeys(
            remoteAPIKeysByProviderID,
            models: normalizedModels
        )
        self.localExecAllowedCommands = Self.normalizedLocalExecAllowedCommands(
            localExecAllowedCommands
        )
        self.chatGPTSubscriptionCredentials = chatGPTSubscriptionCredentials
        self.anthropicSubscriptionCredentials = anthropicSubscriptionCredentials
        self.subscriptionAccounts = subscriptionAccounts?.isEmpty == false ? subscriptionAccounts : nil
        self.responseLanguage = responseLanguage?.nilIfBlank
        // Tri-state: absent (nil) preserves legacy env fallback; an explicit
        // disabled marker (nil endpoint) or a valid endpoint is kept; a non-nil
        // endpoint that fails validation is dropped.
        if let memoryEmbedding {
            self.memoryEmbedding = (memoryEmbedding.isExplicitlyDisabled || memoryEmbedding.isConfigured)
                ? memoryEmbedding : nil
        } else {
            self.memoryEmbedding = nil
        }
        self.usageStatisticsEnabled = usageStatisticsEnabled
        self.diagnosticLogLevel = diagnosticLogLevel
        self.commandSandboxEnabled = commandSandboxEnabled
    }

    /// A copy with `changes` applied and every other setting kept, normalized as
    /// a new manifest is.
    package func updating(_ changes: (inout AgentSettingsManifest) -> Void) -> AgentSettingsManifest {
        var copy = self
        changes(&copy)
        return AgentSettingsManifest(
            version: copy.version,
            providers: copy.providers,
            models: copy.models,
            selectedModelID: copy.selectedModelID,
            selectedThinkingSelection: copy.selectedThinkingSelection,
            telegram: copy.telegram,
            voice: copy.voice,
            remoteAPIKeysByProviderID: copy.remoteAPIKeysByProviderID,
            localExecAllowedCommands: copy.localExecAllowedCommands,
            chatGPTSubscriptionCredentials: copy.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: copy.anthropicSubscriptionCredentials,
            subscriptionAccounts: copy.subscriptionAccounts,
            responseLanguage: copy.responseLanguage,
            memoryEmbedding: copy.memoryEmbedding,
            usageStatisticsEnabled: copy.usageStatisticsEnabled,
            diagnosticLogLevel: copy.diagnosticLogLevel,
            commandSandboxEnabled: copy.commandSandboxEnabled
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        let selected = try container.decodeIfPresent(
            AgentSettingsSelectionManifest.self,
            forKey: .selected
        )
        let models = try container.decode([AgentSettingsModelManifest].self, forKey: .models)
        self.init(
            version: version,
            providers: try container.decodeIfPresent(
                [AgentSettingsProviderManifest].self,
                forKey: .providers
            ) ?? [],
            models: models,
            selectedModelID: selected?.modelID,
            selectedThinkingSelection: selected?.thinking,
            telegram: try container.decodeIfPresent(
                AgentTelegramSettingsManifest.self,
                forKey: .telegram
            ),
            voice: try container.decodeIfPresent(
                AgentVoiceSettingsManifest.self,
                forKey: .voice
            ),
            remoteAPIKeysByProviderID: try container.decodeIfPresent(
                [String: String].self,
                forKey: .remoteAPIKeysByProviderID
            ) ?? [:],
            localExecAllowedCommands: try container.decodeIfPresent(
                [String].self,
                forKey: .localExecAllowedCommands
            ) ?? [],
            chatGPTSubscriptionCredentials: try container.decodeIfPresent(
                CodexAgentCredentials.self,
                forKey: .chatGPTSubscriptionCredentials
            ),
            anthropicSubscriptionCredentials: try container.decodeIfPresent(
                AnthropicSubscriptionCredentials.self,
                forKey: .anthropicSubscriptionCredentials
            ),
            subscriptionAccounts: try container.decodeIfPresent(
                AgentSubscriptionAccountsManifest.self,
                forKey: .subscriptionAccounts
            ),
            responseLanguage: try container.decodeIfPresent(
                String.self,
                forKey: .responseLanguage
            ),
            memoryEmbedding: try container.decodeIfPresent(
                AgentMemoryEmbeddingSettingsManifest.self,
                forKey: .memoryEmbedding
            ),
            // These keys are optional and additive: a wrong type or unknown value is
            // absent, never an error that would make settings.json unreadable.
            usageStatisticsEnabled: (try? container.decodeIfPresent(Bool.self, forKey: .usageStatisticsEnabled)) ?? false,
            diagnosticLogLevel: (try? container.decodeIfPresent(String.self, forKey: .diagnosticLogLevel)).flatMap(ZenLogLevel.parse),
            commandSandboxEnabled: (try? container.decodeIfPresent(Bool.self, forKey: .commandSandboxEnabled)) ?? true
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        if !providers.isEmpty {
            try container.encode(providers, forKey: .providers)
        }
        try container.encode(models, forKey: .models)
        let selection = AgentSettingsSelectionManifest(
            modelID: selectedModelID,
            thinking: selectedThinkingSelection
        )
        if !selection.isEmpty {
            try container.encode(selection, forKey: .selected)
        }
        if let telegram, telegram.isConfigured {
            try container.encode(telegram, forKey: .telegram)
        }
        if let voice, !voice.isEmpty {
            try container.encode(voice, forKey: .voice)
        }
        if !remoteAPIKeysByProviderID.isEmpty {
            try container.encode(remoteAPIKeysByProviderID, forKey: .remoteAPIKeysByProviderID)
        }
        if let chatGPTSubscriptionCredentials {
            try container.encode(chatGPTSubscriptionCredentials, forKey: .chatGPTSubscriptionCredentials)
        }
        if let anthropicSubscriptionCredentials {
            try container.encode(anthropicSubscriptionCredentials, forKey: .anthropicSubscriptionCredentials)
        }
        try container.encodeIfPresent(subscriptionAccounts, forKey: .subscriptionAccounts)
        if let responseLanguage {
            try container.encode(responseLanguage, forKey: .responseLanguage)
        }
        if let memoryEmbedding {
            try container.encode(memoryEmbedding, forKey: .memoryEmbedding)
        }
        if usageStatisticsEnabled {
            try container.encode(true, forKey: .usageStatisticsEnabled)
        }
        try container.encodeIfPresent(diagnosticLogLevel?.settingsName, forKey: .diagnosticLogLevel)
        if !commandSandboxEnabled {
            try container.encode(false, forKey: .commandSandboxEnabled)
        }
    }

    /// The API key stored for `providerID` (a stable provider key), or `nil`.
    public func apiKey(providerID: String) -> String? {
        guard let key = AgentRemoteProvider.normalizedProviderID(providerID) else {
            return nil
        }
        return remoteAPIKeysByProviderID[key]?.nilIfBlank
    }

    private static func normalizedLocalExecAllowedCommands(_ commands: [String]) -> [String] {
        var seen = Set<String>()
        return commands.compactMap { command in
            let normalized = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else {
                return nil
            }
            let key = normalized.lowercased()
            guard seen.insert(key).inserted else {
                return nil
            }
            return normalized
        }
    }

    private static func normalizedModels(
        _ models: [AgentSettingsModelManifest],
        providersByID: [String: AgentSettingsProviderManifest]
    ) -> [AgentSettingsModelManifest] {
        var seen = Set<String>()
        return models.compactMap { model in
            guard let normalizedModel = model.normalized(providersByID: providersByID),
                  seen.insert(normalizedModel.id.lowercased()).inserted else {
                return nil
            }
            return normalizedModel
        }
    }

    private static func normalizedProviders(
        _ providers: [AgentSettingsProviderManifest],
        models: [AgentSettingsModelManifest]
    ) -> [AgentSettingsProviderManifest] {
        var providersByID: [String: AgentSettingsProviderManifest] = [:]
        for model in models {
            if let provider = model.provider {
                providersByID[provider.id] = AgentSettingsProviderManifest(provider: provider)
            }
        }
        for provider in providers {
            providersByID[provider.id] = provider
        }
        return providersByID.values.sorted {
            let comparison = $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle)
            if comparison == .orderedSame {
                return $0.id < $1.id
            }
            return comparison == .orderedAscending
        }
    }

    private static func normalizedSelectedModelID(
        _ selectedModelID: String?,
        models: [AgentSettingsModelManifest]
    ) -> String? {
        guard let selectedModelID = selectedModelID?.nilIfBlank else {
            return nil
        }
        return models.first { $0.matches(selectedModelID) }?.id
    }

    private static func normalizedSelectedThinkingSelection(
        _ selectedThinkingSelection: AgentThinkingSelection?,
        selectedModelID: String?,
        models: [AgentSettingsModelManifest]
    ) -> AgentThinkingSelection? {
        guard let selectedModelID,
              let model = models.first(where: { $0.matches(selectedModelID) }) else {
            return nil
        }
        return model.thinkingSelection(for: selectedThinkingSelection)
    }

    private static func normalizedRemoteAPIKeys(
        _ values: [String: String],
        models: [AgentSettingsModelManifest]
    ) -> [String: String] {
        var normalized: [String: String] = [:]
        for model in models {
            guard let providerID = model.provider?.id ?? model.providerID,
                  let apiKey = model.apiKey?.nilIfBlank else {
                continue
            }
            normalized[providerID] = apiKey
        }
        for (providerID, apiKey) in values {
            guard let providerKey = AgentRemoteProvider.normalizedProviderID(providerID),
                  let normalizedAPIKey = apiKey.nilIfBlank else {
                continue
            }
            normalized[providerKey] = normalizedAPIKey
        }
        return normalized
    }
}

extension ZenLogLevel {
    /// The lowercase name `settings.json` stores; `ZenLogLevel.parse` reads it back.
    package var settingsName: String { label.lowercased() }
}
