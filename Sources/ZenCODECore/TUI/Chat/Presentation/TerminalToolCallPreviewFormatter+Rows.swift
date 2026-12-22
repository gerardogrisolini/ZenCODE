//
//  TerminalToolCallPreviewFormatter+Rows.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/11/26.
//

import Foundation
import ZenCODERuntime

extension TerminalToolCallPreviewFormatter {
    // MARK: - Header

    /// The path is only accumulated: it selects the language of the source
    /// text and identifies the call, but the header stays the tool name alone,
    /// so it is the same whether the path arrives before or after the source
    /// text, and nothing is written. The compact tool block shows the path on
    /// its status row.
    mutating func appendPath(_ text: String) -> String {
        path += text
        return ""
    }

    func headerTitle() -> String {
        guard let tool else {
            return ""
        }
        let title = "\(ToolCallPresentation.toolIcon(for: tool.name))  \(tool.name)"
        return styled(title, TerminalStyle.Tool.title)
    }

    /// Reopens the header of the suspended call with the tool name alone and
    /// closes it at once: only source text reopens a call, and it goes on from
    /// the row after the header.
    mutating func reopen() -> String {
        isSuspended = false
        headerIsOpen = true
        return headerTitle() + closeHeader()
    }

    mutating func closeHeader() -> String {
        guard headerIsOpen else {
            return ""
        }
        headerIsOpen = false
        return "\n"
    }

    // MARK: - Source rows

    /// One scalar of an edit list: the source text it decodes to is drawn row
    /// by row with the marker of its string, and the end of a string closes
    /// its row, as the end of the `old` or `new` argument of `local.edit`
    /// does. Edits follow one another without a separator.
    mutating func appendEdit(
        _ scalar: Unicode.Scalar,
        columns: () -> Int
    ) -> String {
        var output = ""
        for event in editList.consume(scalar) {
            switch event {
            case let .scalar(decoded, marker):
                output += appendCode(decoded, marker: marker, columns: columns)
            case let .stringEnded(marker):
                output += closeRow(marker: marker, columns: columns)
                // The next string is another source.
                syntaxState = TerminalCodeBlockRenderer.SyntaxState()
            }
        }
        return output
    }

    // MARK: - Patch rows

    /// One scalar of a patch: it is written with the rules of source text
    /// without a marker and kept in the raw text of its line, and a line break
    /// ends the line (see ``ParameterRole/patch``).
    mutating func appendPatch(
        _ scalar: Unicode.Scalar,
        columns: () -> Int
    ) -> String {
        if Self.absorbsLineBreak(
            scalar,
            rowWasEnded: &rowWasEndedByInterruption,
            pairsLineFeed: &swallowsLineFeed
        ) {
            // The line break that completes a row an interruption ended ends
            // its line too; the line feed of a CRLF has no line open.
            if !patchLine.isEmpty {
                _ = completePatchLine(columns: columns)
            }
            return ""
        }
        switch scalar {
        case "\n", "\r":
            let output = completePatchLine(columns: columns) + "\n"
            resetRow()
            swallowsLineFeed = scalar == "\r"
            return output
        default:
            patchLine.unicodeScalars.append(scalar)
            return appendSourceScalar(scalar, marker: nil)
        }
    }

    /// Classifies the patch line that ended, and returns the repaint of its
    /// row when the row holds the whole line and can be repainted. A file
    /// header selects the language of the lines that follow it.
    private mutating func completePatchLine(columns: () -> Int) -> String {
        let kind = diffState.classify(patchLine)
        let output: String
        if patchLineIsSplit {
            output = ""
        } else {
            let language = language
            let palette = palette
            output = repaint(
                marker: nil,
                background: TerminalCodeBlockRenderer.diffRowTint(kind, palette: palette),
                columns: columns
            ) {
                TerminalCodeBlockRenderer.renderDiffLine(
                    $0,
                    sourceLanguage: language,
                    kind: kind,
                    palette: palette
                )
            }
        }
        if let value = Self.patchFileHeaderPath(in: patchLine, kind: kind) {
            // A header without a usable path (`/dev/null`) leaves only the
            // diff colors.
            language = TextUtilities.normalizedPatchPath(value, stripTabSuffix: true)
                .flatMap(ToolLanguageHint.hint(forPath:))
        }
        patchLine = ""
        patchLineIsSplit = false
        return output
    }

    /// Ends the patch line open at the end of its argument, and its row.
    mutating func closePatchRow(columns: () -> Int) -> String {
        let repainted = patchLine.isEmpty ? "" : completePatchLine(columns: columns)
        let output = row.isEmpty ? "" : repainted + "\n"
        resetRow()
        return output
    }

    /// Ends the row of the open patch line on screen before other output, but
    /// not the line, which goes on after the call reopens.
    mutating func suspendPatchRow() -> String {
        guard !row.isEmpty else {
            resetRow()
            return ""
        }
        patchLineIsSplit = true
        resetRow()
        return "\n"
    }

    /// The raw path a patch line names when it is a file header: a Begin Patch
    /// section line, or a `+++ ` line classified as a header.
    private static func patchFileHeaderPath(
        in line: String,
        kind: TerminalCodeBlockRenderer.DiffLineKind
    ) -> String? {
        // Diff markers are ASCII bytes, so prefixes are compared on UTF-8.
        let prefix = patchSectionPrefixes.first { line.utf8.starts(with: $0.utf8) }
            ?? (kind == .header && line.utf8.starts(with: "+++ ".utf8) ? "+++ " : nil)
        guard let prefix else {
            return nil
        }
        return String(decoding: line.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    /// The target the tool block shows for the patch the call applies: the
    /// text of `patch` unless it is empty, otherwise the one of `diff`, as
    /// `local.applyPatch` chooses; empty when it names no file.
    func patchTarget() -> String {
        let patch = patchTexts["patch"].flatMap { $0.isEmpty ? nil : $0 }
            ?? patchTexts["diff"]
            ?? ""
        return ToolCallPresentation.patchDisplayTarget(from: ["patch": patch]) ?? ""
    }

    /// Whether `scalar` is a line break that completes a row already ended on
    /// screen, and so writes nothing: the line break right after an
    /// interruption that ended a row, or the line feed of a CRLF whose carriage
    /// return ended the row. `rowWasEnded` and `pairsLineFeed` are the state of
    /// ``rowWasEndedByInterruption`` and ``swallowsLineFeed``, updated as the
    /// scalar changes them.
    static func absorbsLineBreak(
        _ scalar: Unicode.Scalar,
        rowWasEnded: inout Bool,
        pairsLineFeed: inout Bool
    ) -> Bool {
        if rowWasEnded {
            rowWasEnded = false
            if scalar == "\n" || scalar == "\r" {
                // The interruption already broke this row on screen.
                pairsLineFeed = scalar == "\r"
                return true
            }
        }
        if pairsLineFeed {
            pairsLineFeed = false
            if scalar == "\n" {
                return true
            }
        }
        return false
    }

    mutating func appendCode(
        _ scalar: Unicode.Scalar,
        marker: CodeMarker?,
        columns: () -> Int
    ) -> String {
        if Self.absorbsLineBreak(
            scalar,
            rowWasEnded: &rowWasEndedByInterruption,
            pairsLineFeed: &swallowsLineFeed
        ) {
            return ""
        }
        switch scalar {
        case "\n", "\r":
            // CRLF and a lone CR break the row like LF, as the tool blocks
            // normalize them; neither reaches the terminal as a cursor move.
            // An empty row still carries its marker and, when it has one, the
            // tint of the whole row: the repaint reaches the right edge from
            // the marker alone. A channel that is not interactive, or a row
            // too narrow to repaint, keeps the plain marker.
            let rowText: String
            if row.isEmpty {
                let repainted = repaintSourceRow(
                    marker: marker,
                    background: rowBackground(marker),
                    columns: columns
                )
                rowText = repainted.isEmpty ? markerText(marker) : repainted
            } else {
                rowText = repaintSourceRow(
                    marker: marker,
                    background: rowBackground(marker),
                    columns: columns
                )
            }
            let output = rowText + "\n"
            resetRow()
            swallowsLineFeed = scalar == "\r"
            return output
        default:
            return appendSourceScalar(scalar, marker: marker)
        }
    }

    /// One scalar of source text that is not a line break, written on the
    /// current row.
    private mutating func appendSourceScalar(
        _ scalar: Unicode.Scalar,
        marker: CodeMarker?
    ) -> String {
        switch scalar {
        case "\t":
            // Tabs are expanded from the source column zero, not from the
            // marker, as the diff renderer does.
            let spaces = Self.tabWidth - rowWidth % Self.tabWidth
            return appendRowText(String(repeating: " ", count: spaces), marker: marker)
        default:
            // A control scalar becomes its visible picture, a bidi or join
            // control the replacement glyph: the text written and the text
            // highlighted are the same terminal-safe text.
            return appendRowText(
                TerminalCodeBlockRenderer.terminalSafeSourceLine(String(scalar)),
                marker: marker
            )
        }
    }

    private mutating func appendRowText(_ text: String, marker: CodeMarker?) -> String {
        guard !text.isEmpty else {
            return ""
        }
        let output = (row.isEmpty ? markerText(marker) : "") + text
        row += text
        rowWidth += TerminalANSIText.visibleWidth(text)
        if rowIsPrintableASCII {
            rowIsPrintableASCII = text.unicodeScalars.allSatisfy {
                (0x20...0x7E).contains($0.value)
            }
        }
        return output
    }

    /// The colored copy of the current source row, written over the plain one
    /// from its first cell, or nothing when that copy could cover different
    /// cells. The width is read last, only for a row that would otherwise be
    /// repainted.
    ///
    /// The row is highlighted with what the rows before it left open
    /// (``syntaxState``), and leaves open what it opens. It is tokenized
    /// whether or not it is repainted: a row with non-ASCII text or wider than
    /// the terminal is not repainted but still opens or closes a comment. A
    /// channel that is not interactive repaints nothing, so nothing is
    /// tokenized. A row that an interruption ended is a row of its own.
    mutating func repaintSourceRow(
        marker: CodeMarker?,
        background: String?,
        columns: () -> Int
    ) -> String {
        let language = language
        let palette = palette
        var state = syntaxState
        var isHighlighted = false
        let output = repaint(marker: marker, background: background, columns: columns) {
            isHighlighted = true
            return TerminalCodeBlockRenderer.renderLine(
                $0,
                language: language,
                palette: palette,
                syntaxState: &state
            )
        }
        if isInteractive, !isHighlighted, !row.isEmpty {
            _ = TerminalCodeBlockRenderer.renderLine(
                row,
                language: language,
                palette: palette,
                syntaxState: &state
            )
        }
        syntaxState = state
        return output
    }

    /// ``repaintSourceRow(marker:background:columns:)`` with the colored copy
    /// of the row that `highlight` returns, called only for a row that may be
    /// repainted.
    /// A row with a `background` tint is repainted even when its colors would
    /// look the same, since the tint alone changes it.
    private func repaint(
        marker: CodeMarker?,
        background: String?,
        columns: () -> Int,
        highlight: (String) -> String
    ) -> String {
        // A row with a tint is repainted even when it holds no source text:
        // an empty line of an addition or a removal is still a tinted row.
        guard isInteractive, rowIsPrintableASCII, !row.isEmpty || background != nil else {
            return ""
        }
        let highlighted = highlight(row)
        guard background != nil || highlighted != row,
              TerminalANSIText.stripANSI(highlighted) == row else {
            return ""
        }
        let markerWidth = marker.map { $0.text.utf8.count } ?? 0
        let rowCells = TerminalTextMetrics.displayWidth(lineInset) + markerWidth + row.utf8.count
        guard rowCells < columns() else {
            return ""
        }
        let content = markerText(marker) + highlighted
        // A row with text was written plain first: its copy goes back to the
        // first cell and rewrites the margin. An empty row has nothing on
        // screen yet, so its copy is its first write, and the writer places
        // the margin before its marker; a carriage return and a margin of its
        // own would put a second margin before the marker.
        let start = row.isEmpty ? "" : "\r\(lineInset)"
        guard let background else {
            return "\(start)\(content)\(TerminalStyle.reset)"
        }
        // The tint covers the whole row, as the background of an artifact row
        // does: every style reset of the row restores it, and `ESC[K` reaches
        // the right edge without writing cells a later resize could wrap.
        let tinted = content.replacingOccurrences(
            of: TerminalStyle.reset,
            with: "\(TerminalStyle.reset)\(background)"
        )
        return "\(start)\(background)\(tinted)\u{1B}[K\(TerminalStyle.reset)"
    }

    /// The tint of a whole row of an edit's old or new text: the one the
    /// artifact rows of a removal or an addition carry.
    func rowBackground(_ marker: CodeMarker?) -> String? {
        switch marker {
        case .removal: palette.diffRemovalBackground
        case .addition: palette.diffAdditionBackground
        case nil: nil
        }
    }

    private func markerText(_ marker: CodeMarker?) -> String {
        guard let marker else {
            return ""
        }
        let color = marker == .removal ? palette.diffRemoval : palette.diffAddition
        return styled(marker.text, color)
    }

    private func styled(_ text: String, _ style: String) -> String {
        isInteractive ? "\(style)\(text)\(TerminalStyle.reset)" : text
    }

    mutating func resetRow() {
        row = ""
        rowWidth = 0
        rowIsPrintableASCII = true
        swallowsLineFeed = false
        rowWasEndedByInterruption = false
    }

    mutating func resetCall() {
        tool = nil
        isSuspended = false
        headerIsOpen = false
        parameter = nil
        editList = EditListDecoder()
        path = ""
        language = nil
        diffState = TerminalCodeBlockRenderer.DiffState()
        syntaxState = TerminalCodeBlockRenderer.SyntaxState()
        patchLine = ""
        patchLineIsSplit = false
        patchArgument = ""
        patchTexts = [:]
        resetRow()
    }
}
