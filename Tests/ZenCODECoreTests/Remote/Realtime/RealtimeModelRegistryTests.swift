//
//  RealtimeModelRegistryTests.swift
//  ZenCODE
//
//  Which configured providers and models can host a live voice conversation,
//  the endpoint and authentication headers they connect with, and the fixed
//  provider entries.
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("Realtime model registry")
struct RealtimeModelRegistryTests {
    // MARK: - Fixtures

    static let geminiEndpoint =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    private static func geminiProvider(modelID: String) -> AgentRemoteProvider {
        AgentRemoteProvider(
            name: "Google Gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            modelID: modelID,
            providerProfileID: .googleGemini
        )
    }

    private static func openAIProvider(modelID: String) -> AgentRemoteProvider {
        AgentRemoteProvider(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            modelID: modelID,
            providerProfileID: .openAI
        )
    }

    private static func xAIProvider(modelID: String) -> AgentRemoteProvider {
        AgentRemoteProvider(
            name: "xAI",
            baseURL: "https://api.x.ai/v1",
            modelID: modelID,
            providerProfileID: .xAI
        )
    }

    private static func customProvider(
        name: String = "Local Gateway",
        baseURL: String = "http://localhost:4000/v1",
        modelID: String = "gpt-realtime"
    ) -> AgentRemoteProvider {
        AgentRemoteProvider(
            name: name,
            baseURL: baseURL,
            modelID: modelID,
            providerProfileID: .custom
        )
    }

    private static func match(
        _ provider: AgentRemoteProvider,
        modelID: String? = nil,
        apiKey: String? = nil
    ) -> RealtimeModelMatch? {
        RealtimeModelRegistry.match(provider: provider, modelID: modelID, apiKey: apiKey)
    }

    // MARK: - Recognized models

    struct RecognizedCase: CustomTestStringConvertible, Sendable {
        let modelID: String
        let entryID: String
        let endpoint: String

        var testDescription: String { modelID }
    }

    static let recognizedCases: [RecognizedCase] = [
        RecognizedCase(modelID: "gemini-live-2.5-flash-preview", entryID: "gemini", endpoint: geminiEndpoint),
        RecognizedCase(
            modelID: "models/gemini-2.5-flash-native-audio-preview-09-2025",
            entryID: "gemini",
            endpoint: geminiEndpoint
        ),
        RecognizedCase(
            modelID: "gpt-realtime-2.1",
            entryID: "openai",
            endpoint: "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1"
        ),
        RecognizedCase(
            modelID: "gpt-4o-mini-realtime-preview",
            entryID: "openai",
            endpoint: "wss://api.openai.com/v1/realtime?model=gpt-4o-mini-realtime-preview"
        ),
        RecognizedCase(
            modelID: "grok-voice-latest",
            entryID: "xai",
            endpoint: "wss://api.x.ai/v1/realtime?model=grok-voice-latest"
        )
    ]

    @Test("live models of each provider are recognized with their endpoint", arguments: recognizedCases)
    func recognizesLiveModels(_ recognized: RecognizedCase) throws {
        let provider: AgentRemoteProvider
        switch recognized.entryID {
        case "gemini":
            provider = Self.geminiProvider(modelID: recognized.modelID)
        case "openai":
            provider = Self.openAIProvider(modelID: recognized.modelID)
        default:
            provider = Self.xAIProvider(modelID: recognized.modelID)
        }

        let match = try #require(Self.match(provider))

        #expect(match.entry.id == recognized.entryID)
        #expect(match.modelID == recognized.modelID)
        #expect(match.endpoint.absoluteString == recognized.endpoint)
        #expect(match.headers.isEmpty)
    }

    @Test("a custom OpenAI-compatible gateway is recognized with its own base URL")
    func recognizesCustomGateway() throws {
        let match = try #require(Self.match(Self.customProvider()))

        #expect(match.entry.id == "custom")
        #expect(match.endpoint.absoluteString == "ws://localhost:4000/v1/realtime?model=gpt-realtime")
        #expect(match.providerDisplayName == "Local Gateway")

        let secure = try #require(Self.match(
            Self.customProvider(baseURL: "https://gateway.example.test/openai/v1/")
        ))
        #expect(
            secure.endpoint.absoluteString
                == "wss://gateway.example.test/openai/v1/realtime?model=gpt-realtime"
        )
    }

    @Test("the explicit model overrides the provider model and is trimmed")
    func explicitModelOverridesProviderModel() throws {
        let provider = Self.openAIProvider(modelID: "gpt-5")

        #expect(Self.match(provider) == nil)
        let overridden = try #require(Self.match(provider, modelID: "  gpt-realtime-2.1\n"))
        #expect(overridden.modelID == "gpt-realtime-2.1")

        let fallback = Self.openAIProvider(modelID: "  gpt-realtime  ")
        for blank in [nil, "", "   "] as [String?] {
            let match = try #require(Self.match(fallback, modelID: blank))
            #expect(match.modelID == "gpt-realtime")
        }
        #expect(Self.match(Self.openAIProvider(modelID: ""), modelID: nil) == nil)
    }

    @Test("models are matched by lowercase words, not by substrings")
    func matchesWholeWords() {
        let cases: [(AgentRemoteProvider, Bool)] = [
            (Self.openAIProvider(modelID: "GPT-REALTIME"), true),
            (Self.openAIProvider(modelID: "gpt_4o.realtime"), true),
            (Self.openAIProvider(modelID: "gpt-unrealtime"), false),
            (Self.openAIProvider(modelID: "realtimes"), false),
            (Self.geminiProvider(modelID: "Gemini-Live-Flash"), true),
            (Self.geminiProvider(modelID: "gemini-alive"), false),
            (Self.geminiProvider(modelID: "gemini-delivery-flash"), false),
            (Self.geminiProvider(modelID: "gemini-native-audio"), true),
            (Self.geminiProvider(modelID: "gemini-native-video-audio"), false),
            (Self.geminiProvider(modelID: "gemini-audio-native"), false),
            (Self.xAIProvider(modelID: "Grok-Voice-Think-Fast"), true),
            (Self.xAIProvider(modelID: "xgrok-voice"), false),
            (Self.customProvider(modelID: "My-Realtime-Model"), true),
            (Self.customProvider(modelID: "realtimeish"), false)
        ]
        for (provider, expected) in cases {
            #expect(
                (Self.match(provider) != nil) == expected,
                "\(provider.providerProfileID) \(provider.modelID)"
            )
        }
    }

    @Test("the gemini prefix is ignored and the model is kept as configured")
    func keepsGeminiModelPrefix() throws {
        let match = try #require(
            Self.match(Self.geminiProvider(modelID: "models/gemini-live-2.5-flash-preview"))
        )

        #expect(match.modelID == "models/gemini-live-2.5-flash-preview")
        #expect(Self.match(Self.geminiProvider(modelID: "models/gemini-2.5-flash")) == nil)
    }

    // MARK: - Unrecognized models

    @Test("models without live support are not recognized")
    func rejectsNonLiveModels() {
        let rejected: [AgentRemoteProvider] = [
            Self.openAIProvider(modelID: "gpt-5"),
            Self.openAIProvider(modelID: "gpt-live-1.1"),
            Self.xAIProvider(modelID: "grok-4"),
            Self.geminiProvider(modelID: "gemini-2.5-flash"),
            Self.geminiProvider(modelID: "gemini-2.5-flash-preview-tts"),
            Self.customProvider(modelID: "gpt-5")
        ]
        for provider in rejected {
            #expect(Self.match(provider) == nil, "\(provider.providerProfileID) \(provider.modelID)")
        }
    }

    @Test("the ChatGPT subscription never hosts a live conversation")
    func rejectsChatGPTSubscription() {
        let subscription = AgentRemoteProvider(
            name: AgentRemoteProvider.chatGPTSubscriptionDisplayTitle,
            baseURL: AgentRemoteProvider.chatGPTSubscriptionBaseURL,
            modelID: "gpt-realtime",
            chatEndpoint: .responses,
            providerProfileID: .openAI,
            protocolProfileID: .openAIChatGPTSubscription,
            authPolicy: .chatGPTSubscription
        )
        let subscriptionOnAPIHost = AgentRemoteProvider(
            name: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            modelID: "gpt-realtime",
            chatEndpoint: .responses,
            providerProfileID: .openAI,
            protocolProfileID: .openAIChatGPTSubscription,
            authPolicy: .chatGPTSubscription
        )

        #expect(Self.match(subscription, apiKey: "key") == nil)
        #expect(Self.match(subscriptionOnAPIHost, apiKey: "key") == nil)
    }

    @Test("a realtime model ID on a provider without live support is not recognized")
    func rejectsRealtimeIDsOnOtherProviders() {
        let providers: [AgentRemoteProvider] = [
            AgentRemoteProvider(
                name: "OpenRouter",
                baseURL: "https://openrouter.ai/api/v1",
                modelID: "openai/gpt-realtime",
                providerProfileID: .openRouter
            ),
            AgentRemoteProvider(
                name: "Z.ai",
                baseURL: "https://api.z.ai/api/paas/v4",
                modelID: "glm-realtime",
                providerProfileID: .zAI
            ),
            AgentRemoteProvider(
                name: "Qwen",
                baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
                modelID: "qwen-omni-realtime",
                providerProfileID: .qwen
            ),
            AgentRemoteProvider(
                name: "DeepSeek",
                baseURL: "https://api.deepseek.com",
                modelID: "deepseek-realtime",
                providerProfileID: .deepSeek
            )
        ]
        for provider in providers {
            #expect(Self.match(provider, apiKey: "key") == nil, "\(provider.providerProfileID)")
        }
    }

    @Test("a custom DS4 runtime is not recognized")
    func rejectsCustomDS4Runtime() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try AgentDS4RuntimeManifest(rootDirectory: root.path)

        let explicitCustom = AgentRemoteProvider(
            name: "DS4",
            baseURL: "http://127.0.0.1:8000/v1",
            modelID: "gpt-realtime",
            providerProfileID: .custom,
            ds4Runtime: manifest
        )
        let inferred = AgentRemoteProvider(
            name: "DS4",
            baseURL: "http://127.0.0.1:8000/v1",
            modelID: "gpt-realtime",
            ds4Runtime: manifest
        )

        #expect(explicitCustom.ds4Runtime != nil)
        #expect(Self.match(explicitCustom) == nil)
        #expect(Self.match(inferred) == nil)
        #expect(Self.match(Self.customProvider(baseURL: "http://127.0.0.1:8000/v1")) != nil)
    }

    @Test("a provider profile on a foreign base URL is not recognized")
    func rejectsForeignBaseURLs() {
        let geminiOnForeignHost = AgentRemoteProvider(
            name: "Gemini",
            baseURL: "https://gateway.example.test/v1",
            modelID: "gemini-live-2.5-flash-preview",
            providerProfileID: .googleGemini
        )
        let openAIOnForeignHost = AgentRemoteProvider(
            name: "OpenAI",
            baseURL: "https://gateway.example.test/v1",
            modelID: "gpt-realtime",
            providerProfileID: .openAI
        )

        #expect(Self.match(geminiOnForeignHost) == nil)
        #expect(Self.match(openAIOnForeignHost) == nil)
    }

    @Test("a base URL that is not HTTP has no live endpoint")
    func rejectsUnsupportedSchemes() {
        #expect(Self.match(Self.customProvider(baseURL: "ftp://gateway.example.test/v1")) == nil)
        #expect(Self.match(Self.customProvider(baseURL: "gateway.example.test/v1")) == nil)
    }

    // MARK: - Headers

    @Test("gemini authenticates with x-goog-api-key and the key never reaches the URL")
    func geminiHeaders() throws {
        let key = "AIzaSyTestKey-123"
        let match = try #require(Self.match(
            Self.geminiProvider(modelID: "gemini-live-2.5-flash-preview"),
            apiKey: "  \(key)\n"
        ))

        #expect(match.headers == [RemoteHTTPHeader(name: "x-goog-api-key", value: key)])
        #expect(!match.endpoint.absoluteString.contains(key))
    }

    @Test("the other providers authenticate with a bearer token and the key never reaches the URL")
    func bearerHeaders() throws {
        let key = "sk-test-key/with+chars"
        let providers: [AgentRemoteProvider] = [
            Self.openAIProvider(modelID: "gpt-realtime"),
            Self.xAIProvider(modelID: "grok-voice-latest"),
            Self.customProvider()
        ]
        for provider in providers {
            let match = try #require(Self.match(provider, apiKey: " \(key) "))

            #expect(match.headers == [RemoteHTTPHeader(name: "Authorization", value: "Bearer \(key)")])
            #expect(!match.endpoint.absoluteString.contains("sk-test-key"))
            #expect(match.endpoint.query?.contains("key") != true)
        }
    }

    @Test("a missing or blank key sends no authentication header")
    func omitsHeadersWithoutKey() throws {
        let providers: [AgentRemoteProvider] = [
            Self.geminiProvider(modelID: "gemini-live-2.5-flash-preview"),
            Self.openAIProvider(modelID: "gpt-realtime"),
            Self.xAIProvider(modelID: "grok-voice-latest"),
            Self.customProvider()
        ]
        for provider in providers {
            for key in [nil, "", "  \n "] as [String?] {
                let match = try #require(Self.match(provider, apiKey: key))
                #expect(match.headers.isEmpty)
            }
        }
    }

    @Test("a provider without authentication never sends the key")
    func honorsAuthenticationPolicy() throws {
        let provider = AgentRemoteProvider(
            name: "Local Gateway",
            baseURL: "http://localhost:4000/v1",
            modelID: "gpt-realtime",
            providerProfileID: .custom,
            authPolicy: .noAuthentication
        )

        let match = try #require(Self.match(provider, apiKey: "sk-test-key"))

        #expect(match.headers.isEmpty)
    }

    // MARK: - Endpoint

    @Test("the OpenAI-compatible endpoint maps the scheme, the path and the model")
    func openAICompatibleEndpoint() {
        func endpoint(_ baseURL: String, _ modelID: String = "gpt-realtime") -> String? {
            RealtimeModelRegistry.openAICompatibleEndpoint(baseURL: baseURL, modelID: modelID)?.absoluteString
        }

        #expect(endpoint("https://api.openai.com/v1") == "wss://api.openai.com/v1/realtime?model=gpt-realtime")
        #expect(endpoint("HTTP://localhost:4000/v1/") == "ws://localhost:4000/v1/realtime?model=gpt-realtime")
        #expect(endpoint("https://example.test") == "wss://example.test/realtime?model=gpt-realtime")
        #expect(endpoint("https://example.test///") == "wss://example.test/realtime?model=gpt-realtime")
        #expect(endpoint("  https://example.test/v1  ") == "wss://example.test/v1/realtime?model=gpt-realtime")
        #expect(endpoint("https://example.test/v1?old=1#frag") == "wss://example.test/v1/realtime?model=gpt-realtime")
        #expect(endpoint("ws://example.test/v1") == nil)
        #expect(endpoint("chatgpt://subscription") == nil)
        #expect(endpoint("example.test/v1") == nil)
        #expect(endpoint("") == nil)
    }

    @Test("the model is percent-encoded in the query")
    func percentEncodesModel() throws {
        let url = try #require(RealtimeModelRegistry.openAICompatibleEndpoint(
            baseURL: "https://example.test/v1",
            modelID: "org/my model&x=1+2#3"
        ))

        #expect(url.absoluteString == "wss://example.test/v1/realtime?model=org%2Fmy%20model%26x%3D1%2B2%233")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.count == 1)
        #expect(components.queryItems?.first?.name == "model")
        #expect(components.queryItems?.first?.value == "org/my model&x=1+2#3")
    }

    // MARK: - Entries

    @Test("the registry has the four provider entries")
    func entries() throws {
        let entries = RealtimeModelRegistry.entries
        #expect(entries.map(\.id) == ["gemini", "openai", "xai", "custom"])
        #expect(entries.map(\.displayName) == ["Gemini", "OpenAI", "xAI", "Custom"])

        let gemini = try #require(entries.first { $0.id == "gemini" })
        #expect(gemini.dialect == .geminiLive)
        #expect(gemini.voice == "Charon")
        #expect(gemini.inputTranscriptionModel == nil)

        let openAI = try #require(entries.first { $0.id == "openai" })
        #expect(openAI.dialect == .openAIRealtime(.openAI))
        #expect(openAI.voice == "marin")
        #expect(openAI.inputTranscriptionModel == "gpt-4o-mini-transcribe")

        let xAI = try #require(entries.first { $0.id == "xai" })
        #expect(xAI.dialect == .openAIRealtime(.xAI))
        #expect(xAI.voice == "eve")
        #expect(xAI.inputTranscriptionModel == nil)

        let custom = try #require(entries.first { $0.id == "custom" })
        #expect(custom.dialect == .openAIRealtime(.openAI))
        #expect(custom.voice == nil)
        #expect(custom.inputTranscriptionModel == nil)
    }

    @Test("every entry exchanges 24 kHz audio")
    func sampleRates() {
        #expect(RealtimeModelRegistry.entries.count == 4)
        for entry in RealtimeModelRegistry.entries {
            #expect(entry.sampleRate == 24_000, "\(entry.id)")
        }
    }

    // MARK: - Voices and settings

    @Test("each provider lists its documented voices and the default is one of them")
    func voiceCatalogs() throws {
        let counts = Dictionary(
            uniqueKeysWithValues: RealtimeModelRegistry.entries.map { ($0.id, $0.voices.count) }
        )
        #expect(counts == ["gemini": 30, "openai": 10, "xai": 28, "custom": 0])

        for entry in RealtimeModelRegistry.entries where !entry.voices.isEmpty {
            let defaultVoice = try #require(entry.voice, "\(entry.id)")
            #expect(entry.voices.contains { $0.id == defaultVoice }, "\(entry.id)")
            #expect(Set(entry.voices.map(\.id)).count == entry.voices.count, "\(entry.id)")
        }

        let gemini = try #require(RealtimeModelRegistry.entries.first { $0.id == "gemini" })
        #expect(gemini.voices.first == RealtimeVoiceOption(id: "Zephyr", summary: "Bright"))
        #expect(gemini.voices.last == RealtimeVoiceOption(id: "Sulafat", summary: "Warm"))
        let openAI = try #require(RealtimeModelRegistry.entries.first { $0.id == "openai" })
        #expect(openAI.voices.map(\.id).prefix(3) == ["alloy", "ash", "ballad"])
        #expect(openAI.voices.first { $0.id == "marin" }?.summary == "recommended")
        #expect(openAI.voices.first { $0.id == "alloy" }?.summary == nil)
        let xAI = try #require(RealtimeModelRegistry.entries.first { $0.id == "xai" })
        #expect(xAI.voices.allSatisfy { $0.id == $0.id.lowercased() })
        #expect(xAI.voices.first == RealtimeVoiceOption(id: "ara", summary: "Warm and friendly"))
        #expect(xAI.voices.last == RealtimeVoiceOption(id: "liora", summary: "Calm, grounded, luminous"))
    }

    @Test("each provider points to its official page where the voices can be heard, the custom endpoint to none")
    func voicesPreviewURLs() {
        let urls = Dictionary(
            uniqueKeysWithValues: RealtimeModelRegistry.entries.map { ($0.id, $0.voicesPreviewURL?.absoluteString) }
        )
        #expect(urls == [
            "gemini": "https://aistudio.google.com/generate-speech",
            "openai": "https://www.openai.fm",
            "xai": "https://docs.grok.com/developers/model-capabilities/audio/text-to-speech#voices",
            "custom": nil
        ])
        for entry in RealtimeModelRegistry.entries {
            if let url = entry.voicesPreviewURL {
                #expect(url.scheme == "https", "\(entry.id)")
            }
        }
    }

    @Test("only the custom endpoint makes the input transcription model a setting")
    func inputTranscriptionModelIsConfigurableOnlyOnCustomEndpoints() {
        for entry in RealtimeModelRegistry.entries {
            #expect(entry.inputTranscriptionModelIsConfigurable == (entry.id == "custom"), "\(entry.id)")
        }
    }

    @Test("the settings replace the voice and the input transcription model")
    func applyingReplacesVoiceAndTranscription() throws {
        let gemini = try #require(Self.match(Self.geminiProvider(modelID: "gemini-live-2.5-flash-preview"), apiKey: "key"))
        let custom = try #require(Self.match(Self.customProvider(), apiKey: "key"))

        let geminiApplied = gemini.applying(AgentGenerationParameterOverrides(realtimeVoice: "Kore"))
        #expect(geminiApplied.entry.voice == "Kore")
        #expect(geminiApplied.entry.inputTranscriptionModel == nil)

        let customApplied = custom.applying(AgentGenerationParameterOverrides(
            realtimeVoice: "  af_heart ",
            realtimeInputTranscriptionModel: " whisper-1 "
        ))
        #expect(customApplied.entry.voice == "af_heart")
        #expect(customApplied.entry.inputTranscriptionModel == "whisper-1")

        // The page where the voices can be heard survives the settings.
        #expect(geminiApplied.entry.voicesPreviewURL?.absoluteString == "https://aistudio.google.com/generate-speech")
        #expect(customApplied.entry.voicesPreviewURL == nil)

        // Everything else is the same match.
        for (original, applied) in [(gemini, geminiApplied), (custom, customApplied)] {
            #expect(applied.modelID == original.modelID)
            #expect(applied.endpoint == original.endpoint)
            #expect(applied.headers == original.headers)
            #expect(applied.providerDisplayName == original.providerDisplayName)
            #expect(applied.entry.id == original.entry.id)
            #expect(applied.entry.displayName == original.entry.displayName)
            #expect(applied.entry.dialect == original.entry.dialect)
            #expect(applied.entry.sampleRate == original.entry.sampleRate)
            #expect(applied.entry.voices == original.entry.voices)
            #expect(applied.entry.voicesPreviewURL == original.entry.voicesPreviewURL)
            #expect(
                applied.entry.inputTranscriptionModelIsConfigurable
                    == original.entry.inputTranscriptionModelIsConfigurable
            )
        }
    }

    @Test("a missing or blank setting keeps the default of the entry")
    func applyingKeepsDefaultsForMissingOrBlankValues() throws {
        let openAI = try #require(Self.match(Self.openAIProvider(modelID: "gpt-realtime"), apiKey: "key"))

        let empty = openAI.applying(AgentGenerationParameterOverrides())
        #expect(empty == openAI)

        let blank = openAI.applying(AgentGenerationParameterOverrides(
            realtimeVoice: "  \n",
            realtimeInputTranscriptionModel: ""
        ))
        #expect(blank == openAI)
        #expect(blank.entry.voice == "marin")
        #expect(blank.entry.inputTranscriptionModel == "gpt-4o-mini-transcribe")

        // Settings that have nothing to do with live voice change nothing.
        #expect(openAI.applying(AgentGenerationParameterOverrides(maxTokens: 512)) == openAI)
    }

    @Test("the provider display name is the entry name, or the title of a custom provider")
    func providerDisplayNames() throws {
        let gemini = try #require(Self.match(Self.geminiProvider(modelID: "gemini-live-2.5-flash-preview")))
        let openAI = try #require(Self.match(Self.openAIProvider(modelID: "gpt-realtime")))
        let xAI = try #require(Self.match(Self.xAIProvider(modelID: "grok-voice-latest")))
        let custom = try #require(Self.match(Self.customProvider(name: "  Acme Voice  ")))

        #expect(gemini.providerDisplayName == "Gemini")
        #expect(openAI.providerDisplayName == "OpenAI")
        #expect(xAI.providerDisplayName == "xAI")
        #expect(custom.providerDisplayName == "Acme Voice")
        #expect(custom.entry.displayName == "Custom")
    }
}
