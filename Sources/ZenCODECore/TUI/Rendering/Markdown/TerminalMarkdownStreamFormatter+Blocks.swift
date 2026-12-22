//
//  TerminalMarkdownStreamFormatter+Blocks.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

import Foundation
import Markdown
import ZenCODERuntime

extension TerminalMarkdownStreamFormatter {
    /// Renders and clears the buffered multi-line block, parsing it as a single
    /// markdown document so nested structure is preserved.
    mutating func flushBlock() -> String {
        guard let kind = blockKind, !blockLines.isEmpty else {
            blockKind = nil
            blockLines = []
            tableTruncated = false
            return ""
        }
        let lines = blockLines
        blockKind = nil
        blockLines = []
        tableTruncated = false
        return renderBlock(lines: lines, kind: kind)
    }

    /// Renders an arbitrary slice of buffered lines as a single markdown
    /// document. Shared by the full-block flush and the incremental/partial
    /// list flushes so ordered-list renumbering is applied consistently.
    private mutating func renderBlock(lines: [String], kind: BlockKind) -> String {
        var sourceLines = kind == .list ? compactListBlockLines(lines) : lines
        if kind == .list, streamingOrderedStart != nil {
            let renumbered = renumberTopLevelOrderedMarkers(sourceLines, from: nextOrderedNumber)
            sourceLines = renumbered.lines
            nextOrderedNumber = renumbered.next
        }
        let source = sanitizedMarkdownSource(sourceLines.joined(separator: "\n"))
        var renderer = makeRenderer()
        return renderer.visit(Document(parsing: source)) + "\n"
    }

    func shouldFlushBufferedBlock() -> Bool {
        // Tables need the whole block for layout, so both a confirmed table and
        // its one-line candidate (an arbitrarily long header awaiting a
        // delimiter) use the dedicated cap; a partial table never takes the
        // generic flush, which would yield an incoherent layout.
        if blockKind == .table || blockKind == .quotedTable || blockKind == .tableCandidate {
            return exceedsBufferCap(
                lineCount: Self.maxBufferedTableLineCount,
                characterCount: Self.maxBufferedTableCharacterCount
            )
        }
        return exceedsBufferCap(
            lineCount: Self.maxBufferedBlockLineCount,
            characterCount: Self.maxBufferedBlockCharacterCount
        )
    }

    private func exceedsBufferCap(lineCount: Int, characterCount: Int) -> Bool {
        blockLines.count >= lineCount
            || blockLines.reduce(0) { $0 + $1.count } >= characterCount
    }

    /// Handles the safety-limit trigger. For lists, flush only the completed
    /// top-level items and keep the still-open item buffered so its nested
    /// children are never promoted to the top level. Only fall back to a full
    /// flush past the much higher hard cap to avoid unbounded buffering.
    mutating func flushBufferedBlockForSafety() -> String {
        // Tables: render the rows accumulated so far as a complete table and
        // append an explicit dim truncation marker, then mark the block as
        // truncated so subsequent rows are discarded. This never flushes a
        // half-table as raw markdown, which would corrupt the column layout.
        if blockKind == .table || blockKind == .quotedTable {
            return flushTruncatedTable()
        }
        if blockKind == .list {
            if let partial = flushCompletedListItems(), !partial.isEmpty {
                return partial
            }
            // No completed item to split off (a single deeply-nested item).
            // Keep buffering until the hard cap, preserving hierarchy in the
            // common case; force-flush only as a last resort.
            return isPastHardBufferCap() ? flushBlock() : ""
        }
        // A blockquote with an open `**` span must defer flush until the span
        // closes (or the hard cap), matching the guard in handleCompleteLine.
        if blockKind == .blockQuote, !bufferedStrongMarkersAreBalanced() {
            return isPastHardBufferCap() ? flushBlock() : ""
        }
        return flushBlock()
    }

    /// Explicit degradation for a table past its buffering cap: the buffered rows
    /// render as one coherent table followed by a dim truncation marker. The
    /// block stays open so further rows are discarded (bounded memory),
    /// while a following non-table line ends it normally and is never lost.
    private mutating func flushTruncatedTable() -> String {
        let lines = blockLines
        blockLines = []
        tableTruncated = true
        return renderBlock(lines: lines, kind: .table)
            + "\(Self.dim)\(Self.tableTruncationMarker)\(Self.reset)\n"
    }

    /// Whether the buffered block has exceeded the much higher hard cap used
    /// only as a last resort to bound buffering on pathological inputs.
    func isPastHardBufferCap() -> Bool {
        exceedsBufferCap(
            lineCount: Self.hardBufferedBlockLineCount,
            characterCount: Self.hardBufferedBlockCharacterCount
        )
    }

    /// Whether the incoming top-level list marker is a different type (ordered
    /// vs unordered) than the current list block. In markdown such a change
    /// starts a new list block, so the old one should be flushed in full and
    /// numbering state reset.
    func listMarkerTypeChanged(toOrdered newIsOrdered: Bool) -> Bool {
        newIsOrdered != (streamingOrderedStart != nil)
    }

    /// Flushes every completed top-level list item, leaving the last
    /// (still-open) item and its continuation/nested lines buffered. Returns nil
    /// when there is no completed item to split off (only one open item).
    private mutating func flushCompletedListItems() -> String? {
        guard blockKind == .list,
              let split = lastTopLevelItemStartIndex(in: blockLines),
              split > 0 else {
            return nil
        }
        let toFlush = Array(blockLines[..<split])
        blockLines = Array(blockLines[split...])
        return renderBlock(lines: toFlush, kind: .list)
    }

    /// Starts a fresh list block and records whether it is an ordered list so
    /// the streaming flush can keep ascending numbers across separately-rendered
    /// items (the common "1./1./1." lazy convention renders as 1./2./3.).
    mutating func beginListBlock(line: String, trimmed: String) {
        blockKind = .list
        blockLines = [line]
        if let start = leadingOrderedNumber(in: trimmed) {
            streamingOrderedStart = start
            nextOrderedNumber = start
        } else {
            streamingOrderedStart = nil
            nextOrderedNumber = 0
        }
    }

    mutating func renderCompleteLine(
        _ line: String,
        appendsNewline: Bool
    ) -> String {
        let newline = appendsNewline ? "\n" : ""

        guard mayContainMarkdown(in: line) else {
            return "\(line)\(newline)"
        }

        let parsed = leadingIndent(in: sanitizedMarkdownSource(line))
        var renderer = makeRenderer()
        return "\(parsed.indent)\(renderer.visit(Document(parsing: parsed.body)))\(newline)"
    }
}
