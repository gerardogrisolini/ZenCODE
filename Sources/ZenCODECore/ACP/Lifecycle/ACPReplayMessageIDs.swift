//
//  ACPReplayMessageIDs.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The ids an ACP v2 replay gives the messages of the history the client knows
/// by no id: the ones of the agent, and the prompts of another channel.
///
/// An id comes from what the message is and what precedes it, never from its
/// position: it is the same in every replay and in every process, and when a
/// compaction drops the beginning of the history the other messages keep
/// theirs. The first one left can get a new id, but never the one of another
/// message. Messages that nothing tells apart are numbered in order.
struct ACPReplayMessageIDs {
    private var previousText = ""
    private var counts: [String: Int] = [:]

    /// The id of the message `kind`, the next entry of the rebuilt log. Every
    /// entry has to pass through here, in order; only a message uses its id.
    mutating func id(of kind: ChatTurnEntry.Kind) -> String {
        let (type, text) = Self.content(of: kind)
        // The length keeps two different pairs of texts from reading the same.
        let digest = Data("\(type) \(previousText.utf8.count) \(previousText)\(text)".utf8).sha256Hex()
        previousText = text
        let id = "replay-\(digest.prefix(32))"
        let count = counts[id, default: 0] + 1
        counts[id] = count
        return count == 1 ? id : "\(id)-\(count)"
    }

    /// What tells an entry from the others. A tool call counts by what it was
    /// asked, not by its id, which the rebuild can make up from its position.
    private static func content(of kind: ChatTurnEntry.Kind) -> (type: String, text: String) {
        switch kind {
        case let .userPrompt(text, _, _): ("user", text)
        case let .thought(text): ("thought", text)
        case let .assistantText(text): ("agent", text)
        case let .toolCallStarted(call), let .toolCallCompleted(call, _): ("tool", "\(call.name) \(call.argumentsJSON)")
        case .fileArtifacts, .notice, .workflowNotice, .contextCompaction, .turnPhase: ("other", "")
        }
    }
}
