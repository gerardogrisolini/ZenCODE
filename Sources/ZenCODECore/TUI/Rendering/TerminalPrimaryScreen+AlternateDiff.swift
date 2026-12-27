import Foundation

/// What to write on the alternate screen to show new rows. A terminal without
/// synchronized output (DECSET 2026, Terminal.app) flickers on every row that
/// is erased and drawn again, so only what changed is written.
extension TerminalPrimaryScreen {
    /// Whether two drawn strings are the same bytes. `String ==` is canonical
    /// equivalence, so "é" would match "e\u{301}", drawn from other bytes.
    static func sameBytes(_ first: String, _ second: String) -> Bool {
        first.utf8.count == second.utf8.count && first.utf8.elementsEqual(second.utf8)
    }

    /// A drawing of alternate-screen rows: `body` written with full-screen
    /// margins, without autowrap and with the cursor hidden.
    static func alternateDrawing(_ body: String) -> String {
        "\u{1B}[?25l\u{1B}[r\u{1B}[?7l" + body + "\u{1B}[0m\u{1B}[?7h\u{1B}[1;1H"
    }

    /// The sequence that turns the alternate screen showing `old` into one
    /// showing `new`; empty when they are the same.
    ///
    /// Both are screen rows from the first one, at most `geometry.rows` of
    /// them; the rows below are blank. Rows that moved are first scrolled into
    /// place when that saves writing at least 3 of them, then each row that
    /// differs from what the screen shows is written.
    static func alternateDiff(from old: [String], to new: [String], geometry: Geometry) -> String {
        let rows = max(1, geometry.rows)
        let old = (0..<rows).map { $0 < old.count ? old[$0] : "" }
        let new = (0..<rows).map { $0 < new.count ? new[$0] : "" }
        let changed = (0..<rows).filter { !sameBytes(new[$0], old[$0]) }
        guard !changed.isEmpty else { return "" }
        let scroll = bestScroll(from: old, to: new, changed: changed)
        var sequence = scroll?.sequence ?? ""
        for row in 0..<rows {
            let line = new[row]
            guard !sameBytes(line, scroll?.shown(row, of: old) ?? old[row]) else { continue }
            // The interior rows of the panels write up to their `ESC[K`, which
            // clears the rest: they are written over the old row, which is
            // never blank meanwhile. A tab moves the cursor without writing,
            // so a row with one is erased first.
            let overwrites = line.contains("\u{1B}[K") && !line.utf8.contains(0x09)
            sequence += "\u{1B}[\(row + 1);1H\u{1B}[0m" + (overwrites ? "" : "\u{1B}[2K") + line
        }
        return alternateDrawing(sequence)
    }

    /// The rows of `region` scrolled by `offset`, up when positive and down
    /// when negative. Rows are counted from 0 at the top of the screen.
    private struct AlternateScroll {
        let region: ClosedRange<Int>
        let offset: Int

        /// What `row` shows after the scroll of a screen that showed `old`.
        /// The rows the scroll brings in are blank.
        func shown(_ row: Int, of old: [String]) -> String {
            guard region.contains(row) else { return old[row] }
            return region.contains(row + offset) ? old[row + offset] : ""
        }

        /// `LF` on the last row of the margins scrolls them up, `ESC M` on the
        /// first one down; unlike `CSI S` and `CSI T`, every terminal has both.
        var sequence: String {
            let move = offset > 0
                ? "\u{1B}[\(region.upperBound + 1);1H" + String(repeating: "\n", count: offset)
                : "\u{1B}[\(region.lowerBound + 1);1H" + String(repeating: "\u{1B}M", count: -offset)
            return "\u{1B}[0m\u{1B}[\(region.lowerBound + 1);\(region.upperBound + 1)r" + move + "\u{1B}[r"
        }
    }

    /// The shift that brings the most `changed` rows into place, on the
    /// smallest region holding them and their sources; `nil` when it saves
    /// writing fewer than 3 rows. Only the size of the diff depends on it: the
    /// rows are compared with what it leaves on screen.
    private static func bestScroll(from old: [String], to new: [String], changed: [Int]) -> AlternateScroll? {
        var best = (matches: 2, offset: 0, first: 0, last: 0)
        func consider(_ offset: Int) {
            var matches = 0, first = 0, last = 0
            for row in changed where old.indices.contains(row + offset) && sameBytes(new[row], old[row + offset]) {
                if matches == 0 { first = row }
                matches += 1
                last = row
            }
            if matches > best.matches { best = (matches, offset, first, last) }
        }
        for distance in 1..<old.count {
            consider(distance)
            consider(-distance)
        }
        guard best.offset != 0 else { return nil }
        let scroll = AlternateScroll(
            region: min(best.first, best.first + best.offset)...max(best.last, best.last + best.offset),
            offset: best.offset
        )
        // Rows of the region that were already right move with it: what counts
        // is the rows left to write with and without the scroll.
        let saved = scroll.region.reduce(0) { saved, row in
            saved + (sameBytes(new[row], old[row]) ? 0 : 1)
                - (sameBytes(new[row], scroll.shown(row, of: old)) ? 0 : 1)
        }
        return saved >= 3 ? scroll : nil
    }
}
