import Testing
import ZenAppSession
import ZenCODECore

@testable import ZenCODEApp

@Suite("Conversation rows")
@MainActor
struct ZenTranscriptRowsTests {
    private func item(_ id: String, _ content: ZenTranscriptItem.Content) -> ZenTranscriptItem {
        ZenTranscriptItem(id: id, turnID: 1, content: content)
    }

    private func thought(_ id: String) -> ZenTranscriptItem {
        item(id, .thought("reasoning of \(id)", isStreaming: false))
    }

    /// A tool call the conversation hides, as the shared chat delivers it.
    private func hiddenCall(_ id: String) -> ZenTranscriptItem {
        item(
            id,
            .toolCall(
                call: DirectAgentToolCall(
                    id: id,
                    name: "agent.message",
                    argumentsObject: [:],
                    argumentsJSON: ""
                ),
                result: nil
            )
        )
    }

    /// The artifacts of a turn, which show in the sidebar instead of a row.
    private func artifacts(_ id: String) -> ZenTranscriptItem {
        item(
            id,
            .fileArtifacts(
                SessionFileArtifactHistory.Turn(number: 1, artifacts: []),
                agentID: nil,
                isSealed: false
            )
        )
    }

    @Test("only the reasoning rows take an ordinal")
    func thoughtOrdinals() {
        let transcript = [
            item("a1", .assistantText("first", isStreaming: false)),
            item("t1", .thought("thinking", isStreaming: false)),
            item("a2", .assistantText("second", isStreaming: false)),
            item("t2", .thought("thinking again", isStreaming: false)),
            item("a3", .assistantText("third", isStreaming: false)),
        ]
        let rows = ZenConversationRow.rows(for: transcript)
        #expect(rows.map(\.id) == ["a1", "t1", "a2", "t2", "a3"])
        #expect(rows.map(\.thoughtOrdinal) == [nil, 0, nil, 1, nil])
    }

    @Test("hidden rows leave the reasoning ordinals alone")
    func hiddenRowsLeaveOrdinalsAlone() {
        let rows = ZenConversationRow.rows(for: [
            thought("t1"),
            hiddenCall("c1"),
            artifacts("f1"),
            item("a1", .assistantText("text", isStreaming: false)),
            thought("t2"),
        ])
        #expect(rows.map(\.id) == ["t1", "a1", "t2"])
        #expect(rows.map(\.thoughtOrdinal) == [0, nil, 1])
    }

    @Test("the live block takes the ordinal of the closed row that replaces it")
    func liveOrdinalMatchesTheClosedRow() {
        let cache = ZenConversationRowCache()
        let closed = [
            thought("t1"),
            item("a1", .assistantText("text", isStreaming: false)),
            thought("t2"),
        ]
        _ = cache.rows(for: closed)
        let liveOrdinal = cache.thoughtCount
        #expect(liveOrdinal == 2)
        // The reasoning ends: its row joins the transcript with the ordinal the
        // live block had, so the block that stays open is the same one.
        let rows = cache.rows(for: closed + [thought("t3")])
        #expect(rows.last?.thoughtOrdinal == liveOrdinal)
    }

    @Test("the cache counts the reasoning rows of the transcript")
    func cacheCountsThoughts() {
        let cache = ZenConversationRowCache()
        _ = cache.rows(for: [
            item("a1", .assistantText("first", isStreaming: false)),
            item("t1", .thought("thinking", isStreaming: false)),
            item("t2", .thought("thinking again", isStreaming: false)),
        ])
        #expect(cache.thoughtCount == 2)
        _ = cache.rows(for: [item("t1", .thought("thinking", isStreaming: false))])
        #expect(cache.thoughtCount == 1)
    }

    @Test("an empty transcript has no rows and no reasoning")
    func emptyTranscript() {
        let cache = ZenConversationRowCache()
        #expect(cache.rows(for: []).isEmpty)
        #expect(cache.thoughtCount == 0)
    }
}
