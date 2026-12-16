//
//  FileChangeLineDiff.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The line diff of two texts as structured rows, shared by the terminal's
//  unified diffs and the macOS app's diff views.
//

import Foundation

/// One row of a line diff: an unchanged line, a removed line, or an added line.
public struct FileChangeDiffRow: Sendable, Equatable {
    /// What the row does to its line. The raw value is the unified-diff marker.
    public enum Kind: String, Sendable, Equatable {
        case context = " "
        case addition = "+"
        case deletion = "-"
    }

    public let kind: Kind
    /// The 1-based line in the old text, `nil` for an addition.
    public let oldLineNumber: Int?
    /// The 1-based line in the new text, `nil` for a deletion.
    public let newLineNumber: Int?
    /// The line without its terminator.
    public let text: String
    /// `false` for the last line of a text that does not end with a line
    /// terminator.
    public let hasLineTerminator: Bool

    init(
        kind: Kind,
        oldLineNumber: Int?,
        newLineNumber: Int?,
        text: String,
        hasLineTerminator: Bool = true
    ) {
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
        self.hasLineTerminator = hasLineTerminator
    }
}

/// Line diffs computed with `CollectionDifference` over the lines, which avoids
/// the `old.count × new.count` matrix of a longest-common-subsequence table.
public enum FileChangeLineDiff {
    private struct Line: Equatable {
        let text: String
        let hasLineTerminator: Bool
    }

    /// The lines of `text` without their terminators. CRLF and CR are line
    /// breaks; a final line break does not add an empty last line.
    public static func lines(of text: String) -> [String] {
        splitLines(text).map(\.text)
    }

    /// The line diff that turns `old` into `new`: unchanged lines as context,
    /// removed lines before the inserted lines that replace them.
    ///
    /// The line terminators take part in the comparison unless
    /// `comparesFinalLineBreak` is `false`, so by default an edit that only
    /// adds or removes the final line break is a change, without manufacturing
    /// an extra blank line. `lineLimit` cuts both texts to their first lines.
    public static func rows(
        old: String,
        new: String,
        comparesFinalLineBreak: Bool = true,
        lineLimit: Int? = nil
    ) -> [FileChangeDiffRow] {
        func comparedLines(_ text: String) -> [Line] {
            var lines = splitLines(text)
            if let lineLimit {
                lines = Array(lines.prefix(max(0, lineLimit)))
            }
            guard !comparesFinalLineBreak else { return lines }
            return lines.map { Line(text: $0.text, hasLineTerminator: true) }
        }
        return rows(old: comparedLines(old), new: comparedLines(new))
    }

    /// The line diff of two texts the caller already split into lines.
    package static func rows(oldLines: [String], newLines: [String]) -> [FileChangeDiffRow] {
        rows(
            old: oldLines.map { Line(text: $0, hasLineTerminator: true) },
            new: newLines.map { Line(text: $0, hasLineTerminator: true) }
        )
    }

    /// The hunks of a diff, as ranges of `rows`: the changed rows with up to
    /// `context` unchanged rows around them, overlapping ranges merged. An
    /// unchanged diff has none.
    public static func hunkRanges(of rows: [FileChangeDiffRow], context: Int) -> [Range<Int>] {
        let context = max(0, context)
        var ranges: [Range<Int>] = []
        for index in rows.indices where rows[index].kind != .context {
            let range = max(0, index - context)..<min(rows.count, index + context + 1)
            if let last = ranges.last, last.upperBound >= range.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }

    private static func splitLines(_ text: String) -> [Line] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !normalized.isEmpty else { return [] }
        var parts = normalized.components(separatedBy: "\n")
        let isTerminated = normalized.hasSuffix("\n")
        if isTerminated {
            parts.removeLast()
        }
        return parts.enumerated().map { index, part in
            Line(text: part, hasLineTerminator: isTerminated || index < parts.count - 1)
        }
    }

    private static func rows(old: [Line], new: [Line]) -> [FileChangeDiffRow] {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }

        var rows: [FileChangeDiffRow] = []
        rows.reserveCapacity(max(old.count, new.count))
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            if oldIndex < old.count, removed.contains(oldIndex) {
                let line = old[oldIndex]
                rows.append(FileChangeDiffRow(
                    kind: .deletion,
                    oldLineNumber: oldIndex + 1,
                    newLineNumber: nil,
                    text: line.text,
                    hasLineTerminator: line.hasLineTerminator
                ))
                oldIndex += 1
            } else if newIndex < new.count, inserted.contains(newIndex) {
                let line = new[newIndex]
                rows.append(FileChangeDiffRow(
                    kind: .addition,
                    oldLineNumber: nil,
                    newLineNumber: newIndex + 1,
                    text: line.text,
                    hasLineTerminator: line.hasLineTerminator
                ))
                newIndex += 1
            } else if oldIndex < old.count, newIndex < new.count {
                let line = old[oldIndex]
                rows.append(FileChangeDiffRow(
                    kind: .context,
                    oldLineNumber: oldIndex + 1,
                    newLineNumber: newIndex + 1,
                    text: line.text,
                    hasLineTerminator: line.hasLineTerminator
                ))
                oldIndex += 1
                newIndex += 1
            } else {
                break
            }
        }
        return rows
    }
}
