//
//  TerminalPanelTextBlock.swift
//  ZenCODE
//
//  Rendered text cut into the physical rows of a detail panel as it grows,
//  and the text blocks of a sub-agent's conversation drawn with it.
//

import Foundation
import ZenCODERuntime

/// Cuts rendered text into the physical rows of a panel `width` columns wide,
/// one piece at a time: only the logical row still open is laid out again when
/// more text arrives, so a growing text gives the rows the whole text would.
///
/// The blank rows (blank once the escape sequences are ignored) that open or
/// close the text are dropped, and those in between are kept: a blank row is
/// held until a visible one follows it. With `isStyled` every row carries its
/// own styling: it starts with the SGR style still active at the end of the row
/// before it, and resets the style it leaves open. The rows dropped before the
/// text do not contribute to that style.
struct TerminalPanelRowAccumulator {
    private let width: Int
    private let isStyled: Bool
    /// The physical rows of the logical rows already ended.
    private var rows: [String] = []
    /// The SGR style active after ``rows``.
    private var activeStyle = ""
    /// The logical row the next text continues.
    private var openRow = ""
    /// The blank logical rows ended after ``rows``, kept once a visible row
    /// follows them.
    private var heldBlankRows: [String] = []
    private var hasVisibleRow = false

    init(width: Int, isStyled: Bool) {
        self.width = max(1, width)
        self.isStyled = isStyled
    }

    /// Continues the text with `rendered`, which never splits an escape
    /// sequence.
    mutating func append(_ rendered: String) {
        let pieces = rendered.components(separatedBy: "\n")
        openRow += pieces[0]
        for piece in pieces.dropFirst() {
            endOpenRow()
            openRow = piece
        }
    }

    /// Adds `row`, a whole logical row that is not part of the text: it is
    /// kept even when it is blank, and the blank rows that open the text after
    /// it are still dropped.
    mutating func appendRow(_ row: String) {
        guard isStyled else {
            rows += TerminalANSIText.wrapPreservingWhitespace(row, width: width)
            return
        }
        var styledRow = activeStyle + row
        activeStyle = TerminalANSIText.updatedActiveStyle(activeStyle, scanning: row)
        if !activeStyle.isEmpty {
            styledRow += TerminalStyle.reset
        }
        rows += TerminalANSIText.wrapPreservingWhitespace(styledRow, width: width)
    }

    /// The physical rows of the text so far, as if it ended here.
    func finishedRows() -> [String] {
        var finished = self
        finished.endOpenRow()
        return finished.rows
    }

    private mutating func endOpenRow() {
        let row = openRow
        openRow = ""
        guard !TerminalANSIText.stripANSI(row).trimmingCharacters(in: .whitespaces).isEmpty else {
            if hasVisibleRow {
                heldBlankRows.append(row)
            }
            return
        }
        hasVisibleRow = true
        let blankRows = heldBlankRows
        heldBlankRows = []
        for blankRow in blankRows {
            appendRow(blankRow)
        }
        appendRow(row)
    }
}

/// One text block of a sub-agent's conversation, a response or a reasoning
/// block, as the physical rows of a detail panel: the rendering of the main
/// chat (``TerminalTranscriptTextBlock``) cut at the panel's width
/// (``TerminalPanelRowAccumulator``). The transcript feeds it a whole block at
/// once, the live activity the text as it arrives (``TerminalSubAgentLiveText``).
///
/// A reasoning block opens with the thinking title
/// (``TerminalTranscriptRendering/thinkingTitle(isStyled:)``); a response drops
/// the line feeds that open it. A block without visible text has no row, not
/// even its title.
struct TerminalPanelTextBlock {
    private var block: TerminalTranscriptTextBlock
    private var rows: TerminalPanelRowAccumulator
    private var hasVisibleText = false

    init(_ kind: TerminalTranscriptTextBlock.Kind, width: Int, standardErrorIsTerminal: Bool) {
        block = TerminalTranscriptTextBlock(
            kind,
            isTerminal: standardErrorIsTerminal,
            surface: .panel(width: width)
        )
        rows = TerminalPanelRowAccumulator(width: width, isStyled: standardErrorIsTerminal)
        if kind == .thought {
            rows.appendRow(TerminalTranscriptRendering.thinkingTitle(isStyled: standardErrorIsTerminal))
        }
    }

    /// Continues the block with `delta`, text as the model wrote it.
    mutating func append(_ delta: String) {
        let text = block.kind == .assistant && !block.isStreaming
            ? String(delta.unicodeScalars.drop(while: CharacterSet.newlines.contains))
            : delta
        guard !text.isEmpty else { return }
        block.isStreaming = true
        let normalized = block.normalized(text)
        if !hasVisibleText {
            // A reasoning of control characters alone, spaces on a panel, is
            // not visible.
            hasVisibleText = !(block.kind == .thought ? normalized : text)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        rows.append(block.render(normalized))
    }

    /// The rows of the block so far, as if it ended here: the text its
    /// Markdown still holds back is shown too, and the block goes on.
    func finishedRows() -> [String] {
        guard hasVisibleText else { return [] }
        var block = block
        var rows = rows
        rows.append(block.finish() ?? "")
        return rows.finishedRows()
    }
}
