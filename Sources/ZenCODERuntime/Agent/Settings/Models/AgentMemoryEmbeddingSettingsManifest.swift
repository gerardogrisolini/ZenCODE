//
//  AgentMemoryEmbeddingSettingsManifest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

/// Memory-embedding configuration persisted in `settings.json`.
///
/// The persisted states are represented without extra user-visible fields:
/// - A valid ``endpoint`` enables an OpenAI-compatible embedding provider,
///   optionally paired with a ``model`` identifier and — for the OpenRouter
///   preset only — a non-secret ``providerID`` reference to the configured
///   provider whose API key is reused at runtime.
/// - A ``local`` value (`{"local": {"model": "<catalog id>"}}`) selects a
///   model of the local embedding catalog, served on this machine by a shared
///   `llama-server`. It is mutually exclusive with ``endpoint``: when a file
///   carries both, the endpoint wins, as it does for releases that predate the
///   key. Those releases read a local-only value as ``disabled`` (BM25).
/// - A value with neither an endpoint nor a local model (``disabled``) forces
///   BM25-only retrieval and deliberately suppresses the legacy
///   `ZENCODE_MEMORY_EMBEDDING_ENDPOINT` fallback so the user's explicit
///   choice prevails.
/// - When the entire `memoryEmbedding` key is **absent** from the manifest,
///   `AgentSettingsManifest` normalizes it to `nil`, which preserves the legacy
///   environment-variable fallback for existing v10/v11 installations.
///
/// `model` and `providerID` are optional: legacy endpoint-only configurations
/// (and custom endpoints typed by hand in setup) keep them nil. When `model` is
/// present, ZenCODE sends it in the `/v1/embeddings` request body; when
/// `providerID` (a stable provider key such as `openrouter`) is present, the
/// resolver derives the Authorization key from that provider's
/// `remoteAPIKeysByProviderID` entry instead of duplicating the secret in the
/// embeddings manifest.
public struct AgentMemoryEmbeddingSettingsManifest: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case endpoint
        case model
        case providerID
        case local
    }

    /// Canonical OpenRouter embeddings endpoint proposed by setup when a
    /// configured provider is OpenRouter.
    public static let openRouterEmbeddingsEndpoint = "https://openrouter.ai/api/v1/embeddings"
    /// Embedding model precompiled with the OpenRouter proposal. A different
    /// model already saved in the settings (such as `qwen/qwen3-embedding-8b`,
    /// the previous default) stays valid and is preselected by setup.
    public static let openRouterEmbeddingsModel = "qwen/qwen3-embedding-4b"

    /// The normalized absolute HTTP(S) embedding endpoint, or `nil` when
    /// embeddings are explicitly disabled (BM25 only) or local.
    public let endpoint: String?
    /// Optional OpenAI-compatible model identifier sent in the request body.
    /// Nil keeps the endpoint-only behavior: the server chooses the model.
    public let model: String?
    /// Optional non-secret provider key of a configured provider whose API key
    /// is reused for this embedding endpoint. Present only for provider presets
    /// (OpenRouter); nil for custom/legacy endpoint-only configurations.
    public let providerID: String?
    /// The local embedding model, or `nil` for the endpoint and disabled
    /// states. Always `nil` when ``endpoint`` is set.
    public let local: AgentMemoryEmbeddingLocalSettingsManifest?

    /// The explicitly-disabled marker: no endpoint and no local model, semantic
    /// retrieval is off, and the legacy environment fallback is suppressed.
    public static let disabled = Self(endpoint: nil)

    /// Creates a value from `endpoint`. Pass `nil` for ``disabled``. Non-nil
    /// invalid values are retained only by this direct initializer so callers
    /// can surface their own validation error; `AgentSettingsManifest` drops
    /// them and decoding rejects them. A nil endpoint forces `model` and
    /// `providerID` to nil so the disabled state stays canonical.
    public init(endpoint: String?, model: String? = nil, providerID: String? = nil) {
        if let endpoint {
            let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            self.endpoint = Self.normalizedEndpoint(trimmed) ?? trimmed
            self.model = model?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            self.providerID = AgentRemoteProvider.normalizedProviderID(providerID)
        } else {
            self.endpoint = nil
            self.model = nil
            self.providerID = nil
        }
        self.local = nil
    }

    /// Creates the local state for `local`. A blank model id is retained only
    /// by this direct initializer (``isLocal`` is then `false`), mirroring an
    /// invalid endpoint: `AgentSettingsManifest` drops such a value.
    public init(local: AgentMemoryEmbeddingLocalSettingsManifest) {
        self.endpoint = nil
        self.model = nil
        self.providerID = nil
        self.local = local
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawEndpoint = try container.decodeIfPresent(String.self, forKey: .endpoint)
        guard let rawEndpoint else {
            self.endpoint = nil
            self.model = nil
            self.providerID = nil
            // Additive key: a malformed value or a blank model decodes as
            // absent (the disabled state, as older releases read it) instead
            // of making settings.json unreadable.
            let local = try? container.decodeIfPresent(
                AgentMemoryEmbeddingLocalSettingsManifest.self,
                forKey: .local
            )
            self.local = local?.isValid == true ? local : nil
            return
        }
        guard let endpoint = Self.normalizedEndpoint(rawEndpoint) else {
            throw DecodingError.dataCorruptedError(
                forKey: .endpoint,
                in: container,
                debugDescription: "Memory embedding endpoint must be a non-empty absolute http:// or https:// URL without embedded credentials."
            )
        }
        self.endpoint = endpoint
        self.model = try container.decodeIfPresent(String.self, forKey: .model)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfBlank
        self.providerID = AgentRemoteProvider.normalizedProviderID(
            try container.decodeIfPresent(String.self, forKey: .providerID)
        )
        // Mutually exclusive with the endpoint, which wins as it does for
        // releases that predate the local key.
        self.local = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(endpoint, forKey: .endpoint)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encodeIfPresent(providerID, forKey: .providerID)
        try container.encodeIfPresent(local, forKey: .local)
    }

    /// The endpoint as a URL when this value carries a valid endpoint.
    public var endpointURL: URL? {
        guard let endpoint else { return nil }
        return Self.url(for: endpoint)
    }

    /// `true` when a valid endpoint is configured (provider mode).
    public var isConfigured: Bool {
        endpointURL != nil
    }

    /// `true` when a local embedding model is selected (local mode). The id is
    /// not checked against the catalog here: an unknown id stays persisted and
    /// resolves to no provider (BM25) at runtime.
    public var isLocal: Bool {
        endpoint == nil && local?.isValid == true
    }

    /// The catalog id of the selected local model in local mode.
    public var localModelID: String? {
        isLocal ? local?.model : nil
    }

    /// `true` when embeddings are explicitly disabled (BM25 only, no env
    /// fallback). The field is present in the manifest but carries neither an
    /// endpoint nor a local model.
    public var isExplicitlyDisabled: Bool {
        endpoint == nil && local == nil
    }

    /// Returns the canonical endpoint string when `rawEndpoint` is an absolute
    /// HTTP(S) URL with a host and no embedded credentials. This validation is
    /// entirely local and never performs a network request.
    public static func normalizedEndpoint(_ rawEndpoint: String) -> String? {
        let trimmed = rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.nilIfBlank,
              components.user?.nilIfBlank == nil,
              components.password?.nilIfBlank == nil else {
            return nil
        }

        components.scheme = scheme
        components.host = host.lowercased()
        guard let url = components.url else {
            return nil
        }
        return url.absoluteString
    }

    /// Parses and validates an endpoint without performing I/O.
    public static func url(for rawEndpoint: String) -> URL? {
        guard let normalized = normalizedEndpoint(rawEndpoint) else {
            return nil
        }
        return URL(string: normalized)
    }

    /// Returns a valid normalized settings value, or `nil` for invalid input.
    /// `model` and `providerID` are optional and preserved when the endpoint is
    /// valid.
    public static func validated(
        endpoint rawEndpoint: String,
        model: String? = nil,
        providerID: String? = nil
    ) -> Self? {
        guard let endpoint = normalizedEndpoint(rawEndpoint) else {
            return nil
        }
        return Self(endpoint: endpoint, model: model, providerID: providerID)
    }
}

/// The local state of ``AgentMemoryEmbeddingSettingsManifest``, persisted as
/// `"local": {"model": "<catalog id>"}`. `model` is an id of the local
/// embedding catalog (for example `qwen3-embedding-4b`), never a path or a URL;
/// the files it names live under `<support>/embeddings`.
public struct AgentMemoryEmbeddingLocalSettingsManifest: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case model
    }

    /// The catalog id of the local embedding model, trimmed.
    public let model: String

    public init(model: String) {
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(model: try container.decode(String.self, forKey: .model))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
    }

    /// `true` when the model id is not blank.
    var isValid: Bool {
        !model.isEmpty
    }
}
