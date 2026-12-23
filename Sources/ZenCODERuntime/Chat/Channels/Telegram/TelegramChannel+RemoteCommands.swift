//
//  TelegramChannel+RemoteCommands.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension TelegramChannel {
    // MARK: - Remote commands

    /// Answers the remote `command` in the chat on `lease`: `/start`,
    /// `/help`, `/status`, `/changes` and `/undo` with their text, `/chat`
    /// with the mention picker sent to `chatID`, `/sessions`, `/models`,
    /// `/think` and `/agents` with their selection menu, and `/diff` with the
    /// session's diff. The one dispatcher of the remote commands: the
    /// ingress while the session generates
    /// (``remoteCommandWhileGenerating(in:)``), the ingress before the queue
    /// (``remoteCommandBeforeTheQueue(in:)``), and ``lineAction(for:lease:)``
    /// each decide which commands they run.
    func runRemoteCommand(
        _ command: TerminalTelegramRemoteCommand,
        lease: TerminalTelegramRouteLease,
        chatID: Int64
    ) async {
        switch command {
        case .start:
            await sendSystemMessageIfLinked(alreadyLinkedText, lease: lease)
        case .help:
            await sendSystemMessageIfLinked(remoteHelpText(), lease: lease)
        case .status:
            await sendSystemMessageIfLinked(remoteStatusText(), lease: lease)
        case .chat:
            await handleMentionPickerRequest(chatID: chatID, lease: lease)
        case .sessions:
            await handleSessionsMenuRequest(lease: lease)
        case .models:
            await handleModelsMenuRequest(lease: lease)
        case .think:
            await handleThinkMenuRequest(lease: lease)
        case .agents:
            await handleAgentsMenuRequest(lease: lease)
        case .changes:
            await sendSystemMessageIfLinked(remoteChangesText(), lease: lease)
        case .undo:
            await sendSystemMessageIfLinked(undoText, lease: lease)
        case .diff:
            await handleDiffRequest(lease: lease)
        }
    }

    // MARK: - Support

    /// A menu selection is delivered by Telegram as a bare message. Asks for
    /// the missing argument with a receipt-backed ForceReply, then accepts
    /// only a reply to that exact receipt on its original route.
    func requestCommandArgument(
        _ command: String, chatID: Int64, lease: TerminalTelegramRouteLease
    ) async {
        let prompt: String
        if command == "/plan" {
            prompt = "Enter the goal or subcommand for /plan (save, load, list, delete, status, approve, clear). Reply to this message; it will not be treated as a normal prompt."
        } else {
            prompt = "Enter the argument for \(command). Reply to this message; it will not be treated as a normal prompt."
        }
        let receipt = await sendReplyMarkupMessage(
            prompt, to: chatID, replyMarkup: .forceReply, lease: lease
        )
        guard let receipt else { return }
        // One unanswered command per route bounds this ledger even if an
        // operator repeatedly opens a parameterized menu command.
        commandReplyBindings = commandReplyBindings.filter { $0.value.lease != lease }
        commandReplyBindings[.init(chatID: chatID, receiptMessageID: receipt)] =
            TerminalTelegramCommandReplyBinding(command: command, chatID: chatID, lease: lease)
    }

    /// The command a reply to a ForceReply receipt completes, consuming the
    /// receipt, or `nil` when `message` answers no receipt of its route.
    func consumeCommandArgumentReply(
        from message: TerminalTelegramIncomingMessage,
        lease: TerminalTelegramRouteLease
    ) -> String? {
        guard let receipt = message.replyToMessageID,
              let binding = commandReplyBindings[
                  .init(chatID: message.chatID, receiptMessageID: receipt)
              ],
              binding.chatID == message.chatID,
              binding.lease == lease,
              let argument = message.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !argument.isEmpty else {
            return nil
        }
        commandReplyBindings.removeValue(
            forKey: .init(chatID: message.chatID, receiptMessageID: receipt)
        )
        return "\(binding.command) \(argument)"
    }
}
