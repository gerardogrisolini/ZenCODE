//
//  ZenCODESetupRunner+LiveVoiceSettings.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live voice settings of `zen --setup` > Providers and models: for each
//  live (realtime) model of a provider, the voice and, on a custom endpoint
//  (a local or self-hosted OpenAI Realtime compatible server), the model that
//  transcribes the user's speech. They are stored in the model's
//  `generation.overrides` (`realtimeVoice`, `realtimeInputTranscriptionModel`)
//  and applied when the live session connects. The audio sample rate is fixed
//  and is not a setting. Before the voice menu the setup shows the page where
//  the provider's voices can be heard, when it has one; it plays no audio.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// A choice of the voice menu: a voice of the provider's list, or a voice
    /// ID typed by hand.
    enum LiveVoiceChoice: Hashable {
        case voice(String)
        case other
    }

    typealias LiveVoiceModelSelector = (
        String,
        [TerminalCheckboxMenuItem<Int>],
        Set<Int>
    ) -> Set<Int>?

    typealias LiveVoiceSelector = (
        String,
        [TerminalCheckboxMenuItem<LiveVoiceChoice>],
        LiveVoiceChoice
    ) -> LiveVoiceChoice?

    /// Asks for a text value: the label, the value shown as default and the
    /// help text. Esc throws `ZenCODESetupError.cancelled`.
    typealias LiveVoiceTextPrompter = (String, String?, String) throws -> String

    /// The value that stands for "no value" in a live voice text prompt.
    static let liveVoiceClearInput = "-"

    /// The live provider entry of a remote model, or `nil` when the model is
    /// not a live one.
    static func liveVoiceEntry(for model: AgentSettingsModelManifest) -> RealtimeProviderEntry? {
        guard model.kind == .remoteAPI, let provider = model.provider else {
            return nil
        }
        return RealtimeModelRegistry.match(
            provider: provider,
            modelID: model.modelID,
            apiKey: nil
        )?.entry
    }

    /// Asks for the live voice settings of the live models among `models`; the
    /// models without a live setting start checked. A provider without live
    /// models shows nothing and returns `models` unchanged, as does an empty
    /// selection; Esc throws `ZenCODESetupError.cancelled`.
    static func configureLiveVoiceSettings(
        providerName: String,
        models: [AgentSettingsModelManifest],
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        selectModels: LiveVoiceModelSelector = {
            TerminalCheckboxMenu.select(title: $0, items: $1, selected: $2)
        },
        selectVoice: LiveVoiceSelector = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        },
        promptText: LiveVoiceTextPrompter = {
            try promptString($0, defaultValue: $1, allowEmpty: true, help: $2)
        }
    ) throws -> [AgentSettingsModelManifest] {
        let liveEntries: [Int: RealtimeProviderEntry] = models.enumerated().reduce(into: [:]) { entries, element in
            if let entry = liveVoiceEntry(for: element.element) {
                entries[element.offset] = entry
            }
        }
        guard !liveEntries.isEmpty else {
            return models
        }

        let items = liveEntries.keys.sorted().compactMap { index -> TerminalCheckboxMenuItem<Int>? in
            guard let entry = liveEntries[index] else {
                return nil
            }
            return TerminalCheckboxMenuItem(
                value: index,
                title: models[index].displayTitle,
                detail: liveVoiceDetail(models[index], entry: entry)
            )
        }
        let unconfigured = Set(
            liveEntries.keys.filter { !hasLiveVoiceSettings(models[$0]) }
        )
        let selectedIndexes = try promptMenuSelection(
            title: "Configure live voice for \(providerName)",
            items: items,
            selected: unconfigured,
            select: selectModels
        )

        var updatedModels = models
        for index in selectedIndexes.sorted() {
            guard let entry = liveEntries[index] else {
                continue
            }
            updatedModels[index] = try readLiveVoiceSettings(
                for: models[index],
                entry: entry,
                write: write,
                selectVoice: selectVoice,
                promptText: promptText
            )
        }
        return updatedModels
    }

    /// Whether any live setting is stored on `model`.
    static func hasLiveVoiceSettings(_ model: AgentSettingsModelManifest) -> Bool {
        model.generationParameterOverrides?.realtimeVoice != nil
            || model.generationParameterOverrides?.realtimeInputTranscriptionModel != nil
    }

    /// The menu detail of a live model: its voice and, where it is a setting,
    /// its input transcription model.
    static func liveVoiceDetail(
        _ model: AgentSettingsModelManifest,
        entry: RealtimeProviderEntry
    ) -> String {
        let overrides = model.generationParameterOverrides
        var detail: String
        if let voice = overrides?.realtimeVoice?.nilIfBlank {
            detail = "voice \(voice)"
        } else if let defaultVoice = entry.voice {
            detail = "voice \(defaultVoice) (default)"
        } else {
            detail = "voice: server default"
        }
        if entry.inputTranscriptionModelIsConfigurable {
            if let transcription = overrides?.realtimeInputTranscriptionModel?.nilIfBlank
                ?? entry.inputTranscriptionModel {
                detail += ", transcription \(transcription)"
            } else {
                detail += ", no transcription model"
            }
        }
        return detail
    }

    /// The voice menu items: the provider's voices, then "Other voice ID".
    static func liveVoiceMenuItems(
        entry: RealtimeProviderEntry
    ) -> [TerminalCheckboxMenuItem<LiveVoiceChoice>] {
        var items = entry.voices.map { voice -> TerminalCheckboxMenuItem<LiveVoiceChoice> in
            let isDefault = entry.voice.map {
                $0.caseInsensitiveCompare(voice.id) == .orderedSame
            } ?? false
            let detail: String?
            switch (voice.summary, isDefault) {
            case let (summary?, true):
                detail = "\(summary) · default"
            case let (summary?, false):
                detail = summary
            case (nil, true):
                detail = "default"
            case (nil, false):
                detail = nil
            }
            return TerminalCheckboxMenuItem(
                value: .voice(voice.id),
                title: voice.id,
                detail: detail
            )
        }
        items.append(TerminalCheckboxMenuItem(
            value: .other,
            title: "Other voice ID",
            detail: "a voice ID not listed, for example a custom or cloned voice"
        ))
        return items
    }

    /// Asks for the live settings of one model and returns it with them
    /// stored; every other setting, the generation parameters included, is
    /// kept.
    private static func readLiveVoiceSettings(
        for model: AgentSettingsModelManifest,
        entry: RealtimeProviderEntry,
        write: (String) -> Void,
        selectVoice: LiveVoiceSelector,
        promptText: LiveVoiceTextPrompter
    ) throws -> AgentSettingsModelManifest {
        let title = model.displayTitle
        write("\nLive voice for \(title)\n")
        var overrides = model.generationParameterOverrides ?? AgentGenerationParameterOverrides()
        let currentVoice = overrides.realtimeVoice?.nilIfBlank

        let voice: String?
        if entry.voices.isEmpty {
            let typed = try promptText(
                "Voice",
                currentVoice,
                "The voice ID your server expects; see its documentation. Enter keeps the value shown; "
                    + "\(liveVoiceClearInput) (or an empty field when no value is shown) uses the server's default voice."
            )
            voice = liveVoiceTextValue(typed)
        } else {
            let listedVoice = currentVoice.flatMap { current in
                entry.voices.first { $0.id.caseInsensitiveCompare(current) == .orderedSame }?.id
            }
            let initialChoice: LiveVoiceChoice
            if let listedVoice {
                initialChoice = .voice(listedVoice)
            } else if currentVoice != nil {
                initialChoice = .other
            } else {
                initialChoice = entry.voice.map { .voice($0) } ?? .other
            }
            if let url = entry.voicesPreviewURL {
                write("Listen to the \(entry.displayName) voices: \(url.absoluteString)\n")
            }
            guard let choice = selectVoice(
                "Voice for \(title)",
                liveVoiceMenuItems(entry: entry),
                initialChoice
            ) else {
                throw ZenCODESetupError.cancelled
            }
            switch choice {
            case let .voice(id):
                voice = id
            case .other:
                let typed = try promptText(
                    "Voice ID",
                    listedVoice == nil ? currentVoice : nil,
                    "The ID of a voice that is not in the list, for example a custom or cloned voice of your account. "
                        + "Enter keeps the value shown; \(liveVoiceClearInput) (or an empty field when no value is shown) "
                        + "uses the provider's default voice."
                )
                voice = liveVoiceTextValue(typed)
            }
        }
        overrides.realtimeVoice = voice

        var summary = "Live voice: "
        if let voice {
            summary += "\(voice)."
        } else if let defaultVoice = entry.voice {
            summary += "provider default (\(defaultVoice))."
        } else {
            summary += "server default."
        }

        if entry.inputTranscriptionModelIsConfigurable {
            let typed = try promptText(
                "Input transcription model",
                overrides.realtimeInputTranscriptionModel?.nilIfBlank,
                "The model that transcribes what you say, for example whisper-1 on a local server. "
                    + "Enter keeps the value shown; \(liveVoiceClearInput) (or an empty field when no value is shown) "
                    + "sends no model and lets the server decide."
            )
            let transcription = liveVoiceTextValue(typed)
            overrides.realtimeInputTranscriptionModel = transcription
            summary += " Input transcription: \(transcription ?? "server decides")."
        }
        write("\(summary)\n")
        return modelWithGenerationParameterOverrides(model, overrides.normalized().nilIfEmpty)
    }

    /// The trimmed value of a live voice text prompt; an empty answer and
    /// "-" stand for no value.
    private static func liveVoiceTextValue(_ typed: String) -> String? {
        guard let value = typed.nilIfBlank, value != liveVoiceClearInput else {
            return nil
        }
        return value
    }

    /// `model` with `overrides` as its generation parameter overrides, every
    /// other field copied.
    static func modelWithGenerationParameterOverrides(
        _ model: AgentSettingsModelManifest,
        _ overrides: AgentGenerationParameterOverrides?
    ) -> AgentSettingsModelManifest {
        AgentSettingsModelManifest(
            id: model.id,
            kind: model.kind,
            title: model.title,
            llmID: model.llmID,
            modelID: model.modelID,
            providerID: model.providerID,
            provider: model.provider,
            configuredContextWindowLimit: model.configuredContextWindowLimit,
            generationParameterOverrides: overrides,
            apiKey: model.apiKey,
            thinkingOptions: model.thinkingOptions,
            defaultThinkingSelection: model.defaultThinkingSelection,
            ds4Runtime: model.ds4Runtime
        )
    }
}
