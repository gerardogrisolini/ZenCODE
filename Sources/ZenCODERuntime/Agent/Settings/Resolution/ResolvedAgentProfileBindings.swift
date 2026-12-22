//
//  ResolvedAgentProfileBindings.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

/// A profile model binding intersected with one configured model.
public struct ResolvedAgentModelBinding: Sendable, Hashable {
    public let binding: AgentModelBinding
    public let model: AgentSettingsModelManifest

    public init(
        binding: AgentModelBinding,
        model: AgentSettingsModelManifest
    ) {
        self.binding = binding
        self.model = model
    }

    public var bindingID: String {
        binding.id
    }

    /// The only reference advertised to the model. A dedicated namespace keeps
    /// a binding id from colliding with another binding's model id.
    public var selectionReference: String {
        "binding:\(bindingID)"
    }

    /// Canonical provider-qualified identity retained until backend creation.
    public var canonicalModelID: String {
        model.id
    }

    /// Raw provider model name, used only after the provider is already fixed by
    /// the resolved snapshot.
    public var providerModelID: String {
        model.modelID
    }

    public var providerTitle: String? {
        AgentModelCatalogPresentation.providerGroupTitle(for: model).nilIfBlank
            ?? binding.modelProvider?.nilIfBlank
    }

    public var modelTitle: String {
        AgentModelCatalogPresentation.modelTitle(for: model)
    }

    public var capability: Int? {
        binding.capability
    }

    public var thinkingSelection: AgentThinkingSelection? {
        model.thinkingSelection(for: binding.thinkingSelection)
    }

    public var routingBinding: AgentModelBinding {
        AgentModelBinding(
            id: binding.id,
            modelID: canonicalModelID,
            modelProvider: providerTitle ?? binding.modelProvider,
            thinkingSelection: thinkingSelection,
            capability: binding.capability
        )
    }
}

/// A profile binding that cannot be routed against the authoritative snapshot.
public struct UnresolvedAgentModelBinding: Sendable, Hashable {
    public enum Reason: Error, Sendable, Hashable {
        case catalogUnavailable(String)
        case modelNotConfigured
        case ambiguousModelReference([String])
        case duplicateCanonicalModel(String, bindingIDs: [String])
        case providerAuthenticationUnavailable(String)
    }

    public let binding: AgentModelBinding
    public let reason: Reason

    public init(binding: AgentModelBinding, reason: Reason) {
        self.binding = binding
        self.reason = reason
    }

    public var diagnostic: String {
        switch reason {
        case let .catalogUnavailable(reason):
            return "the configured model catalog is unavailable: \(reason)"
        case .modelNotConfigured:
            let provider = binding.modelProvider?.nilIfBlank.map { " (provider \($0))" } ?? ""
            return "model '\(binding.modelID)'\(provider) is no longer configured in the model catalog"
        case let .ambiguousModelReference(candidates):
            return "model reference '\(binding.modelID)' matches several configured models "
                + "(\(candidates.joined(separator: ", "))) and does not identify one provider"
        case let .duplicateCanonicalModel(modelID, bindingIDs):
            return "several bindings (\(bindingIDs.joined(separator: ", "))) resolve to canonical "
                + "model '\(modelID)'"
        case let .providerAuthenticationUnavailable(reason):
            return reason
        }
    }
}

public enum AgentDelegationBindingSelection: Sendable {
    case unconstrained
    case selected(ResolvedAgentModelBinding)
    case unavailable(UnresolvedAgentModelBinding)
    case notAuthorized
    case ambiguous([String])
}

/// A profile with all uniquely resolved bindings and the subset eligible for
/// model-driven delegation.
public struct ResolvedAgentProfileBindings: Sendable {
    public let profile: AgentProfile
    public let bindings: [ResolvedAgentModelBinding]
    public let staleBindings: [UnresolvedAgentModelBinding]
    public let isCatalogAvailable: Bool

    public init(
        profile: AgentProfile,
        bindings: [ResolvedAgentModelBinding],
        staleBindings: [UnresolvedAgentModelBinding],
        isCatalogAvailable: Bool
    ) {
        self.profile = profile
        self.bindings = bindings
        self.staleBindings = staleBindings
        self.isCatalogAvailable = isCatalogAvailable
    }

    public var hasDeclaredBindings: Bool {
        !profile.modelBindings.isEmpty
    }

    /// Prompt and runtime consume this exact list. Bindings without a capability
    /// remain valid for direct profile use but are not eligible for delegation.
    public var delegatableBindings: [ResolvedAgentModelBinding] {
        bindings.filter { $0.capability != nil }
    }

    public func isDefault(_ binding: ResolvedAgentModelBinding) -> Bool {
        guard let defaultModelBindingID = profile.defaultModelBindingID else {
            return false
        }
        return AgentDelegationCatalog.lookupKey(binding.bindingID)
            == AgentDelegationCatalog.lookupKey(defaultModelBindingID)
    }

    /// Resolves the explicit model reference accepted by `agent.create`.
    ///
    /// The model-visible `binding:<id>` namespace is deterministic. Unprefixed
    /// references remain accepted for wire compatibility, but every namespace is
    /// considered together and collisions are rejected rather than selecting the
    /// first match.
    public func selection(for reference: String?) -> AgentDelegationBindingSelection {
        guard hasDeclaredBindings else {
            return .unconstrained
        }
        guard let reference = reference?.nilIfBlank else {
            return .notAuthorized
        }

        let bindingPrefix = "binding:"
        let normalizedReference = AgentDelegationCatalog.lookupKey(reference)
        if normalizedReference.hasPrefix(bindingPrefix) {
            let bindingKey = String(normalizedReference.dropFirst(bindingPrefix.count))
            let liveMatches = delegatableBindings.filter {
                AgentDelegationCatalog.lookupKey($0.bindingID) == bindingKey
            }
            let staleMatches = staleBindings.filter {
                AgentDelegationCatalog.lookupKey($0.binding.id) == bindingKey
            }
            return resolvedSelection(
                liveMatches: liveMatches,
                staleMatches: staleMatches
            )
        }

        let liveMatches = delegatableBindings.filter { binding in
            let keys = [
                binding.bindingID,
                binding.binding.modelID,
                binding.canonicalModelID,
                binding.providerModelID,
            ].map(AgentDelegationCatalog.lookupKey)
            return keys.contains(normalizedReference)
        }
        let staleMatches = staleBindings.filter { stale in
            [stale.binding.id, stale.binding.modelID]
                .map(AgentDelegationCatalog.lookupKey)
                .contains(normalizedReference)
        }
        return resolvedSelection(
            liveMatches: liveMatches,
            staleMatches: staleMatches
        )
    }

    private func resolvedSelection(
        liveMatches: [ResolvedAgentModelBinding],
        staleMatches: [UnresolvedAgentModelBinding]
    ) -> AgentDelegationBindingSelection {
        let uniqueLive = Dictionary(
            grouping: liveMatches,
            by: { AgentDelegationCatalog.lookupKey($0.bindingID) }
        ).values.compactMap(\.first)

        if uniqueLive.count == 1, staleMatches.isEmpty, let binding = uniqueLive.first {
            return .selected(binding)
        }
        if uniqueLive.isEmpty, staleMatches.count == 1, let stale = staleMatches.first {
            return .unavailable(stale)
        }
        let candidates = Set(
            uniqueLive.map(\.selectionReference)
                + staleMatches.map { "binding:\($0.binding.id)" }
        ).sorted()
        if candidates.count > 1 || (!uniqueLive.isEmpty && !staleMatches.isEmpty) {
            return .ambiguous(candidates)
        }
        return .notAuthorized
    }
}

public struct AgentDelegationLiveConfiguration: Sendable {
    public let profiles: [AgentProfile]
    public let catalog: AgentDelegationCatalogSnapshot

    public init(
        profiles: [AgentProfile],
        catalog: AgentDelegationCatalogSnapshot
    ) {
        self.profiles = profiles
        self.catalog = catalog
    }
}
