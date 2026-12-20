//
//  ChatSubAgentReadAloudCursor.swift
//  ZenCODE
//

import Foundation
import ToolCore

/// The assistant blocks a delegated sub-agent adds between two reads of its
/// transcript, for a detail that reads them aloud with
/// ``VoiceModeSession/readAnswerAloud(_:)`` (`/voice on` on a model that is
/// not live).
///
/// A cursor belongs to one detail: the host creates a new one whenever the
/// detail opens or shows another agent. The first read is a silent baseline.
/// Each later read returns, oldest first, the non-blank
/// ``ChatTurnEntry/Kind/assistantText(_:)`` blocks after those of the previous
/// read, each once (a text equal to an earlier one at another position
/// included); reasoning, prompts and tools are never returned, and blocks are
/// never joined. Only the number of blocks and the last one are kept, so tool
/// details, durations and IDs do not matter. A read that does not continue
/// the previous one (fewer blocks, or another block where the last one was, as
/// after a compaction) or that belongs to another agent reads nothing and is
/// the new baseline.
public struct ChatSubAgentReadAloudCursor: Sendable {
    private var agentID: String?
    private var count = 0
    private var last: String?

    public init() {}

    /// The blocks `transcript` adds to the previous read; none on the first.
    public mutating func newAssistantTexts(in transcript: ChatSubAgentTranscript) -> [String] {
        let texts = transcript.kinds.compactMap { kind -> String? in
            guard case let .assistantText(text) = kind, text.nilIfBlank != nil else { return nil }
            return text
        }
        let continues = agentID == transcript.agentID
            && texts.count >= count
            && (count == 0 || texts[count - 1] == last)
        let added = continues ? Array(texts[count...]) : []
        agentID = transcript.agentID
        count = texts.count
        last = texts.last
        return added
    }
}
