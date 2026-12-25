//
//  ACPV2LiveTurn.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore

/// What an ACP v2 client was told of the turn a session is running, as a
/// replay repeats it: each message and each tool call whole, under the id it
/// has live, so that the live updates that follow continue them.
///
/// The runtime's history cannot give it: it holds neither the text that is
/// still streaming nor the state of a tool call that is still running, and it
/// knows no live id.
///
/// ``ACPWriter`` records every update it writes, already in v2 shape. The
/// `user_message` of a prompt opens the turn and the idle `state_update` closes
/// it: from then on the history holds it, and only the tool calls still open
/// stay, because they go on behind the next turns.
struct ACPV2LiveTurn: Sendable {
    /// What an update belongs to: its kind and its id.
    private enum EntityID: Hashable {
        case message(kind: String, id: String)
        case toolCall(String)
    }

    private enum Block {
        /// A text block without any other field: the chunks of a message
        /// become one.
        case text(String)
        case other(JSONValue)

        init(_ block: JSONValue) {
            if case let .object(fields) = block, fields.count == 2,
               fields["type"]?.stringValue == "text", let text = fields["text"]?.stringValue {
                self = .text(text)
            } else {
                self = .other(block)
            }
        }

        var json: JSONValue {
            switch self {
            case let .text(text):
                .object(["type": .string("text"), "text": .string(text)])
            case let .other(block):
                block
            }
        }
    }

    private struct Entity {
        /// Every field but the `content` of a message.
        var fields: [String: JSONValue] = [:]
        /// The content of a message.
        var blocks: [Block] = []
    }

    /// The id of the user message that opened the turn; `nil` when no prompt
    /// of the client is running.
    private(set) var messageID: String?
    private var entities: [EntityID: Entity] = [:]
    /// The entities in the order the client met them.
    private var order: [EntityID] = []

    var isEmpty: Bool { messageID == nil && order.isEmpty }

    /// Records an update the client was written.
    mutating func record(_ update: JSONValue) {
        guard case let .object(fields) = update, let kind = fields["sessionUpdate"]?.stringValue else {
            return
        }
        switch kind {
        case "user_message":
            messageID = fields["messageId"]?.stringValue ?? messageID
            replaceMessage(kind: kind, with: fields)
        case "agent_message", "agent_thought":
            replaceMessage(kind: kind, with: fields)
        case "user_message_chunk", "agent_message_chunk", "agent_thought_chunk":
            append(fields, toMessageOfKind: String(kind.dropLast("_chunk".count)))
        case "tool_call_update":
            guard let id = fields["toolCallId"]?.stringValue else { return }
            patch(.toolCall(id), with: fields)
            if messageID == nil, isFinal(.toolCall(id)) {
                remove(.toolCall(id))
            }
        case "state_update":
            if fields["state"]?.stringValue == "idle" {
                close()
            }
        default:
            // The rest is not part of the conversation, or live only, or, as
            // the plan, read from its source when it is replayed.
            return
        }
    }

    /// The updates that give a client the turn as it is now, and the tool
    /// calls that earlier turns left open.
    var updates: [JSONValue] {
        order.compactMap { id in
            guard let entity = entities[id] else { return nil }
            var fields = entity.fields
            if case .message = id {
                fields["content"] = .array(entity.blocks.map(\.json))
            }
            return .object(fields)
        }
    }

    // MARK: - Entities

    /// Closes the turn: only the tool calls still open outlive it.
    private mutating func close() {
        messageID = nil
        for id in order where !isOpenToolCall(id) {
            entities[id] = nil
        }
        order.removeAll { entities[$0] == nil }
    }

    /// A message update: `content` replaces the whole content, and the fields
    /// it omits stay.
    private mutating func replaceMessage(kind: String, with fields: [String: JSONValue]) {
        guard messageID != nil, let messageID = fields["messageId"]?.stringValue else { return }
        let id = EntityID.message(kind: kind, id: messageID)
        var fields = fields
        let content = fields.removeValue(forKey: "content")
        patch(id, with: fields)
        switch content {
        case let .array(blocks):
            entities[id]?.blocks = blocks.map(Block.init)
        case .null:
            entities[id]?.blocks = []
        default:
            break
        }
    }

    private mutating func append(_ fields: [String: JSONValue], toMessageOfKind kind: String) {
        guard self.messageID != nil, let messageID = fields["messageId"]?.stringValue,
              let content = fields["content"] else { return }
        let id = EntityID.message(kind: kind, id: messageID)
        if entities[id] == nil {
            patch(id, with: ["sessionUpdate": .string(kind), "messageId": .string(messageID)])
        }
        let block = Block(content)
        // Taken out before it grows, so a long message is not copied at every
        // chunk.
        if case let .text(addition) = block, case .text(var text)? = entities[id]?.blocks.last {
            entities[id]?.blocks.removeLast()
            text += addition
            entities[id]?.blocks.append(.text(text))
        } else {
            entities[id]?.blocks.append(block)
        }
    }

    /// Applies `fields` to the entity `id`, new or not: a field given replaces
    /// the one before, a field omitted stays, and `_meta` is patched by key.
    private mutating func patch(_ id: EntityID, with fields: [String: JSONValue]) {
        if entities[id] == nil {
            entities[id] = Entity()
            order.append(id)
        }
        for (name, value) in fields {
            if name == "_meta", case let .object(changes) = value,
               case let .object(meta)? = entities[id]?.fields[name] {
                entities[id]?.fields[name] = .object(meta.merging(changes) { $1 })
            } else {
                entities[id]?.fields[name] = value
            }
        }
    }

    private mutating func remove(_ id: EntityID) {
        entities[id] = nil
        order.removeAll { $0 == id }
    }

    private func isOpenToolCall(_ id: EntityID) -> Bool {
        guard case .toolCall = id else { return false }
        return !isFinal(id)
    }

    private func isFinal(_ id: EntityID) -> Bool {
        ["completed", "failed", "cancelled"].contains(entities[id]?.fields["status"]?.stringValue)
    }
}
