//
//  AgentDelegationCatalog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

/// One authoritative snapshot of the model catalog used by a delegation batch.
///
/// `available` is authoritative even when its manifest contains no models.
/// `unavailable` is fail-closed: bindings cannot be advertised or routed when
/// settings are missing or invalid.
public enum AgentDelegationCatalogSnapshot: Sendable {
    case available(AgentSettingsManifest)
    /// Explicit dependency-injection form for catalog-only resolution. It is
    /// used by setup reconciliation and deterministic tests, where credentials
    /// are intentionally outside the question being answered.
    case catalogOnly(AgentSettingsManifest)
    case unavailable(String)

    public static func available(
        models: [AgentSettingsModelManifest]
    ) -> AgentDelegationCatalogSnapshot {
        .catalogOnly(AgentSettingsManifest(models: models))
    }

    public var models: [AgentSettingsModelManifest] {
        switch self {
        case let .available(manifest), let .catalogOnly(manifest):
            return manifest.models
        case .unavailable:
            return []
        }
    }

    public var unavailableReason: String? {
        if case let .unavailable(reason) = self {
            return reason
        }
        return nil
    }

    /// Builds the provider selection from this exact snapshot. No later global
    /// model lookup is needed, which keeps the provider identity stable between
    /// validation, task claim and backend creation.
    public func modelSelection(
        for binding: ResolvedAgentModelBinding
    ) -> AgentModelSelection? {
        guard let manifest,
              routingIssue(for: binding) == nil,
              let provider = binding.model.provider,
              let rawModelID = binding.model.modelID.nilIfBlank else {
            return nil
        }
        let model = binding.model

        let resolvedProvider = provider.withModelID(rawModelID)
        let apiKey = provider.authPolicy.effectiveAPIKey(
            manifest.apiKey(providerID: provider.id)
        )
        let configuredContextWindowLimit = model.configuredContextWindowLimit

        return AgentModelSelection(
            providerKind: model.kind,
            modelID: rawModelID,
            remoteProvider: resolvedProvider,
            apiKey: apiKey,
            configuredContextWindowLimit: configuredContextWindowLimit,
            generationParameterOverrides: model.generationParameterOverrides,
            thinkingOptions: model.thinkingOptions,
            thinkingSelection: model.thinkingSelection(for: binding.thinkingSelection),
            ds4Runtime: model.ds4Runtime
        )
    }

    fileprivate var manifest: AgentSettingsManifest? {
        switch self {
        case let .available(manifest), let .catalogOnly(manifest):
            return manifest
        case .unavailable:
            return nil
        }
    }

    /// The model a session of `profile` opens with, chosen as `zen` chooses it
    /// at launch, through the same
    /// ``AgentSettingsStore/resolvedEffectiveModelID(explicitModelID:agentModelID:manifest:)``:
    /// the profile's default binding (``AgentProfile/defaultModelBinding``)
    /// when this snapshot can route it, otherwise the last used model (the
    /// selected model of the settings, with its thinking level), otherwise the
    /// only configured model. `isProfileDefault` tells the first case from the
    /// others; `nil` when none resolves. Routing the result is still the
    /// caller's job (``modelSelection(for:)``).
    func launchModelBinding(
        for profile: AgentProfile
    ) -> (binding: ResolvedAgentModelBinding, isProfileDefault: Bool)? {
        guard let manifest else {
            return nil
        }
        let defaultBinding = profile.defaultModelBinding.flatMap { binding in
            AgentDelegationCatalog.resolvedBindings(for: profile, snapshot: self).bindings.first {
                AgentDelegationCatalog.lookupKey($0.bindingID)
                    == AgentDelegationCatalog.lookupKey(binding.id)
            }
        }
        guard let modelID = AgentSettingsStore.resolvedEffectiveModelID(
            explicitModelID: nil,
            agentModelID: defaultBinding?.canonicalModelID,
            manifest: manifest
        ) else {
            return nil
        }
        if let defaultBinding,
           AgentDelegationCatalog.lookupKey(modelID)
            == AgentDelegationCatalog.lookupKey(defaultBinding.canonicalModelID) {
            return (defaultBinding, true)
        }
        guard let model = manifest.models.first(where: { $0.matches(modelID) }) else {
            return nil
        }
        let lastUsedBinding = AgentModelBinding(
            modelID: model.id,
            thinkingSelection: manifest.selectedThinkingSelection
        )
        return (ResolvedAgentModelBinding(binding: lastUsedBinding, model: model), false)
    }

    fileprivate func routingIssue(
        for binding: ResolvedAgentModelBinding
    ) -> String? {
        guard let manifest,
              let provider = binding.model.provider else {
            return "the resolved provider configuration is incomplete"
        }
        guard case .available = self else {
            return nil
        }

        let apiKey = provider.authPolicy.effectiveAPIKey(
            manifest.apiKey(providerID: provider.id)
        )
        if provider.requiresAPIKey, apiKey == nil {
            return "the configured provider has no API key"
        }
        if provider.isChatGPTSubscriptionProvider,
           !Self.hasUsableChatGPTCredentials(
               manifest.chatGPTSubscriptionAccounts.map(\.credentials)
           ) {
            return "the ChatGPT subscription is not authenticated"
        }
        if provider.isAnthropicSubscriptionProvider,
           !Self.hasUsableAnthropicCredentials(
               manifest.anthropicSubscriptionAccounts.map(\.credentials)
           ) {
            return "the Anthropic subscription is not authenticated"
        }
        return nil
    }

    /// Whether the environment or any configured account supplies usable
    /// credentials. The project's active account is always a configured one;
    /// unusable tokens of that account surface at the request.
    static func hasUsableChatGPTCredentials(
        _ accounts: [CodexAgentCredentials],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if let accessToken = environment["CHATGPT_ACCESS_TOKEN"]?.nilIfBlank {
            return environment["CHATGPT_ACCOUNT_ID"]?.nilIfBlank != nil
                || (try? ChatGPTSubscriptionAuthService.chatGPTAccountID(from: accessToken)) != nil
        }
        return accounts.contains { credentials in
            credentials.accessToken.nilIfBlank != nil
                && credentials.refreshToken.nilIfBlank != nil
                && credentials.accountID.nilIfBlank != nil
        }
    }

    static func hasUsableAnthropicCredentials(
        _ accounts: [AnthropicSubscriptionCredentials],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["ANTHROPIC_OAUTH_TOKEN"]?.nilIfBlank != nil
            || environment["ANTHROPIC_ACCESS_TOKEN"]?.nilIfBlank != nil {
            return true
        }
        return accounts.contains { credentials in
            credentials.accessToken.nilIfBlank != nil
                && credentials.refreshToken.nilIfBlank != nil
        }
    }
}

/// The single provider-safe view shared by prompt, parser/runtime and setup.
public enum AgentDelegationCatalog {
    private static let identifierLocale = Locale(identifier: "en_US_POSIX")

    public static func liveSnapshot(
        fileManager: FileManager = .default
    ) -> AgentDelegationCatalogSnapshot {
        let url = AgentSettingsManifestStore.settingsURL(fileManager: fileManager)
        guard fileManager.fileExists(atPath: url.path) else {
            return .unavailable("settings.json is not configured")
        }
        do {
            return .available(try AgentSettingsManifestStore.loadRequired(from: url))
        } catch {
            return .unavailable("settings.json could not be loaded: \(error.localizedDescription)")
        }
    }

    public static func liveConfiguration(
        fileManager: FileManager = .default
    ) -> AgentDelegationLiveConfiguration {
        do {
            return try SensitiveManifestCoordination.withExclusiveLock(
                fileManager: fileManager
            ) {
                let profiles = try AgentProfileStore.loadRequired(
                    fileManager: fileManager
                )
                return AgentDelegationLiveConfiguration(
                    profiles: profiles,
                    catalog: liveSnapshotUnlocked(fileManager: fileManager)
                )
            }
        } catch {
            return AgentDelegationLiveConfiguration(
                profiles: [],
                catalog: .unavailable(
                    "delegation manifests could not be loaded: \(error.localizedDescription)"
                )
            )
        }
    }

    static func liveSnapshotUnlocked(
        fileManager: FileManager
    ) -> AgentDelegationCatalogSnapshot {
        let url = AgentSettingsManifestStore.settingsURL(fileManager: fileManager)
        guard fileManager.fileExists(atPath: url.path) else {
            return .unavailable("settings.json is not configured")
        }
        do {
            return .available(
                try AgentSettingsManifestStore.loadRequiredUnlocked(from: url)
            )
        } catch {
            return .unavailable(
                "settings.json could not be loaded: \(error.localizedDescription)"
            )
        }
    }

    public static func roster(
        agents: [AgentProfile],
        snapshot: AgentDelegationCatalogSnapshot
    ) -> [ResolvedAgentProfileBindings] {
        AgentProfileStore.unambiguousAgents(in: agents).map {
            resolvedBindings(for: $0, snapshot: snapshot)
        }
    }

    public static func resolvedBindings(
        for profile: AgentProfile,
        snapshot: AgentDelegationCatalogSnapshot
    ) -> ResolvedAgentProfileBindings {
        guard let manifest = snapshot.manifest else {
            let reason = snapshot.unavailableReason ?? "unknown catalog error"
            return ResolvedAgentProfileBindings(
                profile: profile,
                bindings: [],
                staleBindings: profile.modelBindings.map {
                    UnresolvedAgentModelBinding(
                        binding: $0,
                        reason: .catalogUnavailable(reason)
                    )
                },
                isCatalogAvailable: false
            )
        }

        var resolved: [ResolvedAgentModelBinding] = []
        var stale: [UnresolvedAgentModelBinding] = []
        for binding in profile.modelBindings {
            switch catalogModel(for: binding, in: manifest.models) {
            case let .success(model):
                let resolvedBinding = ResolvedAgentModelBinding(binding: binding, model: model)
                if let issue = snapshot.routingIssue(for: resolvedBinding) {
                    stale.append(
                        UnresolvedAgentModelBinding(
                            binding: binding,
                            reason: .providerAuthenticationUnavailable(issue)
                        )
                    )
                } else {
                    resolved.append(resolvedBinding)
                }
            case let .failure(reason):
                stale.append(UnresolvedAgentModelBinding(binding: binding, reason: reason))
            }
        }

        let duplicateGroups = Dictionary(
            grouping: resolved,
            by: { lookupKey($0.canonicalModelID) }
        ).values.filter { $0.count > 1 }
        let duplicateBindingKeys = Set(
            duplicateGroups.flatMap { $0.map { lookupKey($0.bindingID) } }
        )
        for group in duplicateGroups {
            let canonicalModelID = group[0].canonicalModelID
            let bindingIDs = group.map(\.bindingID).sorted()
            stale.append(contentsOf: group.map {
                UnresolvedAgentModelBinding(
                    binding: $0.binding,
                    reason: .duplicateCanonicalModel(
                        canonicalModelID,
                        bindingIDs: bindingIDs
                    )
                )
            })
        }
        resolved.removeAll { duplicateBindingKeys.contains(lookupKey($0.bindingID)) }

        return ResolvedAgentProfileBindings(
            profile: profile,
            bindings: sorted(resolved),
            staleBindings: stale.sorted {
                lookupKey($0.binding.id) < lookupKey($1.binding.id)
            },
            isCatalogAvailable: true
        )
    }

    /// Resolves all identifier namespaces as a set. No namespace is allowed to
    /// choose the first catalog entry when another entry carries the same key.
    public static func catalogModel(
        for binding: AgentModelBinding,
        in models: [AgentSettingsModelManifest]
    ) -> Result<AgentSettingsModelManifest, UnresolvedAgentModelBinding.Reason> {
        let key = lookupKey(binding.modelID)
        guard !key.isEmpty else {
            return .failure(.modelNotConfigured)
        }

        var candidatesByID: [String: AgentSettingsModelManifest] = [:]
        for model in models {
            let referenceKeys = [model.id, model.llmID ?? "", model.modelID]
                .map(lookupKey)
            if referenceKeys.contains(key) {
                candidatesByID[lookupKey(model.id)] = model
            }
        }
        var candidates = Array(candidatesByID.values)
        guard !candidates.isEmpty else {
            return .failure(.modelNotConfigured)
        }
        if candidates.count == 1, let model = candidates.first {
            return .success(model)
        }

        if let providerHint = binding.modelProvider?.nilIfBlank {
            let hintKey = lookupKey(providerHint)
            candidates = candidates.filter { model in
                lookupKey(AgentModelCatalogPresentation.providerGroupTitle(for: model)) == hintKey
                    || lookupKey(model.provider?.displayTitle ?? "") == hintKey
                    || lookupKey(model.provider?.id ?? "") == hintKey
                    || lookupKey(model.providerID ?? "") == hintKey
            }
            if candidates.count == 1, let model = candidates.first {
                return .success(model)
            }
        }

        return .failure(.ambiguousModelReference(candidates.map(\.id).sorted()))
    }

    static func lookupKey(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: identifierLocale
            )
            .lowercased(with: identifierLocale)
    }

    private static func sorted(
        _ bindings: [ResolvedAgentModelBinding]
    ) -> [ResolvedAgentModelBinding] {
        bindings.sorted { lhs, rhs in
            let lhsCapability = lhs.capability ?? Int.max
            let rhsCapability = rhs.capability ?? Int.max
            if lhsCapability != rhsCapability {
                return lhsCapability < rhsCapability
            }
            let lhsModel = lookupKey(lhs.canonicalModelID)
            let rhsModel = lookupKey(rhs.canonicalModelID)
            if lhsModel != rhsModel {
                return lhsModel < rhsModel
            }
            return lookupKey(lhs.bindingID) < lookupKey(rhs.bindingID)
        }
    }
}
