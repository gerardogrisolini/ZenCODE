//
//  PresentationDocument+Pages.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The split of a presentation document into ordered pages, each within the
//  budget of one message of a transport, and the cut of a plain text into
//  pieces within a length.
//

import Foundation

/// The room of one page of a document and the number of pages a document may
/// take. A transport adapter owns the values; the presentation layer only
/// applies them (``PresentationDocument/pages(within:)``).
struct PresentationPageBudget: Sendable, Equatable {
    /// UTF-8 bytes of text a page may hold: every text run, code block, and
    /// link URL, and every table row as its plain-text line (its cells joined
    /// by ` | `, with their link URLs) followed by a line break.
    var maximumTextBytes: Int
    /// Blocks a page may hold, counting every nested block, every list item,
    /// and every table row, the header row included.
    var maximumBlocks: Int
    /// Pages a document may take: beyond them the document is cut, and the
    /// last page ends with a paragraph of ``truncationNotice``.
    var maximumPages: Int
    /// The text of the paragraph that ends a document cut at
    /// ``maximumPages``.
    var truncationNotice: String

    /// The same room per page, with no limit on the number of pages.
    var withoutPageLimit: PresentationPageBudget {
        var budget = self
        budget.maximumPages = .max
        return budget
    }
}

/// What a block, a piece of it, or a page takes of a
/// ``PresentationPageBudget``.
struct PresentationPageCost: Sendable, Equatable {
    var bytes: Int
    var blocks: Int

    static let zero = PresentationPageCost(bytes: 0, blocks: 0)
    /// The block that holds others: a list, a quotation, a table.
    static let container = PresentationPageCost(bytes: 0, blocks: 1)

    static func + (lhs: Self, rhs: Self) -> Self {
        PresentationPageCost(bytes: lhs.bytes + rhs.bytes, blocks: lhs.blocks + rhs.blocks)
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        PresentationPageCost(bytes: lhs.bytes - rhs.bytes, blocks: lhs.blocks - rhs.blocks)
    }

    func fits(in room: PresentationPageCost) -> Bool {
        bytes <= room.bytes && blocks <= room.blocks
    }
}

extension PresentationDocument {
    init(blocks: [PresentationBlock]) {
        self.blocks = blocks
    }

    /// What the whole document takes of a page.
    var pageCost: PresentationPageCost {
        blocks.reduce(PresentationPageCost.zero) { $0 + $1.pageCost }
    }

    /// The document as ordered pages, each within `budget`.
    ///
    /// A document that fits one page is its only page, unchanged. Otherwise
    /// its top-level blocks are packed in order, never reordered: a block
    /// that does not fit what is left of a page starts the next one, and a
    /// block larger than a whole page is split into pieces of its own kind,
    /// the first filling what is left of the page
    /// (``PresentationPageSplitter``). No text is lost and its order is kept;
    /// a page of blank text is left out. Beyond `budget.maximumPages` the
    /// document is cut: the last page ends with a paragraph of
    /// `budget.truncationNotice`, which takes the place of its last blocks
    /// when it would not fit after them.
    func pages(within budget: PresentationPageBudget) -> [PresentationDocument] {
        let room = PresentationPageCost(bytes: budget.maximumTextBytes, blocks: budget.maximumBlocks)
        guard !pageCost.fits(in: room) else { return [self] }
        var paginator = PresentationPaginator(room: room, maximumPages: max(budget.maximumPages, 1))
        return paginator.paginate(blocks, truncationNotice: budget.truncationNotice)
            .map(PresentationDocument.init(blocks:))
    }
}

extension PresentationBlock {
    /// What the block takes of a page (``PresentationPageBudget``).
    var pageCost: PresentationPageCost {
        switch self {
        case let .paragraph(text), let .heading(_, text):
            PresentationPageCost(bytes: text.pageBytes, blocks: 1)
        case let .preformatted(code, _):
            PresentationPageCost(bytes: code.utf8.count, blocks: 1)
        case let .list(list):
            list.items.reduce(PresentationPageCost.container) { $0 + $1.pageCost }
        case let .quote(blocks):
            blocks.reduce(PresentationPageCost.container) { $0 + $1.pageCost }
        case let .table(table):
            table.rows.reduce(PresentationPageCost.container + table.headerPageCost) {
                $0 + PresentationTable.pageCost(ofRow: $1)
            }
        case .divider:
            PresentationPageCost(bytes: 0, blocks: 1)
        }
    }

    /// A paragraph of plain `text`.
    static func plainParagraph(_ text: String) -> PresentationBlock {
        .paragraph(PresentationText(runs: [.plain(text)]))
    }
}

extension PresentationListItem {
    /// The item and its blocks.
    var pageCost: PresentationPageCost {
        blocks.reduce(PresentationPageCost(bytes: 0, blocks: 1)) { $0 + $1.pageCost }
    }
}

extension PresentationList {
    /// The items in `range`, numbered as they are in the whole list.
    func items(in range: Range<Int>) -> PresentationList {
        let pieceKind: Kind = switch kind {
        case .unordered: .unordered
        case let .ordered(start): .ordered(start: start + range.lowerBound)
        }
        return PresentationList(kind: pieceKind, items: Array(items[range]))
    }
}

extension PresentationTable {
    /// The header row; nothing for a table without one.
    var headerPageCost: PresentationPageCost {
        header.isEmpty ? .zero : Self.pageCost(ofRow: header)
    }

    /// One row: its plain-text line (``plainText(ofRow:)``) with the URLs of
    /// its links, and a line break.
    static func pageCost(ofRow row: [PresentationText]) -> PresentationPageCost {
        let separators = max(row.count - 1, 0) * 3
        let bytes = row.reduce(separators + 1) { $0 + $1.pageBytes }
        return PresentationPageCost(bytes: bytes, blocks: 1)
    }

    /// The table with the body rows in `range`, its header and alignments
    /// kept.
    func rows(in range: Range<Int>) -> PresentationTable {
        PresentationTable(alignments: alignments, header: header, rows: Array(rows[range]))
    }
}

extension PresentationText {
    /// UTF-8 bytes of its text and of its link URLs.
    var pageBytes: Int {
        runs.reduce(0) { $0 + $1.pageBytes }
    }
}

extension PresentationTextRun {
    /// UTF-8 bytes of its text and, for a link, of its URL.
    var pageBytes: Int {
        switch self {
        case let .plain(text), let .code(text): text.utf8.count
        case let .emphasis(text), let .strong(text), let .strikethrough(text): text.pageBytes
        case let .link(label, url): label.pageBytes + url.absoluteString.utf8.count
        }
    }
}

// MARK: - Packing

/// Packs blocks into pages in order (``PresentationDocument/pages(within:)``).
private struct PresentationPaginator {
    let room: PresentationPageCost
    let maximumPages: Int
    private var pages: [[PresentationBlock]] = []
    private var page: [PresentationBlock] = []
    private var used = PresentationPageCost.zero

    init(room: PresentationPageCost, maximumPages: Int) {
        self.room = room
        self.maximumPages = maximumPages
    }

    mutating func paginate(_ blocks: [PresentationBlock], truncationNotice: String) -> [[PresentationBlock]] {
        // Blocks still to place, the next one last.
        var pending = Array(blocks.reversed())
        var isCut = false
        while let block = pending.popLast() {
            if pages.count == maximumPages {
                isCut = !PresentationPaginator.isBlank(pending + [block])
                break
            }
            let cost = block.pageCost
            if cost.fits(in: room - used) {
                append(block, cost: cost)
                continue
            }
            if !page.isEmpty, cost.fits(in: room) {
                closePage()
                pending.append(block)
                continue
            }
            switch PresentationPageSplitter.split(block, room: room - used, pageRoom: room, isPageEmpty: page.isEmpty) {
            case .nextPage:
                if page.isEmpty {
                    // Never reached: an empty page always takes a piece.
                    append(block, cost: cost)
                } else {
                    closePage()
                    pending.append(block)
                }
            case let .pieces(head, tail):
                for piece in head {
                    append(piece, cost: piece.pageCost)
                }
                // The head is the most of the block the page takes: the rest
                // starts the next page, never a second piece on this one.
                if !tail.isEmpty { closePage() }
                pending.append(contentsOf: tail.reversed())
            case let .replaced(blocks):
                pending.append(contentsOf: blocks.reversed())
            }
        }
        closePage()
        if isCut {
            endLastPage(with: .plainParagraph(truncationNotice))
        }
        return pages
    }

    private mutating func append(_ block: PresentationBlock, cost: PresentationPageCost) {
        page.append(block)
        used = used + cost
    }

    /// Ends the page being filled; one of blank text is left out.
    private mutating func closePage() {
        if !Self.isBlank(page) {
            pages.append(page)
        }
        page = []
        used = .zero
    }

    /// Ends the last page with `notice`, which replaces its last blocks
    /// until it fits.
    private mutating func endLastPage(with notice: PresentationBlock) {
        guard var last = pages.popLast() else {
            pages = [[notice]]
            return
        }
        var cost = last.reduce(PresentationPageCost.zero) { $0 + $1.pageCost }
        while let block = last.last, !(cost + notice.pageCost).fits(in: room) {
            last.removeLast()
            cost = cost - block.pageCost
        }
        last.append(notice)
        pages.append(last)
    }

    private static func isBlank(_ blocks: [PresentationBlock]) -> Bool {
        PresentationBlock.plainText(of: blocks).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
