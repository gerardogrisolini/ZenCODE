//
//  RealtimeModelRegistry.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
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

/// A voice a live provider offers, with an optional description.
package struct RealtimeVoiceOption: Sendable, Equatable {
    /// The voice ID sent to the provider.
    package let id: String
    /// A short description of the voice, when the provider publishes one.
    package let summary: String?

    package init(id: String, summary: String? = nil) {
        self.id = id
        self.summary = summary
    }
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
    /// The voices the provider documents, in catalog order; empty when the
    /// server decides which voices exist.
    package let voices: [RealtimeVoiceOption]
    /// The provider's official page where its voices can be heard, or `nil`
    /// when there is none.
    package let voicesPreviewURL: URL?
    /// Whether the input transcription model is a setting: only for endpoints
    /// that run a local or self-hosted server.
    package let inputTranscriptionModelIsConfigurable: Bool
    /// How the provider takes the frames of a screen share: a video stream,
    /// image items of the conversation, or none.
    package let screenFrameDelivery: SwiftFeatureScreenShare.Delivery
    /// The seconds of silence after which the provider takes the user's
    /// sentence as finished; `nil` when it documents no such setting, so
    /// none is sent.
    package let responseDelaySeconds: Double?

    /// ``responseDelaySeconds`` as the dialects send it.
    package var silenceDurationMilliseconds: Int? {
        responseDelaySeconds.map { Int(($0 * 1000).rounded()) }
    }

    package init(
        id: String,
        displayName: String,
        dialect: RealtimeDialectKind,
        voice: String?,
        inputTranscriptionModel: String?,
        sampleRate: Int = 24_000,
        voices: [RealtimeVoiceOption] = [],
        voicesPreviewURL: URL? = nil,
        inputTranscriptionModelIsConfigurable: Bool = false,
        screenFrameDelivery: SwiftFeatureScreenShare.Delivery = .unsupported,
        responseDelaySeconds: Double? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.dialect = dialect
        self.voice = voice
        self.inputTranscriptionModel = inputTranscriptionModel
        self.sampleRate = sampleRate
        self.voices = voices
        self.voicesPreviewURL = voicesPreviewURL
        self.inputTranscriptionModelIsConfigurable = inputTranscriptionModelIsConfigurable
        self.screenFrameDelivery = screenFrameDelivery
        self.responseDelaySeconds = responseDelaySeconds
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
    /// How long live voice may stay quiet before it pauses itself; `nil`
    /// never pauses it.
    package let idlePause: Duration?

    package init(
        entry: RealtimeProviderEntry,
        modelID: String,
        endpoint: URL,
        headers: [RemoteHTTPHeader],
        providerDisplayName: String,
        idlePause: Duration? = RealtimeVoiceLink.defaultIdlePause
    ) {
        self.entry = entry
        self.modelID = modelID
        self.endpoint = endpoint
        self.headers = headers
        self.providerDisplayName = providerDisplayName
        self.idlePause = idlePause
    }

    /// The same match with the voice, the input transcription model, the
    /// response delay and the inactivity pause the model's settings choose; a
    /// blank or missing value keeps the default. A provider without a response
    /// delay takes none.
    package func applying(_ overrides: AgentGenerationParameterOverrides) -> RealtimeModelMatch {
        // Brings the numbers into their ranges, whoever built `overrides`.
        let overrides = overrides.normalized()
        let adjustedIdlePause: Duration? = switch overrides.realtimeIdlePauseMinutes {
        case nil: idlePause
        case 0?: nil
        case let minutes?: .seconds(minutes * 60)
        }
        let adjustedEntry = RealtimeProviderEntry(
            id: entry.id,
            displayName: entry.displayName,
            dialect: entry.dialect,
            voice: overrides.realtimeVoice?.nilIfBlank ?? entry.voice,
            inputTranscriptionModel: overrides.realtimeInputTranscriptionModel?.nilIfBlank
                ?? entry.inputTranscriptionModel,
            sampleRate: entry.sampleRate,
            voices: entry.voices,
            voicesPreviewURL: entry.voicesPreviewURL,
            inputTranscriptionModelIsConfigurable: entry.inputTranscriptionModelIsConfigurable,
            screenFrameDelivery: entry.screenFrameDelivery,
            responseDelaySeconds: entry.responseDelaySeconds.map {
                overrides.realtimeResponseDelaySeconds ?? $0
            }
        )
        return RealtimeModelMatch(
            entry: adjustedEntry,
            modelID: modelID,
            endpoint: endpoint,
            headers: headers,
            providerDisplayName: providerDisplayName,
            idlePause: adjustedIdlePause
        )
    }
}

/// Resolves configured remote providers to live voice providers.
package enum RealtimeModelRegistry {
    private static let gemini = RealtimeProviderEntry(
        id: "gemini",
        displayName: "Gemini",
        dialect: .geminiLive,
        voice: "Charon",
        inputTranscriptionModel: nil,
        voices: geminiVoices,
        // The Google AI Studio gallery asks for a Google account.
        voicesPreviewURL: URL(string: "https://aistudio.google.com/generate-speech"),
        // `realtimeInput.video`, at most one frame per second.
        screenFrameDelivery: .videoStream,
        responseDelaySeconds: 1.0
    )
    private static let openAI = RealtimeProviderEntry(
        id: "openai",
        displayName: "OpenAI",
        dialect: .openAIRealtime(.openAI),
        voice: "marin",
        inputTranscriptionModel: "gpt-4o-mini-transcribe",
        voices: openAIVoices,
        voicesPreviewURL: URL(string: "https://www.openai.fm"),
        // `input_image` conversation items, one at a time.
        screenFrameDelivery: .imageItems,
        responseDelaySeconds: 0.7
    )
    private static let xAI = RealtimeProviderEntry(
        id: "xai",
        displayName: "xAI",
        dialect: .openAIRealtime(.xAI),
        // xAI takes the lowercase voice ID.
        voice: "eve",
        inputTranscriptionModel: nil,
        voices: xAIVoices,
        voicesPreviewURL: URL(string: "https://docs.grok.com/developers/model-capabilities/audio/text-to-speech#voices"),
        // The Grok Voice Agent API takes no images.
        screenFrameDelivery: .unsupported
    )
    private static let custom = RealtimeProviderEntry(
        id: "custom",
        displayName: "Custom",
        dialect: .openAIRealtime(.openAI),
        voice: nil,
        inputTranscriptionModel: nil,
        voices: [],
        inputTranscriptionModelIsConfigurable: true,
        // Whether a compatible server takes images is unknown.
        screenFrameDelivery: .unsupported,
        responseDelaySeconds: 0.7
    )

    // MARK: - Voice catalogs

    /// The Gemini Live preset voices (ai.google.dev, Live API capabilities and
    /// speech generation).
    private static let geminiVoices: [RealtimeVoiceOption] = [
        ("Zephyr", "Bright"),
        ("Puck", "Upbeat"),
        ("Charon", "Informative"),
        ("Kore", "Firm"),
        ("Fenrir", "Excitable"),
        ("Leda", "Youthful"),
        ("Orus", "Firm"),
        ("Aoede", "Breezy"),
        ("Callirrhoe", "Easy-going"),
        ("Autonoe", "Bright"),
        ("Enceladus", "Breathy"),
        ("Iapetus", "Clear"),
        ("Umbriel", "Easy-going"),
        ("Algieba", "Smooth"),
        ("Despina", "Smooth"),
        ("Erinome", "Clear"),
        ("Algenib", "Gravelly"),
        ("Rasalgethi", "Informative"),
        ("Laomedeia", "Upbeat"),
        ("Achernar", "Soft"),
        ("Alnilam", "Firm"),
        ("Schedar", "Even"),
        ("Gacrux", "Mature"),
        ("Pulcherrima", "Forward"),
        ("Achird", "Friendly"),
        ("Zubenelgenubi", "Casual"),
        ("Vindemiatrix", "Gentle"),
        ("Sadachbia", "Lively"),
        ("Sadaltager", "Knowledgeable"),
        ("Sulafat", "Warm")
    ].map { RealtimeVoiceOption(id: $0.0, summary: $0.1) }

    /// The OpenAI Realtime voices (developers.openai.com, realtime
    /// conversations).
    private static let openAIVoices: [RealtimeVoiceOption] = [
        RealtimeVoiceOption(id: "alloy"),
        RealtimeVoiceOption(id: "ash"),
        RealtimeVoiceOption(id: "ballad"),
        RealtimeVoiceOption(id: "coral"),
        RealtimeVoiceOption(id: "echo"),
        RealtimeVoiceOption(id: "sage"),
        RealtimeVoiceOption(id: "shimmer"),
        RealtimeVoiceOption(id: "verse"),
        RealtimeVoiceOption(id: "marin", summary: "recommended"),
        RealtimeVoiceOption(id: "cedar", summary: "recommended")
    ]

    /// The xAI voices (docs.grok.com, text to speech: the same roster serves
    /// speech to speech). IDs are lowercase.
    private static let xAIVoices: [RealtimeVoiceOption] = [
        ("ara", "Warm and friendly"),
        ("eve", "Energetic and upbeat, British accent"),
        ("leo", "Authoritative and strong, British accent"),
        ("rex", "Confident and clear"),
        ("sal", "Smooth and balanced"),
        ("carina", "Soft, empathetic, soothing"),
        ("zagan", "Powerful, dramatic"),
        ("helix", "Bold, dynamic"),
        ("orion", "Rich, cinematic, resonant"),
        ("luna", "Gentle, patient, nurturing"),
        ("iris", "Friendly, upbeat, charming"),
        ("altair", "Elegant, refined"),
        ("zenith", "Sharp, focused, driven"),
        ("perseus", "Strong, confident, trustworthy"),
        ("helios", "Upbeat, energetic, versatile"),
        ("lux", "Grounded, calm, wise"),
        ("kepler", "Inventive, charismatic"),
        ("rigel", "Precise, professional, Australian accent"),
        ("cosmo", "Bright, curious"),
        ("celeste", "Compassionate, reassuring"),
        ("ursa", "Friendly, warm, steadfast"),
        ("sirius", "Quick-witted, playful"),
        ("lumen", "Warm, articulate, engaging"),
        ("castor", "Charismatic, easygoing"),
        ("naksh", "Warm, thoughtful, Indian accent"),
        ("atlas", "Confident, commanding"),
        ("aurora", "Serene, steady, radiant"),
        ("liora", "Calm, grounded, luminous")
    ].map { RealtimeVoiceOption(id: $0.0, summary: $0.1) }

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
