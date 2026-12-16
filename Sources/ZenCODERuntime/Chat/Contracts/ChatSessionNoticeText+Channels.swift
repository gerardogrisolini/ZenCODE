//
//  ChatSessionNoticeText+Channels.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Texts that more than one channel shows for the same situation: `/telegram`
//  and the full prompt queue. Unlike the rest of ``ChatSessionNoticeText``
//  they carry no trailing newline, because Telegram sends them as messages
//  and the terminal writes them as lines: each channel adds its own ending.
//

extension ChatSessionNoticeText {
    // MARK: - /telegram

    /// The answer to `/telegram` with an argument other than `on` or `off`.
    public static let telegramUsageText = "Usage: /telegram [on|off]"

    /// The status line shown once Telegram drives the session.
    public static let telegramDrivingStatusText =
        "Session driven from Telegram. Type /telegram off to take it back."

    // MARK: - Prompt queue

    /// The answer to a prompt the full queue refuses. While a prompt runs the
    /// operator waits for it to finish; with no prompt running the queued
    /// prompts are about to start.
    public static func promptQueueFullText(isPromptRunning: Bool) -> String {
        isPromptRunning
            ? "ZenCODE: prompt queue is full; wait for the current prompt to finish."
            : "ZenCODE: prompt queue is full; wait for a queued prompt to start."
    }

    /// The answer of the Telegram channel to a transcribed voice note the full
    /// queue refuses.
    static let telegramVoicePromptQueueFullText =
        "ZenCODE: prompt queue is full; voice prompt was not queued."

    /// The answer of the Telegram channel to a message the full queue refuses;
    /// `kind` names what was not queued (`prompt`, `voice note`, …).
    static func telegramPromptQueueFullText(kind: String) -> String {
        "ZenCODE is busy and the prompt queue is full. Your \(kind) was not queued; "
            + "try again after a running prompt completes."
    }
}
