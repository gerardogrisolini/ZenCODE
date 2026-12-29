//
//  TerminalFileChangeSummaryBlock.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/12/26.
//

import Foundation
import ZenCODERuntime

/// The framed file-change summary of a turn, as the terminal writes it at the
/// end of the turn and for `/changes`:
///
/// ```
/// ╭─────────────────────────────────────────────────────╮
/// │ 🪬 Summary: 2 files  +12 -3                         │
/// │   modified Sources/App/Transcript.swift  +12 -3     │
/// │   added Resources/logo.png (binary)                 │
/// │ Use /undo to revert, /changes diff to show patches. │
/// ╰─────────────────────────────────────────────────────╯
/// ```
///
/// The frame is as wide as its longest row, never wider than the width it is
/// given. It is not stretched to the width of the terminal: the scrollback is
/// not redrawn on resize, and a frame that fills the last column would wrap onto
/// a new row once the terminal got narrower. A row too long for the frame wraps
/// inside it.
enum TerminalFileChangeSummaryBlock {
    /// The cells of chrome around the content of a row: `│ ` and ` │`.
    private static let frameChromeWidth = 4

    /// The summary `text` framed at `width` columns at most. Its leading and
    /// trailing line breaks stay outside the frame, so the spacing around the
    /// section does not change.
    static func framed(_ text: String, width: Int) -> String {
        let leadingCount = text.prefix { $0 == "\n" }.count
        let trailingCount = text.reversed().prefix { $0 == "\n" }.count
        let body = text.dropFirst(leadingCount).dropLast(trailingCount)
        guard !body.isEmpty else {
            return text
        }

        // Rows are measured once colored, by their visible width.
        let plainRows = body.split(separator: "\n", omittingEmptySubsequences: false)
        let coloredRows = plainRows.map {
            TerminalChatTextFormatting.fileChangeSummaryLineColorApplied(String($0))
        }
        let longestRow = coloredRows.map { TerminalANSIText.visibleWidth($0) }.max() ?? 0
        let contentWidth = max(min(longestRow, width - frameChromeWidth), 1)

        // File rows keep their spacing and indent their continuation lines.
        // The title and the hint wrap on words. Each wrap keeps the style of
        // the colored row it cuts.
        var contentRows: [String] = []
        for (plain, colored) in zip(plainRows, coloredRows) {
            if plain.hasPrefix("  ") {
                contentRows += TerminalANSIText.wrapPreservingWhitespace(
                    colored,
                    width: contentWidth,
                    hangingIndent: "    "
                )
            } else {
                contentRows += TerminalANSIText.wrap(colored, width: contentWidth)
                    .components(separatedBy: "\n")
            }
        }

        let border = TerminalStyle.FileChange.border
        let reset = TerminalStyle.reset
        let horizontal = String(repeating: "─", count: contentWidth + 2)
        var rows = ["\(border)╭\(horizontal)╮\(reset)"]
        for row in contentRows {
            let padding = String(
                repeating: " ",
                count: max(contentWidth - TerminalANSIText.visibleWidth(row), 0)
            )
            rows.append("\(border)│\(reset) \(row)\(padding) \(border)│\(reset)")
        }
        rows.append("\(border)╰\(horizontal)╯\(reset)")

        return String(repeating: "\n", count: leadingCount)
            + rows.joined(separator: "\n")
            + String(repeating: "\n", count: trailingCount)
    }
}
