//
//  TerminalContextCompactionBlockTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Testing
import ZenCODERuntime
@testable import ZenCODECore

/// The block the terminal writes when the runtime compacts the conversation
/// by itself (``TerminalContextCompactionBlock``), alone and written into the
/// transcript by the render coordinator.
@Suite
struct TerminalContextCompactionBlockTests {
    private static let escape = "\u{1B}"

    private static func compaction(
        trigger: DirectAgentContextCompaction.Trigger = .automatic,
        original: Int = 182_400,
        compacted: Int = 41_200,
        window: Int? = 200_000,
        summarized: Int = 38,
        kept: Int = 6,
        images: Int = 1,
        files: Int = 0
    ) -> DirectAgentContextCompaction {
        DirectAgentContextCompaction(
            trigger: trigger,
            originalEstimatedTokenCount: original,
            estimatedTokenCount: compacted,
            contextWindowTokens: window,
            summarizedMessageCount: summarized,
            keptRecentMessageCount: kept,
            removedImageCount: images,
            removedFileCount: files
        )
    }

    private static func rows(
        _ compaction: DirectAgentContextCompaction,
        width: Int
    ) -> [String] {
        TerminalContextCompactionBlock.rows(for: compaction, width: width, isStyled: false)
    }

    private static func visibleWidth(_ row: String) -> Int {
        TerminalANSIText.visibleWidth(row)
    }

    // MARK: - Content

    @Test
    func automaticCompactionShowsTokensMessagesAndRemovedImage() {
        let rows = Self.rows(Self.compaction(), width: 78)

        #expect(rows == [
            "╭─ Context compacted · automatic ───────────────╮",
            "│ Tokens    182.4k → 41.2k est. (window 200.0k) │",
            "│ Messages  38 removed · 6 recent kept          │",
            "│ Removed   1 image                             │",
            "╰───────────────────────────────────────────────╯"
        ])
    }

    @Test
    func removedMessagesAreNotPromisedAsSummarized() {
        let history = (0..<16).map { index in
            AgentRuntimeMessage(role: index.isMultiple(of: 2) ? .user : .assistant,
                                content: String(repeating: "Word ", count: 196))
        }
        let result = AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            history, budget: .init(contextWindowTokens: 3_334)
        )
        #expect(result.compactedSystemPrompt == "")
        let notice = DirectAgentContextCompaction(trigger: .automatic, result: result)
        let rows = Self.rows(notice, width: 78)
        #expect(rows.contains { $0.contains("12 removed · 4 recent kept") })
        let search = ContextCompactionFormatting.searchText(for: notice)
        #expect(search.contains("Messages 12 removed · 4 recent kept"))
    }

    // MARK: - Width

    @Test
    func noRowEverExceedsTheWidth() {
        let compactions = [
            Self.compaction(),
            Self.compaction(trigger: .contextLimitRetry, images: 12, files: 3),
            Self.compaction(original: 1_234_567, compacted: 987_654, window: 1_048_576, summarized: 1_240, kept: 12)
        ]
        for compaction in compactions {
            for width in [120, 80, 60, 40, 33, 32, 31, 24, 20, 12, 8, 4, 2, 1] {
                for row in Self.rows(compaction, width: width) {
                    #expect(
                        Self.visibleWidth(row) <= width,
                        "a row is wider than \(width) columns: \(row)"
                    )
                }
            }
        }
    }

    // MARK: - In the transcript

    private static func coordinator(
        columns: Int,
        isTerminal: Bool,
        stdinIsTerminal: Bool = true
    ) -> TerminalChatRenderCoordinator {
        TerminalChatRenderCoordinator(
            stdinIsTerminal: stdinIsTerminal,
            standardOutput: nil,
            standardError: nil,
            standardOutputIsTerminal: isTerminal,
            standardErrorIsTerminal: isTerminal,
            cursorTopology: .separate,
            capturesWrites: true,
            streamingFlushDelay: nil,
            columnWidthProvider: { columns }
        )
    }

    private static func standardErrorText(of coordinator: TerminalChatRenderCoordinator) async -> String {
        await coordinator.capturedWriteEvents()
            .filter { $0.channel == .standardError }
            .map(\.text)
            .joined()
    }

    @Test
    func coordinatorWritesTheBlockWithinTheTerminalWidth() async {
        for columns in [80, 40, 24] {
            let coordinator = Self.coordinator(columns: columns, isTerminal: false)
            await coordinator.writeContextCompaction(Self.compaction())
            let text = await Self.standardErrorText(of: coordinator)

            #expect(!text.contains(Self.escape))
            #expect(text.contains("Context compacted"))
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            #expect(lines.count >= 4)
            // The line inset and the free last column come off the width.
            #expect(lines.allSatisfy { Self.visibleWidth($0) <= columns - 1 }, "wider than \(columns) columns")
            #expect(lines.allSatisfy { $0.hasPrefix(" ") })
        }
    }
}
