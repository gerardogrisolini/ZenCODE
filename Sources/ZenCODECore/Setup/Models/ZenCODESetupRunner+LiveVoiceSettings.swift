//
//  ZenCODESetupRunner+LiveVoiceSettings.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The live voice settings of `zen --setup` > Providers and models: for each
//  live (realtime) model of a provider, the voice, on a custom endpoint
//  (a local or self-hosted OpenAI Realtime compatible server) the model that
//  transcribes the user's speech, the silence before an answer where the
//  provider documents it, and the inactivity pause. They are stored in the
//  model's `generation.overrides` (`realtimeVoice`,
//  `realtimeInputTranscriptionModel`, `realtimeResponseDelaySeconds`,
//  `realtimeIdlePauseMinutes`) and applied when the live session connects. The
//  audio sample rate is fixed and is not a setting. Before the voice menu the
//  setup shows the page where the provider's voices can be heard, when it has
//  one; it plays no audio.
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

    /// The value that stands for "no value" in a live voice text prompt.
    static let liveVoiceClearInput = "-"

    /// What the answer to a live voice number prompt stands for.
    enum LiveVoiceNumber<Value: Equatable>: Equatable {
        /// No value: the default applies.
        case unset
        case value(Value)
        /// Not a number in the accepted range.
        case invalid
    }

    /// The seconds of silence `typed` stands for; a point or a comma separates
    /// the decimals.
    static func liveVoiceResponseDelay(_ typed: String) -> LiveVoiceNumber<Double> {
        guard let text = liveVoiceTextValue(typed) else {
            return .unset
        }
        guard let seconds = Double(text.replacingOccurrences(of: ",", with: ".")),
              AgentGenerationParameterOverrides.realtimeResponseDelaySecondsRange.contains(seconds) else {
            return .invalid
        }
        return .value(seconds)
    }

    /// The minutes of the inactivity pause `typed` stands for; 0 never pauses.
    static func liveVoiceIdlePauseMinutes(_ typed: String) -> LiveVoiceNumber<Int> {
        guard let text = liveVoiceTextValue(typed) else {
            return .unset
        }
        guard let minutes = Int(text),
              AgentGenerationParameterOverrides.realtimeIdlePauseMinutesRange.contains(minutes) else {
            return .invalid
        }
        return .value(minutes)
    }

    /// `seconds` without a needless decimal: `1`, `1.5`.
    static func liveVoiceSecondsText(_ seconds: Double) -> String {
        let text = String(seconds)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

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
        models: [AgentSettingsModelManifest]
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
            selected: unconfigured
        )

        var updatedModels = models
        for index in selectedIndexes.sorted() {
            guard let entry = liveEntries[index] else {
                continue
            }
            updatedModels[index] = try readLiveVoiceSettings(
                for: models[index],
                entry: entry
            )
        }
        return updatedModels
    }

    /// Whether any live setting is stored on `model`.
    static func hasLiveVoiceSettings(_ model: AgentSettingsModelManifest) -> Bool {
        model.generationParameterOverrides?.realtimeVoice != nil
            || model.generationParameterOverrides?.realtimeInputTranscriptionModel != nil
            || model.generationParameterOverrides?.realtimeResponseDelaySeconds != nil
            || model.generationParameterOverrides?.realtimeIdlePauseMinutes != nil
    }

    /// The menu detail of a live model: its voice, where it is a setting its
    /// input transcription model, and the timing values that are set.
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
        // A provider without a response delay ignores a stored one.
        if entry.responseDelaySeconds != nil, let seconds = overrides?.realtimeResponseDelaySeconds {
            detail += ", answers after \(liveVoiceSecondsText(seconds)) s"
        }
        if let minutes = overrides?.realtimeIdlePauseMinutes {
            detail += minutes == 0 ? ", never pauses" : ", pauses after \(minutes) min"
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
        entry: RealtimeProviderEntry
    ) throws -> AgentSettingsModelManifest {
        let title = model.displayTitle
        AgentOutput.standardError.writeString("\nLive voice for \(title)\n")
        var overrides = model.generationParameterOverrides ?? AgentGenerationParameterOverrides()
        let currentVoice = overrides.realtimeVoice?.nilIfBlank

        let voice: String?
        if entry.voices.isEmpty {
            let typed = try promptString(
                "Voice",
                defaultValue: currentVoice,
                allowEmpty: true,
                help: "The voice ID your server expects; see its documentation. Enter keeps the value shown; "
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
                AgentOutput.standardError.writeString("Listen to the \(entry.displayName) voices: \(url.absoluteString)\n")
            }
            guard let choice = TerminalCheckboxMenu.selectOne(
                title: "Voice for \(title)",
                items: liveVoiceMenuItems(entry: entry),
                selected: initialChoice
            ) else {
                throw ZenCODESetupError.cancelled
            }
            switch choice {
            case let .voice(id):
                voice = id
            case .other:
                let typed = try promptString(
                    "Voice ID",
                    defaultValue: listedVoice == nil ? currentVoice : nil,
                    allowEmpty: true,
                    help: "The ID of a voice that is not in the list, for example a custom or cloned voice of your account. "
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
            let typed = try promptString(
                "Input transcription model",
                defaultValue: overrides.realtimeInputTranscriptionModel?.nilIfBlank,
                allowEmpty: true,
                help: "The model that transcribes what you say, for example whisper-1 on a local server. "
                    + "Enter keeps the value shown; \(liveVoiceClearInput) (or an empty field when no value is shown) "
                    + "sends no model and lets the server decide."
            )
            let transcription = liveVoiceTextValue(typed)
            overrides.realtimeInputTranscriptionModel = transcription
            summary += " Input transcription: \(transcription ?? "server decides")."
        }

        if let providerDelay = entry.responseDelaySeconds {
            let range = AgentGenerationParameterOverrides.realtimeResponseDelaySecondsRange
            let rangeText = "\(liveVoiceSecondsText(range.lowerBound)) to \(liveVoiceSecondsText(range.upperBound))"
            let seconds = try promptLiveVoiceNumber(
                "Seconds of silence before the answer",
                savedValue: overrides.realtimeResponseDelaySeconds.map { liveVoiceSecondsText($0) },
                help: "How long you stay silent before the provider takes your sentence as finished and answers: "
                    + "\(liveVoiceSecondsText(providerDelay)) s by default, from \(rangeText). A high value makes the "
                    + "answers slower; a low one can interrupt you when you pause. Enter keeps the value shown; "
                    + "\(liveVoiceClearInput) (or an empty field when no value is shown) uses the provider's default.",
                invalidMessage: "Enter a number of seconds from \(rangeText), or \(liveVoiceClearInput) for the default.",
                parse: liveVoiceResponseDelay
            )
            overrides.realtimeResponseDelaySeconds = seconds
            summary += " Answers after \(liveVoiceSecondsText(seconds ?? providerDelay)) s of silence."
        }

        let pauseRange = AgentGenerationParameterOverrides.realtimeIdlePauseMinutesRange
        let defaultPauseMinutes = Int(RealtimeVoiceLink.defaultIdlePause.components.seconds / 60)
        let pauseMinutes = try promptLiveVoiceNumber(
            "Minutes without speech before live voice pauses",
            savedValue: overrides.realtimeIdlePauseMinutes.map { String($0) },
            help: "Live voice pauses itself after this many minutes without speech: \(defaultPauseMinutes) by default, "
                + "0 means never, at most \(pauseRange.upperBound). Without the pause the microphone stays open and its "
                + "audio keeps going to the provider, which may cost money. Enter keeps the value shown; "
                + "\(liveVoiceClearInput) (or an empty field when no value is shown) uses the default.",
            invalidMessage: "Enter a whole number of minutes from \(pauseRange.lowerBound) to \(pauseRange.upperBound), "
                + "or \(liveVoiceClearInput) for the default.",
            parse: liveVoiceIdlePauseMinutes
        )
        overrides.realtimeIdlePauseMinutes = pauseMinutes
        let effectivePauseMinutes = pauseMinutes ?? defaultPauseMinutes
        summary += effectivePauseMinutes == 0
            ? " Never pauses."
            : " Pauses after \(effectivePauseMinutes) min without speech."

        AgentOutput.standardError.writeString("\(summary)\n")
        return modelWithGenerationParameterOverrides(model, overrides.normalized().nilIfEmpty)
    }

    /// Asks for an optional number until the answer is one in range or no
    /// value; an answer that is neither is reported and asked again.
    private static func promptLiveVoiceNumber<Value: Equatable>(
        _ label: String,
        savedValue: String?,
        help: String,
        invalidMessage: String,
        parse: (String) -> LiveVoiceNumber<Value>
    ) throws -> Value? {
        while true {
            let typed = try promptString(label, defaultValue: savedValue, allowEmpty: true, help: help)
            switch parse(typed) {
            case .unset:
                return nil
            case let .value(value):
                return value
            case .invalid:
                AgentOutput.standardError.writeString("\(invalidMessage)\n")
            }
        }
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
