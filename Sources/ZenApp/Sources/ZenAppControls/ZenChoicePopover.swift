//
//  ZenChoicePopover.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The popover of the single, multiple and focused choice menus.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// A choice menu popover driven by a ``ZenChoiceMenuState``, presented by
/// ``View/zenPendingMenuPopover(_:arrowEdge:onAnswer:)`` over the view it
/// points to.
///
/// Items are grouped under muted section headers, details are secondary and
/// the current item is marked in the accent color. A search field filters by
/// title and detail; typing in the list starts a search.
/// - Single choice: ↑/↓ move the highlight, Return (or a double click)
///   chooses it.
/// - Multiple choice: checkboxes, Space (or a click) toggles, Return confirms.
/// - Focused multiple choice: checkboxes plus the focused row; Space (or a
///   click on the checkbox) toggles, Return (or a double click) confirms on
///   the focused row with the request's confirm label.
///
/// The popover is ``width`` points wide. Its list grows with the items up to
/// ``maximumListHeight`` points and scrolls the rest, and it keeps the
/// tallest height it had while a search filters it, so the popover does not
/// change size at every key (``listHeight(contentHeight:)``).
///
/// Esc or Cancel answers `nil`. The popover answers once.
public struct ZenChoicePopover: View {
    /// The width of the popover, padding included.
    static let width: CGFloat = 460
    /// The padding around the content of the popover.
    static let padding: CGFloat = 16
    /// The tallest the list grows: a longer menu scrolls inside it.
    static let maximumListHeight: CGFloat = 360
    /// The shortest the list gets, before it has measured its rows and for
    /// a menu without items.
    static let minimumListHeight: CGFloat = 32

    @Environment(\.zenPalette) private var palette
    @State private var state: ZenChoiceMenuState
    @State private var hasAnswered = false
    /// The tallest height of the list's rows measured so far.
    @State private var contentHeight: CGFloat = 0
    @FocusState private var focus: Field?
    private let onAnswer: @MainActor (ChatPendingRequest.Answer?) -> Void

    private enum Field: Hashable {
        case search
        case list
    }

    public init(
        state: ZenChoiceMenuState,
        onAnswer: @escaping @MainActor (ChatPendingRequest.Answer?) -> Void
    ) {
        self._state = State(initialValue: state)
        self.onAnswer = onAnswer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ZenDotSeparator.widened(state.title))
                .font(ZenFonts.title)
                .foregroundStyle(palette.textPrimary)
            searchField
            list
            footer
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        .defaultFocus($focus, .list)
        .onAppear { focus = .list }
    }

    // MARK: - Height

    /// The height of the list for rows `contentHeight` points tall: theirs,
    /// at least ``minimumListHeight`` and at most ``maximumListHeight``.
    static func listHeight(contentHeight: CGFloat) -> CGFloat {
        min(max(contentHeight, minimumListHeight), maximumListHeight)
    }

    /// The content height the list keeps after measuring its rows `measured`
    /// points tall: the tallest so far, so the list does not shrink while a
    /// search filters it.
    static func retainedContentHeight(_ previous: CGFloat, measured: CGFloat) -> CGFloat {
        max(previous, measured)
    }

    // MARK: - Parts

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textMuted)
            ZenFilterField("Search", placeholder: "Search", text: $state.query)
                .foregroundStyle(palette.textPrimary)
                .focused($focus, equals: .search)
                .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in
                    state.moveHighlight(by: -1)
                    return .handled
                }
                .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in
                    state.moveHighlight(by: 1)
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { _ in
                    confirm()
                    return .handled
                }
                .onKeyPress(.escape, phases: .down) { _ in
                    answer(nil)
                    return .handled
                }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                    if state.visibleItems.isEmpty {
                        Text(state.items.isEmpty ? "No selectable items." : "No matches.")
                            .font(ZenFonts.text)
                            .foregroundStyle(palette.textMuted)
                            .padding(8)
                    }
                    ForEach(state.sections) { section in
                        if let title = section.title {
                            Text(title)
                                .font(ZenFonts.small.weight(.semibold))
                                .foregroundStyle(palette.textMuted)
                                .padding(.horizontal, 8)
                                .padding(.top, section.id == 0 ? 0 : 8)
                        }
                        ForEach(section.items, id: \.id) { item in
                            row(item)
                                .id(item.id)
                        }
                    }
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { _, height in
                contentHeight = Self.retainedContentHeight(contentHeight, measured: height)
            }
            .onChange(of: state.highlightedID) { _, newValue in
                if let newValue {
                    proxy.scrollTo(newValue)
                }
            }
            .onAppear {
                if let highlighted = state.highlightedID {
                    proxy.scrollTo(highlighted, anchor: .center)
                }
            }
        }
        .frame(height: Self.listHeight(contentHeight: contentHeight))
        .focusable()
        .focused($focus, equals: .list)
        .focusEffectDisabled()
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in
            state.moveHighlight(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in
            state.moveHighlight(by: 1)
            return .handled
        }
        .onKeyPress(.space, phases: .down) { _ in
            if state.showsCheckboxes {
                state.toggleHighlighted()
            } else {
                // Like the terminal menu, Space chooses in a single menu.
                confirm()
            }
            return .handled
        }
        .onKeyPress(.return, phases: .down) { _ in
            confirm()
            return .handled
        }
        .onKeyPress(.escape, phases: .down) { _ in
            answer(nil)
            return .handled
        }
        .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters), phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control]) else {
                return .ignored
            }
            // Type to search.
            state.query.append(press.characters)
            focus = .search
            return .handled
        }
    }

    private func row(_ item: ChatChoiceItem) -> some View {
        let isHighlighted = item.id == state.highlightedID
        return HStack(spacing: 10) {
            if state.showsCheckboxes {
                Image(systemName: state.isSelected(item.id) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(state.isSelected(item.id) ? palette.accent : palette.textMuted)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        state.highlight(item.id)
                        state.toggle(item.id)
                    }
                    .accessibilityLabel(state.isSelected(item.id) ? "Selected" : "Not selected")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(ZenFonts.text)
                    .foregroundStyle(palette.textPrimary)
                if let detail = item.detail, !detail.isEmpty {
                    Text(ZenDotSeparator.widened(detail))
                        .font(ZenFonts.small)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Spacer(minLength: 8)
            if item.isCurrent {
                Text("current")
                    .font(ZenFonts.small.weight(.medium))
                    .foregroundStyle(palette.accent)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(palette.accent.opacity(isHighlighted ? 0.18 : 0))
        }
        .contentShape(Rectangle())
        .gesture(rowGesture(for: item))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private func rowGesture(for item: ChatChoiceItem) -> AnyGesture<Void> {
        let click = TapGesture(count: 1).onEnded {
            state.highlight(item.id)
            if state.mode == .multiple {
                state.toggle(item.id)
            }
            focus = .list
        }
        guard state.mode != .multiple else {
            return AnyGesture(click)
        }
        let doubleClick = TapGesture(count: 2).onEnded {
            state.highlight(item.id)
            if let answer = state.activationAnswer(for: item.id) {
                self.answer(answer)
            }
        }
        return AnyGesture(doubleClick.exclusively(before: click).map { _ in () })
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(ZenDotSeparator.widened(hint))
                .font(ZenFonts.small)
                .foregroundStyle(palette.textMuted)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(role: .cancel) {
                answer(nil)
            } label: {
                Text("Cancel")
                    .font(ZenFonts.button)
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)
            Button {
                confirm()
            } label: {
                Text(confirmTitle)
                    .font(ZenFonts.button)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
            .keyboardShortcut(.defaultAction)
            .disabled(!state.canConfirm)
        }
    }

    private var hint: String {
        switch state.mode {
        case .single:
            return "↑/↓ move · Return or double-click selects · Esc cancels"
        case .multiple:
            return "↑/↓ move · Space toggles · Return confirms · Esc cancels"
        case let .focused(toggleLabel, confirmLabel):
            return "↑/↓ move · Space toggles \(toggleLabel) · Return \(confirmLabel) · Esc cancels"
        }
    }

    private var confirmTitle: String {
        switch state.mode {
        case .single:
            return "Select"
        case .multiple:
            return "Confirm"
        case let .focused(_, confirmLabel):
            return Self.capitalizedFirst(confirmLabel)
        }
    }

    // MARK: - Answers

    private func confirm() {
        guard let answer = state.confirmAnswer else { return }
        self.answer(answer)
    }

    private func answer(_ answer: ChatPendingRequest.Answer?) {
        guard !hasAnswered else { return }
        hasAnswered = true
        onAnswer(answer)
    }

    static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

#Preview("Choice – single") {
    ZenChoicePopover(
        state: ZenChoiceMenuState(
            title: "Choose the model",
            items: ZenControlsPreviewData.items,
            mode: .single,
            preferredHighlightID: "c"
        ),
        onAnswer: { _ in }
    )
}

#Preview("Choice – multiple") {
    ZenChoicePopover(
        state: ZenChoiceMenuState(
            title: "Select the tool groups",
            items: ZenControlsPreviewData.items,
            mode: .multiple,
            selectedIDs: ["a", "c"]
        ),
        onAnswer: { _ in }
    )
}

#Preview("Choice – focused") {
    ZenChoicePopover(
        state: ZenChoiceMenuState(
            title: "Project agents",
            items: ZenControlsPreviewData.items,
            mode: .focused(toggleLabel: "agents", confirmLabel: "use agent"),
            selectedIDs: ["b"],
            preferredHighlightID: "b"
        ),
        onAnswer: { _ in }
    )
}
