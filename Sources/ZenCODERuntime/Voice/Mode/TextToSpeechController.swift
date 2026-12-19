//
//  TextToSpeechController.swift
//  ZenCODE
//

import Foundation
import ToolCore

/// Output only. Send the answer over stdin, never through a shell or the process arguments.
actor TextToSpeechController: VoiceModeController {
    static func creation(callbacks: VoiceModeCallbacks) -> VoiceModeControllerCreation {
        #if os(macOS)
        let executable = "/usr/bin/say"
        let arguments: [String] = []
        #else
        let programs = ["espeak-ng", "espeak"].flatMap { name in
            ["/usr/bin", "/bin", "/usr/local/bin"].map { "\($0)/\(name)" }
        }
        guard let executable = programs.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            return .unavailable("ZenCODE: text-to-speech needs espeak-ng or espeak. Install one with your package manager.\n")
        }
        let language = VoiceLanguage.resolvedCode(manifest: AgentSettingsManifestStore.load())
        let arguments = ["--stdin", "-v", language]
        #endif
        return .ready(TextToSpeechController(callbacks: callbacks) { text in
            let result = try await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: executable), arguments: arguments, stdinData: Data(text.utf8)
            )
            return result.exitCode == 0
        })
    }

    private let callbacks: VoiceModeCallbacks
    private let speak: @Sendable (String) async throws -> Bool
    private var playback: Task<Void, Never>?
    private var pending: [String] = []
    private(set) var isActive = true
    private(set) var isPaused = false
    var isSpeaking: Bool { playback != nil }

    init(callbacks: VoiceModeCallbacks, speak: @escaping @Sendable (String) async throws -> Bool) {
        self.callbacks = callbacks
        self.speak = speak
    }

    func start() async {
        guard isActive else { return }
        await callbacks.systemMessage("Voice: text-to-speech on. Assistant messages will be read aloud; the microphone is off.\n")
    }

    func read(_ answer: String) async {
        guard isActive, !isPaused, let text = answer.nilIfBlank else { return }
        if isSpeaking {
            pending.append(text)
            return
        }
        play(text)
        await callbacks.speakingChanged(true)
    }

    private func play(_ text: String) {
        playback = Task(name: "ZenCODE.voice-read") { [weak self, speak] in
            guard !Task.isCancelled else { return }
            let success = try? await speak(text)
            await self?.finished(success: success == true)
        }
    }

    private func finished(success: Bool) async {
        // A cancelled reader may have been replaced by the next answer.
        guard !Task.isCancelled else { return }
        if success, !pending.isEmpty {
            play(pending.removeFirst())
            return
        }
        pending.removeAll()
        playback = nil
        if !success { isActive = false }
        await callbacks.speakingChanged(false)
        if !success { await callbacks.failureMessage("ZenCODE: text-to-speech playback failed.\n") }
    }

    func interruptPlayback() async {
        guard let playback else { return }
        pending.removeAll()
        self.playback = nil
        playback.cancel()
        await callbacks.speakingChanged(false)
    }

    func setPaused(_ paused: Bool) async -> Bool {
        guard isPaused != paused else { return false }
        isPaused = paused
        if paused { await interruptPlayback() }
        return true
    }

    func stop() async {
        isActive = false
        await interruptPlayback()
    }
}
