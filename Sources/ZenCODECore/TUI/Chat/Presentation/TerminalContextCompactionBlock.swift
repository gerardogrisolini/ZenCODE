//
//  TerminalContextCompactionBlock.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 18/12/26.
//

import Foundation
import ZenCODERuntime

/// The framed notice the terminal writes into the chat when the runtime
/// compacts the conversation by itself:
///
/// ```
/// ╭─ Context compacted · automatic ───────────────╮
/// │ Tokens    182.4k → 41.2k est. (window 200.0k) │
/// │ Messages  38 summarized · 6 recent kept       │
/// │ Removed   1 image                             │
/// ╰───────────────────────────────────────────────╯
/// ```
///
/// The frame is as wide as its text, never wider than the width it is given:
/// on a narrow terminal each row drops its optional detail (the context
/// window, then "est.", and so on), then is cut with an ellipsis, and below
/// ``minimumFramedWidth`` the frame itself goes and the rows are written bare,
/// each in one terminal row. The block has no color unless `isStyled`.
enum TerminalContextCompactionBlock {
    /// The narrowest width the frame is drawn at, wide enough for the short
    /// form of every row; below it the rows are written without a frame.
    static let minimumFramedWidth = 32

    /// The two cells of chrome on each side of a row: `│ ` and ` │`.
    private static let sideChromeWidth = 2

    /// One line of the body: a label and the text that says it, written in
    /// several forms from the most to the least detailed.
    private struct Row {
        let label: String
        let values: [String]
        /// A row of what the model no longer receives, drawn in the accent.
        let isLoss: Bool
    }

    /// A row that fits: the label with the gap that follows it, and the value.
    private struct FittedRow {
        let label: String
        let value: String
        let isLoss: Bool

        var visibleWidth: Int {
            TerminalANSIText.visibleWidth(label) + TerminalANSIText.visibleWidth(value)
        }
    }

    /// The rows of the block, at most `width` columns each (one at least).
    static func rows(
        for compaction: DirectAgentContextCompaction,
        width: Int,
        isStyled: Bool
    ) -> [String] {
        let width = max(width, 1)
        let bodyRows = bodyRows(for: compaction)
        let titles = titleForms(for: compaction.trigger)
        guard width >= minimumFramedWidth else {
            return unframedRows(titles: titles, bodyRows: bodyRows, width: width, isStyled: isStyled)
        }

        // `between` counts the cells between the two corners (or side bars).
        let maximumBetween = width - 2
        let labelWidth = bodyRows.map { TerminalANSIText.visibleWidth($0.label) }.max() ?? 0
        let fitted = bodyRows.map {
            fitted($0, labelWidth: labelWidth, width: maximumBetween - sideChromeWidth)
        }
        let bodyWidth = fitted.map(\.visibleWidth).max() ?? 0
        // The top border keeps `─ ` before the title and ` ─` after it.
        let titleChromeWidth = 4
        let between = min(
            max(
                bodyWidth + sideChromeWidth,
                TerminalANSIText.visibleWidth(titles[0]) + titleChromeWidth
            ),
            maximumBetween
        )
        let title = title(from: titles, width: between - titleChromeWidth)
        let contentWidth = between - sideChromeWidth

        let style = Style(isStyled: isStyled)
        var rows: [String] = []
        let fill = String(
            repeating: "─",
            count: max(between - TerminalANSIText.visibleWidth(title) - 3, 1)
        )
        rows.append(
            style.frame("╭─ ") + style.title(title) + style.frame(" \(fill)╮")
        )
        for row in fitted {
            let padding = String(
                repeating: " ",
                count: max(contentWidth - row.visibleWidth, 0)
            )
            rows.append(
                style.frame("│") + " " + style.label(row.label)
                    + style.value(row.value, isLoss: row.isLoss)
                    + padding + " " + style.frame("│")
            )
        }
        rows.append(style.frame("╰\(String(repeating: "─", count: between))╯"))
        return rows
    }

    /// The block with no frame, for a terminal too narrow to draw one: the
    /// title, then each row on its own terminal row.
    private static func unframedRows(
        titles: [String],
        bodyRows: [Row],
        width: Int,
        isStyled: Bool
    ) -> [String] {
        let style = Style(isStyled: isStyled)
        var rows = [style.title(title(from: titles, width: width))]
        for row in bodyRows {
            let fitted = fitted(row, labelWidth: nil, width: width)
            rows.append(style.label(fitted.label) + style.value(fitted.value, isLoss: fitted.isLoss))
        }
        return rows
    }

    // MARK: - Content

    private static func titleForms(for trigger: DirectAgentContextCompaction.Trigger) -> [String] {
        switch trigger {
        case .automatic:
            return ["Context compacted · automatic", "Context compacted", "Compacted"]
        case .contextLimitRetry:
            return [
                "Context compacted · retry after context limit",
                "Context compacted · retry",
                "Context compacted",
                "Compacted"
            ]
        }
    }

    private static func bodyRows(for compaction: DirectAgentContextCompaction) -> [Row] {
        let before = StatusMetricsFormatting.contextTokenCountText(compaction.originalEstimatedTokenCount)
        let after = StatusMetricsFormatting.contextTokenCountText(compaction.estimatedTokenCount)
        var tokenForms = ["\(before) → \(after) est.", "\(before) → \(after)"]
        if let window = compaction.contextWindowTokens, window > 0 {
            let windowText = StatusMetricsFormatting.contextTokenCountText(window)
            tokenForms.insert("\(before) → \(after) est. (window \(windowText))", at: 0)
        }

        let summarized = compaction.summarizedMessageCount
        let kept = compaction.keptRecentMessageCount
        var rows = [
            Row(label: "Tokens", values: tokenForms, isLoss: false),
            Row(
                label: "Messages",
                values: [
                    "\(summarized) summarized · \(kept) recent kept",
                    "\(summarized) summarized · \(kept) kept",
                    "\(summarized) old · \(kept) kept"
                ],
                isLoss: false
            )
        ]

        var removed: [String] = []
        if compaction.removedImageCount > 0 {
            removed.append(counted(compaction.removedImageCount, "image"))
        }
        if compaction.removedFileCount > 0 {
            removed.append(counted(compaction.removedFileCount, "file"))
        }
        if !removed.isEmpty {
            rows.append(Row(label: "Removed", values: [removed.joined(separator: " · ")], isLoss: true))
        }
        return rows
    }

    /// `1 image`, `2 images`.
    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    // MARK: - Fitting

    /// The first form of `row` that fits `width`, with its label aligned to
    /// `labelWidth` and two spaces after it (a row that is not aligned,
    /// `labelWidth` `nil`, skips this); else the first that fits with the
    /// label and a single space; else its shortest form cut to the space the
    /// label leaves.
    private static func fitted(_ row: Row, labelWidth: Int?, width: Int) -> FittedRow {
        if let labelWidth {
            let labelCells = TerminalANSIText.visibleWidth(row.label)
            let aligned = row.label
                + String(repeating: " ", count: max(labelWidth - labelCells, 0)) + "  "
            for value in row.values
            where TerminalANSIText.visibleWidth(aligned) + TerminalANSIText.visibleWidth(value) <= width {
                return FittedRow(label: aligned, value: value, isLoss: row.isLoss)
            }
        }
        let compact = row.label + " "
        for value in row.values
        where TerminalANSIText.visibleWidth(compact) + TerminalANSIText.visibleWidth(value) <= width {
            return FittedRow(label: compact, value: value, isLoss: row.isLoss)
        }
        let room = max(width - TerminalANSIText.visibleWidth(compact), 0)
        guard room > 0 else {
            return FittedRow(
                label: TerminalANSIText.truncate(compact, to: max(width, 1)),
                value: "",
                isLoss: row.isLoss
            )
        }
        return FittedRow(
            label: compact,
            value: TerminalANSIText.truncate(row.values[row.values.count - 1], to: room),
            isLoss: row.isLoss
        )
    }

    /// The first form of the title that fits `width`, else the shortest cut to it.
    private static func title(from forms: [String], width: Int) -> String {
        let width = max(width, 1)
        if let fitting = forms.first(where: { TerminalANSIText.visibleWidth($0) <= width }) {
            return fitting
        }
        return TerminalANSIText.truncate(forms[forms.count - 1], to: width)
    }

    // MARK: - Style

    /// The colors of the block: the dimmed frame of the prompt and the menus,
    /// the accent for the title, muted labels, the primary text color for
    /// values. Without `isStyled` every part is returned as it is.
    private struct Style {
        let isStyled: Bool

        func frame(_ text: String) -> String {
            wrapped(text, TerminalStyle.Chrome.border)
        }

        func title(_ text: String) -> String {
            wrapped(text, TerminalStyle.Attribute.bold + TerminalStyle.Accent.primary)
        }

        func label(_ text: String) -> String {
            wrapped(text, TerminalStyle.Text.muted)
        }

        func value(_ text: String, isLoss: Bool) -> String {
            wrapped(text, isLoss ? TerminalStyle.Accent.primary : TerminalStyle.Text.primary)
        }

        private func wrapped(_ text: String, _ style: String) -> String {
            guard isStyled, !text.isEmpty else { return text }
            return "\(style)\(text)\(TerminalStyle.reset)"
        }
    }
}
