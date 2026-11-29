import Testing

@testable import ZenAppTranscript

@Suite("Reasoning expansion")
struct ZenThoughtExpansionTests {
    @Test("a block stays open when its reasoning ends")
    func staysOpenWhenReasoningEnds() {
        var expansion = ZenThoughtExpansion()
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        #expect(expansion.isExpanded(0))
        // The reasoning ends and the block becomes a closed row with the same
        // ordinal: the live row it streamed in reports itself again, which
        // changes nothing.
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        #expect(expansion.isExpanded(0))
    }

    @Test("the next block closes the one before")
    func nextBlockClosesPrevious() throws {
        var expansion = ZenThoughtExpansion()
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        expansion.open(streamingRow: "b2-thought", ordinal: 1)
        #expect(!expansion.isExpanded(0))
        #expect(!expansion.isExpanded(1))
        expansion.finish(try #require(expansion.pending))
        #expect(expansion.isExpanded(1))
    }

    @Test("a newer request supersedes the collapsed layout being measured")
    func staleLayoutCannotOpenABlock() throws {
        var expansion = ZenThoughtExpansion()
        expansion.toggle(0)
        expansion.open(streamingRow: "one", ordinal: 1)
        let first = try #require(expansion.pending)
        expansion.open(streamingRow: "two", ordinal: 2)
        let second = try #require(expansion.pending)
        expansion.finish(first)
        #expect(expansion.expandedOrdinal == nil)
        #expect(expansion.pending == second)
        expansion.toggle(2)
        expansion.finish(second)
        expansion.open(streamingRow: "two", ordinal: 2)
        #expect(expansion.expandedOrdinal == nil)
        #expect(expansion.pending == nil)
    }

    @Test("a block closed while it streams stays closed")
    func collapsedDuringStreamingStaysClosed() {
        var expansion = ZenThoughtExpansion()
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        expansion.toggle(0)
        #expect(!expansion.isExpanded(0))
        // The tokens that follow do not reopen the block.
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        #expect(!expansion.isExpanded(0))
        // The block after it opens as usual.
        expansion.open(streamingRow: "b2-thought", ordinal: 1)
        #expect(!expansion.isExpanded(0))
        #expect(expansion.isExpanded(1))
    }

    @Test("the operator opens one block at a time")
    func operatorOpensOneBlockAtATime() throws {
        var expansion = ZenThoughtExpansion()
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        expansion.open(streamingRow: "b2-thought", ordinal: 1)
        expansion.toggle(0)
        #expect(expansion.expandedOrdinal == nil)
        expansion.finish(try #require(expansion.pending))
        #expect(expansion.isExpanded(0))
        #expect(!expansion.isExpanded(1))
        expansion.toggle(0)
        #expect(!expansion.isExpanded(0))
        #expect(!expansion.isExpanded(1))
    }

    @Test("the block the operator opens survives the tokens that follow")
    func operatorChoiceSurvivesStreaming() throws {
        var expansion = ZenThoughtExpansion()
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        // The operator opens another block while the first one still streams:
        // its remaining tokens do not open the first one again.
        expansion.toggle(2)
        expansion.finish(try #require(expansion.pending))
        #expect(expansion.isExpanded(2))
        #expect(!expansion.isExpanded(0))
        expansion.open(streamingRow: "b1-thought", ordinal: 0)
        #expect(expansion.isExpanded(2))
        #expect(!expansion.isExpanded(0))
        // The block after it opens as usual.
        expansion.open(streamingRow: "b2-thought", ordinal: 1)
        expansion.finish(try #require(expansion.pending))
        #expect(expansion.isExpanded(1))
        #expect(!expansion.isExpanded(2))
    }

    @Test("a row without an ordinal is never open")
    func rowWithoutOrdinalIsNeverOpen() {
        var expansion = ZenThoughtExpansion()
        #expect(!expansion.isExpanded(nil))
        expansion.toggle(2)
        #expect(!expansion.isExpanded(nil))
        #expect(expansion.isExpanded(2))
    }
}
