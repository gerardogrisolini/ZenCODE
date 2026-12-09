//
//  ZenCODESetupRunner+Telegram.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODESetupRunner {
    static func configureTelegram(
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
            voice: voiceSettings(for: telegram, existing: manifest.voice),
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
    /// frameworks, Linux with the sherpa-onnx files of `zen --setup` > Voice mode.
    /// Keep it absent whenever Telegram is not active so disabling Telegram
    /// cannot leave voice enabled. The language follows the response language.
    /// The reading voice and the options chosen in `zen --setup` > Voice mode
    /// belong to terminal voice mode, so they survive either way (and on
    /// Linux, where the reading voice is inert).
    static func voiceSettings(
        for telegram: AgentTelegramSettingsManifest?,
        existing: AgentVoiceSettingsManifest? = nil
    ) -> AgentVoiceSettingsManifest? {
        let settings = AgentVoiceSettingsManifest(
            enabled: telegram?.isEnabled == true,
            macOSVoiceIdentifier: existing?.macOSVoiceIdentifier,
            utteranceSilenceSeconds: existing?.utteranceSilenceSeconds,
            sendMode: existing?.sendMode,
            sendKeyword: existing?.sendKeyword
        )
        return settings.isEmpty ? nil : settings
    }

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
