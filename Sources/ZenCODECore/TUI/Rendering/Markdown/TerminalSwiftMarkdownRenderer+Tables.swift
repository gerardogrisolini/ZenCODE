//
//  TerminalSwiftMarkdownRenderer+Tables.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import Markdown
import ZenCODERuntime

extension TerminalSwiftMarkdownRenderer {
    // MARK: - Tables

    mutating func renderTable(_ table: Table) -> String {
        var headerCells: [String] = []
        for cell in table.head.cells {
            headerCells.append(renderChildren(of: cell))
        }

        var bodyRows: [[String]] = []
        for row in table.body.rows {
            var cells: [String] = []
            for cell in row.cells {
                cells.append(renderChildren(of: cell))
            }
            bodyRows.append(cells)
        }

        let columnCount = max(headerCells.count, bodyRows.map(\.count).max() ?? 0)
        guard columnCount > 0 else {
            return ""
        }

        headerCells = padCells(headerCells, to: columnCount)
        bodyRows = bodyRows.map { padCells($0, to: columnCount) }

        // Identify separator rows (every cell carries the sentinel) and exclude
        // them from width and truncation calculations so they don't skew column
        // sizing or get truncated.
        let separatorRowIndices = Set(
            bodyRows.indices.filter { isTableSeparatorRow(bodyRows[$0]) }
        )

        let alignments = columnAlignments(for: table, columnCount: columnCount)
        let terminalWidth = renderWidth
        let width = terminalWidth > 0 ? max(1, terminalWidth - enclosingIndentWidth) : 0
        // Even a one-cell column needs two spaces and a border. Split only
        // when that minimum cannot fit, keeping each column with its header.
        if width > 0, columnCount * 4 + 1 > width {
            // Leave room for short labels rather than filling the first
            // grid with one-cell ellipses and leaving the last nearly empty.
            let groupSize = max(1, (width - 1) / 6)
            return stride(from: 0, to: columnCount, by: groupSize).map { start in
                let columns = start..<min(start + groupSize, columnCount)
                return renderGrid(
                    header: Array(headerCells[columns]), rows: bodyRows.map { Array($0[columns]) },
                    alignments: Array(alignments[columns]), separators: separatorRowIndices, width: width
                )
            }.joined(separator: "\n")
        }
        return renderGrid(
            header: headerCells, rows: bodyRows, alignments: alignments,
            separators: separatorRowIndices, width: width
        )
    }

    private func renderGrid(
        header headerCells: [String],
        rows bodyRows: [[String]],
        alignments: [Table.ColumnAlignment?],
        separators separatorRowIndices: Set<Int>,
        width: Int
    ) -> String {
        if width > 0, width < 5 {
            // Not even a single framed column fits.
            let values = [headerCells[0]] + bodyRows.enumerated().compactMap { index, row in
                separatorRowIndices.contains(index) ? nil : row[0]
            }
            return values.map { Self.fitted($0, to: width) }.joined(separator: "\n")
        }
        var widths = headerCells.map(TerminalANSIText.visibleWidth)
        for (rowIndex, row) in bodyRows.enumerated() {
            guard !separatorRowIndices.contains(rowIndex) else { continue }
            for (index, cell) in row.enumerated() {
                widths[index] = max(widths[index], TerminalANSIText.visibleWidth(cell))
            }
        }

        // Shrinking the widest column first preserves narrow labels. The
        // grid already fits at one cell per column, so no second pass is needed.
        if width > 0 {
            let available = width - widths.count * 3 - 1
            var total = widths.reduce(0, +)
            while total > available, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
                widths[widest] -= 1
                total -= 1
            }
        }

        var lines: [String] = []
        lines.append(renderTableBorder(widths: widths, kind: .top))
        lines.append(renderTableRow(headerCells, widths: widths, alignments: alignments, isHeader: true))
        lines.append(renderTableBorder(widths: widths, kind: .middle))
        for (rowIndex, row) in bodyRows.enumerated() {
            if separatorRowIndices.contains(rowIndex) {
                lines.append(renderTableBorder(widths: widths, kind: .middle))
            } else {
                lines.append(renderTableRow(row, widths: widths, alignments: alignments, isHeader: false))
            }
        }
        lines.append(renderTableBorder(widths: widths, kind: .bottom))
        return lines.joined(separator: "\n")
    }

    private static func fitted(_ cell: String, to width: Int) -> String {
        TerminalANSIText.visibleWidth(cell) <= width
            ? cell
            : TerminalANSIText.truncate(cell, to: width)
    }

    private func isTableSeparatorRow(_ cells: [String]) -> Bool {
        !cells.isEmpty && cells.allSatisfy {
            TerminalANSIText.stripANSI($0) == Self.tableSeparatorRowSentinel
        }
    }

    private func padCells(_ cells: [String], to count: Int) -> [String] {
        guard cells.count < count else {
            return cells
        }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    private func columnAlignments(
        for table: Table,
        columnCount: Int
    ) -> [Table.ColumnAlignment?] {
        var alignments = table.columnAlignments
        if alignments.count < columnCount {
            alignments += Array(repeating: nil, count: columnCount - alignments.count)
        } else if alignments.count > columnCount {
            alignments = Array(alignments.prefix(columnCount))
        }
        return alignments
    }

    private enum TableBorderKind {
        case top, middle, bottom
    }

    private func renderTableBorder(widths: [Int], kind: TableBorderKind) -> String {
        let (left, joint, right): (String, String, String)
        switch kind {
        case .top:
            (left, joint, right) = ("┌", "┬", "┐")
        case .middle:
            (left, joint, right) = ("├", "┼", "┤")
        case .bottom:
            (left, joint, right) = ("└", "┴", "┘")
        }
        let segments = widths.map { String(repeating: "─", count: $0 + 2) }
        return "\(Self.tableBorder)\(left)\(segments.joined(separator: joint))\(right)\(Self.reset)"
    }

    private func renderTableRow(
        _ cells: [String],
        widths: [Int],
        alignments: [Table.ColumnAlignment?],
        isHeader: Bool
    ) -> String {
        var rendered: [String] = []
        for (index, cell) in cells.enumerated() {
            let width = widths[index]
            let alignment = alignments.indices.contains(index) ? alignments[index] : nil
            let padded = padCell(Self.fitted(cell, to: width), to: width, alignment: alignment)
            let styled = isHeader ? styleTableHeaderCell(padded) : padded
            rendered.append(" \(styled) ")
        }
        let separator = "\(Self.tableBorder)│\(Self.reset)"
        return separator + rendered.joined(separator: separator) + separator
    }

    private func styleTableHeaderCell(_ cell: String) -> String {
        applyStyle(Self.tableHeader, to: cell)
    }

    private func padCell(
        _ cell: String,
        to width: Int,
        alignment: Table.ColumnAlignment?
    ) -> String {
        let visible = TerminalANSIText.visibleWidth(cell)
        let padding = max(0, width - visible)
        switch alignment {
        case .left:
            return cell + String(repeating: " ", count: padding)
        case .right:
            return String(repeating: " ", count: padding) + cell
        case .center:
            let left = padding / 2
            let right = padding - left
            return String(repeating: " ", count: left) + cell + String(repeating: " ", count: right)
        case nil:
            return cell + String(repeating: " ", count: padding)
        @unknown default:
            return cell + String(repeating: " ", count: padding)
        }
    }
}
