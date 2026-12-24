//
//  AnthropicProgressUpdate.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore

/// The notes Claude writes for the user between tool calls ("progress
/// updates"). Recent models return them as `thinking` blocks instead of `text`
/// ones, and with `display: "summarized"` no field tells them from reasoning.
///
/// Only their documented place does: a block of its own, after the reasoning
/// block and right before the tool call it introduces. A `thinking` block is
/// therefore an update when it directly follows another `thinking` block and a
/// `tool_use` block directly follows it. An update without reasoning before it
/// looks like reasoning and is left as such. The signature is opaque and is
/// never read.
///
/// Updates are assistant text for presentation only: the history keeps them in
/// their signed `thinking` blocks, which are sent back unchanged.
enum AnthropicProgressUpdate {
    /// Splits the `thinking` blocks of a recorded assistant message, in stream
    /// order, into its reasoning blocks and the text of its update. `nil` when
    /// the message has no update with text.
    ///
    /// `isFollowedByToolCall`: the message has tool calls and no text, so its
    /// last `thinking` block comes right before the first call.
    static func split(
        _ blocks: [JSONValue],
        isFollowedByToolCall: Bool
    ) -> (reasoning: [JSONValue], update: String)? {
        guard isFollowedByToolCall,
              blocks.count >= 2,
              blocks.suffix(2).allSatisfy({ $0.objectValue?["type"] == .string("thinking") }),
              case let .string(text)? = blocks.last?.objectValue?["thinking"],
              let update = text.nilIfBlank else {
            return nil
        }
        return (Array(blocks.dropLast()), update)
    }

    /// Turns the `thinking` text of one streamed response into events:
    /// reasoning as `.thought`, an update as `.content`.
    ///
    /// The text of a block that directly follows another `thinking` block is
    /// held until the next block starts, which tells what it is. An update is a
    /// sentence or two and its tool call follows at once, so the wait is not
    /// noticeable.
    struct Relay {
        private var lastBlockType: String?
        private var heldText: String?

        /// A content block of `type` starts: the event of the text held until
        /// now, if any.
        mutating func blockStarted(type: String?) -> DirectAgentEvent? {
            let event = releaseHeldText(asUpdate: type == "tool_use")
            if type == "thinking", lastBlockType == "thinking" {
                heldText = ""
            }
            lastBlockType = type
            return event
        }

        /// `text` was streamed in the current `thinking` block: its event, or
        /// `nil` while it is held.
        mutating func thinking(_ text: String) -> DirectAgentEvent? {
            guard !text.isEmpty else { return nil }
            guard heldText == nil else {
                heldText?.append(text)
                return nil
            }
            return .thought(text)
        }

        /// The response ended: the event of the text still held, if any. No
        /// tool call follows it, so it is reasoning.
        mutating func finish() -> DirectAgentEvent? {
            releaseHeldText(asUpdate: false)
        }

        private mutating func releaseHeldText(asUpdate: Bool) -> DirectAgentEvent? {
            guard let text = heldText else { return nil }
            heldText = nil
            guard let trimmed = text.nilIfBlank else { return nil }
            return asUpdate ? .content(trimmed) : .thought(text)
        }
    }
}
