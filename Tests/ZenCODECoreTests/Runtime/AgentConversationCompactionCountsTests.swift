//
//  AgentConversationCompactionCountsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// What a compaction reports about the messages it folded into the memory
/// summary (``AgentConversationCompactionResult/summarizedMessageCount``,
/// ``AgentConversationCompactionResult/removedImageCount``,
/// ``AgentConversationCompactionResult/removedFileCount``) and how the event of
/// the chat carries it (``DirectAgentContextCompaction``).
struct AgentConversationCompactionCountsTests {
    private static let filler = String(repeating: "Lorem ipsum dolor sit amet. ", count: 40)

    private static func image(_ name: String) -> AgentRuntimeAttachment {
        AgentRuntimeAttachment(kind: .image, data: Data([1, 2, 3]), contentType: "image/png", originalFilename: name)
    }

    private static func video(_ name: String) -> AgentRuntimeAttachment {
        AgentRuntimeAttachment(kind: .video, data: Data([4, 5, 6]), contentType: "video/mp4", originalFilename: name)
    }

    /// `count` alternating user and assistant messages, each of about 1,100
    /// characters, with `attachments` on the messages at the given indexes.
    private static func conversation(
        count: Int,
        attachments: [Int: [AgentRuntimeAttachment]] = [:]
    ) -> [AgentRuntimeMessage] {
        (0..<count).map { index in
            AgentRuntimeMessage(
                role: index.isMultiple(of: 2) ? .user : .assistant,
                content: "Message \(index). " + filler,
                attachments: attachments[index] ?? []
            )
        }
    }

    private static let budget = AgentConversationCompactionBudget(contextWindowTokens: 4_000)

    private static func compact(
        _ messages: [AgentRuntimeMessage],
        force: Bool = false
    ) -> AgentConversationCompactionResult {
        AgentConversationCompactionSupport.compactedMessagesIfNeeded(messages, budget: budget, force: force)
    }

    @Test func compactionCountsTheAttachmentsOfTheSummarizedMessagesOnly() {
        let conversation = Self.conversation(
            count: 24,
            attachments: [
                1: [Self.image("a.png"), Self.image("b.png")],
                2: [Self.video("clip.mp4")],
                3: [Self.image("c.png")],
                // The newest messages are kept as they are: their attachments stay.
                22: [Self.image("recent.png")],
                23: [Self.video("recent.mp4")]
            ]
        )

        let result = Self.compact(conversation)

        #expect(result.wasCompacted)
        #expect(result.summarizedMessageCount > 3)
        #expect(result.removedImageCount == 3)
        #expect(result.removedFileCount == 1)
        let keptAttachments = result.messages.suffix(result.keptRecentMessageCount).flatMap(\.attachments)
        #expect(keptAttachments.map(\.originalFilename).contains("recent.png"))
        #expect(keptAttachments.map(\.originalFilename).contains("recent.mp4"))
    }

    @Test func tightBudgetWithARecentImagePreservesTheMeasuredCandidate() {
        let messages = (0..<80).map { index in
            AgentRuntimeMessage(
                role: index.isMultiple(of: 2) ? .user : .assistant,
                content: String(repeating: "Word ", count: 200),
                attachments: index == 78 ? [Self.image("a.png")] : []
            )
        }
        let result = AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            messages, budget: .init(contextWindowTokens: 32_000, maxOutputTokens: 12_000)
        )
        // Characterization of the exhaustive search with only a little
        // room left for the summary after reserving the last four messages.
        #expect(result.keptRecentMessageCount == 4)
        #expect(result.compactedSystemPrompt?.count == 703)
        #expect(result.estimatedTokenCount == 6_000)
        #expect(result.estimatedTokenCount == AgentConversationCompactionSupport.estimatedTokenCount(for: result.messages))
        #expect(result.removedImageCount == 0)
    }

    @Test func providerPreflightReportsAnAutomaticCompaction() throws {
        let result = Self.compact(Self.conversation(count: 24))

        guard case let .contextCompacted(compaction) = SubscriptionCompactionSupport.compactionEvent(from: result) else {
            Issue.record("the preflight must report the compaction as .contextCompacted")
            return
        }

        #expect(compaction == DirectAgentContextCompaction(trigger: .automatic, result: result))
    }

    @Test func contextLimitRetryReportsARetryCompaction() throws {
        let result = AgentConversationCompactionSupport.compactedMessagesForContextLimitRetry(
            Self.conversation(count: 24),
            budget: AgentConversationCompactionBudget(contextWindowTokens: nil)
        )

        guard case let .contextCompacted(compaction) = SubscriptionCompactionSupport.contextLimitRetryEvent(from: result) else {
            Issue.record("the retry must report the compaction as .contextCompacted")
            return
        }

        #expect(compaction == DirectAgentContextCompaction(trigger: .contextLimitRetry, result: result))
        #expect(compaction.contextWindowTokens == nil)
    }
}
