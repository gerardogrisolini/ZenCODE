import Foundation
import Synchronization
import ZenCODERuntime

extension TerminalPrimaryScreen {
    /// Numbers shared by rendering and the scroll-limit query, so both always
    /// agree on how many rows the header and the items get.
    private struct MenuLayout {
        let fixed: [String]
        let items: [TerminalCheckboxMenu.RenderedMenuLine]
        let focusedIndex: Int
        let capacity: Int
        let itemCapacity: Int
        let header: TerminalCheckboxMenu.HeaderLayout
    }
    private func menuLayout(for modal: Modal) -> MenuLayout {
        let width = max(1, geometry.columns - 4)
        var items = modal.lines
        var focusedIndex = modal.focusedIndex
        if let input = modal.input {
            let marker = input.index(input.startIndex, offsetBy: min(max(0, modal.inputCursor ?? input.count), input.count))
            let prefix = (items.first?.text ?? "") + String(input[..<marker])
            let wrapped = TerminalANSIText.wrapPreservingWhitespace(prefix + "▏" + String(input[marker...]), width: width)
            focusedIndex = max(0, TerminalANSIText.wrapPreservingWhitespace(prefix + "▏", width: width).count - 1)
            items = wrapped.enumerated().map { .init(text: $0.element, itemIndex: $0.offset) }
        }
        let capacity = max(1, geometry.rows - footerRows - 4)
        let fixed = Self.menuFixedLines(
            title: modal.title, help: modal.help, keys: modal.keys, frameTitle: modal.frameTitle
        )
        let itemCapacity = max(1, capacity - fixed.count)
        // A header that does not fit scrolls inside a share of the rows; the
        // items keep the rest.
        let header = TerminalCheckboxMenu.headerLayout(
            modal.header,
            offset: modal.headerScrollOffset,
            itemLineCount: items.count,
            itemCapacity: itemCapacity
        )
        return MenuLayout(
            fixed: fixed, items: items, focusedIndex: focusedIndex,
            capacity: capacity, itemCapacity: itemCapacity, header: header
        )
    }
    /// The lines a menu shows above its items. Without a frame title they are
    /// the title, the help, the key help and a blank separator. With one, the
    /// body always opens with a blank line under the top border; the key help
    /// goes to the bottom border (see ``menuBottomBorder(keys:columns:)``);
    /// the title is left out when it is empty or the same as the frame title,
    /// which already shows it in the top border; and a blank separator follows
    /// the title and the help only when there is one of them.
    static func menuFixedLines(
        title: String,
        help: [String],
        keys: [String] = [],
        frameTitle: String?
    ) -> [String] {
        guard let frame = framedTitle(frameTitle) else { return [title] + help + keys + [""] }
        let shown = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = (shown.isEmpty || shown == frame ? [] : [title]) + help
        return [""] + (lines.isEmpty ? [] : lines + [""])
    }
    /// `frameTitle` without surrounding blanks, or `nil` when there is none:
    /// only a menu with a frame title draws labels in its borders.
    private static func framedTitle(_ frameTitle: String?) -> String? {
        let frame = frameTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return frame.isEmpty ? nil : frame
    }
    /// The top border of a menu frame `columns` wide. Plain (`╭───╮`) without a
    /// title, or with fewer than 6 columns, where a label does not fit; with one,
    /// `╭─ Title ───╮`, the title cut to fit. The whole line is in the border
    /// colour, the title included.
    static func menuTopBorder(title: String?, columns: Int) -> String {
        let border = TerminalStyle.Chrome.border, reset = TerminalStyle.reset
        let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !label.isEmpty, columns >= 6 else {
            return border + "╭" + String(repeating: "─", count: max(0, columns - 2)) + "╮" + reset
        }
        let fitted = TerminalCheckboxMenu.fitLine(label, width: columns - 5)
        let rule = String(repeating: "─", count: max(0, columns - TerminalANSIText.visibleWidth(fitted) - 5))
        return border + "╭─ " + fitted + " " + rule + "╮" + reset
    }
    /// The bottom border of a menu frame `columns` wide. Plain (`╰───╯`)
    /// without key help, or with fewer than 6 columns, where it does not fit;
    /// with it, the key help on the right, `╰─── Keys ─╯`, cut to fit. The
    /// whole line is in the border colour, the key help included.
    static func menuBottomBorder(keys: String?, columns: Int) -> String {
        let border = TerminalStyle.Chrome.border, reset = TerminalStyle.reset
        let label = keys?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !label.isEmpty, columns >= 6 else {
            return border + "╰" + String(repeating: "─", count: max(0, columns - 2)) + "╯" + reset
        }
        let fitted = TerminalCheckboxMenu.fitLine(label, width: columns - 5)
        let rule = String(repeating: "─", count: max(0, columns - TerminalANSIText.visibleWidth(fitted) - 5))
        return border + "╰" + rule + " " + fitted + " ─╯" + reset
    }
    /// Largest header scroll offset `modal` accepts with the current geometry
    /// and footer; `0` when the header is not scrollable.
    func menuHeaderScrollLimit(for modal: Modal) -> Int {
        TerminalOutputSynchronization.withTransaction {
            menuLayout(for: modal).header.scrollLimit
        }
    }
    /// Rows and columns a dialog may fill with the current geometry and
    /// footer: a ``TerminalDialogPresentation`` with at most `rows` lines, each
    /// at most `columns` wide, is shown whole, without the `…` elision. Same
    /// budget `dialogLines` applies. The full-screen modal `id`
    /// (``beginFullScreenModal()``) has the whole screen.
    func dialogViewport(for id: UUID? = nil) -> (rows: Int, columns: Int) {
        TerminalOutputSynchronization.withTransaction {
            if let id, fullScreen?.id == id { return (geometry.rows, geometry.columns) }
            return (max(0, geometry.rows - footerRows - 2), geometry.columns)
        }
    }
    private func modalLines() -> [String] {
        guard let presentation = modals.last?.value, case let .menu(modal) = presentation else { return [] }
        let layout = menuLayout(for: modal)
        let header = layout.header.lines
        let selected = TerminalCheckboxMenu.visibleItemLines(
            layout.items,
            focusedIndex: layout.focusedIndex,
            capacity: max(1, layout.itemCapacity - header.count)
        )
        return Array(layout.fixed.prefix(max(0, layout.capacity - selected.count - header.count))) + header + selected
    }
    private func dialogLines(_ dialog: TerminalDialogPresentation) -> [String] {
        dialog.visibleLines(columns: geometry.columns, capacity: max(0, geometry.rows - footerRows - 2))
    }
    func modalRowCount() -> Int {
        guard let presentation = modals.last?.value else { return 0 }
        switch presentation {
        case .menu:
            return menuRowCount(lineCount: modalLines().count)
        case let .dialog(dialog):
            return dialogLines(dialog).count
        }
    }
    /// Rows a menu frame takes for `lineCount` content lines, borders
    /// included, within the rows the footer leaves.
    private func menuRowCount(lineCount: Int) -> Int {
        min(max(0, geometry.rows - footerRows - 2), lineCount + 2)
    }
    /// Every input of `modalSequence()`. The frame style is static and every
    /// layout helper is pure, so equal keys always draw the same bytes. The
    /// presentation is identified by `modalsRevision` rather than compared:
    /// `String ==` is canonical equivalence, so "é" would match "e\u{301}"
    /// and reuse the bytes drawn for another presentation.
    struct ModalKey: Equatable {
        let modalsRevision: UInt64
        let geometry: Geometry
        let footerRows: Int
        let chromeTop: Int
    }
    /// Every write repaints the modal area. It is redrawn only when an input
    /// differs from the memoized key, so no mutation has to invalidate it.
    func modalSequence() -> String {
        let key = ModalKey(modalsRevision: modalsRevision, geometry: geometry, footerRows: footerRows, chromeTop: chromeTop)
        if let modalMemo, modalMemo.key == key { return modalMemo.sequence }
        let sequence = drawnModalSequence()
        modalMemo = (key, sequence)
        return sequence
    }
    private func drawnModalSequence() -> String {
        guard let presentation = modals.last?.value else { return "" }
        switch presentation {
        case .menu:
            return menuSequence()
        case let .dialog(dialog):
            return dialogLines(dialog).enumerated().map {
                cup(chromeTop + $0.offset) + "\u{1B}[2K" + $0.element
            }.joined()
        }
    }
    private func menuSequence() -> String {
        let width = max(1, geometry.columns - 4)
        let border = TerminalStyle.Chrome.border, reset = TerminalStyle.reset
        let lines = modalLines()
        let frameTitle: String?
        let keys: String?
        if case let .menu(modal)? = modals.last?.value {
            frameTitle = modal.frameTitle
            // Only a framed menu moves its key help to the bottom border.
            keys = Self.framedTitle(modal.frameTitle) == nil ? nil : modal.keys.joined(separator: " · ")
        } else {
            frameTitle = nil
            keys = nil
        }
        let box = [Self.menuTopBorder(title: frameTitle, columns: geometry.columns)]
            + lines.map { border + "│" + reset + " " + TerminalCheckboxMenu.padded(TerminalCheckboxMenu.fitLine($0, width: width), width: width) + " " + border + "│" + reset }
            + [Self.menuBottomBorder(keys: keys, columns: geometry.columns)]
        return Array(box.suffix(menuRowCount(lineCount: lines.count))).enumerated().map { cup(chromeTop + $0.offset) + "\u{1B}[2K" + $0.element }.joined()
    }
}
