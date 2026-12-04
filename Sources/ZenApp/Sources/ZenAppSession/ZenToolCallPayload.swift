//
//  ZenToolCallPayload.swift
//  ZenApp
//
//  What a conversation row keeps of a tool call: its metadata, never its
//  output.
//

import Foundation
import ZenCODECore

/// The reduction of a tool call's result to the metadata a row shows.
///
/// A row of a conversation shows the status, the summary, and the time of a
/// call; what the tool returned is read when the operator opens that call's
/// detail (`ChatSessionController.toolCallDetail(callID:agentID:)`). Nothing
/// that shows a list of calls keeps an output, so a session with thousands of
/// tool calls costs its metadata alone.
enum ZenToolCallPayload {
    /// `kind` with the tool payload of its result removed; any other kind as it
    /// is.
    static func metadataOnly(_ kind: ChatTurnEntry.Kind) -> ChatTurnEntry.Kind {
        guard case let .toolCallCompleted(call, result) = kind else { return kind }
        return .toolCallCompleted(call, result: result.metadataOnly)
    }

    /// `kinds` with the tool payload of every result removed.
    static func metadataOnly(_ kinds: [ChatTurnEntry.Kind]) -> [ChatTurnEntry.Kind] {
        kinds.map(metadataOnly)
    }
}
