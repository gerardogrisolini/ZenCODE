//
//  ZenArtifactsSidebar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The artifacts sidebar of a window, on the right like Xcode's inspectors:
//  the file artifacts of the session grouped by turn with a sticky header
//  per turn, at most one turn open (the latest, followed as it changes, or an
//  earlier one the operator chose), one collapsed card per file (unread ones
//  stand out until the operator opens them), and the toolbar button that
//  shows and hides it, with the number of unread entries as its badge (the
//  toolbar's, shared with the Chat and Tasks buttons, in
//  ZenToolbarBadge.swift).
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript

/// The file artifacts of a window's session (``ZenWindowSession/fileArtifacts``),
/// oldest turn first: one `List` section per turn, whose header
/// (`Turn N · K files`) sticks at the top of the list while its section
/// scrolls, and one ``ZenFileArtifactCard`` per artifact in the open turn.
/// The open turn is the latest one (the last group), which the sidebar follows
/// as artifacts and new turns arrive, unless the operator chose an earlier
/// turn (``ZenArtifactTurnExpansion``); opening a turn closes the open one.
/// A card is unread until the operator opens it
/// (``ZenWindowSession/markArtifactRead(id:)``);
/// showing or scrolling the sidebar does not read it. It reads the
/// artifacts in its own body, so they update live without running the
/// conversation's body.
struct ZenArtifactsSidebar: View {
    let session: ZenWindowSession

    @Environment(\.zenPalette) private var palette
    @State private var expansion = ZenArtifactTurnExpansion()

    /// The insets of every row of the list, headers included: the 12 pt
    /// leading and trailing margins the `ScrollView` gave the cards, and a
    /// 12 pt gap between the cards of a section and between a section and
    /// the next one.
    private static let rowInsets = EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)

    var body: some View {
        let groups = session.fileArtifacts
        let ids = groups.map(\.id)
        let latestID = ids.last
        let openID = expansion.openID(in: ids)
        Group {
            if groups.isEmpty {
                Text("No file artifacts in this session.")
                    .font(ZenFonts.text)
                    .foregroundStyle(palette.systemMessage)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups) { group in
                        Section(header: ZenArtifactTurnHeader(
                            number: group.number,
                            fileCount: group.entries.count,
                            disclosure: ZenArtifactTurnExpansion.disclosure(
                                of: group.id, latestID: latestID, openID: openID
                            ),
                            onSelect: { expansion.select(group.id, in: ids) }
                        )
                            .listRowInsets(Self.rowInsets)) {
                            if openID == group.id {
                                ForEach(group.entries) { entry in
                                    ZenFileArtifactCard(
                                        artifact: entry.artifact,
                                        agentID: entry.agentID,
                                        readed: entry.readed,
                                        onOpen: { session.markArtifactRead(id: entry.id) }
                                    )
                                        .listRowInsets(Self.rowInsets)
                                        .listRowSeparator(.hidden)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .onChange(of: ids) { _, current in
            expansion.retain(in: current)
        }
    }
}

/// Which turn of the artifacts sidebar is open: at most one, and exactly one
/// while the session has artifacts.
///
/// A turn first appears in the sidebar when it has artifacts; its artifact
/// number is independent of the chat turn ID. Follow the latest group until
/// the operator pins an earlier one, then resume following when they select
/// the latest or close the pin. The pin uses the group ID (derived from its
/// transcript row), not the turn number, so it never carries across sessions.
struct ZenArtifactTurnExpansion {
    /// How the header of a turn presents itself, and what selecting it does.
    enum Disclosure: Equatable {
        /// The latest turn, open because the sidebar follows it. Selecting it
        /// does nothing: it is already the followed one.
        case following
        /// An earlier turn the operator chose, open. Selecting it closes it
        /// and goes back to following the latest turn.
        case pinned
        /// The latest turn, closed because an earlier one is pinned.
        /// Selecting it opens it and goes back to following.
        case latest
        /// An earlier turn, closed. Selecting it opens it, closing the open
        /// one, and pins it.
        case collapsed

        /// The turn shows its files.
        var isExpanded: Bool {
            self == .following || self == .pinned
        }

        /// Selecting the header changes something.
        var isActionable: Bool {
            self != .following
        }

        /// What the accessibility hint of the header says its action does;
        /// empty when it has none.
        var actionHint: String {
            switch self {
            case .following: ""
            case .pinned: "Hides the files and follows the latest turn"
            case .latest: "Shows the files and follows the latest turn"
            case .collapsed: "Shows the files"
            }
        }
    }

    /// The earlier turn the operator chose, by group id; `nil` while the
    /// sidebar follows the latest turn.
    private(set) var pinnedID: String?

    init() {}

    /// The pin, when it still is an earlier turn of `ids`: the latest turn is
    /// the followed one, whatever pins it.
    private func effectivePinnedID(in ids: [String]) -> String? {
        guard let pinnedID, pinnedID != ids.last, ids.contains(pinnedID) else { return nil }
        return pinnedID
    }

    /// The group of `ids` (oldest first) that is open: the pinned one, else
    /// the latest; `nil` without groups. It does not depend on ``retain(in:)``
    /// having run, so a view never shows the pin of another session.
    func openID(in ids: [String]) -> String? {
        effectivePinnedID(in: ids) ?? ids.last
    }

    /// Projects the already resolved open turn onto a single header.
    static func disclosure(of id: String, latestID: String?, openID: String?) -> Disclosure {
        if id == latestID {
            return id == openID ? .following : .latest
        }
        return id == openID ? .pinned : .collapsed
    }

    /// The operator selected the header of group `id` of `ids` (oldest
    /// first): the latest turn, or the pinned one, goes back to following;
    /// any other turn is pinned, replacing the pinned one. A group that is
    /// not in `ids` changes nothing.
    mutating func select(_ id: String, in ids: [String]) {
        guard ids.contains(id) else { return }
        let backToFollowing = id == ids.last || id == effectivePinnedID(in: ids)
        pinnedID = backToFollowing ? nil : id
    }

    /// Forgets the pin when its group is not in `ids` any more: the session
    /// changed, or its log dropped the turn.
    mutating func retain(in ids: [String]) {
        if let pinnedID, !ids.contains(pinnedID) {
            self.pinnedID = nil
        }
    }
}

/// The header of a turn in the artifacts sidebar: `Turn N · K files`. A turn
/// that can be selected is a button; the followed turn, open and not closed on
/// its own, is a plain header without an action.
struct ZenArtifactTurnHeader: View {
    let number: UInt64
    let fileCount: Int
    let disclosure: ZenArtifactTurnExpansion.Disclosure
    let onSelect: () -> Void

    @Environment(\.zenPalette) private var palette

    var body: some View {
        if disclosure.isActionable {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    onSelect()
                }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(disclosure.isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(disclosure.actionHint)
        } else {
            label
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue("Expanded")
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "chevron.right")
                .font(ZenFonts.glyph)
                .foregroundStyle(palette.textMuted)
                .rotationEffect(.degrees(disclosure.isExpanded ? 90 : 0))
                .frame(width: 12)
                .accessibilityHidden(true)
            Text("Turn \(number)")
                .fontWeight(.bold)
                .foregroundStyle(palette.fileSummaryHeader)
            Text("· \(Self.fileCountText(fileCount))")
                .foregroundStyle(palette.textMuted)
            Spacer(minLength: 0)
        }
        .font(ZenFonts.mono)
        .contentShape(Rectangle())
    }

    /// `1 file` or `N files`.
    static func fileCountText(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count) files"
    }
}

/// What the toolbar's Artifacts button says about the unread entries, apart
/// from the view: the badge and the accessibility value are the toolbar's
/// (``ZenToolbarBadgeLogic``); the help is the sidebar's.
enum ZenArtifactsToolbarLogic {
    /// The help of the button: what a click does, then how many entries are
    /// unread, when some are.
    static func help(isPresented: Bool, unreadCount: Int) -> String {
        let action = isPresented
            ? "Hide the artifacts sidebar (/artifacts)"
            : "Show the artifacts sidebar (/artifacts)"
        return ZenToolbarBadgeLogic.help(action: action, unreadCount: unreadCount)
    }
}

/// The toolbar button that shows and hides the artifacts sidebar, with a
/// badge of the entries the operator did not open yet
/// (``ZenWindowSession/unreadArtifactCount``), hidden at zero. It reads
/// whether the sidebar shows and the count in its own body, so a toggle or a
/// new artifact does not rebuild the toolbar, and the badge updates with the
/// sidebar closed too. The badge is the toolbar's
/// (``View/zenToolbarUnreadBadge(_:)``), the one of the Chat button.
struct ZenArtifactsToolbarButton: View {
    let session: ZenWindowSession

    var body: some View {
        let unreadCount = session.unreadArtifactCount
        Button {
            session.toggleArtifactsSidebar()
        } label: {
            Label("Artifacts", systemImage: "sidebar.right")
                .zenToolbarUnreadBadge(unreadCount)
        }
        .help(ZenArtifactsToolbarLogic.help(
            isPresented: session.isArtifactsSidebarPresented,
            unreadCount: unreadCount
        ))
        .accessibilityValue(Text(ZenToolbarBadgeLogic.accessibilityValue(unreadCount: unreadCount)))
    }
}
