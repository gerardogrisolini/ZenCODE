//
//  ChatContextCompactionLogTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 18/12/26.
//
//  The compaction of the conversation, as the reducer records it: a log entry
//  that the session transcript does not know.
//

import Testing
@testable import ZenCODERuntime

@Suite
struct ChatContextCompactionLogTests {
    private static let compaction = DirectAgentContextCompaction(
        trigger: .contextLimitRetry,
        originalEstimatedTokenCount: 182_400,
        estimatedTokenCount: 41_200,
        contextWindowTokens: 200_000,
        summarizedMessageCount: 38,
        keptRecentMessageCount: 6,
        removedImageCount: 1,
        removedFileCount: 2
    )

    @Test("The saved transcript never has the compaction: the log rebuilds no message from it")
    func theTranscriptHasNoMessageForTheCompaction() {
        let entries = [
            ChatTurnEntry(sequence: 1, turnID: 1, kind: .userPrompt(text: "Go", attachments: [], origin: .app)),
            ChatTurnEntry(sequence: 2, turnID: 1, kind: .contextCompaction(Self.compaction)),
            ChatTurnEntry(sequence: 3, turnID: 1, kind: .assistantText("Done")),
        ]
        let messages = ChatTurnEntry.transcriptMessages(from: entries)
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.map(\.content) == ["Go", "Done"])
    }
}
