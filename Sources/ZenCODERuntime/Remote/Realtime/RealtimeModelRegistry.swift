//
//  RealtimeModelRegistry.swift
//  ZenCODE
//
//  The live (realtime) voice providers and the rules that decide whether a
//  configured remote provider and model can be used for a live conversation,
//  and over which endpoint.
//

import Foundation
import ToolCore

/// The wire flavor of an OpenAI Realtime compatible provider.
package enum OpenAIRealtimeStyle: Sendable, Equatable {
    case openAI
    case xAI
}

/// The protocol dialect a live provider speaks.
package enum RealtimeDialectKind: Sendable, Equatable {
    case geminiLive
    case openAIRealtime(OpenAIRealtimeStyle)
}

/// A provider that can host a live conversation.
package struct RealtimeProviderEntry: Sendable, Equatable {
    package let id: String
    package let displayName: String
    package let dialect: RealtimeDialectKind
    /// The default voice, or `nil` to let the provider choose.
    package let voice: String?
    /// The model that transcribes the user's speech, or `nil` when the
    /// provider transcribes without a configurable model.
    package let inputTranscriptionModel: String?
    /// The PCM16 sample rate of the audio exchanged with the provider.
    package let sampleRate: Int

    package init(
        id: String,
        displayName: String,
        dialect: RealtimeDialectKind,
        voice: String?,
        inputTranscriptionModel: String?,
        sampleRate: Int = 24_000
    ) {
        self.id = id
        self.displayName = displayName
        self.dialect = dialect
        self.voice = voice
        self.inputTranscriptionModel = inputTranscriptionModel
        self.sampleRate = sampleRate
    }
}

/// A configured provider and model resolved to a live connection target.
package struct RealtimeModelMatch: Sendable, Equatable {
    package let entry: RealtimeProviderEntry
    /// The trimmed model ID as configured, including any `models/` prefix.
    package let modelID: String
    /// The WebSocket endpoint. It never contains the API key.
    package let endpoint: URL
    /// The authentication headers; empty without an API key.
    package let headers: [RemoteHTTPHeader]
    /// The provider name for error and voice messages: the entry's display
    /// name, or the configured title for a custom provider.
    package let providerDisplayName: String

    package init(
        entry: RealtimeProviderEntry,
        modelID: String,
        endpoint: URL,
        headers: [RemoteHTTPHeader],
        providerDisplayName: String
    ) {
        self.entry = entry
        self.modelID = modelID
        self.endpoint = endpoint
        self.headers = headers
        self.providerDisplayName = providerDisplayName
    }
}

/// Resolves configured remote providers to live voice providers.
package enum RealtimeModelRegistry {
    private static let gemini = RealtimeProviderEntry(
        id: "gemini",
        displayName: "Gemini",
        dialect: .geminiLive,
        voice: "Charon",
        inputTranscriptionModel: nil
    )
    private static let openAI = RealtimeProviderEntry(
        id: "openai",
        displayName: "OpenAI",
        dialect: .openAIRealtime(.openAI),
        voice: "marin",
        inputTranscriptionModel: "gpt-4o-mini-transcribe"
    )
    private static let xAI = RealtimeProviderEntry(
        id: "xai",
        displayName: "xAI",
        dialect: .openAIRealtime(.xAI),
        // xAI takes the lowercase voice ID.
        voice: "eve",
        inputTranscriptionModel: nil
    )
    private static let custom = RealtimeProviderEntry(
        id: "custom",
        displayName: "Custom",
        dialect: .openAIRealtime(.openAI),
        voice: nil,
        inputTranscriptionModel: nil
    )

    package static let entries: [RealtimeProviderEntry] = [gemini, openAI, xAI, custom]

    /// The fixed Gemini Live endpoint. The key travels in a header, never in
    /// the URL.
    private static let geminiEndpoint = URL(
        string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    )

    /// Resolves `provider` and `modelID` (or the provider's own model when
    /// `modelID` is blank) to a live connection target, or `nil` when the model
    /// does not support live conversations on that provider.
    package static func match(
        provider: AgentRemoteProvider,
        modelID: String?,
        apiKey: String?
    ) -> RealtimeModelMatch? {
        let requested = (modelID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID = requested.isEmpty
            ? provider.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            : requested
        guard !resolvedID.isEmpty else {
            return nil
        }
        let lowercasedID = resolvedID.lowercased()
        let credential = provider.authPolicy.effectiveAPIKey(apiKey)

        switch provider.providerProfileID {
        case .googleGemini:
            guard AgentRemoteProvider.isGeminiOpenAIBaseURL(provider.baseURL),
                  isGeminiLiveModel(lowercasedID),
                  let endpoint = geminiEndpoint else {
                return nil
            }
            return RealtimeModelMatch(
                entry: gemini,
                modelID: resolvedID,
                endpoint: endpoint,
                headers: credential.map { [RemoteHTTPHeader(name: "x-goog-api-key", value: $0)] } ?? [],
                providerDisplayName: gemini.displayName
            )
        case .openAI:
            guard provider.protocolProfileID != .openAIChatGPTSubscription,
                  AgentRemoteProvider.isOpenAIBaseURL(provider.baseURL),
                  words(of: lowercasedID).contains("realtime"),
                  let endpoint = openAICompatibleEndpoint(baseURL: provider.baseURL, modelID: resolvedID) else {
                return nil
            }
            return RealtimeModelMatch(
                entry: openAI,
                modelID: resolvedID,
                endpoint: endpoint,
                headers: bearerHeaders(credential),
                providerDisplayName: openAI.displayName
            )
        case .xAI:
            guard lowercasedID.hasPrefix("grok-voice"),
                  let endpoint = openAICompatibleEndpoint(baseURL: provider.baseURL, modelID: resolvedID) else {
                return nil
            }
            return RealtimeModelMatch(
                entry: xAI,
                modelID: resolvedID,
                endpoint: endpoint,
                headers: bearerHeaders(credential),
                providerDisplayName: xAI.displayName
            )
        case .custom:
            guard provider.ds4Runtime == nil,
                  words(of: lowercasedID).contains("realtime"),
                  let endpoint = openAICompatibleEndpoint(baseURL: provider.baseURL, modelID: resolvedID) else {
                return nil
            }
            return RealtimeModelMatch(
                entry: custom,
                modelID: resolvedID,
                endpoint: endpoint,
                headers: bearerHeaders(credential),
                providerDisplayName: provider.displayTitle
            )
        case .anthropic, .openRouter, .zAI, .deepSeek, .moonshot, .qwen, .nvidia, .modal, .ds4:
            return nil
        }
    }

    /// The OpenAI Realtime endpoint of `baseURL`: `https` becomes `wss`, `http`
    /// becomes `ws`, `/realtime` is appended to the path and the model travels
    /// in the `model` query item. Other schemes yield `nil`.
    package static func openAICompatibleEndpoint(baseURL: String, modelID: String) -> URL? {
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBaseURL.isEmpty,
              var components = URLComponents(string: trimmedBaseURL),
              let host = components.host, !host.isEmpty,
              let scheme = components.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        default:
            return nil
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.percentEncodedPath = path + "/realtime"
        guard let encodedModel = modelID.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) else {
            return nil
        }
        components.percentEncodedQuery = "model=\(encodedModel)"
        components.fragment = nil
        return components.url
    }

    // MARK: - Matching rules

    /// Gemini Live models: a `live` word, or the consecutive words `native` and
    /// `audio`, after the optional `models/` prefix.
    private static func isGeminiLiveModel(_ lowercasedID: String) -> Bool {
        let prefix = "models/"
        let bareID = lowercasedID.hasPrefix(prefix) ? String(lowercasedID.dropFirst(prefix.count)) : lowercasedID
        let words = words(of: bareID)
        if words.contains("live") {
            return true
        }
        return zip(words, words.dropFirst()).contains { $0 == "native" && $1 == "audio" }
    }

    /// The lowercase words of an ID: runs of letters and digits.
    private static func words(of lowercasedID: String) -> [String] {
        lowercasedID
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    // MARK: - Headers

    private static func bearerHeaders(_ credential: String?) -> [RemoteHTTPHeader] {
        credential.map { [RemoteHTTPHeader(name: "Authorization", value: "Bearer \($0)")] } ?? []
    }

    /// Unreserved URI characters: everything else, `/`, `&`, `=`, `+` and `#`
    /// included, is percent-encoded in the `model` value.
    private static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()
}
