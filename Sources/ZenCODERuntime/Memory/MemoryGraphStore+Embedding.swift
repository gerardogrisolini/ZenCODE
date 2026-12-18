//
//  MemoryGraphStore+Embedding.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

// MARK: - Embeddings

package enum MemoryEmbedding {
    static let environmentEndpointKey = "ZENCODE_MEMORY_EMBEDDING_ENDPOINT"

    /// Task-local override for provider resolution. Tests must never reach a real
    /// embedding endpoint just because the shell exports
    /// `ZENCODE_MEMORY_EMBEDDING_ENDPOINT`; a `setenv` override would be
    /// process-global and racy, so the seam is a task-local (inherited by the
    /// `Task` `MemoryGraphStoreRegistry` uses to open the engine).
    ///
    /// The double optional has three states: `nil` (unbound) resolves from
    /// persisted settings then the legacy environment variable (production);
    /// `.some(nil)` forces "no provider"; `.some(provider)` forces that provider.
    @TaskLocal static var override: (any EmbeddingProvider)?? = nil

    /// Runs `operation` with a forced provider resolution (`nil` forces "no
    /// provider": no environment lookup, no network).
    static func withProvider<T: Sendable>(
        _ provider: (any EmbeddingProvider)?,
        operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        try await $override.withValue(Optional(provider)) {
            try await operation()
        }
    }

    /// Embeddings are opt-in: with no provider, recall uses pure BM25 and entries
    /// store no vector. An OpenAI-compatible provider can be enabled through the
    /// persisted endpoint or the legacy environment endpoint, and a local
    /// provider through the persisted `local` model, without changing the
    /// graph format: entries record an identity derived from the endpoint or
    /// the local model and the engine only compares vectors from a matching
    /// identity, so a provider change degrades to BM25 instead of returning
    /// wrong matches.
    ///
    /// A bound task-local override (``withProvider(_:operation:)``) takes
    /// precedence. Under a test harness the real process environment is never
    /// consulted; use the override or the `provider(manifest:environment:)` seam.
    package static func provider() -> (any EmbeddingProvider)? {
        provider(
            isRunningUnderTestHarness: AppStorageDirectory.isRunningUnderTestHarness,
            manifest: { AgentSettingsManifestStore.load() },
            environment: { ProcessInfo.processInfo.environment }
        )
    }

    /// The unbound-resolution policy behind ``provider()``, with its three
    /// process-level inputs injected so the test-harness guard can be exercised
    /// without a real harness, a real manifest or a mutated environment.
    ///
    /// Precedence is the one of ``provider()``: a bound task-local override
    /// wins over everything; otherwise a test harness resolves to `nil` without
    /// calling `manifest` or `environment` (no persisted-settings read, no
    /// environment lookup, no network); otherwise the manifest/environment
    /// resolution of ``provider(manifest:environment:)`` applies. The closures
    /// are evaluated at most once, and only on that last path.
    static func provider(
        isRunningUnderTestHarness: Bool,
        manifest: () -> AgentSettingsManifest?,
        environment: () -> [String: String]
    ) -> (any EmbeddingProvider)? {
        switch override {
        case .some(let forced):
            return forced
        case .none:
            guard !isRunningUnderTestHarness else {
                return nil
            }
            return providerFromSettings(manifest(), environment())
        }
    }

    /// Resolves an embedding provider without network I/O. This explicit seam
    /// keeps the precedence testable while `provider()` remains safe under a
    /// test harness.
    ///
    /// Resolution order: task-local override > manifest (endpoint, local or
    /// disabled) > legacy environment fallback (only when the manifest field
    /// is absent) > BM25. A local value resolves to a provider only when its
    /// model is in the catalog and both `llama-server` and the model file are
    /// installed in `localLayout` (a file-existence check); otherwise it is
    /// BM25, never the environment fallback. `localLayout` is evaluated only
    /// for a local value.
    package static func provider(
        manifest: AgentSettingsManifest?,
        environment: [String: String],
        localLayout: @autoclosure () -> LocalEmbeddingLayout = LocalEmbeddingLayout()
    ) -> (any EmbeddingProvider)? {
        switch override {
        case .some(let forced):
            return forced
        case .none:
            return providerFromSettings(manifest, environment, localLayout: localLayout)
        }
    }

    private static func providerFromSettings(
        _ manifest: AgentSettingsManifest?,
        _ environment: [String: String],
        localLayout: () -> LocalEmbeddingLayout = { LocalEmbeddingLayout() }
    ) -> (any EmbeddingProvider)? {
        // A present memoryEmbedding field takes precedence over the environment.
        if let settings = manifest?.memoryEmbedding {
            if settings.isExplicitlyDisabled {
                // Explicit BM25: no provider and no environment fallback.
                return nil
            }
            if settings.isLocal {
                // Local: no environment fallback either.
                return localProvider(modelID: settings.localModelID, layout: localLayout())
            }
            if let endpoint = settings.endpointURL {
                return OpenAICompatibleEmbeddingProvider(
                    endpoint: endpoint,
                    model: settings.model,
                    apiKey: providerAPIKey(
                        manifest: manifest,
                        providerID: settings.providerID,
                        endpoint: endpoint
                    )
                )
            }
            // endpoint present but invalid: degrade to absent and try the env.
        }
        // Field absent (or invalid endpoint): legacy environment fallback.
        return providerFromEnvironment(environment)
    }

    /// Derives the embedding Authorization key from the provider referenced by
    /// `providerID` (set only by the OpenRouter preset) without duplicating the
    /// secret in the embeddings manifest. The key is reused only when the
    /// reference resolves to a provider in the manifest, that provider is
    /// OpenRouter, and the embedding endpoint is itself an OpenRouter endpoint;
    /// any other combination yields no key, so an edited `settings.json` can never
    /// forward an OpenRouter key to an arbitrary host.
    private static func providerAPIKey(
        manifest: AgentSettingsManifest?,
        providerID: String?,
        endpoint: URL
    ) -> String? {
        guard let providerID,
              let manifest,
              let provider = manifest.providers.first(where: { $0.id == providerID }),
              AgentRemoteProvider.isOpenRouterBaseURL(provider.baseURL),
              AgentRemoteProvider.isOpenRouterBaseURL(endpoint.absoluteString) else {
            return nil
        }
        return provider.authPolicy.effectiveAPIKey(
            manifest.apiKey(providerID: providerID)
        )
    }

    /// The local provider for catalog model `modelID`, or `nil` (BM25) when the
    /// id is unknown or the server or the model is not installed in `layout`.
    static func localProvider(
        modelID: String?,
        layout: LocalEmbeddingLayout
    ) -> (any EmbeddingProvider)? {
        guard let model = LocalEmbeddingCatalog.model(id: modelID),
              layout.isInstalled(model: model) else {
            return nil
        }
        return LocalLlamaEmbeddingProvider(model: model, layout: layout)
    }

    // MARK: - Unavailable provider

    /// `true` when the persisted settings select an embedding provider that
    /// does not resolve right now: a `local` model whose id is not in the
    /// catalog, or whose `llama-server` or model file is not installed (the
    /// normal state after a backup import, which leaves `embeddings/` out).
    /// Memory then uses BM25, but the vectors in a graph may still be that
    /// model's, so maintenance that drops the vectors of other providers
    /// (Clean memory › Graph hygiene) must leave them alone.
    ///
    /// The precedence is the one of ``provider()``: a bound task-local
    /// override decides alone (`false`), and a test harness never reads the
    /// real settings (`false`).
    package static func configuredProviderIsUnavailable() -> Bool {
        guard case .none = override, !AppStorageDirectory.isRunningUnderTestHarness else {
            return false
        }
        return configuredProviderIsUnavailable(manifest: AgentSettingsManifestStore.load())
    }

    /// The settings-and-layout part of ``configuredProviderIsUnavailable()``,
    /// without the override and test-harness guards.
    static func configuredProviderIsUnavailable(
        manifest: AgentSettingsManifest?,
        localLayout: @autoclosure () -> LocalEmbeddingLayout = LocalEmbeddingLayout()
    ) -> Bool {
        guard let settings = manifest?.memoryEmbedding,
              !settings.isExplicitlyDisabled,
              settings.isLocal else {
            return false
        }
        guard let model = LocalEmbeddingCatalog.model(id: settings.localModelID) else {
            return true
        }
        return !localLayout().isInstalled(model: model)
    }

    private static func providerFromEnvironment(
        _ environment: [String: String]
    ) -> (any EmbeddingProvider)? {
        guard let rawEndpoint = environment[environmentEndpointKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawEndpoint.isEmpty,
              let endpoint = AgentMemoryEmbeddingSettingsManifest.url(for: rawEndpoint) else {
            return nil
        }
        return OpenAICompatibleEmbeddingProvider(endpoint: endpoint)
    }
}

// MARK: - Retrieval selection

/// Deterministic, offline score-threshold selector.
///
/// Replaces the engine's default `TopScoreMemorySelector(minimumScore: 0)`, which
/// returns every candidate: every retrieved entry would be boosted and never
/// decayed, and every recall would link all its results pairwise, saturating the
/// graph until cascade retrieval degenerates into noise. This selector keeps
/// only candidates at or above a fraction of the top score (relative, because
/// BM25/cascade scores have no absolute scale), restoring decay for weak
/// candidates. It makes no LLM or network call.
struct ScoreThresholdMemorySelector: MemorySelector {
    /// A candidate is selected when its score is at least this fraction of the
    /// strongest candidate's score (`0.5`: within a factor of two of the best).
    let relativeThreshold: Float

    init(relativeThreshold: Float = 0.5) {
        self.relativeThreshold = relativeThreshold
    }

    func select(
        context: String,
        candidates: [MemoryCandidate],
        limit: Int
    ) async throws -> [MemoryCandidate] {
        guard limit > 0 else { return [] }
        // Sort defensively: a selector must not rely on the caller's ordering.
        let ordered = candidates.sorted { lhs, rhs in
            if lhs.score == rhs.score { return lhs.memory.id < rhs.memory.id }
            return lhs.score > rhs.score
        }
        guard let topScore = ordered.first?.score, topScore > 0 else {
            // No positive top score: the relative threshold cannot
            // discriminate, so fall back to rank order, still honouring `limit`.
            return Array(ordered.prefix(limit))
        }
        let floor = topScore * relativeThreshold
        return ordered.filter { $0.score >= floor }.prefix(limit).map { $0 }
    }
}
