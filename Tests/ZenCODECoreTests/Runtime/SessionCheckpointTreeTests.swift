//
//  SessionCheckpointTreeTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
@testable import ZenCODECore

@Suite
struct SessionCheckpointTreeTests {

    @Test
    func navigateThenAppendCreatesBranch() {
        var tree = SessionCheckpointTree.fromLinearHistory(
            [
                AgentRuntimeMessage(role: .user, content: "Original"),
                AgentRuntimeMessage(role: .user, content: "Second"),
            ],
            sessionID: "test"
        )

        // Navigate back to "Original"
        let rootID = tree.entries[0].id
        tree.navigate(to: rootID)

        // Append a new message — it should branch from root
        _ = tree.append(.message(AgentRuntimeMessage(role: .user, content: "Alternate path")))

        // Active path should be Original + Alternate path (not Second)
        let active = tree.activeMessages
        #expect(active.count == 2)
        #expect(active[0].content == "Original")
        #expect(active[1].content == "Alternate path")

        // The old "Second" entry should still exist as a separate branch
        #expect(tree.entries.filter { $0.parentID == rootID }.count == 2)
    }

    @Test
    func mergingACompactedHistoryReplacesTheActivePathInsteadOfAppendingToIt() {
        // A compaction rewrites the conversation: the new history shares
        // nothing with the old one. Appending it to the old leaf would leave an
        // active path that describes neither conversation, and would copy the
        // whole history at every later save.
        let tree = SessionCheckpointTree.fromLinearHistory(
            [
                AgentRuntimeMessage(role: .user, content: "Old question"),
                AgentRuntimeMessage(role: .assistant, content: "Old answer"),
                AgentRuntimeMessage(role: .user, content: "Old follow-up"),
            ],
            sessionID: "test"
        )
        let compacted = [
            AgentRuntimeMessage(role: .assistant, content: "Compacted summary of the conversation"),
            AgentRuntimeMessage(role: .user, content: "New question"),
        ]

        let merged = tree.mergingHistory(compacted)

        #expect(merged.activeMessages.map(\.content) == compacted.map(\.content))
        #expect(merged.entries.count == compacted.count)

        // Saving the same conversation again adds nothing.
        #expect(merged.mergingHistory(compacted).entries.count == compacted.count)
    }

    @Test
    func mergingADivergingHistoryBranchesFromTheCommonPrefix() {
        let first = [
            AgentRuntimeMessage(role: .user, content: "Question"),
            AgentRuntimeMessage(role: .assistant, content: "Answer one"),
            AgentRuntimeMessage(role: .user, content: "Follow-up"),
        ]
        let tree = SessionCheckpointTree.fromLinearHistory(first, sessionID: "test")
        let rewritten = [
            AgentRuntimeMessage(role: .user, content: "Question"),
            AgentRuntimeMessage(role: .assistant, content: "Answer two"),
        ]

        let merged = tree.mergingHistory(rewritten)

        // The active path is the new conversation; the old answer stays as the
        // abandoned branch it was.
        #expect(merged.activeMessages.map(\.content) == rewritten.map(\.content))
        #expect(merged.entries.count == first.count + 1)
        let rootID = merged.entries[0].id
        #expect(merged.entries.filter { $0.parentID == rootID }.count == 2)
    }

    // MARK: - Codable round-trip

    @Test
    func codableRoundTripPreservesTree() throws {
        let messages = [
            AgentRuntimeMessage(role: .user, content: "Hello"),
            AgentRuntimeMessage(role: .assistant, content: "Hi!"),
        ]
        let tree = SessionCheckpointTree.fromLinearHistory(messages, sessionID: "test-123")

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(tree)

        let decoder = PropertyListDecoder()
        let decoded = try decoder.decode(SessionCheckpointTree.self, from: data)

        #expect(decoded.sessionID == "test-123")
        #expect(decoded.entries.count == tree.entries.count)
        #expect(decoded.activeLeafID == tree.activeLeafID)
        #expect(decoded.activeMessages.count == 2)
    }
}
