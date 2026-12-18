//
//  DirectAgentContextCompaction.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Foundation

/// The conversation was compacted while a turn ran: the older messages were
/// replaced by a memory summary, so the model no longer receives them as they
/// were. A channel that draws it tells the user what was folded away, notably
/// the attachments, which the summary reduces to a count.
///
/// Emitted as ``DirectAgentEvent/contextCompacted(_:)`` where the runtime
/// compacts by itself. The manual `/sessions compact` does not emit it: it
/// answers with its own outcome.
public struct DirectAgentContextCompaction: Sendable, Equatable {
    /// Why the runtime compacted.
    public enum Trigger: String, Sendable, Equatable {
        /// Before a request, or at the start of a prompt, because the
        /// conversation no longer fit the context window with room for the
        /// answer.
        case automatic
        /// The provider refused a request for the context limit, and the
        /// request is sent once more with the compacted conversation.
        case contextLimitRetry
    }

    public let trigger: Trigger
    /// The estimated tokens of the conversation before the compaction.
    public let originalEstimatedTokenCount: Int
    /// The estimated tokens of the conversation after it.
    public let estimatedTokenCount: Int
    /// The context window the compaction aimed at, when it is known.
    public let contextWindowTokens: Int?
    /// The messages folded into the memory summary.
    public let summarizedMessageCount: Int
    /// The recent messages kept as they were.
    public let keptRecentMessageCount: Int
    /// The images of the summarized messages: the model no longer receives
    /// them.
    public let removedImageCount: Int
    /// The other attachments of the summarized messages (videos), dropped for
    /// the same reason.
    public let removedFileCount: Int

    public init(
        trigger: Trigger,
        originalEstimatedTokenCount: Int,
        estimatedTokenCount: Int,
        contextWindowTokens: Int?,
        summarizedMessageCount: Int,
        keptRecentMessageCount: Int,
        removedImageCount: Int = 0,
        removedFileCount: Int = 0
    ) {
        self.trigger = trigger
        self.originalEstimatedTokenCount = originalEstimatedTokenCount
        self.estimatedTokenCount = estimatedTokenCount
        self.contextWindowTokens = contextWindowTokens
        self.summarizedMessageCount = summarizedMessageCount
        self.keptRecentMessageCount = keptRecentMessageCount
        self.removedImageCount = removedImageCount
        self.removedFileCount = removedFileCount
    }

    /// The compaction `result` describes, for the reason `trigger`.
    package init(trigger: Trigger, result: AgentConversationCompactionResult) {
        self.init(
            trigger: trigger,
            originalEstimatedTokenCount: result.originalEstimatedTokenCount,
            estimatedTokenCount: result.estimatedTokenCount,
            contextWindowTokens: result.maxTokens,
            summarizedMessageCount: result.summarizedMessageCount,
            keptRecentMessageCount: result.keptRecentMessageCount,
            removedImageCount: result.removedImageCount,
            removedFileCount: result.removedFileCount
        )
    }
}
