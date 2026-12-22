//
//  PresentationPageSplitter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

// MARK: - Splitting

/// How a block that does not fit what is left of a page goes on.
enum PresentationPageSplit {
    /// Nothing of it fits what is left of the page, and its first part fits
    /// a whole one: it starts the next page.
    case nextPage
    /// `head` fits what is left of the page; `tail` is placed after it.
    case pieces(head: [PresentationBlock], tail: [PresentationBlock])
    /// Placed instead of the block, from what is left of the page: a part
    /// of it too large for any page, degraded to its plain text.
    case replaced([PresentationBlock])
}

/// Splits a block into pieces of its own kind. A part of a block is cut only
/// when it does not fit a whole page, and then its first piece fills what is
/// left of the page: a code block by lines, and a line by graphemes; a list by
/// items, an ordered one numbering on from where it stopped; a table by rows,
/// each piece with the header and the alignments; a quotation by its blocks,
/// recursively; a paragraph or a heading by its runs, a plain or code run by
/// whitespace and then by graphemes, a styled run as its plain text. A piece
/// of a heading after the first is a paragraph. An item or a row that alone
/// exceeds a page is its plain text, as paragraphs.
enum PresentationPageSplitter {
    /// `room` is what is left of the page, `pageRoom` a whole page;
    /// `isPageEmpty` says the page holds nothing yet, so a piece of the block
    /// must be taken.
    static func split(
        _ block: PresentationBlock, room: PresentationPageCost, pageRoom: PresentationPageCost, isPageEmpty: Bool
    ) -> PresentationPageSplit {
        switch block {
        case let .paragraph(text):
            guard let (head, tail) = split(text, room: room, pageRoom: pageRoom, isPageEmpty: isPageEmpty) else {
                return .nextPage
            }
            return .pieces(head: [.paragraph(head)], tail: tail.runs.isEmpty ? [] : [.paragraph(tail)])
        case let .heading(level, text):
            guard let (head, tail) = split(text, room: room, pageRoom: pageRoom, isPageEmpty: isPageEmpty) else {
                return .nextPage
            }
            return .pieces(head: [.heading(level: level, text: head)], tail: tail.runs.isEmpty ? [] : [.paragraph(tail)])
        case let .preformatted(code, language):
            return splitCode(code, language: language, room: room, pageRoom: pageRoom, isPageEmpty: isPageEmpty)
        case let .list(list):
            return splitList(list, room: room, pageRoom: pageRoom, isPageEmpty: isPageEmpty)
        case let .table(table):
            return splitTable(table, room: room, pageRoom: pageRoom, isPageEmpty: isPageEmpty)
        case let .quote(blocks):
            return splitQuote(blocks, room: room, pageRoom: pageRoom, isPageEmpty: isPageEmpty)
        case .divider:
            return .nextPage
        }
    }

    /// The runs of `text` that fit `room`, and the rest; `nil` when none
    /// fits and the first one fits a whole page.
    private static func split(
        _ text: PresentationText, room: PresentationPageCost, pageRoom: PresentationPageCost, isPageEmpty: Bool
    ) -> (PresentationText, PresentationText)? {
        guard room.blocks >= 1, let first = text.runs.first else { return nil }
        var bytes = 0
        var count = 0
        for run in text.runs {
            let runBytes = run.pageBytes
            guard bytes + runBytes <= room.bytes else { break }
            bytes += runBytes
            count += 1
        }
        if count > 0 {
            return (PresentationText(runs: Array(text.runs[..<count])), PresentationText(runs: Array(text.runs[count...])))
        }
        guard isPageEmpty || first.pageBytes > pageRoom.bytes else { return nil }
        // The first run alone exceeds a page: a plain or code run is cut by
        // whitespace, a styled one as its plain text.
        let (source, isCode): (String, Bool) = switch first {
        case let .plain(value): (value, false)
        case let .code(value): (value, true)
        default: (first.plainText, false)
        }
        guard let (head, tail) = PresentationTextSplitter.splitAtWhitespace(
            source, limit: room.bytes, pageLimit: pageRoom.bytes, mustTake: isPageEmpty
        ) else { return nil }
        let piece: (String) -> PresentationTextRun = { isCode ? .code($0) : .plain($0) }
        let rest = (tail.isEmpty ? [] : [piece(tail)]) + text.runs.dropFirst()
        return (PresentationText(runs: [piece(head)]), PresentationText(runs: rest))
    }

    private static func splitCode(
        _ code: String, language: String?, room: PresentationPageCost, pageRoom: PresentationPageCost,
        isPageEmpty: Bool
    ) -> PresentationPageSplit {
        guard room.blocks >= 1 else { return .nextPage }
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        var bytes = 0
        var count = 0
        for line in lines {
            let lineBytes = line.utf8.count + (count > 0 ? 1 : 0)
            guard bytes + lineBytes <= room.bytes else { break }
            bytes += lineBytes
            count += 1
        }
        if count > 0 {
            let head = lines[..<count].joined(separator: "\n")
            let tail = count < lines.count ? [PresentationBlock.preformatted(
                code: lines[count...].joined(separator: "\n"), language: language
            )] : []
            return .pieces(head: [.preformatted(code: head, language: language)], tail: tail)
        }
        // The first line alone does not fit what is left of the page.
        let first = lines[0]
        guard isPageEmpty || first.utf8.count > pageRoom.bytes,
              let end = PresentationTextSplitter.Scan(first, limit: room.bytes, measure: .utf8Bytes)
                  .graphemeEnd(mustTake: isPageEmpty) else {
            return .nextPage
        }
        let rest = String(first[end...]) + (lines.count > 1 ? "\n" + lines[1...].joined(separator: "\n") : "")
        return .pieces(
            head: [.preformatted(code: String(first[..<end]), language: language)],
            tail: rest.isEmpty ? [] : [.preformatted(code: rest, language: language)]
        )
    }

    private static func splitList(
        _ list: PresentationList, room: PresentationPageCost, pageRoom: PresentationPageCost, isPageEmpty: Bool
    ) -> PresentationPageSplit {
        guard let first = list.items.first else { return .nextPage }
        var used = PresentationPageCost.container
        var count = 0
        for item in list.items {
            let next = used + item.pageCost
            guard next.fits(in: room) else { break }
            used = next
            count += 1
        }
        let total = list.items.count
        if count > 0 {
            return .pieces(
                head: [.list(list.items(in: 0 ..< count))],
                tail: count < total ? [.list(list.items(in: count ..< total))] : []
            )
        }
        guard isPageEmpty || !(PresentationPageCost.container + first.pageCost).fits(in: pageRoom) else {
            return .nextPage
        }
        // The first item alone exceeds a page: its plain text, as paragraphs.
        let rest: [PresentationBlock] = total > 1 ? [.list(list.items(in: 1 ..< total))] : []
        return .replaced([.plainParagraph(list.plainText(ofItemAt: 0))] + rest)
    }

    private static func splitTable(
        _ table: PresentationTable, room: PresentationPageCost, pageRoom: PresentationPageCost, isPageEmpty: Bool
    ) -> PresentationPageSplit {
        let base = PresentationPageCost.container + table.headerPageCost
        guard base.fits(in: pageRoom), let first = table.rows.first else {
            // The header alone exceeds a page: its plain text, as paragraphs,
            // then the rows without a header.
            let rows: [PresentationBlock] = table.rows.isEmpty ? [] : [.table(PresentationTable(
                alignments: table.alignments, header: [], rows: table.rows
            ))]
            return .replaced([.plainParagraph(PresentationTable.plainText(ofRow: table.header))] + rows)
        }
        var used = base
        var count = 0
        for row in table.rows {
            let next = used + PresentationTable.pageCost(ofRow: row)
            guard next.fits(in: room) else { break }
            used = next
            count += 1
        }
        let total = table.rows.count
        if count > 0 {
            return .pieces(
                head: [.table(table.rows(in: 0 ..< count))],
                tail: count < total ? [.table(table.rows(in: count ..< total))] : []
            )
        }
        guard isPageEmpty || !(base + PresentationTable.pageCost(ofRow: first)).fits(in: pageRoom) else {
            return .nextPage
        }
        // The first row with the header exceeds a page: the row's plain text,
        // as paragraphs.
        let rest: [PresentationBlock] = total > 1 ? [.table(table.rows(in: 1 ..< total))] : []
        return .replaced([.plainParagraph(PresentationTable.plainText(ofRow: first))] + rest)
    }

    private static func splitQuote(
        _ blocks: [PresentationBlock], room: PresentationPageCost, pageRoom: PresentationPageCost, isPageEmpty: Bool
    ) -> PresentationPageSplit {
        guard let first = blocks.first else { return .nextPage }
        var used = PresentationPageCost.container
        var count = 0
        for block in blocks {
            let next = used + block.pageCost
            guard next.fits(in: room) else { break }
            used = next
            count += 1
        }
        if count > 0 {
            return .pieces(
                head: [.quote(Array(blocks[..<count]))],
                tail: count < blocks.count ? [.quote(Array(blocks[count...]))] : []
            )
        }
        guard room.blocks >= 2,
              isPageEmpty || !(PresentationPageCost.container + first.pageCost).fits(in: pageRoom) else {
            return .nextPage
        }
        // The first block alone exceeds a page: it is split inside the
        // quotation, which takes one block of the room.
        let rest = blocks.dropFirst()
        switch split(
            first, room: room - .container, pageRoom: pageRoom - .container, isPageEmpty: isPageEmpty
        ) {
        case .nextPage:
            return .nextPage
        case let .pieces(head, tail):
            let remainder = tail + rest
            return .pieces(head: [.quote(head)], tail: remainder.isEmpty ? [] : [.quote(remainder)])
        case let .replaced(replacement):
            return .replaced([.quote(replacement + rest)])
        }
    }
}

// MARK: - Plain text

/// Cuts a plain text into pieces within a length, measured in UTF-8 bytes or
/// in UTF-16 code units, always on grapheme boundaries.
enum PresentationTextSplitter {
    enum Measure: Sendable {
        case utf8Bytes
        case utf16Units

        func width(of character: Character) -> Int {
            switch self {
            case .utf8Bytes: character.utf8.count
            case .utf16Units: character.utf16.count
            }
        }
    }

    /// One pass over the start of a text, up to the first character that
    /// would take it past `limit`: where the longest prefix within the limit
    /// ends, and the last blank line, line break, and whitespace in it.
    struct Scan {
        let text: Substring
        /// Whether the whole text is within the limit.
        let fitsWhole: Bool
        /// The end of the longest prefix within the limit.
        let end: String.Index
        /// After the last line break that ends a blank line.
        let afterBlankLine: String.Index?
        /// After the last line break.
        let afterLineBreak: String.Index?
        /// After the last whitespace, a line break included.
        let afterWhitespace: String.Index?

        init(_ text: Substring, limit: Int, measure: Measure) {
            var width = 0
            var index = text.startIndex
            var afterBlankLine: String.Index?
            var afterLineBreak: String.Index?
            var afterWhitespace: String.Index?
            // Whether only whitespace follows the last line break.
            var lineIsBlank = false
            while index < text.endIndex {
                let character = text[index]
                width += measure.width(of: character)
                guard width <= limit else { break }
                let next = text.index(after: index)
                if character.isNewline {
                    if lineIsBlank { afterBlankLine = next }
                    afterLineBreak = next
                    lineIsBlank = true
                } else if !character.isWhitespace {
                    lineIsBlank = false
                }
                if character.isWhitespace { afterWhitespace = next }
                index = next
            }
            self.text = text
            fitsWhole = index == text.endIndex
            end = index
            self.afterBlankLine = afterBlankLine
            self.afterLineBreak = afterLineBreak
            self.afterWhitespace = afterWhitespace
        }

        /// The end of the longest prefix within the limit; when not even the
        /// first grapheme fits, the end of that grapheme if `mustTake`, else
        /// `nil`.
        func graphemeEnd(mustTake: Bool) -> String.Index? {
            if end > text.startIndex { return end }
            guard mustTake, !text.isEmpty else { return nil }
            return text.index(after: text.startIndex)
        }
    }

    /// `text` cut where the longest prefix within `limit` UTF-8 bytes ends
    /// after whitespace; the whole text and nothing when it fits. A first
    /// word longer than the limit is cut by graphemes only when it exceeds
    /// `pageLimit` too, or when `mustTake` asks for a piece anyway; otherwise
    /// `nil`: the word fits a whole page.
    static func splitAtWhitespace(
        _ text: String, limit: Int, pageLimit: Int, mustTake: Bool
    ) -> (String, String)? {
        let scan = Scan(text[...], limit: limit, measure: .utf8Bytes)
        if scan.fitsWhole { return (text, "") }
        if let end = scan.afterWhitespace {
            return (String(text[..<end]), String(text[end...]))
        }
        guard mustTake || firstWordWidth(text, measure: .utf8Bytes) > pageLimit,
              let end = scan.graphemeEnd(mustTake: mustTake) else {
            return nil
        }
        return (String(text[..<end]), String(text[end...]))
    }

    /// `text` as pieces of at most `limit` each, in order, trimmed and none
    /// blank: each one cut after the last blank line within the limit, else
    /// the last line break, else the last whitespace, else the last grapheme
    /// that fits. A single grapheme wider than the limit is a piece of its
    /// own.
    static func pieces(of text: String, limit: Int, measure: Measure) -> [String] {
        var pieces: [String] = []
        var rest = text[...].drop(while: \.isWhitespace)
        while !rest.isEmpty {
            let scan = Scan(rest, limit: limit, measure: measure)
            let end = scan.fitsWhole
                ? rest.endIndex
                : scan.afterBlankLine ?? scan.afterLineBreak ?? scan.afterWhitespace
                    ?? scan.graphemeEnd(mustTake: true) ?? rest.endIndex
            let piece = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { pieces.append(piece) }
            rest = rest[end...].drop(while: \.isWhitespace)
        }
        return pieces
    }

    /// The width of the text up to its first whitespace, that whitespace
    /// included.
    private static func firstWordWidth(_ text: String, measure: Measure) -> Int {
        var width = 0
        for character in text {
            width += measure.width(of: character)
            if character.isWhitespace { break }
        }
        return width
    }
}
