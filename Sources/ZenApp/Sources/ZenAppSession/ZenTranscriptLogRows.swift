//
//  ZenTranscriptLogRows.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ZenCODECore

// MARK: - Log rows

/// The rows of the log entries of one epoch (or of the kinds of a sub-agent
/// transcript), with what merging the tool results needs.
struct LogRows: Sendable {
    struct Row: Sendable {
        let sequence: Int
        var item: ZenTranscriptItem
    }

    private struct CallKey: Hashable, Sendable {
        let turnID: Int?
        let callID: String
    }

    /// The prefix of the row ids, followed by the sequence: `<epoch>-log-`
    /// for the log of a session.
    let idPrefix: String
    private(set) var rows: [Row] = []
    /// The index of the last row of each turn.
    private(set) var lastRowIndexByTurn: [Int: Int] = [:]
    /// The last sequence applied.
    private(set) var lastSequence: Int
    /// Open tool calls with an id, by turn and id.
    private var openCalls: [CallKey: Int] = [:]
    /// Open tool calls without an id, oldest first, by turn.
    private var openCallsWithoutID: [Int?: [Int]] = [:]
    /// The closed assistant and reasoning blocks of each turn.
    private var closedBlockCountByTurn: [Int: Int] = [:]

    init(epoch: UInt64) {
        self.init(idPrefix: Self.logIDPrefix(epoch: epoch))
    }

    init(idPrefix: String) {
        self.idPrefix = idPrefix
        lastSequence = 0
    }

    init(epoch: UInt64, entries: [ChatTurnEntry], firstRetainedSequence: Int) {
        idPrefix = Self.logIDPrefix(epoch: epoch)
        lastSequence = firstRetainedSequence - 1
        for entry in entries {
            apply(entry)
        }
    }

    /// `<epoch>-log-`, the prefix of the rows of a session log.
    private static func logIDPrefix(epoch: UInt64) -> String {
        "\(epoch)-log-"
    }

    func closedBlockCount(inTurn turnID: Int) -> Int {
        closedBlockCountByTurn[turnID] ?? 0
    }

    /// Applies `entry`; `true` when it added or changed a row.
    @discardableResult
    mutating func apply(_ entry: ChatTurnEntry) -> Bool {
        apply(entry.kind, sequence: entry.sequence, turnID: entry.turnID)
    }

    /// Applies an entry of `kind` at `sequence` in `turnID`; `true` when it
    /// added or changed a row.
    @discardableResult
    mutating func apply(_ kind: ChatTurnEntry.Kind, sequence: Int, turnID: Int?) -> Bool {
        lastSequence = max(lastSequence, sequence)
        let content: ZenTranscriptItem.Content
        var startsTurn = false
        switch kind {
        case let .userPrompt(text, attachments, origin):
            content = .userPrompt(text: text, attachments: attachments, origin: origin)
            startsTurn = true
        case let .assistantText(text):
            content = .assistantText(text, isStreaming: false)
            countClosedBlock(in: turnID)
        case let .thought(text):
            content = .thought(text, isStreaming: false)
            countClosedBlock(in: turnID)
        case let .toolCallStarted(call):
            let index = rows.count
            if call.id.isEmpty {
                openCallsWithoutID[turnID, default: []].append(index)
            } else {
                openCalls[CallKey(turnID: turnID, callID: call.id)] = index
            }
            content = .toolCall(call: call, result: nil)
        case let .toolCallCompleted(call, result):
            return complete(call, result: result, turnID: turnID)
        case let .fileArtifacts(turn, agentID, isSealed):
            content = .fileArtifacts(turn, agentID: agentID, isSealed: isSealed)
        case let .notice(notice):
            content = .notice(notice)
        case let .workflowNotice(notice):
            content = .workflowNotice(notice)
        case let .contextCompaction(compaction):
            content = .contextCompaction(compaction)
        default:
            // `.turnPhase` adds no row, nor does a kind a later release adds.
            return false
        }
        if let turnID {
            lastRowIndexByTurn[turnID] = rows.count
        }
        rows.append(Row(
            sequence: sequence,
            item: ZenTranscriptItem(
                id: "\(idPrefix)\(sequence)",
                turnID: turnID,
                startsTurn: startsTurn,
                content: content
            )
        ))
        return true
    }

    private mutating func countClosedBlock(in turnID: Int?) {
        guard let turnID else { return }
        closedBlockCountByTurn[turnID, default: 0] += 1
    }

    private mutating func complete(_ call: DirectAgentToolCall, result: DirectAgentToolResult, turnID: Int?) -> Bool {
        let index: Int?
        if call.id.isEmpty {
            if var queue = openCallsWithoutID[turnID], !queue.isEmpty {
                index = queue.removeFirst()
                openCallsWithoutID[turnID] = queue
            } else {
                index = nil
            }
        } else {
            index = openCalls.removeValue(forKey: CallKey(turnID: turnID, callID: call.id))
        }
        guard let index, case let .toolCall(startedCall, _) = rows[index].item.content else {
            return false
        }
        rows[index].item = ZenTranscriptItem(
            id: rows[index].item.id,
            turnID: rows[index].item.turnID,
            content: .toolCall(call: startedCall, result: result)
        )
        return true
    }
}
