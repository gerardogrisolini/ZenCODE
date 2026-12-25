//
//  ACPHistoryReplay+V2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The replay of an ACP v2 `session/resume`: the same entries `session/load`
/// replays, each entity in one update that carries all of it. A client that
/// already holds the entity never sees it go back to an earlier state, and a
/// replay that stops leaves none incomplete.
extension ACPHistoryReplay {
    /// One message or one tool call of the replay. As an ``Entry``, it holds
    /// its images as bytes until its update is built.
    enum Entity: Equatable, Sendable {
        /// The entries of one message: they share its kind and its id.
        case message([Entry])
        case toolCall(DirectAgentToolCall, toolCallID: String, Outcome)
    }

    /// What the history knows of the end of a tool call.
    enum Outcome: Equatable, Sendable {
        case finished(DirectAgentToolResult)
        /// It has no result, and nothing runs that could give it one.
        case cancelled
        /// It has no result yet.
        case running
    }

    /// The entities of `entries`, in order. `isLastTurnRunning` tells that the
    /// session still runs the last turn of the history, so a call of that turn
    /// without a result may still get one.
    static func entities(of entries: [Entry], isLastTurnRunning: Bool = false) -> [Entity] {
        var results: [String: DirectAgentToolResult] = [:]
        for case let .toolCallCompletion(_, result, toolCallID) in entries {
            results[toolCallID] = result
        }
        let lastPrompt = entries.lastIndex { entry in
            if case .userText = entry { true } else { false }
        } ?? 0
        var entities: [Entity] = []
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .userText, .thought, .assistantText:
                entities.append(.message([entry]))
            case .userImage:
                // An image follows the text of its message.
                guard case let .message(parts)? = entities.last else { continue }
                entities[entities.count - 1] = .message(parts + [entry])
            case let .toolCall(call, toolCallID):
                let outcome: Outcome = if let result = results[toolCallID] {
                    .finished(result)
                } else if isLastTurnRunning, index > lastPrompt {
                    .running
                } else {
                    .cancelled
                }
                entities.append(.toolCall(call, toolCallID: toolCallID, outcome))
            case .toolCallCompletion:
                continue
            }
        }
        return entities
    }

    /// The background process each of `entities` goes on showing, by position:
    /// the history does not know them. `jobIDs` are the ones that still run, by
    /// the id of the call that started each. A provider can use one id for many
    /// calls, and then it is the last shell command with that id.
    static func backgroundJobIDs(_ jobIDs: [String: String], in entities: [Entity]) -> [Int: String] {
        guard !jobIDs.isEmpty else { return [:] }
        var positions: [String: Int] = [:]
        for case let (position, .toolCall(call, _, _)) in entities.enumerated() where call.name == "local.exec" {
            positions[call.id] = position
        }
        return Dictionary(uniqueKeysWithValues: jobIDs.compactMap { callID, jobID in
            positions[callID].map { ($0, jobID) }
        })
    }

    /// The v2 update that carries the whole of `entity`, a call that shows the
    /// background process `backgroundJobID` among them.
    static func update(
        for entity: Entity,
        workingDirectory: URL,
        backgroundJobID: String? = nil
    ) -> JSONValue {
        switch entity {
        case let .message(parts):
            // The chunks v1 replays say what each part holds.
            let chunks = parts.compactMap { update(for: $0, workingDirectory: workingDirectory).objectValue }
            let kind = chunks.first?["sessionUpdate"]?.stringValue ?? ""
            return .object([
                "sessionUpdate": .string(String(kind.dropLast("_chunk".count))),
                "messageId": chunks.first?["messageId"] ?? .null,
                "content": .array(chunks.compactMap { $0["content"] })
            ])
        case let .toolCall(call, toolCallID, outcome):
            var fields = ZenCODEACPBridge.toolCallCreateUpdate(for: call, workingDirectory: workingDirectory)
            switch outcome {
            case let .finished(result):
                fields.merge(ZenCODEACPBridge.toolCallCompletionUpdate(
                    for: call,
                    result: result.withExecJobRecordID(backgroundJobID),
                    workingDirectory: workingDirectory,
                    protocolVersion: .v2
                )) { $1 }
            case .cancelled:
                fields["status"] = "cancelled"
            case .running:
                fields["status"] = "in_progress"
            }
            fields["sessionUpdate"] = "tool_call_update"
            fields["toolCallId"] = toolCallID
            return JSONValue.acpValue(from: fields)
        }
    }
}
