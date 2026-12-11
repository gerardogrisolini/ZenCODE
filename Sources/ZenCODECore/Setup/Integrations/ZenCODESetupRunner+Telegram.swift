//
//  ZenCODESetupRunner+Telegram.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization
import ToolCore
import ZenCODERuntime

// The "Telegram remote control" setup section. Voice messages sent to the
// paired chat are transcribed on this machine: macOS uses Apple speech
// recognition and needs no download; Linux uses the pinned sherpa-onnx files,
// which this section downloads (and repairs). Setup deletes them when it
// finishes with Telegram remote control disabled. Like Data management, a
// download acts immediately: nothing of it is staged in the settings manifest,
// and cancelling setup does not undo it.
extension ZenCODESetupRunner {
    /// What the Linux section offers.
    enum TelegramSetupAction: Hashable {
        case remoteControl
        case downloadVoiceMessageFiles
        case back
    }

    /// Written on macOS before the first question of the section.
    static let macOSVoiceMessagesNotice =
        "Voice messages sent to the paired chat are transcribed on this Mac with Apple speech recognition: nothing to download.\n"

    static func configureTelegram(
        in manifest: AgentSettingsManifest
    ) async throws -> AgentSettingsManifest {
        #if os(Linux)
        return try await configureTelegramWithVoiceMessageFiles(in: manifest)
        #else
        #if os(macOS)
        AgentOutput.standardError.writeString(macOSVoiceMessagesNotice)
        #endif
        return try await configureTelegramRemoteControl(in: manifest)
        #endif
    }

    /// The remote-control questions: Telegram on or off, the bot token and
    /// the pairing. Returns `manifest` with Telegram and voice-message
    /// transcription staged.
    static func configureTelegramRemoteControl(
        in manifest: AgentSettingsManifest
    ) async throws -> AgentSettingsManifest {
        let telegram = try await promptTelegramSettings(existingSettings: manifest.telegram)
        return AgentSettingsManifest(
            version: manifest.version,
            providers: manifest.providers,
            models: manifest.models,
            selectedModelID: manifest.selectedModelID,
            selectedThinkingSelection: manifest.selectedThinkingSelection,
            telegram: telegram,
            voice: voiceSettings(for: telegram),
            remoteAPIKeysByProviderID: manifest.remoteAPIKeysByProviderID,
            localExecAllowedCommands: manifest.localExecAllowedCommands,
            chatGPTSubscriptionCredentials: manifest.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: manifest.anthropicSubscriptionCredentials,
            responseLanguage: manifest.responseLanguage,
            memoryEmbedding: manifest.memoryEmbedding,
            usageStatisticsEnabled: manifest.usageStatisticsEnabled,
            diagnosticLogLevel: manifest.diagnosticLogLevel
        )
    }

    /// Voice-message transcription is a Telegram capability, on whenever
    /// Telegram is active: macOS transcribes with the system speech
    /// frameworks, Linux with the sherpa-onnx files of `zen --setup` >
    /// Telegram remote control. Kept absent whenever Telegram is not active,
    /// so disabling Telegram cannot leave voice enabled. The language follows
    /// the response language.
    static func voiceSettings(
        for telegram: AgentTelegramSettingsManifest?
    ) -> AgentVoiceSettingsManifest? {
        telegram?.isEnabled == true ? AgentVoiceSettingsManifest(enabled: true) : nil
    }

    // MARK: Main menu

    /// The detail of the section in the main setup menu: whether Telegram is
    /// enabled and, on Linux, the state of the voice-message files.
    static func telegramSetupDetail(
        manifest: AgentSettingsManifest?,
        installation: SherpaOnnxVoiceInstallation = .standard()
    ) -> String {
        let status = telegramStatusDetail(manifest?.telegram)
        #if os(Linux)
        return "\(status) · voice-message files: \(voiceMessageFilesStatus(installation: installation))"
        #else
        return status
        #endif
    }

    static func telegramStatusDetail(_ telegram: AgentTelegramSettingsManifest?) -> String {
        telegram?.isEnabled == true ? "enabled" : "disabled"
    }

    /// Whether the voice-message files transcribe: every file is there and
    /// laid out as expected.
    static func voiceMessageFilesAreInstalled(installation: SherpaOnnxVoiceInstallation) -> Bool {
        if case .success = installation.transcriptionPaths() {
            return true
        }
        return false
    }

    /// `installed`; `incomplete download` when at least one of the
    /// transcription files is there but they do not transcribe (some are
    /// missing, or they are not laid out as expected); otherwise `not
    /// installed`, also when the folder holds only voices downloaded by earlier
    /// versions or this processor architecture has no prebuilt programs.
    static func voiceMessageFilesStatus(installation: SherpaOnnxVoiceInstallation) -> String {
        if voiceMessageFilesAreInstalled(installation: installation) {
            return "installed"
        }
        return installation.hasInstalledTranscriptionAssets ? "incomplete download" : "not installed"
    }

    // MARK: Linux section

    /// The Linux section: a menu with the remote control and the download of
    /// the voice-message files, shown again after each action until Back, or
    /// Esc, which is Back. Returns the manifest with what Remote control
    /// staged; Esc inside it, or on the download confirmation, returns to the
    /// menu with nothing changed. The download first deletes the voices and
    /// files of earlier versions that are no longer used, and repairs files
    /// that are damaged. `selectAction`, `configureRemoteControl`,
    /// `downloadFiles` and `write` replace the terminal interaction.
    static func configureTelegramWithVoiceMessageFiles(
        in initialManifest: AgentSettingsManifest,
        installation: SherpaOnnxVoiceInstallation = .standard(),
        selectAction: (
            String,
            [TerminalCheckboxMenuItem<TelegramSetupAction>],
            TelegramSetupAction
        ) -> TelegramSetupAction? = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        },
        configureRemoteControl: (AgentSettingsManifest) async throws -> AgentSettingsManifest = {
            try await configureTelegramRemoteControl(in: $0)
        },
        downloadFiles: (SherpaOnnxVoiceInstallation) async throws -> Void = {
            try await downloadVoiceMessageFiles(installation: $0)
        },
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) async throws -> AgentSettingsManifest {
        write(voiceMessageFilesIntroduction(installation: installation))
        var manifest = initialManifest
        var selected = TelegramSetupAction.remoteControl
        while true {
            let items = telegramMenuItems(manifest: manifest, installation: installation)
            guard let action = selectAction(SetupSection.telegram.title, items, selected) else {
                return manifest
            }
            selected = action
            switch action {
            case .back:
                return manifest
            case .remoteControl:
                if let updated = try await returningToMenuOnCancel(nil, {
                    try await configureRemoteControl(manifest)
                }) {
                    manifest = updated
                }
            case .downloadVoiceMessageFiles:
                try await returningToMenuOnCancel(nil, {
                    try await downloadFiles(installation)
                })
            }
        }
    }

    /// Where the files come from, where they are stored, when they are
    /// removed, and their state.
    static func voiceMessageFilesIntroduction(installation: SherpaOnnxVoiceInstallation) -> String {
        "\nVoice messages sent to the paired chat are transcribed on this machine with\n"
            + "sherpa-onnx (Parakeet, 25 European languages). The files are downloaded from\n"
            + "the sherpa-onnx GitHub releases, checked against pinned SHA-256 checksums, and\n"
            + "stored in:\n"
            + "\(installation.directoryURL.path)\n"
            + "The files are removed when setup finishes with Telegram remote control disabled.\n"
            + "Voice-message files: \(voiceMessageFilesStatus(installation: installation))\n\n"
    }

    /// Remote control, the download, then Back.
    static func telegramMenuItems(
        manifest: AgentSettingsManifest,
        installation: SherpaOnnxVoiceInstallation
    ) -> [TerminalCheckboxMenuItem<TelegramSetupAction>] {
        [
            TerminalCheckboxMenuItem(
                value: TelegramSetupAction.remoteControl,
                title: "Remote control",
                detail: telegramStatusDetail(manifest.telegram)
            ),
            TerminalCheckboxMenuItem(
                value: TelegramSetupAction.downloadVoiceMessageFiles,
                title: "Download voice-message files",
                detail: voiceMessageFilesDownloadDetail(installation: installation)
            ),
            TerminalCheckboxMenuItem(
                value: TelegramSetupAction.back,
                title: "Back",
                detail: "return to the main setup menu"
            )
        ]
    }

    /// What is left to download (the missing files and the damaged ones,
    /// which the download replaces), `installed` when there is nothing to
    /// download, `installed · files of earlier versions to remove` when the
    /// folder also holds voices or files that the download deletes, or that
    /// this processor architecture has no prebuilt programs.
    static func voiceMessageFilesDownloadDetail(installation: SherpaOnnxVoiceInstallation) -> String {
        guard let toDownload = installation.transcriptionAssetsToDownload() else {
            return "not available on this processor architecture"
        }
        guard toDownload.isEmpty else {
            return "\(megabytes(totalByteCount(of: toDownload))) to download"
        }
        return installation.hasUnusedFiles
            ? "installed · files of earlier versions to remove"
            : "installed"
    }

    /// First deletes the voices and files of earlier versions that are no
    /// longer used, whatever follows, then downloads the voice-message files
    /// that are missing or damaged after a confirmation: a damaged asset is
    /// downloaded again and replaces the copy on disk. Esc on the confirmation
    /// throws `ZenCODESetupError.cancelled` (the cleanup is already done); a
    /// failed download is written, not thrown, and installs nothing
    /// incomplete. When there is nothing to download, it only says that the
    /// files are installed.
    static func downloadVoiceMessageFiles(
        installation: SherpaOnnxVoiceInstallation,
        confirm: (String, Bool, String?) throws -> Bool = {
            try promptYesNo($0, defaultValue: $1, help: $2)
        },
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) async throws {
        let installer = SherpaOnnxVoiceInstaller(installation: installation)
        if installer.removeUnusedFiles() {
            write("Removed the voices and files of earlier versions that are no longer used.\n")
        }
        guard let toDownload = installation.transcriptionAssetsToDownload() else {
            write("\(SherpaOnnxVoiceInstallError.unsupportedArchitecture.localizedDescription)\n\n")
            return
        }
        guard !toDownload.isEmpty else {
            write("Voice-message files are already installed.\n\n")
            return
        }
        let list = toDownload.map { "\($0.title), \(megabytes($0.byteCount))" }
            .joined(separator: "; ")
        guard try confirm(
            "Download \(megabytes(totalByteCount(of: toDownload))) to transcribe Telegram voice messages?",
            true,
            "Downloads: \(list)."
        ) else {
            return
        }
        let printer = VoiceMessageFilesDownloadPrinter()
        do {
            try await installer.installTranscriptionAssets { step in
                printer.report(step)
            }
            printer.finish()
            write("Voice-message files are installed. Telegram voice messages are transcribed on this machine.\n\n")
        } catch {
            printer.finish()
            write(
                "Voice-message files download failed: \(error.localizedDescription)\n"
                    + "Nothing incomplete was installed; choose Download voice-message files again to retry.\n\n"
            )
        }
    }

    /// Run when setup finishes (never on Cancel): with Telegram remote control
    /// disabled in `manifest`, deletes the whole folder of the voice-message
    /// files if anything is in it, voices and files of earlier versions
    /// included, on every platform. It runs at each setup that completes with
    /// Telegram off, not only when Telegram goes from on to off. A failure is
    /// written and setup goes on. `installation` and `write` replace the
    /// support directory and the terminal.
    static func removeVoiceMessageFilesIfTelegramIsDisabled(
        in manifest: AgentSettingsManifest,
        installation: SherpaOnnxVoiceInstallation = .standard(),
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) {
        guard manifest.telegram?.isEnabled != true, installation.hasContents else {
            return
        }
        do {
            try SherpaOnnxVoiceInstaller(installation: installation).removeAll()
            write("Voice-message files removed: Telegram remote control is disabled.\n")
        } catch {
            write("Voice-message files could not be removed: \(error.localizedDescription)\n")
        }
    }

    static func totalByteCount(of assets: [SherpaOnnxAsset]) -> Int64 {
        assets.reduce(Int64(0)) { $0 + $1.byteCount }
    }

    static func megabytes(_ bytes: Int64) -> String {
        "\(max(1, Int((Double(bytes) / 1_000_000).rounded()))) MB"
    }

    // MARK: Remote control

    static func promptTelegramSettings(
        existingSettings: AgentTelegramSettingsManifest?,
        transport: any TelegramHTTPTransport = NIOTelegramHTTPTransport(),
        confirm: (String, Bool) throws -> Bool = {
            try ZenCODESetupRunner.promptYesNo($0, defaultValue: $1)
        },
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) async throws -> AgentTelegramSettingsManifest? {
        let shouldEnableTelegram = try confirm(
            "Enable Telegram remote control?",
            existingSettings?.isConfigured == true
        )
        guard shouldEnableTelegram else {
            return nil
        }

        let existingToken = existingSettings?.botToken?.nilIfBlank
        if existingSettings?.isEnabled == true {
            let shouldReplacePairing = try confirm(
                "Replace stored Telegram bot token and pairing?",
                false
            )
            if !shouldReplacePairing {
                await printStoredTelegramThreadedModeStatus(
                    botToken: existingToken,
                    transport: transport,
                    write: write
                )
                return existingSettings
            }
        }

        let token: String
        if let existingToken,
           try confirm("Use stored Telegram bot token for pairing?", true) {
            token = existingToken
        } else {
            printTelegramBotTokenGuide()
            token = try promptSecret(
                "Telegram bot token",
                allowEmpty: false
            )
        }

        return try await pairTelegram(botToken: token, transport: transport, write: write)
    }

    /// Status line for Telegram Threaded mode (Bot API 9.3 topics in the private
    /// chat), from `getMe().has_topics_enabled`. A bot that does not report the
    /// flag counts as disabled. The text carries no trailing newline.
    static func telegramThreadedModeStatus(hasTopicsEnabled: Bool?) -> String {
        if hasTopicsEnabled == true {
            return "Threaded mode: enabled — each ZenCODE session gets its own Telegram topic."
        }
        return "Threaded mode: disabled — all sessions share the chat. "
            + "To get one topic per session, open @BotFather › your bot › Bot Settings "
            + "and enable Threaded mode."
    }

    /// Best-effort Threaded-mode status for a pairing that setup keeps. It is a
    /// plain `getMe` with the stored token: no `deleteWebhook`, no pairing
    /// grant, no update offset and no file. Any failure (network, token,
    /// decoding) is ignored and prints nothing.
    static func printStoredTelegramThreadedModeStatus(
        botToken: String?,
        transport: any TelegramHTTPTransport = NIOTelegramHTTPTransport(),
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) async {
        guard let botToken = botToken?.nilIfBlank,
              let bot = try? await TerminalTelegramAPIClient(
                  token: botToken, transport: transport
              ).getMe() else {
            return
        }
        write("\(telegramThreadedModeStatus(hasTopicsEnabled: bot.hasTopicsEnabled))\n")
    }

    static func printTelegramBotTokenGuide() {
        AgentOutput.standardError.writeString(
            """
            \nTelegram bot setup:
              1. Open Telegram and start a chat with @BotFather.
              2. Send /newbot and follow the prompts for bot name and username.
              3. Copy the bot token returned by BotFather and paste it below.
              4. Setup will then show a pairing code to send to your bot.
              Keep the token private; it gives access to your bot.

            """
        )
    }

    static func pairTelegram(
        botToken: String,
        transport: any TelegramHTTPTransport = NIOTelegramHTTPTransport(),
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) async throws -> AgentTelegramSettingsManifest {
        let pairingService = TerminalTelegramPairingService(
            botToken: botToken, transport: transport
        )
        let bot = try await pairingService.prepare()
        write("\(telegramThreadedModeStatus(hasTopicsEnabled: bot.hasTopicsEnabled))\n")
        let botLabel = bot.username.map { "@\($0)" } ?? "your Telegram bot"

        // Deep-link grant: 128 bits of entropy, single use, 10-minute TTL.
        // Telegram delivers `/start <payload>` back to the bot, which consumes
        // the grant atomically. The payload doubles as the manual fallback
        // code for clients that cannot open links.
        let pairingDeadline = Date().addingTimeInterval(
            TerminalTelegramPairingGrant.timeToLive
        )
        let (payload, deepLink) = await pairingService.issuePairingDeepLink(
            botUsername: bot.username
        )

        var instructions = """
        Telegram pairing:
          Open this link to link your private chat:
        """
        if let deepLink {
            instructions += "\n    \(deepLink)\n"
        } else {
            instructions += "\n    (bot username unavailable)\n"
        }
        instructions += """
          Or send this code to \(botLabel) manually:
            \(payload)
          The code works once and expires in 10 minutes.
          Waiting for Telegram...

        """
        write(instructions)

        let linkedChat = try await pairingService.waitForPairing(
            code: payload, deadline: pairingDeadline
        )
        let title = linkedChat.chatTitle?.nilIfBlank ?? "chat \(linkedChat.chatID)"
        write("Telegram linked: \(title)\n")
        return AgentTelegramSettingsManifest(
            enabled: true,
            botToken: botToken,
            linkedChatID: linkedChat.chatID,
            linkedChatTitle: linkedChat.chatTitle,
            ownerUserID: linkedChat.userID,
            routes: [
                AgentTelegramRouteManifest(roomID: "default")
            ]
        )
    }

}

/// Prints the download progress of the voice-message files on one line per
/// file, updating at most once per percent.
final class VoiceMessageFilesDownloadPrinter: Sendable {
    private struct State {
        var currentFile: String?
        var lastPercent = -1
        var lineOpen = false
    }

    private let state = Mutex(State())

    func report(_ step: SherpaOnnxVoiceInstaller.Step) {
        let output: String? = state.withLock { state in
            switch step {
            case let .downloading(asset, received):
                let percent = asset.byteCount > 0 ? Int(received * 100 / asset.byteCount) : 100
                guard state.currentFile != asset.fileName || percent != state.lastPercent else {
                    return nil
                }
                state.currentFile = asset.fileName
                state.lastPercent = percent
                state.lineOpen = true
                return "\r  Downloading \(asset.title): \(percent)% of \(ZenCODESetupRunner.megabytes(asset.byteCount))"
            case let .unpacking(asset):
                let prefix = state.lineOpen ? "\n" : ""
                state.lineOpen = false
                return "\(prefix)  Unpacking \(asset.title)...\n"
            case let .installed(asset):
                let prefix = state.lineOpen ? "\n" : ""
                state.lineOpen = false
                state.currentFile = nil
                state.lastPercent = -1
                return "\(prefix)  Installed \(asset.title).\n"
            }
        }
        if let output {
            AgentOutput.standardError.writeString(output)
        }
    }

    func finish() {
        let lineOpen = state.withLock { state in
            defer { state.lineOpen = false }
            return state.lineOpen
        }
        if lineOpen {
            AgentOutput.standardError.writeString("\n")
        }
    }
}
