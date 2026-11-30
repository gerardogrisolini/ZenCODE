import Testing
import ZenAppTranscript

@testable import ZenCODEApp

@Suite("Sub-agent live reasoning")
struct ZenSubAgentLiveThoughtTests {
    @Test("the block of a phase has an ordinal before its reasoning streams")
    func onlyTheThinkingBlockHasAnOrdinal() {
        #expect(ZenSubAgentLiveThought.ordinal(.thought("x"), afterReasoningRows: 2) == 2)
        #expect(ZenSubAgentLiveThought.ordinal(.thinkingPlaceholder, afterReasoningRows: 2) == 2)
        #expect(ZenSubAgentLiveThought.ordinal(.none, afterReasoningRows: 0) == nil)
    }

    @Test("every ordinal is a block of its own")
    func ordinalsHaveDistinctIDs() {
        #expect(ZenSubAgentLiveThought.rowID(0) != ZenSubAgentLiveThought.rowID(1))
        #expect(ZenSubAgentLiveThought.rowID(2) == ZenSubAgentLiveThought.rowID(2))
    }

    @Test("the block of a phase stays open when the transcript reads its row")
    func blockStaysOpenAcrossTheHandOver() throws {
        var expansion = ZenThoughtExpansion()
        // Two closed reasoning rows, then the phase that streams.
        expansion.open(streamingRow: ZenSubAgentLiveThought.rowID(2), ordinal: 2)
        #expect(expansion.isExpanded(2))
        // The phase ends: the transcript reads its row with the same ordinal,
        // and the block the phase had is still the open one.
        #expect(expansion.isExpanded(2))
        expansion.open(streamingRow: ZenSubAgentLiveThought.rowID(2), ordinal: 2)
        #expect(expansion.isExpanded(2))
        // The next phase waits until the previous block has closed and the
        // transcript has reached the bottom of the collapsed layout.
        expansion.open(streamingRow: ZenSubAgentLiveThought.rowID(3), ordinal: 3)
        #expect(expansion.expandedOrdinal == nil)
        expansion.finish(try #require(expansion.pending))
        #expect(expansion.isExpanded(3))
        #expect(!expansion.isExpanded(2))
    }
}
