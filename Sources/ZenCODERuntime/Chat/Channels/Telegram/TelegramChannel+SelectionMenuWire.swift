//
//  TelegramChannel+SelectionMenuWire.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 05/11/26.
//

import Foundation

extension TelegramChannel {
    // MARK: - Wire

    /// Sends `menu` to the chat on `lease`.
    func sendSelectionMenu(_ menu: TelegramSelectionMenu, lease: TerminalTelegramRouteLease) async {
        _ = await sendReplyMarkupMessage(
            menu.text, to: lease.key.chatID, replyMarkup: menu.replyMarkup, lease: lease
        )
    }

    /// Tells the chat on `lease` that the menu of `/command` is out of date.
    func sendSelectionMenuOutOfDate(command: String, lease: TerminalTelegramRouteLease) async {
        await sendSystemMessageIfLinked(Self.selectionMenuOutOfDateText(command: command), lease: lease)
    }

    /// Replaces the keyboard of the message `messageID` with `markup`, or
    /// removes it (`nil`), best effort: a failed edit (the message is gone,
    /// or unchanged) changes nothing else.
    func editSelectionMenuKeyboard(
        _ markup: TerminalTelegramReplyMarkup?,
        chatID: Int64,
        messageID: Int,
        lease: TerminalTelegramRouteLease
    ) async {
        guard let fence = wireFence(for: lease) else { return }
        try? await controlService.editMessageReplyMarkup(
            markup, chatID: chatID, messageID: messageID, fence: fence
        )
    }

    /// The text of `notice` as the chat shows it, without the trailing
    /// newline the terminal writes.
    nonisolated static func noticeText(_ notice: ChatSessionNotice) -> String {
        ChatSessionNoticeText.text(for: notice).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
