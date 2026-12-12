//
//  ZenToolCallPayload.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  What a conversation row keeps of a tool call: its metadata, and the
//  description of its error when it failed.
//

import Foundation
import ZenCODECore

/// The reduction of a tool call's result to what a row keeps of it.
///
/// A row of a conversation shows the status, the summary, and the time of a
/// call. A call that failed also keeps its output, which is the description
/// of the error; any other call keeps none, and nothing reads the output of a
/// call afterwards, so opening a call's detail loads nothing. Nothing that
/// shows a list of calls keeps a successful output, so a session with
/// thousands of tool calls costs its metadata and its error descriptions
/// alone.
enum ZenToolCallPayload {
    /// `kind` with the tool payload of its result removed, but for the output
    /// of a failed call; any other kind as it is.
    static func metadataOnly(_ kind: ChatTurnEntry.Kind) -> ChatTurnEntry.Kind {
        guard case let .toolCallCompleted(call, result) = kind else { return kind }
        return .toolCallCompleted(call, result: result.metadataOnly(for: call))
    }

    /// `kinds` with the tool payload of every result removed, but for the
    /// output of the failed calls.
    static func metadataOnly(_ kinds: [ChatTurnEntry.Kind]) -> [ChatTurnEntry.Kind] {
        kinds.map(metadataOnly)
    }
}
