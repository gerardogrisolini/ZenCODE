//
//  TerminalToolLogPanelController+Rows.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 09/11/26.
//

import Foundation
import ZenCODERuntime

extension TerminalToolLogPanelController {
    // MARK: - Rows

    /// ``loadingRow``, muted on a terminal.
    nonisolated static func loadingBodyRow(standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal
            ? "\(TerminalStyle.Text.muted)\(loadingRow)\(TerminalStyle.reset)"
            : loadingRow
    }

    /// The list's entries: one row per record, its title
    /// (``styledTitle(_:standardErrorIsTerminal:mutesTime:)``), in the order of
    /// `records`. An entry's id is the index of its record. On a terminal the
    /// title opens with a reset: the panel draws the focused entry in its
    /// accent, which so colors its `▸` alone, not the time or any other text of
    /// the title left in the default color.
    nonisolated static func choiceEntries(
        _ records: [TerminalToolLogRecord],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        records.enumerated().map { index, record in
            let title = styledTitle(record, standardErrorIsTerminal: standardErrorIsTerminal, mutesTime: true)
            return TerminalSubAgentDetailPanel.ChoiceEntry(
                id: String(index),
                title: standardErrorIsTerminal ? TerminalStyle.reset + title : title
            )
        }
    }

    /// `record`'s title with the tool it names
    /// (``TerminalToolLogRecord/tool``) in the color of the tool names of the
    /// chat (`TerminalStyle.Tool.title`) and the parameter that follows it
    /// (``TerminalToolLogRecord/parameter``) in the color of the chat's tool
    /// targets (`TerminalStyle.Tool.value`), as far as the title shows it. The
    /// marker of the outcome that opens the title
    /// (``TerminalToolLogRecord/succeededMarker``,
    /// ``TerminalToolLogRecord/failedMarker``) stays in front, in the opaque
    /// green or red of its outcome (`TerminalStyle.Status.toolLogSucceeded`,
    /// `TerminalStyle.Status.toolLogFailed`), and the tool is colored whether
    /// a time comes before it or not. The timestamp is gray when `mutesTime`
    /// is true (the list). Without a terminal, the title is unchanged.
    nonisolated static func styledTitle(
        _ record: TerminalToolLogRecord,
        standardErrorIsTerminal: Bool,
        mutesTime: Bool = false
    ) -> String {
        guard standardErrorIsTerminal else { return record.title }
        let separator = TerminalToolLogRecord.titleSeparator
        // The marker of the outcome that opens the title is set apart: with no
        // time before it, it would stick to the tool's part. The panel colors
        // it with the outcome of the record.
        var title = record.title
        var prefix = ""
        let marker = TerminalToolLogRecord.succeededMarker
        if title.hasPrefix(marker + " ") {
            title.removeFirst(marker.count + 1)
            let color = record.callCompleted
                ? TerminalStyle.Status.toolLogSucceeded
                : TerminalStyle.Status.toolLogFailed
            prefix = "\(color)\(marker)\(TerminalStyle.reset) "
        }
        if mutesTime, title.hasPrefix(record.time + separator) {
            let time = record.time
            prefix += "\(TerminalStyle.Text.muted)\(time)\(TerminalStyle.reset)\(separator)"
            title.removeFirst(time.count + separator.count)
        }
        guard let tool = record.tool, !tool.isEmpty else { return prefix + title }
        var parts = title.components(separatedBy: separator)
        guard let index = parts.firstIndex(of: tool) else { return prefix + title }
        parts[index] = TerminalStyle.Tool.title + tool + TerminalStyle.reset
        let head = prefix + parts[...index].joined(separator: separator)
        guard index + 1 < parts.count else { return head }
        // The parameter may hold the separator itself: it is looked for in
        // all the text after the tool, not in one part.
        let rest = parts[(index + 1)...].joined(separator: separator)
        return head + separator + styledParameter(record.parameter, openingRest: rest)
    }

    /// `rest`, the text of a title after its tool, with the `parameter` that
    /// opens it in `TerminalStyle.Tool.value`: whole, or up to the `…` that ends
    /// a title cut inside it, `…` included. `rest` as it is when `parameter` is
    /// `nil` or empty, or does not open it.
    private nonisolated static func styledParameter(_ parameter: String?, openingRest rest: String) -> String {
        guard let parameter, !parameter.isEmpty else { return rest }
        let end: String.Index
        if let range = rest.range(of: parameter, options: .anchored) {
            end = range.upperBound
        } else if rest.hasSuffix("…"), parameter.hasPrefix(rest.dropLast()) {
            end = rest.endIndex
        } else {
            return rest
        }
        return "\(TerminalStyle.Tool.value)\(rest[..<end])\(TerminalStyle.reset)\(rest[end...])"
    }

    /// The header of a record's detail: its title
    /// (``styledTitle(_:standardErrorIsTerminal:mutesTime:)``), in full (wrapped at
    /// `width`), then its place among the records, muted.
    nonisolated static func headerRows(
        _ record: TerminalToolLogRecord,
        position: Int,
        count: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let place = "Record \(position) of \(count)"
        let title = styledTitle(record, standardErrorIsTerminal: standardErrorIsTerminal)
        return TerminalANSIText.wrapPreservingWhitespace(title, width: max(1, width))
            + [standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(place)\(TerminalStyle.reset)" : place]
    }

    /// The body of a record's detail: its lines wrapped at `width`, with their
    /// indentation and blank lines kept; ``noDetailRow`` for a record without
    /// detail.
    ///
    /// On a terminal the lines are styled as the record lays them out
    /// (``TerminalToolLogRecord/detail``): before the first blank line the
    /// `Label: value` metadata, its labels in the color of the JSON keys; after
    /// it the body, highlighted as JSON (`TerminalCodeBlockRenderer`) when it
    /// opens with `{` or `[`, drawn as it is otherwise. A detail without a
    /// blank line is all body.
    nonisolated static func bodyRows(
        _ record: TerminalToolLogRecord,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        guard !record.detail.allSatisfy(\.isWhitespace) else { return [noDetailRow] }
        guard standardErrorIsTerminal else {
            return TerminalANSIText.wrapPreservingWhitespace(record.detail, width: width)
        }
        let palette = TerminalMarkdownPalette.detected
        let lines = record.detail.components(separatedBy: "\n")
        let metadataEnd = lines.firstIndex { $0.allSatisfy(\.isWhitespace) } ?? 0
        let bodyIsJSON = opensJSON(lines[metadataEnd...])
        return lines.enumerated().flatMap { index, line in
            let styled: String
            if index < metadataEnd {
                styled = styledMetadataLine(line, palette: palette)
            } else if bodyIsJSON {
                styled = TerminalCodeBlockRenderer.renderLine(line, language: "json", palette: palette)
            } else {
                styled = line
            }
            return TerminalANSIText.wrapPreservingWhitespace(styled, width: width)
        }
    }

    /// Whether the first line of `lines` that is not blank opens a JSON object
    /// or array.
    private nonisolated static func opensJSON(_ lines: ArraySlice<String>) -> Bool {
        let opening = lines
            .first { !$0.allSatisfy(\.isWhitespace) }?
            .trimmingCharacters(in: .whitespaces)
            .first
        return opening == "{" || opening == "["
    }

    /// A metadata line of a detail with its label, the letters before its
    /// first `:`, in the color of the JSON keys; any other line as it is.
    private nonisolated static func styledMetadataLine(_ line: String, palette: TerminalMarkdownPalette) -> String {
        guard let colon = line.firstIndex(of: ":"), colon > line.startIndex,
              line[..<colon].allSatisfy(\.isLetter) else {
            return line
        }
        return "\(palette.syntaxProperty)\(line[...colon])\(TerminalStyle.reset)\(line[line.index(after: colon)...])"
    }

    struct DetailRows {
        let index: Int
        let width: Int
        let rows: [String]
    }
}
