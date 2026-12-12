//
//  TerminalCheckboxMenu.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(Darwin)

import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ZenCODERuntime

public struct TerminalCheckboxMenuItem<Value: Hashable> {
    public let value: Value
    public let title: String
    public let detail: String?
    public let groupTitle: String?
    /// Whether the row can be ticked. Only multiple-selection menus honour it:
    /// there a row that is not selectable shows no `( )` marker, and toggling it
    /// or selecting all leaves it out, while the cursor can still rest on it (for
    /// example a folder to open). Single-selection menus show no marker at all
    /// and ignore it.
    public let isSelectable: Bool

    public init(
        value: Value,
        title: String,
        detail: String?,
        groupTitle: String? = nil,
        isSelectable: Bool = true
    ) {
        self.value = value
        self.title = title
        self.detail = detail
        self.groupTitle = groupTitle
        self.isSelectable = isSelectable
    }
}

/// Immutable value type, so it crosses isolation boundaries safely whenever its
/// payload does. This lets menus run off the actor that owns the chat state.
extension TerminalCheckboxMenuItem: Sendable where Value: Sendable {}

public enum TerminalCheckboxMenu {
    struct RenderedMenuLine: Equatable, Sendable {
        let text: String
        let itemIndex: Int?
    }

    enum Key {
        case up
        case down
        case toggle
        case submit
        case cancel
        case selectAll
        case selectNone
        /// Moves control between the item list and a scrollable header table.
        case tab
        case resize
        case unknown
    }

    enum InputLineReadResult {
        case submitted(String)
        case resized(String)
        case cancel
        case endOfInput
    }

    enum SelectionState<Value: Hashable> {
        case multiple(Set<Value>)
        case single(Value?)

        var helpLines: [String] {
            switch self {
            case .multiple:
                ["↑/↓ move · Space/X toggle · A all · N none · Enter confirm · Esc/Q cancel"]
            case .single:
                ["↑/↓ move · Enter select · Esc/Q cancel"]
            }
        }
    }

    static let escapeSequenceInitialTimeout: Int32 = 120
    static let escapeSequenceContinuationTimeout: Int32 = 60
    static let escapeSequenceMaximumLength = 24
    /// Poll granularity used by cancellation-aware menu reads.
    static let cancellationPollTimeout: Int32 = 50

    /// Runs an interactive selection off the cooperative executor.
    ///
    /// The synchronous `select(...)` blocks its thread for the whole
    /// interaction. Called straight from a `@ChatSessionActor` method it would
    /// hold the actor — and therefore the entire chat runtime — until the
    /// operator answers. This variant keeps the same rendering and key handling
    /// but runs the blocking loop on a dedicated thread and unwinds on
    /// cancellation, returning `nil` exactly like an operator cancel.
    public static func selectOffActor<Value: Hashable & Sendable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Set<Value>,
        reservedBottomRows: Int = 0
    ) async -> Set<Value>? {
        let frameTitle = TerminalMenuFrame.title
        return await TerminalBlockingRead.run { token in
            // The dedicated thread does not inherit the task-locals.
            TerminalMenuFrame.$title.withValue(frameTitle) {
                select(
                    title: title,
                    items: items,
                    selected: initialSelection,
                    reservedBottomRows: reservedBottomRows,
                    shouldCancel: token.isCancelled
                )
            }
        }
    }

    /// Single-selection counterpart of ``selectOffActor(title:items:selected:reservedBottomRows:)``.
    public static func selectOneOffActor<Value: Hashable & Sendable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Value?,
        reservedBottomRows: Int = 0
    ) async -> Value? {
        let frameTitle = TerminalMenuFrame.title
        return await TerminalBlockingRead.run { token in
            TerminalMenuFrame.$title.withValue(frameTitle) {
                selectOne(
                    title: title,
                    items: items,
                    selected: initialSelection,
                    reservedBottomRows: reservedBottomRows,
                    shouldCancel: token.isCancelled
                )
            }
        }
    }

    /// Multiple-selection counterpart of ``selectOffActor(title:items:selected:reservedBottomRows:)``
    /// that also reports the row under the cursor when the operator confirms.
    ///
    /// The cursor starts on `focused` (or the first row when it is `nil` or
    /// absent from `items`). `helpLines` replaces the default key-help line.
    /// `titleForSelection`, when given, recomputes the title from the rows
    /// ticked so far at every redraw, so the title follows each toggle;
    /// `title` is shown otherwise.
    /// Returns `nil` when the operator cancels or there is nothing to select.
    public static func selectWithFocusOffActor<Value: Hashable & Sendable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Set<Value>,
        focused initialFocus: Value?,
        helpLines: [String]? = nil,
        titleForSelection: (@Sendable (Set<Value>) -> String)? = nil,
        reservedBottomRows: Int = 0
    ) async -> (selected: Set<Value>, focused: Value)? {
        let frameTitle = TerminalMenuFrame.title
        return await TerminalBlockingRead.run { token in
            TerminalMenuFrame.$title.withValue(frameTitle) {
                selectWithFocus(
                    title: title,
                    items: items,
                    selected: initialSelection,
                    focused: initialFocus,
                    helpLines: helpLines,
                    titleForSelection: titleForSelection,
                    reservedBottomRows: reservedBottomRows,
                    shouldCancel: token.isCancelled
                )
            }
        }
    }

    public static func select<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Set<Value>,
        reservedBottomRows: Int = 0
    ) -> Set<Value>? {
        select(
            title: title,
            items: items,
            selected: initialSelection,
            reservedBottomRows: reservedBottomRows,
            shouldCancel: nil
        )
    }

    static func select<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Set<Value>,
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> Set<Value>? {
        guard !items.isEmpty else {
            AgentOutput.standardError.writeString("\(title)\nNo selectable items.\n")
            return initialSelection
        }
        guard case let .multiple(selectedValues)? = selectMenu(
            title: title, items: items, initialState: .multiple(initialSelection),
            focusedIndex: 0, reservedBottomRows: reservedBottomRows, shouldCancel: shouldCancel
        ) else { return nil }
        return selectedValues
    }

    /// Synchronous multiple-selection menu that also returns the row under
    /// the cursor on confirmation. See ``selectWithFocusOffActor(title:items:selected:focused:helpLines:titleForSelection:reservedBottomRows:)``.
    public static func selectWithFocus<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Set<Value>,
        focused initialFocus: Value?,
        helpLines: [String]? = nil,
        reservedBottomRows: Int = 0
    ) -> (selected: Set<Value>, focused: Value)? {
        selectWithFocus(
            title: title,
            items: items,
            selected: initialSelection,
            focused: initialFocus,
            helpLines: helpLines,
            reservedBottomRows: reservedBottomRows,
            shouldCancel: nil
        )
    }

    static func selectWithFocus<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Set<Value>,
        focused initialFocus: Value?,
        helpLines: [String]?,
        titleForSelection: ((Set<Value>) -> String)? = nil,
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?,
        rawInput: TerminalRawInput? = nil,
        screen: TerminalPrimaryScreen? = nil
    ) -> (selected: Set<Value>, focused: Value)? {
        guard !items.isEmpty else {
            AgentOutput.standardError.writeString("\(title)\nNo selectable items.\n")
            return nil
        }
        let initialFocusedIndex = initialFocus.flatMap { focus in
            items.firstIndex { $0.value == focus }
        } ?? 0
        guard let result = selectMenuCore(
            title: title,
            items: items,
            initialState: .multiple(initialSelection),
            focusedIndex: initialFocusedIndex,
            helpLines: helpLines,
            titleForSelection: titleForSelection,
            reservedBottomRows: reservedBottomRows,
            shouldCancel: shouldCancel,
            rawInput: rawInput,
            screen: screen
        ), case let .multiple(selectedValues) = result.state,
           items.indices.contains(result.focusedIndex) else { return nil }
        return (selectedValues, items[result.focusedIndex].value)
    }

    /// - Parameter header: Non-selectable context lines (for example a
    ///   summary table) rendered inside the menu frame above the items.
    public static func selectOne<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Value?,
        header: [String] = [],
        reservedBottomRows: Int = 0
    ) -> Value? {
        selectOne(title: title, items: items, selected: initialSelection, header: header,
                  reservedBottomRows: reservedBottomRows, shouldCancel: nil)
    }

    static func selectOne<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        selected initialSelection: Value?,
        header: [String] = [],
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> Value? {
        guard !items.isEmpty else {
            AgentOutput.standardError.writeString("\(title)\nNo selectable items.\n")
            return nil
        }
        let focusedIndex = items.firstIndex { $0.value == initialSelection } ?? 0
        guard case let .single(selectedValue)? = selectMenu(
            title: title, items: items, initialState: .single(initialSelection),
            focusedIndex: focusedIndex, header: header,
            reservedBottomRows: reservedBottomRows, shouldCancel: shouldCancel
        ) else { return nil }
        return selectedValue
    }

    static func selectMenu<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        initialState: SelectionState<Value>,
        focusedIndex initialFocusedIndex: Int,
        header: [String] = [],
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?,
        rawInput injectedRawInput: TerminalRawInput? = nil,
        screen: TerminalPrimaryScreen? = nil
    ) -> SelectionState<Value>? {
        selectMenuCore(
            title: title,
            items: items,
            initialState: initialState,
            focusedIndex: initialFocusedIndex,
            header: header,
            reservedBottomRows: reservedBottomRows,
            shouldCancel: shouldCancel,
            rawInput: injectedRawInput,
            screen: screen
        )?.state
    }

    /// Shared menu loop. Besides the final selection state it reports the row
    /// under the cursor when the operator confirmed, and lets a caller replace
    /// the default key-help line of the selection mode. In a multiple
    /// selection, `titleForSelection` recomputes the title from the ticked
    /// rows at every redraw; a single selection always shows `title`.
    static func selectMenuCore<Value: Hashable>(
        title: String,
        items: [TerminalCheckboxMenuItem<Value>],
        initialState: SelectionState<Value>,
        focusedIndex initialFocusedIndex: Int,
        header: [String] = [],
        helpLines helpLinesOverride: [String]? = nil,
        titleForSelection: ((Set<Value>) -> String)? = nil,
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?,
        rawInput injectedRawInput: TerminalRawInput? = nil,
        screen: TerminalPrimaryScreen? = nil
    ) -> (state: SelectionState<Value>, focusedIndex: Int)? {
        var state = initialState
        var focusedIndex = initialFocusedIndex
        // Which part owns the arrow keys, and the first table row shown. Both
        // only matter while the header is taller than the room it gets.
        var headerFocused = false
        var headerOffset = 0
        // Read once, on entry: where the menu was opened from.
        let frameTitle = TerminalMenuFrame.title
        let modal = TerminalModalSession(screen: screen)
        defer { modal.close() }
        let layoutCancelled = modal.cancellationCheck
        let cancel: @Sendable () -> Bool = { layoutCancelled() || shouldCancel?() == true }
        let rawInput = injectedRawInput ?? TerminalRawInput()
        return rawInput.withRawTerminal {
            while true {
                if cancel() { return nil }
                let resizeGeneration = TerminalResizeCoordinator.shared.currentGeneration()
                var headerScrollLimit = 0
                func presentation() -> TerminalPrimaryScreen.Modal {
                    let lines = groupedItemLines(items: items) { offset, item in
                        itemLine(
                            for: item, in: state,
                            isFocused: offset == focusedIndex && !headerFocused,
                            tableFocused: headerFocused
                        )
                    }
                    let help = helpLinesOverride ?? state.helpLines
                    let shownTitle: String
                    if let titleForSelection, case let .multiple(values) = state {
                        shownTitle = titleForSelection(values)
                    } else {
                        shownTitle = title
                    }
                    return .init(
                        title: shownTitle,
                        help: [],
                        lines: lines, focusedIndex: focusedIndex, header: header,
                        headerScrollOffset: headerOffset, headerFocused: headerFocused,
                        frameTitle: frameTitle,
                        keys: headerScrollLimit > 0
                            ? scrollableHeaderHelpLines(help, tableFocused: headerFocused)
                            : help
                    )
                }
                if !header.isEmpty {
                    headerScrollLimit = modal.headerScrollLimit(for: presentation())
                    headerOffset = min(max(0, headerOffset), headerScrollLimit)
                    if headerScrollLimit == 0 { headerFocused = false }
                }
                modal.update(presentation())
                guard let key = readKey(
                    rawInput: rawInput,
                    shouldCancel: cancel,
                    resizeGeneration: resizeGeneration
                ), !cancel() else { return nil }
                switch key {
                case .tab:
                    if headerScrollLimit > 0 { headerFocused.toggle() }
                    continue
                case .up where headerFocused:
                    headerOffset = max(0, headerOffset - 1)
                    continue
                case .down where headerFocused:
                    headerOffset = min(headerScrollLimit, headerOffset + 1)
                    continue
                default:
                    break
                }
                switch apply(key: key, items: items, state: &state, focusedIndex: &focusedIndex) {
                case .continue: continue
                case .submit: return modal.accepted((state: state, focusedIndex: focusedIndex))
                case .cancel: return nil
                }
            }
        }
    }

    enum SelectionAction { case `continue`, submit, cancel }

    /// The text of the menu line of `item`.
    ///
    /// A multiple selection shows the `( )` / `(x)` marker in front of the
    /// title (see ``checkboxMarker(for:in:)``), preceded by the cursor on the
    /// active row: `> (x) Title - detail`. A single selection shows no marker:
    /// the active row is `> Title - detail` and every other row keeps a
    /// two-space gutter, `  Title - detail`, so the titles stay aligned. The
    /// text after the cursor of the active row is bold (see
    /// ``emphasized(_:)``).
    ///
    /// A line is dimmed and loses its cursor while the header table has
    /// control (`tableFocused`). A single-selection row keeps its two-space
    /// gutter then, so it stays in place. `fitLine` trims the leading blanks of
    /// a line, so a line that must keep them starts with an escape: an
    /// unfocused single-selection row (its gutter) and an unfocused
    /// multiple-selection row without a marker (the width of its blank marker).
    /// In a multiple selection `fitLine` also trims the blank cursor column of
    /// an unfocused row; a dimmed row starts with an escape and would keep it,
    /// so it drops the column to stay in place.
    static func itemLine<Value: Hashable>(
        for item: TerminalCheckboxMenuItem<Value>,
        in state: SelectionState<Value>,
        isFocused: Bool,
        tableFocused: Bool
    ) -> String {
        let text = "\(item.title)\(detailSuffix(for: item))"
        guard let marker = checkboxMarker(for: item, in: state) else {
            if tableFocused {
                return TerminalStyle.Text.muted + "  " + text + TerminalStyle.reset
            }
            return isFocused ? "> " + emphasized(text) : TerminalStyle.reset + "  " + text
        }
        let entry = "\(marker) \(text)"
        if tableFocused {
            return TerminalStyle.Text.muted + entry + TerminalStyle.reset
        }
        if !isFocused, marker.first == " " {
            return TerminalStyle.reset + entry
        }
        return isFocused ? "> " + emphasized(entry) : "  " + entry
    }

    /// `text` in bold, closed by a reset so the style does not reach the
    /// frame border. A reset inside `text` would end the bold run early, so
    /// bold is restored after each one.
    static func emphasized(_ text: String) -> String {
        let bold = TerminalStyle.Attribute.bold
        let reset = TerminalStyle.reset
        return bold + text.replacingOccurrences(of: reset, with: reset + bold) + reset
    }

    /// The three-column marker in front of `item`'s title, or `nil` when the
    /// menu shows none. In a multiple selection it is `(x)` for a ticked row
    /// and `( )` for the others; a row that is not selectable shows no marker
    /// but keeps its width, so the titles stay aligned. A single selection
    /// shows no marker at all and ignores
    /// ``TerminalCheckboxMenuItem/isSelectable``.
    static func checkboxMarker<Value: Hashable>(
        for item: TerminalCheckboxMenuItem<Value>,
        in state: SelectionState<Value>
    ) -> String? {
        switch state {
        case let .multiple(values):
            guard item.isSelectable else { return "   " }
            return values.contains(item.value) ? "(x)" : "( )"
        case .single:
            return nil
        }
    }

    static func apply<Value: Hashable>(
        key: Key,
        items: [TerminalCheckboxMenuItem<Value>],
        state: inout SelectionState<Value>,
        focusedIndex: inout Int
    ) -> SelectionAction {
        switch key {
        case .up:
            focusedIndex = max(0, focusedIndex - 1)
            if case .single = state { state = .single(items[focusedIndex].value) }
        case .down:
            focusedIndex = min(items.count - 1, focusedIndex + 1)
            if case .single = state { state = .single(items[focusedIndex].value) }
        case .toggle:
            switch state {
            case var .multiple(selectedValues):
                let item = items[focusedIndex]
                guard item.isSelectable else { break }
                selectedValues.formSymmetricDifference([item.value])
                state = .multiple(selectedValues)
            case .single:
                state = .single(items[focusedIndex].value)
                return .submit
            }
        case .selectAll:
            if case .multiple = state {
                state = .multiple(Set(items.lazy.filter(\.isSelectable).map(\.value)))
            }
        case .selectNone:
            if case .multiple = state { state = .multiple([]) }
        case .submit:
            if case .single = state { state = .single(items[focusedIndex].value) }
            return .submit
        case .cancel:
            return .cancel
        case .tab:
            break
        case .resize:
            break
        case .unknown:
            break
        }
        return .continue
    }

    public static func promptLine(
        title: String,
        prompt: String,
        defaultValue: String? = nil,
        allowEmpty: Bool = true,
        help: String? = nil,
        reservedBottomRows: Int = 0
    ) -> String? {
        promptLine(
            title: title,
            prompt: prompt,
            defaultValue: defaultValue,
            allowEmpty: allowEmpty,
            help: help,
            reservedBottomRows: reservedBottomRows,
            shouldCancel: nil
        )
    }

    static func promptLine(
        title: String,
        prompt: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String?,
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> String? {
        let rawInput = TerminalRawInput()
        guard rawInput.beginRawMode() else {
            return fallbackPromptLine(
                title: title, prompt: prompt, defaultValue: defaultValue,
                allowEmpty: allowEmpty, help: help, reservedBottomRows: reservedBottomRows
            )
        }
        let modal = TerminalModalSession()
        let layoutCancelled = modal.cancellationCheck
        let cancel: @Sendable () -> Bool = { layoutCancelled() || shouldCancel?() == true }
        var inputBuffer = ""
        defer {
            rawInput.restoreRawMode()
            modal.close()
        }
        let suffix = defaultValue.map { " [\($0)]" } ?? ""
        let frameTitle = TerminalMenuFrame.title
        func repaint(_ value: String) {
            modal.update(.init(title: title, help: inputHelpLines(help),
                lines: [.init(text: "\(prompt)\(suffix): ", itemIndex: 0)],
                focusedIndex: 0, input: value, frameTitle: frameTitle))
        }
        while true {
            if cancel() { return nil }
            let generation = TerminalResizeCoordinator.shared.currentGeneration()
            repaint(inputBuffer)
            switch readInputLine(rawInput: rawInput, shouldCancel: cancel,
                                 initialValue: inputBuffer, resizeGeneration: generation,
                                 onChange: repaint) {
            case let .resized(value): inputBuffer = value
            case let .submitted(rawValue):
                guard !modal.isCancelled else { return nil }
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                inputBuffer = ""
                if value == "?", help != nil { continue }
                if value.isEmpty, let defaultValue { return modal.accepted(defaultValue) }
                if value.isEmpty, allowEmpty { return modal.accepted("") }
                if !value.isEmpty { return modal.accepted(value) }
            case .cancel, .endOfInput: return nil
            }
        }
    }

    static func fallbackPromptLine(
        title: String,
        prompt: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String?,
        reservedBottomRows: Int
    ) -> String? {
        readPromptLine(
            title: title, prompt: prompt, defaultValue: defaultValue,
            allowEmpty: allowEmpty, help: help, reservedBottomRows: reservedBottomRows
        ) {
            Swift.readLine().map(InputLineReadResult.submitted) ?? .endOfInput
        }
    }

    static func readPromptLine(
        title: String,
        prompt: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String?,
        reservedBottomRows: Int,
        screen: TerminalPrimaryScreen? = nil,
        read: () -> InputLineReadResult
    ) -> String? {
        let modal = TerminalModalSession(screen: screen)
        defer { modal.close() }
        let frameTitle = TerminalMenuFrame.title
        var inputBuffer = ""
        while true {
            guard !modal.isCancelled else { return nil }
            let suffix = defaultValue.map { " [\($0)]" } ?? ""
            modal.update(.init(title: title, help: inputHelpLines(help),
                lines: [.init(text: "\(prompt)\(suffix): ", itemIndex: 0)],
                focusedIndex: 0, input: inputBuffer, frameTitle: frameTitle))
            switch read() {
            case let .submitted(rawValue):
                guard !modal.isCancelled else { return nil }
                inputBuffer = ""
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if value == "?", help != nil { continue }
                if value.isEmpty, let defaultValue { return modal.accepted(defaultValue) }
                if value.isEmpty, allowEmpty { return modal.accepted("") }
                if !value.isEmpty { return modal.accepted(value) }
            case let .resized(value): inputBuffer = value
            case .cancel, .endOfInput: return nil
            }
        }
    }

}
