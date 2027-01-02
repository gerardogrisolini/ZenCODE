//
//  AgentSharedChat+TurnMessages.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//
//  The messages of the operator for the running turn of the coordinator, and
//  for nothing else.
//

import Foundation

extension AgentSharedChat {
    /// A message that only the running turn of the coordinator may read.
    ///
    /// It waits beside the mailbox, not in it: it never starts a turn of its
    /// own, and its sender takes it back when the turn ends without reading it
    /// (``takeBackTurnMessage(id:roomID:)``).
    struct TurnMessage: Sendable {
        let message: Message
        /// What the model has to know about the message. Nobody else gets it:
        /// the message that the room shows does not carry it.
        let instruction: String
    }

    /// The turn messages of a room.
    struct TurnMessages: Sendable {
        /// The ones that no turn read yet, oldest first.
        fileprivate(set) var unread: [TurnMessage] = []
        /// The ones that a turn read, until their sender asks for them.
        fileprivate(set) var readIDs: Set<UUID> = []

        mutating func append(_ message: TurnMessage) {
            unread.append(message)
        }

        /// Hands over the oldest `limit` messages.
        mutating func read(_ limit: Int) -> [TurnMessage] {
            let read = Array(unread.prefix(limit))
            unread.removeFirst(read.count)
            readIDs.formUnion(read.map(\.message.id))
            return read
        }

        /// Forgets the message `id`; `false` when a turn read it. A message that
        /// is not known here was not read: its room was rebuilt with its backend.
        mutating func takeBack(_ id: UUID) -> Bool {
            unread.removeAll { $0.message.id == id }
            return readIDs.remove(id) == nil
        }
    }

    /// The longest instruction of a turn message. Nothing of it is ever cut.
    static let maximumTurnInstructionUTF8Length = 32_000

    /// Whether a turn message reaches the model whole: neither the room nor the
    /// prompt cuts it.
    static func fitsTurnMessage(_ text: String, instruction: String) -> Bool {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return lines.count <= maximumPromptLinesPerMessage
            && lines.allSatisfy {
                isWithinBounds(
                    String($0), scalarLimit: maximumPromptLineLength, utf8Limit: maximumPromptLineUTF8Length
                )
            }
            && isWithinBounds(text, scalarLimit: maximumMessageLength, utf8Limit: maximumMessageUTF8Length)
            && instruction.utf8.count <= maximumTurnInstructionUTF8Length
    }
}
