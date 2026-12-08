//
//  LiveVoiceSetupTests.swift
//  ZenCODECoreTests
//
//  The live voice settings of `zen --setup` > Providers and models: which
//  models the menu offers, the voice and (on a custom endpoint only) the
//  input transcription model it stores in the model's generation overrides,
//  and what Esc does. Every menu and prompt is injected, so no terminal is
//  involved. The page where the provider's voices can be heard comes before the
//  voice menu.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Live voice setup")
struct LiveVoiceSetupTests {
    // MARK: - Fixtures

    private static let geminiProvider = AgentRemoteProvider(
        name: "Google Gemini",
        baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
        modelID: "gemini-live-2.5-flash-preview",
        providerProfileID: .googleGemini
    )

    private static let openAIProvider = AgentRemoteProvider(
        name: "OpenAI",
        baseURL: "https://api.openai.com/v1",
        modelID: "gpt-realtime",
        providerProfileID: .openAI
    )

    private static let xAIProvider = AgentRemoteProvider(
        name: "xAI",
        baseURL: "https://api.x.ai/v1",
        modelID: "grok-voice-latest",
        providerProfileID: .xAI
    )

    private static let customProvider = AgentRemoteProvider(
        name: "Local Gateway",
        baseURL: "http://localhost:4000/v1",
        modelID: "gpt-realtime",
        providerProfileID: .custom
    )

    private static func model(
        _ modelID: String,
        provider: AgentRemoteProvider,
        overrides: AgentGenerationParameterOverrides? = nil
    ) -> AgentSettingsModelManifest {
        AgentSettingsModelManifest(
            kind: .remoteAPI,
            modelID: modelID,
            provider: provider.withModelID(modelID),
            generationParameterOverrides: overrides
        )
    }

    private static func geminiLive(
        overrides: AgentGenerationParameterOverrides? = nil
    ) -> AgentSettingsModelManifest {
        model("gemini-live-2.5-flash-preview", provider: geminiProvider, overrides: overrides)
    }

    private static func openAILive(
        overrides: AgentGenerationParameterOverrides? = nil
    ) -> AgentSettingsModelManifest {
        model("gpt-realtime", provider: openAIProvider, overrides: overrides)
    }

    private static func customLive(
        overrides: AgentGenerationParameterOverrides? = nil
    ) -> AgentSettingsModelManifest {
        model("gpt-realtime", provider: customProvider, overrides: overrides)
    }

    private static func openAIText() -> AgentSettingsModelManifest {
        model("gpt-5", provider: openAIProvider)
    }

    /// What the injected menus and prompts saw.
    private final class Recorder {
        var output = ""
        var modelMenuTitle: String?
        var modelMenuItems: [(value: Int, title: String, detail: String?)] = []
        var preselected: Set<Int>?
        var voiceMenuTitles: [String] = []
        /// The output written when each voice menu was shown.
        var outputAtVoiceMenu: [String] = []
        var voiceMenuItems: [TerminalCheckboxMenuItem<ZenCODESetupRunner.LiveVoiceChoice>] = []
        var voiceMenuSelection: ZenCODESetupRunner.LiveVoiceChoice?
        var prompts: [(label: String, defaultValue: String?, help: String)] = []
        var modelMenuShown: Bool { modelMenuTitle != nil }
    }

    /// Runs `configureLiveVoiceSettings` with the given answers: `models`
    /// picks the checked models (`nil` is Esc), `voice` the voice menu choice
    /// (`nil` is Esc) and `texts` the typed answers, in the order asked.
    private static func configure(
        _ models: [AgentSettingsModelManifest],
        recorder: Recorder = Recorder(),
        models selectModels: @escaping (Set<Int>) -> Set<Int>? = { $0 },
        voice: ((ZenCODESetupRunner.LiveVoiceChoice) -> ZenCODESetupRunner.LiveVoiceChoice?)? = nil,
        texts: [String] = []
    ) throws -> [AgentSettingsModelManifest] {
        var answers = texts
        return try ZenCODESetupRunner.configureLiveVoiceSettings(
            providerName: "Test Provider",
            models: models,
            write: { recorder.output += $0 },
            selectModels: { title, items, selected in
                recorder.modelMenuTitle = title
                recorder.modelMenuItems = items.map { ($0.value, $0.title, $0.detail) }
                recorder.preselected = selected
                return selectModels(selected)
            },
            selectVoice: { title, items, selected in
                recorder.voiceMenuTitles.append(title)
                recorder.outputAtVoiceMenu.append(recorder.output)
                recorder.voiceMenuItems = items
                recorder.voiceMenuSelection = selected
                guard let voice else {
                    Issue.record("The voice menu was not expected")
                    return selected
                }
                return voice(selected)
            },
            promptText: { label, defaultValue, help in
                recorder.prompts.append((label, defaultValue, help))
                guard !answers.isEmpty else {
                    Issue.record("Unexpected prompt: \(label)")
                    return ""
                }
                return answers.removeFirst()
            }
        )
    }

    // MARK: - Which models are offered

    @Test("a provider without live models shows no menu and changes nothing")
    func providerWithoutLiveModelsShowsNothing() throws {
        let models = [
            Self.openAIText(),
            Self.model(
                "claude-sonnet",
                provider: AgentRemoteProvider(
                    name: "Anthropic",
                    baseURL: "https://api.anthropic.com/v1",
                    modelID: "claude-sonnet",
                    providerProfileID: .anthropic
                )
            )
        ]
        let recorder = Recorder()

        let result = try Self.configure(models, recorder: recorder)

        #expect(result == models)
        #expect(!recorder.modelMenuShown)
        #expect(recorder.output.isEmpty)
        #expect(try Self.configure([], recorder: Recorder()).isEmpty)
    }

    @Test("text models are not in the menu, and the live ones keep their position")
    func textModelsAreNotOffered() throws {
        let models = [Self.openAIText(), Self.openAILive(), Self.openAIText()]
        let recorder = Recorder()

        let result = try Self.configure(models, recorder: recorder, models: { _ in [] })

        #expect(result == models)
        #expect(recorder.modelMenuTitle == "Configure live voice for Test Provider")
        #expect(recorder.modelMenuItems.map(\.value) == [1])
        #expect(recorder.modelMenuItems.map(\.title) == [models[1].displayTitle])
        #expect(recorder.modelMenuItems.first?.detail == "voice marin (default)")
    }

    @Test("the live models without a live setting start checked")
    func unconfiguredLiveModelsStartChecked() throws {
        let models = [
            Self.geminiLive(),
            Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "Kore")),
            Self.openAIText(),
            Self.openAILive(overrides: AgentGenerationParameterOverrides(maxTokens: 512)),
            Self.customLive(overrides: AgentGenerationParameterOverrides(realtimeInputTranscriptionModel: "whisper-1"))
        ]
        let recorder = Recorder()

        let result = try Self.configure(models, recorder: recorder, models: { _ in [] })

        // The model with only a maximum of tokens has no live setting.
        #expect(recorder.preselected == [0, 3])
        #expect(recorder.modelMenuItems.map(\.value) == [0, 1, 3, 4])
        #expect(result == models)
    }

    @Test("an empty selection configures nothing and asks nothing")
    func emptySelectionChangesNothing() throws {
        let models = [Self.geminiLive()]
        let recorder = Recorder()

        let result = try Self.configure(models, recorder: recorder, models: { _ in [] })

        #expect(result == models)
        #expect(recorder.voiceMenuTitles.isEmpty)
        #expect(recorder.prompts.isEmpty)
        #expect(recorder.output.isEmpty)
    }

    @Test("only the checked models are configured, in order")
    func onlyCheckedModelsAreConfigured() throws {
        let models = [
            Self.geminiLive(),
            Self.openAIText(),
            Self.model("gemini-2.5-flash-native-audio-preview-09-2025", provider: Self.geminiProvider),
            Self.openAILive()
        ]
        let recorder = Recorder()

        let result = try Self.configure(
            models,
            recorder: recorder,
            models: { _ in [3, 2] },
            voice: { _ in .voice("Puck") }
        )

        #expect(result[0] == models[0])
        #expect(result[1] == models[1])
        #expect(result[2].generationParameterOverrides?.realtimeVoice == "Puck")
        #expect(result[3].generationParameterOverrides?.realtimeVoice == "Puck")
        #expect(recorder.voiceMenuTitles == [
            "Voice for \(models[2].displayTitle)",
            "Voice for \(models[3].displayTitle)"
        ])
        let first = "\nLive voice for \(models[2].displayTitle)\n"
        let second = "\nLive voice for \(models[3].displayTitle)\n"
        let firstRange = try #require(recorder.output.range(of: first))
        let secondRange = try #require(recorder.output.range(of: second))
        #expect(firstRange.lowerBound < secondRange.lowerBound)
    }

    // MARK: - Voice of a provider with a list

    @Test("a voice picked from the list is stored and the other parameters are kept")
    func voiceFromTheListIsStored() throws {
        let original = AgentGenerationParameterOverrides(maxTokens: 4096, temperature: 0.5)
        let models = [Self.geminiLive(overrides: original)]
        let recorder = Recorder()

        let result = try Self.configure(
            models,
            recorder: recorder,
            voice: { selected in
                #expect(selected == .voice("Charon"))
                return .voice("Kore")
            }
        )

        let overrides = try #require(result.first?.generationParameterOverrides)
        #expect(overrides.realtimeVoice == "Kore")
        #expect(overrides.maxTokens == 4096)
        #expect(overrides.temperature == 0.5)
        #expect(overrides.realtimeInputTranscriptionModel == nil)
        #expect(recorder.preselected == [0])
        #expect(recorder.prompts.isEmpty)
        #expect(
            recorder.output == "\nLive voice for \(models[0].displayTitle)\n"
                + "Listen to the Gemini voices: https://aistudio.google.com/generate-speech\n"
                + "Live voice: Kore.\n"
        )

        // Nothing but the overrides changed.
        let updated = try #require(result.first)
        #expect(updated.id == models[0].id)
        #expect(updated.provider == models[0].provider)
        #expect(updated.modelID == models[0].modelID)
    }

    @Test("the voice menu lists the voices of the provider, its default and Other voice ID")
    func voiceMenuItems() throws {
        let recorder = Recorder()
        _ = try Self.configure([Self.geminiLive()], recorder: recorder, voice: { $0 })

        let items = recorder.voiceMenuItems
        #expect(items.count == 31)
        #expect(items.first?.value == .voice("Zephyr"))
        #expect(items.first?.title == "Zephyr")
        #expect(items.first?.detail == "Bright")
        #expect(items.first { $0.value == .voice("Charon") }?.detail == "Informative · default")
        #expect(items.last?.value == .other)
        #expect(items.last?.title == "Other voice ID")
        #expect(items.last?.detail == "a voice ID not listed, for example a custom or cloned voice")

        let openAI = ZenCODESetupRunner.liveVoiceMenuItems(
            entry: try #require(ZenCODESetupRunner.liveVoiceEntry(for: Self.openAILive()))
        )
        #expect(openAI.count == 11)
        #expect(openAI.first { $0.value == .voice("marin") }?.detail == "recommended · default")
        #expect(openAI.first { $0.value == .voice("cedar") }?.detail == "recommended")
        #expect(openAI.first { $0.value == .voice("alloy") }?.detail == nil)

        let xAI = ZenCODESetupRunner.liveVoiceMenuItems(
            entry: try #require(ZenCODESetupRunner.liveVoiceEntry(
                for: Self.model("grok-voice-latest", provider: Self.xAIProvider)
            ))
        )
        #expect(xAI.count == 29)
        #expect(xAI.first { $0.value == .voice("eve") }?.detail == "Energetic and upbeat, British accent · default")
        #expect(xAI.first { $0.value == .voice("ara") }?.detail == "Warm and friendly")
    }

    // MARK: - Page to listen to the voices

    @Test("the page where the provider's voices can be heard is shown after the heading and before the voice menu")
    func voicePreviewLinkPrecedesTheVoiceMenu() throws {
        let cases: [(model: AgentSettingsModelManifest, line: String)] = [
            (
                Self.geminiLive(),
                "Listen to the Gemini voices: https://aistudio.google.com/generate-speech\n"
            ),
            (
                Self.openAILive(),
                "Listen to the OpenAI voices: https://www.openai.fm\n"
            ),
            (
                Self.model("grok-voice-latest", provider: Self.xAIProvider),
                "Listen to the xAI voices: "
                    + "https://docs.grok.com/developers/model-capabilities/audio/text-to-speech#voices\n"
            )
        ]

        for (model, line) in cases {
            let recorder = Recorder()

            _ = try Self.configure([model], recorder: recorder, voice: { $0 })

            let heading = "\nLive voice for \(model.displayTitle)\n"
            // When the voice menu appeared, the output was the heading and the
            // link, in this order and nothing else.
            #expect(recorder.outputAtVoiceMenu == [heading + line], "\(model.modelID)")
            #expect(recorder.output.hasPrefix(heading + line), "\(model.modelID)")
            #expect(recorder.output.components(separatedBy: line).count == 2, "\(model.modelID)")
        }
    }

    @Test("each model shows the page of its own provider")
    func voicePreviewLinkFollowsTheProviderOfEachModel() throws {
        let models = [Self.geminiLive(), Self.openAILive()]
        let recorder = Recorder()

        _ = try Self.configure(models, recorder: recorder, voice: { $0 })

        let geminiLine = "Listen to the Gemini voices: https://aistudio.google.com/generate-speech\n"
        let openAILine = "Listen to the OpenAI voices: https://www.openai.fm\n"
        #expect(recorder.outputAtVoiceMenu.count == 2)
        #expect(recorder.outputAtVoiceMenu.first?.hasSuffix(geminiLine) == true)
        #expect(recorder.outputAtVoiceMenu.last?.hasSuffix(openAILine) == true)
    }

    @Test("a custom endpoint has no page to listen to and shows no link")
    func customEndpointShowsNoVoicePreviewLink() throws {
        let recorder = Recorder()

        _ = try Self.configure([Self.customLive()], recorder: recorder, texts: ["af_heart", "whisper-1"])

        #expect(!recorder.output.contains("Listen to"))
        #expect(!recorder.output.contains("http"))
        #expect(recorder.outputAtVoiceMenu.isEmpty)
        #expect(recorder.output.hasPrefix("\nLive voice for \(Self.customLive().displayTitle)\n"))
    }

    @Test("the saved voice is preselected, matched without regard to case")
    func savedVoiceIsPreselected() throws {
        let recorder = Recorder()
        _ = try Self.configure(
            [Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "kore"))],
            recorder: recorder,
            models: { _ in [0] },
            voice: { $0 }
        )
        #expect(recorder.voiceMenuSelection == .voice("Kore"))

        // A voice outside the list starts on "Other voice ID".
        let other = Recorder()
        _ = try Self.configure(
            [Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "my-clone"))],
            recorder: other,
            models: { _ in [0] },
            voice: { _ in .voice("Puck") }
        )
        #expect(other.voiceMenuSelection == .other)
    }

    @Test("Other voice ID asks for the ID and stores it")
    func otherVoiceIDStoresTheTypedValue() throws {
        let recorder = Recorder()

        let result = try Self.configure(
            [Self.geminiLive()],
            recorder: recorder,
            voice: { _ in .other },
            texts: ["  my-clone  "]
        )

        #expect(result.first?.generationParameterOverrides?.realtimeVoice == "my-clone")
        #expect(recorder.prompts.map(\.label) == ["Voice ID"])
        #expect(recorder.prompts.first?.defaultValue == nil)
        #expect(recorder.output.contains("Live voice: my-clone.\n"))
    }

    @Test("Other voice ID offers a voice that is not listed as the default")
    func otherVoiceIDOffersTheSavedVoice() throws {
        let recorder = Recorder()

        let result = try Self.configure(
            [Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "my-clone"))],
            recorder: recorder,
            models: { _ in [0] },
            voice: { _ in .other },
            texts: ["my-clone"]
        )

        #expect(recorder.prompts.first?.defaultValue == "my-clone")
        #expect(result.first?.generationParameterOverrides?.realtimeVoice == "my-clone")

        // A listed voice is not offered as the default of "Other voice ID".
        let listed = Recorder()
        _ = try Self.configure(
            [Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "Kore"))],
            recorder: listed,
            models: { _ in [0] },
            voice: { _ in .other },
            texts: [""]
        )
        #expect(listed.prompts.first?.defaultValue == nil)
    }

    @Test("a dash or an empty answer goes back to the provider default and keeps the other parameters")
    func dashRestoresTheProviderDefault() throws {
        for answer in ["-", "", "  - "] {
            let recorder = Recorder()
            let result = try Self.configure(
                [Self.geminiLive(overrides: AgentGenerationParameterOverrides(
                    maxTokens: 2048,
                    realtimeVoice: "my-clone"
                ))],
                recorder: recorder,
                models: { _ in [0] },
                voice: { _ in .other },
                texts: [answer]
            )

            let overrides = try #require(result.first?.generationParameterOverrides, "\(answer)")
            #expect(overrides.realtimeVoice == nil, "\(answer)")
            #expect(overrides.maxTokens == 2048, "\(answer)")
            #expect(recorder.output.contains("Live voice: provider default (Charon).\n"), "\(answer)")
        }

        // Without any other parameter no overrides are left.
        let result = try Self.configure(
            [Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "my-clone"))],
            models: { _ in [0] },
            voice: { _ in .other },
            texts: ["-"]
        )
        #expect(result.first?.generationParameterOverrides == nil)
    }

    // MARK: - Esc

    @Test("Esc in the model menu cancels the setup")
    func escInTheModelMenuCancels() {
        do {
            _ = try Self.configure([Self.geminiLive()], models: { _ in nil })
            Issue.record("Expected the setup to be cancelled")
        } catch ZenCODESetupError.cancelled {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Esc in the voice menu cancels the setup")
    func escInTheVoiceMenuCancels() {
        do {
            _ = try Self.configure([Self.geminiLive()], voice: { _ in nil })
            Issue.record("Expected the setup to be cancelled")
        } catch ZenCODESetupError.cancelled {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    // MARK: - Custom endpoint

    @Test("a custom endpoint asks for the voice and the transcription model")
    func customEndpointAsksForVoiceAndTranscription() throws {
        let recorder = Recorder()

        let result = try Self.configure(
            [Self.customLive(overrides: AgentGenerationParameterOverrides(maxTokens: 1024))],
            recorder: recorder,
            texts: ["af_heart", " whisper-1 "]
        )

        let overrides = try #require(result.first?.generationParameterOverrides)
        #expect(overrides.realtimeVoice == "af_heart")
        #expect(overrides.realtimeInputTranscriptionModel == "whisper-1")
        #expect(overrides.maxTokens == 1024)
        #expect(recorder.voiceMenuTitles.isEmpty)
        #expect(recorder.prompts.map(\.label) == ["Voice", "Input transcription model"])
        #expect(recorder.prompts.allSatisfy { $0.defaultValue == nil })
        #expect(recorder.prompts[0].help.contains("-"))
        #expect(recorder.prompts[1].help.contains("whisper-1"))
        #expect(recorder.output.contains("Live voice: af_heart. Input transcription: whisper-1.\n"))
    }

    @Test("a custom endpoint offers the saved values and a dash clears them")
    func customEndpointReconfigures() throws {
        let saved = AgentGenerationParameterOverrides(
            realtimeVoice: "af_heart",
            realtimeInputTranscriptionModel: "whisper-1"
        )
        let recorder = Recorder()

        let result = try Self.configure(
            [Self.customLive(overrides: saved)],
            recorder: recorder,
            models: { _ in [0] },
            texts: ["-", "-"]
        )

        #expect(recorder.prompts.map(\.defaultValue) == ["af_heart", "whisper-1"])
        #expect(result.first?.generationParameterOverrides == nil)
        #expect(recorder.output.contains("Live voice: server default. Input transcription: server decides.\n"))
    }

    @Test("a custom endpoint left blank stores nothing")
    func customEndpointBlankStoresNothing() throws {
        let models = [Self.customLive()]

        let result = try Self.configure(models, texts: ["", "  "])

        #expect(result == models)
        #expect(result.first?.generationParameterOverrides == nil)
    }

    @Test("the other live providers are not asked for a transcription model")
    func otherProvidersAreNotAskedForTranscription() throws {
        let models = [
            Self.openAILive(),
            Self.model("grok-voice-latest", provider: Self.xAIProvider),
            Self.geminiLive()
        ]
        let recorder = Recorder()

        let result = try Self.configure(
            models,
            recorder: recorder,
            voice: { selected in
                switch selected {
                case .voice("marin"):
                    return .voice("cedar")
                case .voice("eve"):
                    return .voice("rex")
                default:
                    return .voice("Kore")
                }
            }
        )

        #expect(recorder.prompts.isEmpty)
        #expect(result.map { $0.generationParameterOverrides?.realtimeVoice } == ["cedar", "rex", "Kore"])
        #expect(result.allSatisfy { $0.generationParameterOverrides?.realtimeInputTranscriptionModel == nil })
        #expect(!recorder.output.contains("Input transcription"))
    }

    @Test("a transcription model of a provider that does not offer it is left as it is")
    func transcriptionModelOfOtherProvidersIsKept() throws {
        let saved = AgentGenerationParameterOverrides(realtimeInputTranscriptionModel: "whisper-1")

        let result = try Self.configure(
            [Self.openAILive(overrides: saved)],
            models: { _ in [0] },
            voice: { _ in .voice("cedar") }
        )

        #expect(result.first?.generationParameterOverrides?.realtimeVoice == "cedar")
        #expect(result.first?.generationParameterOverrides?.realtimeInputTranscriptionModel == "whisper-1")
    }

    // MARK: - Recognition and details

    @Test("only a remote model of a live provider has a live entry")
    func liveEntryOfAModel() {
        #expect(ZenCODESetupRunner.liveVoiceEntry(for: Self.geminiLive())?.id == "gemini")
        #expect(ZenCODESetupRunner.liveVoiceEntry(for: Self.openAILive())?.id == "openai")
        #expect(
            ZenCODESetupRunner.liveVoiceEntry(
                for: Self.model("grok-voice-latest", provider: Self.xAIProvider)
            )?.id == "xai"
        )
        #expect(ZenCODESetupRunner.liveVoiceEntry(for: Self.customLive())?.id == "custom")
        #expect(ZenCODESetupRunner.liveVoiceEntry(for: Self.openAIText()) == nil)
        // Without a provider nothing can be recognized.
        #expect(
            ZenCODESetupRunner.liveVoiceEntry(
                for: AgentSettingsModelManifest(kind: .remoteAPI, modelID: "gpt-realtime")
            ) == nil
        )
    }

    @Test("the menu detail names the voice and, on a custom endpoint, the transcription")
    func menuDetails() throws {
        func detail(_ model: AgentSettingsModelManifest) throws -> String {
            let entry = try #require(ZenCODESetupRunner.liveVoiceEntry(for: model))
            return ZenCODESetupRunner.liveVoiceDetail(model, entry: entry)
        }

        #expect(try detail(Self.geminiLive()) == "voice Charon (default)")
        #expect(
            try detail(Self.geminiLive(overrides: AgentGenerationParameterOverrides(realtimeVoice: "Kore")))
                == "voice Kore"
        )
        #expect(try detail(Self.customLive()) == "voice: server default, no transcription model")
        #expect(
            try detail(Self.customLive(overrides: AgentGenerationParameterOverrides(
                realtimeVoice: "af_heart",
                realtimeInputTranscriptionModel: "whisper-1"
            ))) == "voice af_heart, transcription whisper-1"
        )
        #expect(try detail(Self.openAILive()) == "voice marin (default)")
    }

    @Test("rebuilding a model with new overrides copies every other field")
    func rebuildKeepsEveryField() {
        let model = AgentSettingsModelManifest(
            id: "custom-id",
            kind: .remoteAPI,
            title: "My voice model",
            llmID: "llm-id",
            modelID: "gpt-realtime",
            provider: Self.customProvider,
            configuredContextWindowLimit: 32_768,
            generationParameterOverrides: AgentGenerationParameterOverrides(maxTokens: 512),
            apiKey: "model-key",
            thinkingOptions: [.low, .high],
            defaultThinkingSelection: .high
        )

        let rebuilt = ZenCODESetupRunner.modelWithGenerationParameterOverrides(
            model,
            AgentGenerationParameterOverrides(realtimeVoice: "af_heart")
        )

        #expect(rebuilt.id == model.id)
        #expect(rebuilt.kind == model.kind)
        #expect(rebuilt.title == model.title)
        #expect(rebuilt.llmID == model.llmID)
        #expect(rebuilt.modelID == model.modelID)
        #expect(rebuilt.providerID == model.providerID)
        #expect(rebuilt.provider == model.provider)
        #expect(rebuilt.configuredContextWindowLimit == 32_768)
        #expect(rebuilt.apiKey == "model-key")
        #expect(rebuilt.thinkingOptions == [.low, .high])
        #expect(rebuilt.defaultThinkingSelection == .high)
        #expect(rebuilt.ds4Runtime == model.ds4Runtime)
        #expect(rebuilt.generationParameterOverrides == AgentGenerationParameterOverrides(realtimeVoice: "af_heart"))
        #expect(ZenCODESetupRunner.modelWithGenerationParameterOverrides(model, nil).generationParameterOverrides == nil)
    }
}
