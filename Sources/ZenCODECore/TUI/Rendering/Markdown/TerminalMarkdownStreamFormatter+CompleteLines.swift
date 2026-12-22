//
//  TerminalMarkdownStreamFormatter+CompleteLines.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalMarkdownStreamFormatter {
    /// Routes a complete line either into the pending multi-line block buffer
    /// or to immediate rendering, flushing the block when the line no longer
    /// belongs to it.
    mutating func handleCompleteLine(
        _ line: String,
        appendsNewline: Bool = true
    ) -> String {
        let newline = appendsNewline ? "\n" : ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        // Fences are presentation boundaries, never literal terminal output.
        // The exact opening marker/run is retained so shorter inner runs and
        // fence-looking payload text remain code rather than being discarded.
        if var activeCodeFence {
            if isClosingCodeFence(line, for: activeCodeFence) {
                self.activeCodeFence = nil
                return flushBlock() + newline
            }
            let diffKind = TerminalCodeBlockRenderer.isDiffLanguage(activeCodeFence.language)
                ? activeCodeFence.diffState.classify(
                    TerminalCodeBlockRenderer.diffSourceLine(line, language: activeCodeFence.language)
                ) : nil
            let rows = TerminalCodeBlockRenderer.renderCodeLine(
                line,
                language: activeCodeFence.language,
                width: codeBlockWidth,
                palette: palette,
                diffKind: diffKind,
                usesEraseToEndOfLine: codeBlocksUseEraseToEndOfLine,
                syntaxState: &activeCodeFence.syntaxState
            )
            self.activeCodeFence = activeCodeFence
            return rows.joined(separator: "\n") + newline
        }

        if let openingFence = openingCodeFence(in: line) {
            let flushed = flushBlock()
            activeCodeFence = openingFence
            let header = TerminalCodeBlockRenderer.renderHeader(
                language: openingFence.language,
                width: codeBlockWidth,
                palette: palette,
                usesEraseToEndOfLine: codeBlocksUseEraseToEndOfLine
            )
            return flushed + header + newline
        }

        // Continue or start a multi-line block.
        if blockKind == .tableCandidate {
            if isTableDelimiterRow(trimmed) {
                blockKind = .table
                blockLines.append(line)
                // The delimiter itself can be the oversized line. Enforce the
                // table cap at confirmation time rather than waiting for a body
                // row, otherwise a two-line pathological table remains buffered
                // indefinitely until another delta arrives.
                return shouldFlushBufferedBlock() ? flushBufferedBlockForSafety() : ""
            }

            let flushed = flushBlock()
            return flushed + handleCompleteLine(line, appendsNewline: appendsNewline)
        }

        if blockKind == .blockQuote, confirmsQuotedTable(trimmed) {
            blockKind = .quotedTable
        }
        if blockKind != nil {
            // Lists and blockquotes stream incrementally: when a new top-level
            // item or quote line begins, the buffered content is already a
            // complete, self-contained block and can be rendered right away.
            // This keeps list-heavy model responses from appearing only at the
            // end of the stream. Tables still buffer fully (layout needs it).
            if shouldStreamIncrementally(forLine: line, trimmed: trimmed) {
                // A blockquote with an open `**` span keeps buffering until it
                // closes, otherwise the bold run would be lost; the hard cap
                // bounds the wait for a stray closer.
                if blockKind == .blockQuote, !bufferedStrongMarkersAreBalanced() {
                    blockLines.append(line)
                    return isPastHardBufferCap() ? flushBlock() : ""
                }
                // A change in top-level list type (bullet ↔ ordered) starts a new
                // markdown list block: flush the whole previous block (keeping
                // the visual separation between the two list types) and restart
                // with fresh numbering state.
                if blockKind == .list,
                   listMarkerTypeChanged(toOrdered: leadingOrderedNumber(in: trimmed) != nil) {
                    // Flush the previous list block, adding a blank line after it
                    // so the visual separation between the two list types matches
                    // what the markdown document renderer produces.
                    let flushed = flushBlock()
                    beginListBlock(line: line, trimmed: trimmed)
                    return flushed + "\n"
                }
                let kind = blockKind
                let flushed = flushBlock()
                blockKind = kind
                // Restart the block with the incoming line so its continuation
                // lines (nested items, wrapped quote text) stay buffered until
                // they close, preserving nested-list and multi-paragraph runs.
                blockLines = [line]
                return flushed
            }
            if lineContinuesBlock(line, trimmed: trimmed) {
                if tableTruncated {
                    // The active table block already hit its cap and emitted a
                    // truncation marker. Discard further table rows so buffering
                    // stays bounded; the block stays open until a non-table line
                    // ends it (preserving that text). The marker already signals
                    // the data loss, so emitting these rows as raw prose would
                    // only add noise and could never reconstruct the table.
                    return ""
                }
                blockLines.append(line)
                return shouldFlushBufferedBlock() ? flushBufferedBlockForSafety() : ""
            }
            let flushed = flushBlock()
            return flushed + handleCompleteLine(line, appendsNewline: appendsNewline)
        }

        if let kind = blockKind(forStartLine: trimmed) {
            if kind == .list {
                // Record ordered-list state up front so incremental flushes can
                // keep ascending numbers across separately-rendered items.
                beginListBlock(line: line, trimmed: trimmed)
            } else {
                blockKind = kind
                blockLines = [line]
            }
            return shouldFlushBufferedBlock() ? flushBufferedBlockForSafety() : ""
        }

        return renderCompleteLine(line, appendsNewline: appendsNewline)
    }

    // MARK: - Incremental prose streaming

    /// Completes a line whose prefix was already streamed as plain text: only the
    /// un-emitted tail is output, rendered inline so late markers are formatted.
    func completePartiallyEmittedLine(
        _ tail: String,
        appendsNewline: Bool = true,
        forcesMarkdownParsing: Bool = false
    ) -> String {
        let newline = appendsNewline ? "\n" : ""
        if thinkingTitle == .closed, tail == "*" { return newline }
        if thinkingTitle == .open, !tail.isEmpty {
            // Recreate just the opening context for a title whose plain prefix
            // has streamed. The regular parser owns nested Markdown in the tail.
            return renderParsedInlineFragment(thinkingTitleDocument(tail)) + newline
        }
        return (tail.isEmpty
            ? ""
            : renderInlineFragment(tail, forcesMarkdownParsing: forcesMarkdownParsing)) + newline
    }
}
