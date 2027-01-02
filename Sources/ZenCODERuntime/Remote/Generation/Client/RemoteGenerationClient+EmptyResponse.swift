//
//  RemoteGenerationClient+EmptyResponse.swift
//  ZenCODE
//
//  A round that ends with neither text nor a tool call: Claude can close one
//  with `thinking` blocks alone and `end_turn`, mostly after a `tool_result`.
//  The Anthropic prompt loops ask the model to go on instead of ending the
//  turn. Also a refusal and why a response stopped, as those streams say it.
//

import Foundation
import ToolCore

extension RemoteGenerationClient {
    /// How many empty rounds in a row a turn continues before it ends.
    static let maximumEmptyResponseContinuations = 3

    /// What the model reads after an empty round. It is recorded in the history
    /// and stays there: the thinking blocks of Claude 5.x are bound to the exact
    /// conversation before them, so a later request cannot leave it out.
    static let emptyResponseContinuationPrompt = "Your previous response had no visible output: "
        + "neither text nor a tool call. If the work is not finished, continue it now with the "
        + "next tool call. If it is finished, or you need something from the user, write your "
        + "final answer."

    /// The stop reasons after which asking again does not help.
    private static let definitiveStopReasons: Set<String> = [
        "refusal",
        "content_filter",
        "safety",
        "max_tokens",
        "max_output_tokens",
        "length",
        "model_context_window_exceeded"
    ]

    /// Whether the turn can go on after `result`: a round with no tool call and
    /// no text, stopped for a reason that is not definitive.
    static func isContinuableEmptyResponse(_ result: RemoteStreamResult) -> Bool {
        result.toolCalls.isEmpty
            && result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !definitiveStopReasons.contains(result.stopReason.lowercased())
    }

    /// Whether the model declined the request: the response is discarded, its
    /// tool calls included, and the turn ends.
    static func isRefusal(_ stopReason: String) -> Bool {
        stopReason.lowercased() == "refusal"
    }

    /// Records the continuation after the turn addition of the last message of
    /// `messages`, a tool result or a prompt; `false`, and nothing changed,
    /// when the history ends with another message.
    static func recordEmptyResponseContinuation(
        on messages: inout [[String: Any]]
    ) -> Bool {
        guard let index = messages.indices.last else {
            return false
        }
        let role = stringValue(messages[index]["role"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard role == "tool" || role == "user" else {
            return false
        }
        let recorded = (messages[index][turnAdditionKey] as? String)?.nilIfEmpty
        messages[index][turnAdditionKey] = [recorded, emptyResponseContinuationPrompt]
            .compactMap(\.self)
            .joined(separator: "\n\n")
        return true
    }

    /// `addition`, a recorded turn addition, without the continuations at its
    /// end, which the client wrote and are nobody's message.
    static func removingEmptyResponseContinuations(from addition: String) -> String {
        var remaining = Substring(addition)
        while remaining.hasSuffix(emptyResponseContinuationPrompt) {
            remaining = remaining.dropLast(emptyResponseContinuationPrompt.count)
            if remaining.hasSuffix("\n\n") {
                remaining = remaining.dropLast(2)
            }
        }
        return String(remaining)
    }

    /// The `stop_details` of an Anthropic `message_delta` event, a refusal's
    /// `category` and `explanation` (either may be null), as one line; `nil`
    /// when the event says nothing. The text comes from the provider.
    static func stopDetail(inMessageDelta event: [String: Any]) -> String? {
        let delta = event["delta"] as? [String: Any]
        guard let details = (delta?["stop_details"] as? [String: Any])
            ?? (event["stop_details"] as? [String: Any]) else {
            return nil
        }
        return ["category", "explanation"]
            .compactMap { (details[$0] as? String)?.nilIfBlank }
            .joined(separator: ": ")
            .nilIfEmpty
    }
}
