//
//  ZenCODESetupRunner+VoiceModeOptions.swift
//  ZenCODE
//
//  Voice send mode: configurable silence, or hold F5 and release to send.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    enum VoiceOptionAction: Hashable {
        case value(Int)
        case back
    }

    enum VoiceSendModeAction: Hashable {
        case pause
        case walkieTalkie
        case back
    }

    typealias VoiceOptionSelector = (
        String,
        [TerminalCheckboxMenuItem<VoiceOptionAction>],
        VoiceOptionAction
    ) -> VoiceOptionAction?

    typealias VoiceSendModeSelector = (
        String,
        [TerminalCheckboxMenuItem<VoiceSendModeAction>],
        VoiceSendModeAction
    ) -> VoiceSendModeAction?

    /// Seconds of silence offered for the pause that ends an utterance.
    static let utteranceSilencePresetSeconds = [2, 3, 5, 8, 10]

    static let defaultUtteranceSilenceSeconds = VoiceModeOptions().utteranceSilenceSeconds

    static let sendModeMenuTitle = "Send mode"

    static func usesWalkieTalkie(manifest: AgentSettingsManifest?) -> Bool {
        manifest?.voice?.sendMode == .walkieTalkie
    }

    static func utteranceSilenceSeconds(manifest: AgentSettingsManifest?) -> Int {
        manifest?.voice?.utteranceSilenceSeconds ?? defaultUtteranceSilenceSeconds
    }

    static func utteranceSilenceLabel(_ seconds: Int) -> String {
        "\(seconds) s"
    }

    /// Menu details of the option items, e.g. "after 5 s of silence".
    static func sendModeItemDetail(manifest: AgentSettingsManifest?) -> String {
        if usesWalkieTalkie(manifest: manifest) {
            return "hold F5 to talk; release to send"
        }
        return "after \(utteranceSilenceLabel(utteranceSilenceSeconds(manifest: manifest))) of silence"
    }

    /// Main menu suffix for options that differ from the defaults, e.g.
    /// " · pause 8 s"; empty when all are default.
    static func voiceOptionsSetupSuffix(manifest: AgentSettingsManifest?) -> String {
        if usesWalkieTalkie(manifest: manifest) { return " · walkie-talkie (F5)" }
        var suffix = ""
        let silence = utteranceSilenceSeconds(manifest: manifest)
        if silence != defaultUtteranceSilenceSeconds {
            suffix += " · pause \(utteranceSilenceLabel(silence))"
        }
        return suffix
    }

    static func sendModeMenuItems(manifest: AgentSettingsManifest?) -> [TerminalCheckboxMenuItem<VoiceSendModeAction>] {
        return [
            TerminalCheckboxMenuItem(
                value: .pause,
                title: "After a pause",
                detail: "the utterance is sent after the silence you choose next, now \(utteranceSilenceLabel(utteranceSilenceSeconds(manifest: manifest))) (default)"
            ),
            TerminalCheckboxMenuItem(
                value: .walkieTalkie,
                title: "Walkie-talkie (F5)",
                detail: "hold F5 to interrupt reading and dictate; release to send (requires key-release support)"
            ),
            TerminalCheckboxMenuItem(
                value: .back,
                title: "Back",
                detail: "keep the current send mode"
            )
        ]
    }

    static func configureSendMode(
        manifest: AgentSettingsManifest?,
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        selectOne: VoiceSendModeSelector = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        },
        selectPause: VoiceOptionSelector = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        }
    ) -> AgentSettingsManifest? {
        let current: VoiceSendModeAction = usesWalkieTalkie(manifest: manifest) ? .walkieTalkie : .pause
        guard let action = selectOne(
            "\(sendModeMenuTitle): how voice mode decides that you finished speaking",
            sendModeMenuItems(manifest: manifest),
            current
        ) else {
            return manifest
        }
        switch action {
        case .back:
            return manifest
        case .pause:
            let current = utteranceSilenceSeconds(manifest: manifest)
            guard let pause = selectPause(
                "After a pause: silence after you stop speaking that sends the utterance",
                utteranceSilenceMenuItems(current: current),
                .value(current)
            ), case let .value(seconds) = pause else {
                return manifest
            }
            write("Send mode: after \(utteranceSilenceLabel(seconds)) of silence.\n\n")
            return manifestByUpdatingVoice(manifest) { voice in
                AgentVoiceSettingsManifest(
                    enabled: voice?.enabled ?? false,
                    macOSVoiceIdentifier: voice?.macOSVoiceIdentifier,
                    utteranceSilenceSeconds: seconds
                )
            }
        case .walkieTalkie:
            write("Send mode: hold F5 to talk, release to send.\n\n")
            return manifestByUpdatingVoice(manifest) { voice in
                AgentVoiceSettingsManifest(
                    enabled: voice?.enabled ?? false,
                    macOSVoiceIdentifier: voice?.macOSVoiceIdentifier,
                    utteranceSilenceSeconds: voice?.utteranceSilenceSeconds,
                    sendMode: .walkieTalkie
                )
            }
        }
    }

    /// The presets, plus a saved value that is not one of them, then Back.
    static func utteranceSilenceMenuItems(current: Int) -> [TerminalCheckboxMenuItem<VoiceOptionAction>] {
        let seconds = Set(utteranceSilencePresetSeconds + [current]).sorted()
        var items = seconds.map { value in
            TerminalCheckboxMenuItem(
                value: VoiceOptionAction.value(value),
                title: utteranceSilenceLabel(value),
                detail: value == defaultUtteranceSilenceSeconds ? "default" : ""
            )
        }
        items.append(TerminalCheckboxMenuItem(
            value: .back,
            title: "Back",
            detail: "keep the current send mode"
        ))
        return items
    }

    /// Replaces the voice settings, keeping every other setting. An unchanged
    /// result returns `manifest` as is.
    static func manifestByUpdatingVoice(
        _ manifest: AgentSettingsManifest?,
        _ update: (AgentVoiceSettingsManifest?) -> AgentVoiceSettingsManifest?
    ) -> AgentSettingsManifest? {
        let updated = update(manifest?.voice)
        // Settings with nothing to store are absent, as the manifest keeps them.
        let voice = updated?.isEmpty == false ? updated : nil
        guard voice != manifest?.voice else {
            return manifest
        }
        return AgentSettingsManifest(
            version: manifest?.version ?? AgentSettingsManifest.currentVersion,
            providers: manifest?.providers ?? [],
            models: manifest?.models ?? [],
            selectedModelID: manifest?.selectedModelID,
            selectedThinkingSelection: manifest?.selectedThinkingSelection,
            telegram: manifest?.telegram,
            voice: voice,
            remoteAPIKeysByProviderID: manifest?.remoteAPIKeysByProviderID ?? [:],
            localExecAllowedCommands: manifest?.localExecAllowedCommands ?? [],
            chatGPTSubscriptionCredentials: manifest?.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: manifest?.anthropicSubscriptionCredentials,
            responseLanguage: manifest?.responseLanguage,
            memoryEmbedding: manifest?.memoryEmbedding
        )
    }
}
