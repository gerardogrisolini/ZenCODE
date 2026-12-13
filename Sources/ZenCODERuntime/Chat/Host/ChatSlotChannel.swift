//
//  ChatSlotChannel.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/11/26.
//

import Foundation

/// The channel that drives a slot: the one whose input runs the session's
/// turns and commands, whose presenter receives the session's output, and
/// whose host answers the controller's questions.
///
/// A slot is driven by the channel that opened it (``primary``) until
/// `/telegram on` hands it to the linked Telegram chat (``telegram``), and
/// back with `/telegram off` (see ``ChatSessionHost/activateTelegram(in:)``).
/// There is no mirror: one channel drives the slot at a time, the other one
/// is dormant and accepts only what takes the slot back, plus the commands
/// of its own that the channel asks to keep
/// (``ChatSessionHost/admitLine(_:in:dormantCommands:)``).
public enum ChatSlotChannel: Sendable, Equatable {
    /// The channel that opened the slot: the terminal, an ACP session, a
    /// window of a host app, or the silent startup channel of
    /// `zen --telegram`, which hands the slot to Telegram at once.
    case primary
    /// The linked Telegram chat, through the slot's ``TelegramChannel``.
    case telegram
}

/// What a dormant channel may do with a line (see
/// ``ChatSessionHost/admitLine(_:in:dormantCommands:)``).
public enum ChatSlotAdmission: Sendable, Equatable {
    /// The channel drives the slot, or the line is one a dormant channel may
    /// run: `/telegram` and `/telegram off` always, and the commands the
    /// channel asked to keep (``DormantCommands``).
    case admitted
    /// Another channel drives the slot: the channel answers `text` instead of
    /// running the line, and runs nothing.
    case refused(String)

    /// The text a dormant channel answers, with the prefix and the trailing
    /// newline of the terminal's system messages.
    public static let dormantRefusalText =
        "ZenCODE: this session is driven from Telegram. Use /telegram off to take it back.\n"

    /// The commands of its own that a channel runs while it is dormant, which
    /// the channel asks for in ``ChatSessionHost/admitLine(_:in:dormantCommands:)``.
    /// `/telegram` and `/telegram off` are not among them: they take the slot
    /// back, so every channel runs them.
    public struct DormantCommands: OptionSet, Sendable, Hashable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// `/exit`, for a channel that ends its own session with it (the
        /// terminal and a host app window). A channel with no `/exit` command
        /// of its own (ACP) leaves it out, so the line is refused instead of
        /// reaching the model as a prompt.
        public static let exit = DormantCommands(rawValue: 1 << 0)
        /// `/artifacts` and `/memory`, with any argument
        /// (``ChatSlotAdmission/isBrowsingCommand(_:)``): they only browse what
        /// the session holds (the changed files, the project memory), so a
        /// channel that opens them without driving the slot may keep them.
        public static let browsing = DormantCommands(rawValue: 1 << 1)
    }

    /// Whether a dormant channel that keeps `dormantCommands` may run `line`:
    /// the one rule of the dormant channel, which every other function of this
    /// type reads. `/telegram` and `/telegram off` are always allowed, as the
    /// lines that take the slot back; `/exit` only with
    /// ``DormantCommands/exit``, and `/artifacts` and `/memory` only with
    /// ``DormantCommands/browsing``. The rule is strict: the line is trimmed
    /// and compared in lowercase, so `/exit now` and `/telegram on` are not
    /// allowed (the browsing commands take any argument,
    /// ``isBrowsingCommand(_:)``).
    nonisolated static func isAllowedWhileDormant(
        _ line: String,
        dormantCommands: DormantCommands
    ) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "/telegram", "/telegram off":
            return true
        case "/exit":
            return dormantCommands.contains(.exit)
        default:
            return dormantCommands.contains(.browsing) && isBrowsingCommand(line)
        }
    }

    /// Whether `line` names `/artifacts` or `/memory`, with any argument: the
    /// command token is the first word of the trimmed line, compared in
    /// lowercase as ``isAllowedWhileDormant(_:dormantCommands:)`` does, so
    /// `/memoryx` is not one.
    nonisolated static func isBrowsingCommand(_ line: String) -> Bool {
        switch ChatCommandRegistry.commandToken(from: line)?.lowercased() {
        case "/artifacts", "/memory":
            return true
        default:
            return false
        }
    }

    /// What a dormant channel that keeps `dormantCommands` does with `line`:
    /// ``admitted`` for the lines of
    /// ``isAllowedWhileDormant(_:dormantCommands:)``, otherwise
    /// ``refused(_:)`` with ``dormantRefusalText``.
    nonisolated static func dormantAdmission(
        of line: String,
        dormantCommands: DormantCommands
    ) -> ChatSlotAdmission {
        isAllowedWhileDormant(line, dormantCommands: dormantCommands)
            ? .admitted
            : .refused(dormantRefusalText)
    }
}

/// How a turn run on a slot ended, as the channel that ran it reports it to
/// the channel that drives the slot when it ends
/// (``ChatSessionHost/presentTurnEnding(_:in:)``): a turn may move from one
/// channel to the other while it runs, so its ending is presented by whoever
/// drives the slot then, not by whoever started it.
package struct ChatTurnEnding: Sendable {
    package enum Outcome: Sendable {
        /// The turn completed with `response`, the runtime's final response.
        case completed(DirectAgentResponse)
        /// The turn failed with this operator-facing message.
        case failed(String)
        /// The operator stopped the turn.
        case cancelled
    }

    package let outcome: Outcome
    package let fileChangeSummary: TurnFileChangeSummary?
    /// The approved plan the turn completed, if any.
    package let automaticallyCompletedPlan: TerminalSessionPlan?

    package init(
        outcome: Outcome,
        fileChangeSummary: TurnFileChangeSummary? = nil,
        automaticallyCompletedPlan: TerminalSessionPlan? = nil
    ) {
        self.outcome = outcome
        self.fileChangeSummary = fileChangeSummary
        self.automaticallyCompletedPlan = automaticallyCompletedPlan
    }

    /// The ending of a turn that returned `result`.
    init(result: ChatTurnResult) {
        self.init(
            outcome: .completed(result.response),
            fileChangeSummary: result.fileChangeSummary,
            automaticallyCompletedPlan: result.automaticallyCompletedPlan
        )
    }

    /// The ending of a turn that threw `error`: a cancellation, or a failure
    /// with the error's description.
    init(error: Error) {
        let failure = error as? ChatTurnFailure
        let underlying = failure?.underlying ?? error
        self.init(
            outcome: underlying is CancellationError
                ? .cancelled
                : .failed(underlying.localizedDescription),
            fileChangeSummary: failure?.fileChangeSummary
        )
    }
}

/// A turn that moves from one channel of the slot to the other while it
/// runs (see ``ChatSlotChannelPresenter/turnDidMoveToChannel(_:)``).
package struct ChatMovedTurn: Sendable {
    /// The request the turn started with.
    package let request: ChatTurnRequest
    /// The assistant text of the block streaming now, which the new channel
    /// did not see begin; blank when nothing streamed yet.
    let liveAssistantText: String
    /// The reasoning of the block streaming now; blank when none.
    let liveThought: String
}

/// What the channel that takes a slot back catches up with: the log entries
/// it did not see while the other channel drove the slot (see
/// ``ChatSessionHost/deactivateTelegram(in:presentingCatchUp:)``).
public struct ChatTelegramCatchUp: Sendable, Equatable {
    /// The id of the session the entries belong to.
    public let sessionID: String
    /// The entries, oldest first: every entry with a sequence greater than
    /// the last one the channel saw, or the whole log of the incarnation when
    /// it changed meanwhile.
    public let entries: [ChatTurnEntry]
    /// The assistant text of the block still streaming when the channel took
    /// the slot back, which is not in the log yet; blank when none.
    public let liveAssistantText: String
    /// `true` when the slot runs another incarnation than the one the channel
    /// handed over (`/sessions new` or `/sessions load` ran meanwhile): the
    /// entries are the whole log of the new session.
    public let incarnationChanged: Bool
    /// `true` when entries older than the first retained one were dropped by
    /// the log's bound, so the catch-up does not start where the channel left:
    /// entries after the last one the channel saw or, when the incarnation
    /// changed, entries of the new incarnation's log since its first one.
    public let omittedOlderEntries: Bool

    public init(
        sessionID: String,
        entries: [ChatTurnEntry],
        liveAssistantText: String = "",
        incarnationChanged: Bool,
        omittedOlderEntries: Bool
    ) {
        self.sessionID = sessionID
        self.entries = entries
        self.liveAssistantText = liveAssistantText
        self.incarnationChanged = incarnationChanged
        self.omittedOlderEntries = omittedOlderEntries
    }

    /// `true` when there is nothing to catch up with.
    public var isEmpty: Bool {
        entries.isEmpty && liveAssistantText.isEmpty && !incarnationChanged
    }
}

/// The presenter of a channel that can drive a slot: besides the turn
/// output every ``ChatSessionPresenter`` receives, it is told when a turn
/// started by the other channel moves onto it, and presents the ending of a
/// turn whichever channel ran it. The slot's presenter
/// (``ChatSlotPresenter``) calls these on the channel that drives the slot.
@ChatSessionActor
package protocol ChatSlotChannelPresenter: ChatSessionPresenter {
    /// A turn that started while the other channel drove the slot continues
    /// on this channel from now on: the channel prepares to present the rest
    /// of it (its streaming state, its progress), knowing that `turn` already
    /// streamed `liveAssistantText`.
    func turnDidMoveToChannel(_ turn: ChatMovedTurn) async

    /// A turn run on the slot ended as `ending` says; the channel presents
    /// the ending as it presents the end of its own turns.
    func presentTurnEnding(_ ending: ChatTurnEnding) async
}
