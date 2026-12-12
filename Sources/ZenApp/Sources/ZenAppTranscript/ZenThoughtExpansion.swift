//
//  ZenThoughtExpansion.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Which reasoning block of a transcript is open.
//

import Foundation

/// The reasoning block a transcript shows open: at most one, by the ordinal of
/// the block among the reasoning rows of the transcript.
///
/// The block the model reasons in opens when it streams, and stays open
/// when the reasoning ends, as a closed row with the same ordinal, until a
/// later block opens: the next one the model streams, or one the operator
/// clicks. A block the operator collapses while it still streams does not
/// open again for its remaining tokens, and a transcript that never streamed
/// (a loaded session) starts with every block closed.
public struct ZenThoughtExpansion: Equatable, Sendable {
    /// The ordinal of the open block; `nil` when every block is closed. It is
    /// the only state that decides which block shows its reasoning.
    public private(set) var expandedOrdinal: Int?
    /// Identifies the collapsed layout that must reach the bottom before a
    /// replacement opens. Late geometry from another switch cannot finish it.
    public struct Pending: Equatable, Sendable {
        fileprivate let id = UUID()
        fileprivate let ordinal: Int
    }

    public private(set) var pending: Pending?

    /// The live row ``open(streamingRow:ordinal:)`` last accepted. A click
    /// does not change it, so a block the operator closed while it streams
    /// does not open again for the tokens that follow.
    public private(set) var streamingRowID: String?

    public init() {}

    /// The block at `ordinal` is open. A row without an ordinal (everything
    /// but the reasoning) is never open.
    public func isExpanded(_ ordinal: Int?) -> Bool {
        guard let ordinal else { return false }
        return ordinal == expandedOrdinal
    }

    /// The reasoning block of the live row `rowID`, whose block has `ordinal`,
    /// started streaming: it opens (the block before closes). A row already
    /// seen does nothing, so a block the operator collapsed stays collapsed
    /// while it streams.
    public mutating func open(streamingRow rowID: String, ordinal: Int) {
        guard rowID != streamingRowID else { return }
        streamingRowID = rowID
        request(ordinal)
    }

    /// Clicking the open or pending block cancels its expansion.
    public mutating func toggle(_ ordinal: Int) {
        if expandedOrdinal == ordinal || pending?.ordinal == ordinal {
            expandedOrdinal = nil
            pending = nil
        } else {
            request(ordinal)
        }
    }

    private mutating func request(_ ordinal: Int) {
        if expandedOrdinal == ordinal || pending?.ordinal == ordinal { return }
        if expandedOrdinal != nil || pending != nil {
            expandedOrdinal = nil
            pending = Pending(ordinal: ordinal)
        } else {
            expandedOrdinal = ordinal
        }
    }

    /// Called with the switch that was measured, not the latest request.
    public mutating func finish(_ measured: Pending) {
        guard pending == measured else { return }
        expandedOrdinal = measured.ordinal
        pending = nil
    }
}
