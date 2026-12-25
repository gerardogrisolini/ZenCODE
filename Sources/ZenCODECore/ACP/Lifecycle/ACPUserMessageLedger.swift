//
//  ACPUserMessageLedger.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ZenCODERuntime

/// The user messages a session inserted for ACP v2 prompts: the id each
/// `session/prompt` was answered with, and the idempotency key it carried.
///
/// ACP v2 asks that a retained message replays with the id its prompt was
/// answered with, and that its key is recognized for as long as the message is
/// retained, also after a restart. The runtime's history knows neither, so the
/// ledger pairs them with the messages of the history by the text the model
/// received, from the last message backwards: a compaction drops the oldest
/// ones. A wrong id is worse than none, so a message the ledger is not sure of
/// gets none.
///
/// Every `conversation` it takes is the history **without** the leading dynamic
/// context (`AgentRuntimeDynamicContext.separating(from:).history`), the one a
/// saved session keeps as its `history`.
///
/// The caller inserts a message, sets the text the model receives once it is
/// known, and calls ``dropUnretained(from:)`` when the turn has ended. Until
/// then the message is in flight: the history may not hold it yet.
///
/// Keys are never written to a log or to the wire.
struct ACPUserMessageLedger: Sendable {
    /// One inserted message.
    struct Entry: Equatable, Sendable {
        let messageID: String
        let idempotencyKey: String?
        /// The prompt the model received, trimmed; `nil` for a message the
        /// history does not keep, such as a command answered at once.
        var modelPrompt: String?
        /// Where the message was when it was last found in the history.
        fileprivate var anchor: Anchor?
    }

    /// Where a message was found: a later one can only be lower, since a
    /// compaction only drops messages from the front, and it is followed by the
    /// same reply, which a later message with the same text is not.
    fileprivate struct Anchor: Equatable, Sendable {
        /// Position among the user messages of the conversation.
        let userPosition: Int
        /// The message that followed it, if any.
        let reply: AgentRuntimeMessage?

        func isFollowed(by message: AgentRuntimeMessage?) -> Bool {
            guard let reply else {
                // It was the last message: only a new prompt may follow it now.
                return message == nil || message?.role == .user
            }
            guard let message else {
                return false
            }
            return ACPUserMessageLedger.isSameReply(message, reply)
        }
    }

    /// A user message of a conversation.
    private struct Prompt {
        /// Index in the conversation.
        let index: Int
        let text: String
        let reply: AgentRuntimeMessage?
    }

    private(set) var entries: [Entry] = []
    /// The last message a turn inserted, until that turn has ended.
    private var inFlightMessageID: String?
    /// The user messages no entry accounted for when the last turn ended, such
    /// as another channel's: the message in flight is none of them.
    private var unclaimed: [Prompt] = []

    init() {}

    /// The ledger of a session restored from a saved one. The saved positions
    /// are the source: each entry takes the text of the user message its record
    /// points at in `conversation`. A record pointing outside the conversation
    /// or at another kind of message is dropped, and so are all the records
    /// sharing a position or an id.
    init(restoring records: [TerminalSavedUserMessage]?, conversation: [AgentRuntimeMessage]) {
        let records = records ?? []
        let prompts = Self.prompts(in: conversation)
        let positions = Dictionary(records.map { ($0.position, 1) }, uniquingKeysWith: +)
        let messageIDs = Dictionary(records.map { ($0.messageID, 1) }, uniquingKeysWith: +)
        entries = records
            .filter { positions[$0.position] == 1 && messageIDs[$0.messageID] == 1 }
            .sorted { $0.position < $1.position }
            .compactMap { record in
                guard let userPosition = prompts.firstIndex(where: { $0.index == record.position }) else {
                    return nil
                }
                let prompt = prompts[userPosition]
                return Entry(
                    messageID: record.messageID,
                    idempotencyKey: record.idempotencyKey,
                    modelPrompt: prompt.text,
                    anchor: Anchor(userPosition: userPosition, reply: prompt.reply)
                )
            }
        unclaimed = Self.prompts(prompts, without: entries.compactMap { $0.anchor?.userPosition })
    }

    /// Records the message a prompt inserted. It is the one in flight from now
    /// on: prompts run one at a time.
    mutating func insert(messageID: String, idempotencyKey: String?) {
        entries.append(Entry(messageID: messageID, idempotencyKey: idempotencyKey))
        inFlightMessageID = messageID
    }

    /// Records the key of an inserted message that is no turn's, because it went
    /// to a sub-agent: the history never holds it, and the message in flight,
    /// that of the turn that may be running, stays the same.
    mutating func insertOutsideTurns(messageID: String, idempotencyKey: String?) {
        guard idempotencyKey != nil else { return }
        entries.append(Entry(messageID: messageID, idempotencyKey: idempotencyKey))
    }

    /// Makes `messageID`, a message inserted outside the turns, the one in
    /// flight: a turn of its own records it, after whatever ran meanwhile.
    mutating func beginTurn(messageID: String) {
        let entry = entries.lastIndex { $0.messageID == messageID }.map { entries.remove(at: $0) }
        entries.append(entry ?? Entry(messageID: messageID, idempotencyKey: nil))
        inFlightMessageID = messageID
    }

    /// Records the text the model receives for the message `messageID`, as it
    /// is passed to the runtime.
    mutating func setModelPrompt(_ prompt: String, forMessageID messageID: String) {
        guard let index = entries.lastIndex(where: { $0.messageID == messageID }) else {
            return
        }
        entries[index].modelPrompt = Self.normalized(prompt)
    }

    /// The id of the message inserted with `key`, if any.
    func messageID(forIdempotencyKey key: String) -> String? {
        entries.last { $0.idempotencyKey == key }?.messageID
    }

    /// The ids of the messages `conversation` holds, by position among its user
    /// messages (0 is the first).
    func messageIDsByUserPosition(in conversation: [AgentRuntimeMessage]) -> [Int: String] {
        pairing(with: Self.prompts(in: conversation)).mapValues { entries[$0].messageID }
    }

    /// What a saved session keeps of the ledger beside `conversation`, in
    /// conversation order; `nil` when none of its messages was inserted by a
    /// prompt.
    func savedRecords(for conversation: [AgentRuntimeMessage]) -> [TerminalSavedUserMessage]? {
        let prompts = Self.prompts(in: conversation)
        let records = pairing(with: prompts)
            .sorted { $0.key < $1.key }
            .map { userPosition, entry in
                TerminalSavedUserMessage(
                    position: prompts[userPosition].index,
                    messageID: entries[entry].messageID,
                    idempotencyKey: entries[entry].idempotencyKey
                )
            }
        return records.isEmpty ? nil : records
    }

    /// Ends the turn of the message in flight and remembers where every message
    /// of `conversation` is. A message it does not hold — compacted away, or
    /// never recorded by a turn that ended early — is not paired again; its key
    /// stays recognized for as long as the session is active, so that a retry
    /// never inserts a second message. Call it only once the history of the
    /// turn is complete.
    mutating func dropUnretained(from conversation: [AgentRuntimeMessage]) {
        let prompts = Self.prompts(in: conversation)
        let found = Dictionary(
            uniqueKeysWithValues: pairing(with: prompts).map { ($0.value, $0.key) }
        )
        for index in entries.indices {
            guard let userPosition = found[index] else {
                entries[index].modelPrompt = nil
                entries[index].anchor = nil
                continue
            }
            entries[index].anchor = Anchor(userPosition: userPosition, reply: prompts[userPosition].reply)
        }
        // Without a message and without a key there is nothing left to remember.
        entries.removeAll { $0.modelPrompt == nil && $0.idempotencyKey == nil }
        unclaimed = Self.prompts(prompts, without: found.values)
        inFlightMessageID = nil
    }

    /// The entry of each user message the ledger knows: index in ``entries`` by
    /// position in `prompts`.
    ///
    /// The message in flight takes one only when the conversation holds a
    /// message with its text that no earlier entry accounts for: otherwise a
    /// prompt that repeats an earlier one, and is not recorded yet, would take
    /// that one's message.
    private func pairing(with prompts: [Prompt]) -> [Int: Int] {
        guard let inFlight = entries.lastIndex(where: { $0.messageID == inFlightMessageID }),
              let text = entries[inFlight].modelPrompt else {
            return pairing(with: prompts, excluding: nil)
        }
        let earlier = pairing(with: prompts, excluding: inFlight)
        let taken = earlier.keys.filter { prompts[$0].text == text }.count
        // A message found where it was left is surely older than the one in
        // flight, which can only come after it.
        let floor = earlier.filter { entries[$0.value].anchor != nil }.keys.max() ?? -1
        guard let newest = prompts.lastIndex(where: { $0.text == text }),
              newest > floor,
              !wasUnclaimed(prompts[newest]),
              prompts.filter({ $0.text == text }).count > taken else {
            return earlier
        }
        return pairing(with: prompts, excluding: nil)
    }

    /// Whether `prompt`, with its reply, was already there without an entry
    /// when the last turn ended. A message without a reply then cannot be told.
    private func wasUnclaimed(_ prompt: Prompt) -> Bool {
        unclaimed.contains { other in
            guard other.text == prompt.text, let reply = other.reply, let current = prompt.reply else {
                return false
            }
            return Self.isSameReply(current, reply)
        }
    }

    /// Pairs from the newest entry to the oldest, each with the last message
    /// with its text before the one the newer entry took, so that no message
    /// has two ids. An entry found before is looked for no higher than it was,
    /// and with the same reply.
    private func pairing(with prompts: [Prompt], excluding excluded: Int?) -> [Int: Int] {
        var paired: [Int: Int] = [:]
        var end = prompts.count
        for index in entries.indices.reversed() where index != excluded {
            guard let text = entries[index].modelPrompt else {
                continue
            }
            let anchor = entries[index].anchor
            let limit = anchor.map { min(end, $0.userPosition + 1) } ?? end
            guard let userPosition = prompts[..<limit].lastIndex(where: {
                $0.text == text && anchor?.isFollowed(by: $0.reply) != false
            }) else {
                continue
            }
            paired[userPosition] = index
            end = userPosition
        }
        return paired
    }

    private static func prompts(in conversation: [AgentRuntimeMessage]) -> [Prompt] {
        conversation.indices.compactMap { index in
            let message = conversation[index]
            guard message.role == .user else {
                return nil
            }
            let next = index + 1
            return Prompt(
                index: index,
                text: normalized(message.content),
                reply: next < conversation.endIndex ? conversation[next] : nil
            )
        }
    }

    private static func prompts(_ prompts: [Prompt], without claimed: some Sequence<Int>) -> [Prompt] {
        let claimed = Set(claimed)
        return prompts.indices.filter { !claimed.contains($0) }.map { prompts[$0] }
    }

    private static func isSameReply(_ message: AgentRuntimeMessage, _ reply: AgentRuntimeMessage) -> Bool {
        message.role == reply.role
            && normalized(message.content) == normalized(reply.content)
            && message.toolCalls == reply.toolCalls
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
