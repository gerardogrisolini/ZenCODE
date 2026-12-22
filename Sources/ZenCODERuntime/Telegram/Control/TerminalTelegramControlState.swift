//
//  TerminalTelegramControlState.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 07/06/26.
//

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TerminalTelegramControlState: Equatable, Sendable {
    public var isConfigured: Bool
    public var isActive: Bool
    public var statusText: String
    public var botUsername: String?
    /// Last send/other operation error. Inbound polling and command-menu
    /// failures have their own fields and never write here.
    public var lastError: String?
    public var lastMessagePreview: String?
    /// Epoch emitted by the active service lifecycle and captured by every
    /// production wire fence. It changes on every successful start.
    public var wireLifecycleEpoch: UUID?
    /// Current inbound long-poll failure (bot token redacted). Set and cleared
    /// only by the dispatcher's poll status: `nil` once a poll succeeds again.
    public var pollError: String?
    /// Last command-menu (`setMyCommands`) publication failure. Cleared by a
    /// later successful publication and on start/stop.
    public var commandMenuError: String?
    /// Whether the bot has Threaded mode (private-chat topics, Bot API 9.3)
    /// enabled, as reported by `getMe` in the last successful `start()`. `nil`
    /// before the first start or when Telegram omits the flag. Like
    /// `botUsername` it survives `stop()` and the next `start()` overwrites it.
    public var hasTopicsEnabled: Bool?
    /// The bot's `id`, as reported by `getMe` in the last successful
    /// `start()`. `nil` before the first start. Like `botUsername` it survives
    /// `stop()` and the next `start()` overwrites it.
    public var botID: Int64?

    public init(
        isConfigured: Bool,
        isActive: Bool,
        statusText: String,
        botUsername: String?,
        lastError: String?,
        lastMessagePreview: String?,
        wireLifecycleEpoch: UUID? = nil,
        pollError: String? = nil,
        commandMenuError: String? = nil,
        hasTopicsEnabled: Bool? = nil,
        botID: Int64? = nil
    ) {
        self.isConfigured = isConfigured
        self.isActive = isActive
        self.statusText = statusText
        self.botUsername = botUsername
        self.lastError = lastError
        self.lastMessagePreview = lastMessagePreview
        self.wireLifecycleEpoch = wireLifecycleEpoch
        self.pollError = pollError
        self.commandMenuError = commandMenuError
        self.hasTopicsEnabled = hasTopicsEnabled
        self.botID = botID
    }

    public static func inactive(
        settings: AgentTelegramSettingsManifest? = AgentSettingsManifestStore.load()?.telegram
    ) -> Self {
        let isConfigured = settings?.isEnabled == true
        return Self(
            isConfigured: isConfigured,
            isActive: false,
            statusText: isConfigured ? "Configured" : "Not configured",
            botUsername: nil,
            lastError: nil,
            lastMessagePreview: nil,
            wireLifecycleEpoch: nil,
            pollError: nil,
            commandMenuError: nil
        )
    }
}
