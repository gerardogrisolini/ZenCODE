//
//  TerminalChat+ToolRendering+Detail.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// Renders a structured detailed row. A side-by-side row draws its two
    /// cells from separate fields, so each is tokenized independently and no
    /// payload sequence can be mistaken for the divider.
    nonisolated static func renderDetailedToolRow(
        _ row: DetailedToolRow,
        codeLanguage: String? = nil,
        contentWidth: Int? = nil
    ) -> String {
        let rendered: String
        switch row {
        case let .text(line):
            let text = renderDetailedToolLine(line, codeLanguage: codeLanguage)
            guard line.hasPrefix("  ") else { return text }
            rendered = text
        case let .parameter(line, highlightsJSON):
            return renderDetailedToolParameterLine(line, highlightsJSON: highlightsJSON)
        case let .code(line):
            rendered = renderCodeAreaLine(
                indentation: line.indentation,
                lineNumber: line.lineNumber,
                content: line.content,
                language: line.contentIsPreHighlighted ? nil : codeLanguage
            )
        case let .diff(cells):
            rendered = renderDiffCodeAreaLine(
                indentation: cells.indentation,
                oldCell: cells.oldCell,
                newCell: cells.newCell,
                language: cells.cellsArePreHighlighted ? nil : codeLanguage
            )
        case let .unifiedDiff(line):
            rendered = renderUnifiedDiffCodeAreaLine(
                indentation: line.indentation,
                marker: line.marker,
                lineNumber: line.lineNumber,
                content: line.content,
                language: line.contentIsPreHighlighted ? nil : codeLanguage
            )
        }
        // Paint only the source viewport, including short rows and the spare
        // cell from an odd side-by-side budget. Reset before EL so the reserved
        // right margin (and any stale background there) uses the host surface.
        let padding = max(0, (contentWidth ?? 0) - TerminalTextMetrics.displayWidth(rendered))
        return rendered + codeAreaBackgroundColor + String(repeating: " ", count: padding)
            + TerminalStyle.reset + "\u{1B}[K"
    }

    /// Renders a source row with a neutral gutter and independently highlighted
    /// content. Keeping the number out of the tokenizer prevents source-language
    /// palettes from coloring it orange.
    nonisolated static func renderCodeAreaLine(
        indentation: String,
        lineNumber: String,
        content: String,
        language: String?
    ) -> String {
        let codeStyle = "\(codeAreaBackgroundColor)\(TerminalMarkdownPalette.dark.codeForeground)"
        return "\(codeAreaBackgroundColor)\(indentation)"
            + "\(toolCodeGutterColor)\(lineNumber)\(DetailedToolCodeLine.gutter)"
            + "\(codeStyle)\(renderCodeAreaFragment(content, language: language))"
    }

    nonisolated static func renderDetailedToolLine(
        _ line: String,
        codeLanguage: String? = nil
    ) -> String {
        if line.hasPrefix("  ") {
            return renderCodeAreaLine(line, language: codeLanguage)
        }
        // Split labeled metadata rows ("label: value") so the label keeps a
        // muted orange while the value uses the peach-orange of compact tool
        // values. The title row (icon + tool name, no leading label colon)
        // stays full orange.
        if let colonIndex = line.firstIndex(of: ":"),
           isDetailedToolLabel(line[..<colonIndex]) {
            let label = line[...colonIndex]
            let value = line[line.index(after: colonIndex)...]
            return "\(toolLabelColor)\(label)\(toolValueColor)\(value)"
        }
        return "\(toolTitleColor)\(line)"
    }

    /// Parameter payloads are highlighted with the shared JSON tokenizer and the
    /// fenced-code palette; punctuation and untokenized text keep the neutral
    /// gray base color, to which token resets are re-anchored so none leaks the
    /// terminal's default foreground. There is no code-area background.
    ///
    /// Rows inside a `"""` block are raw multi-line strings, rendered flat so
    /// prose is never tokenized as data.
    nonisolated static func renderDetailedToolParameterLine(
        _ line: String,
        highlightsJSON: Bool = true
    ) -> String {
        guard highlightsJSON else {
            return "\(toolParameterBaseColor)\(line)"
        }
        let reset = TerminalStyle.reset
        return toolParameterBaseColor + TerminalCodeBlockRenderer
            .renderLine(line, language: "json")
            .replacingOccurrences(of: reset, with: "\(reset)\(toolParameterBaseColor)")
    }

    /// Renders a code snippet fragment over the code background. The enclosing
    /// row renderer owns bounded padding and resets before clearing the margin.
    /// Highlight resets are re-anchored to the background so token colors never
    /// punch holes in the frame.
    nonisolated static func renderCodeAreaLine(
        _ line: String,
        language: String?
    ) -> String {
        "\(codeAreaBackgroundColor)\(renderCodeAreaFragment(line, language: language))"
    }

    /// Renders a single side-by-side diff cell. When the cell carries a
    /// line-number gutter (``<number> │ <content>``), the gutter is painted
    /// with the neutral gray gutter color so the syntax highlighter never
    /// recolors the number — matching the regular code-area rendering.
    nonisolated static func renderDiffCellFragment(
        _ cell: String,
        language: String?
    ) -> String {
        let gutterSeparator = " │ "
        guard let range = cell.range(of: gutterSeparator) else {
            return renderCodeAreaFragment(cell, language: language)
        }
        let numberPart = String(cell[..<range.lowerBound])
        let contentPart = String(cell[range.upperBound...])
        // Only treat the prefix as a line-number gutter when it is entirely
        // numeric or whitespace; otherwise the " │ " belongs to the content.
        let trimmed = numberPart.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty || trimmed.allSatisfy(\.isWholeNumber) else {
            return renderCodeAreaFragment(cell, language: language)
        }
        return "\(toolCodeGutterColor)\(numberPart)\(codeAreaBackgroundColor)\(gutterSeparator)"
            + renderCodeAreaFragment(contentPart, language: language)
    }

    /// The old and new cells of a side-by-side diff must be tokenized as two
    /// independent source lines. In particular, a line comment or an unterminated
    /// string on the old side must not color the divider and hide highlighting on
    /// the new side.
    nonisolated static func renderDiffCodeAreaLine(
        indentation: String,
        oldCell: String,
        newCell: String,
        language: String?
    ) -> String {
        let divider = DetailedToolDiffCells.divider
        return "\(codeAreaBackgroundColor)\(indentation)"
            + renderDiffCellFragment(oldCell, language: language)
            + "\(codeAreaBackgroundColor)\(divider)"
            + renderDiffCellFragment(newCell, language: language)
    }

    /// Renders one stacked unified-diff line inside the same framed code area
    /// used by side-by-side cells. Only the marker is colored as a deletion or
    /// addition; source content is still highlighted independently and every
    /// syntax-renderer reset is re-anchored to the code background.
    nonisolated static func renderUnifiedDiffCodeAreaLine(
        indentation: String,
        marker: String,
        lineNumber: String,
        content: String,
        language: String?
    ) -> String {
        let markerColor = switch marker {
        case "-": TerminalStyle.FileChange.deletion
        case "+": TerminalStyle.FileChange.addition
        default: codeAreaBackgroundColor
        }
        let background = codeAreaBackgroundColor
        return "\(background)\(indentation)\(markerColor)\(marker)\(background) \(toolCodeGutterColor)\(lineNumber)\(background)\(DetailedToolUnifiedDiffLine.gutter)\(renderCodeAreaFragment(content, language: language))"
    }

    nonisolated static func renderCodeAreaFragment(
        _ line: String,
        language: String?
    ) -> String {
        guard let language else {
            // Documentation, plain-text and unknown file types deliberately skip
            // syntax highlighting. Set their foreground explicitly so diff cells
            // cannot inherit the muted gutter color, including after wrapping.
            return "\(TerminalMarkdownPalette.dark.codeForeground)\(line)"
        }
        let reset = TerminalStyle.reset
        return TerminalCodeBlockRenderer
            // Expanded tool snippets always paint their own dark code surface,
            // regardless of the host terminal theme. Keep token colors paired
            // with that surface instead of using the host light-theme palette.
            .renderLine(line, language: language, palette: .dark)
            .replacingOccurrences(of: reset, with: "\(reset)\(codeAreaBackgroundColor)")
    }

    /// Returns whether the text before the first colon looks like a metadata
    /// label (single lowercase word) rather than part of the tool title.
    nonisolated static func isDetailedToolLabel(_ candidate: Substring) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.allSatisfy { $0.isLowercase || $0.isLetter }
    }

    // Orange-family palette: full identity orange for titles, muted terracotta
    // for labels, and peach-orange for compact and expanded metadata values.
    // Parameter JSON keeps the neutral gray base for punctuation while keys,
    // strings and literals use the shared code-block syntax palette.
    nonisolated static let toolTitleColor = TerminalStyle.Tool.title
    nonisolated static let toolLabelColor = TerminalStyle.Tool.label
    nonisolated static let toolValueColor = TerminalStyle.Tool.value
    nonisolated static let toolDurationColor = TerminalStyle.Tool.duration
    nonisolated static let toolParameterBaseColor = TerminalStyle.Tool.parameter
    nonisolated static let toolCodeGutterColor = TerminalStyle.Tool.codeGutter
    // Dark gray background framing the code areas of expanded tool blocks,
    // matching the background used for submitted prompts.
    nonisolated static let codeAreaBackgroundColor = TerminalStyle.Tool.codeBackground
}
