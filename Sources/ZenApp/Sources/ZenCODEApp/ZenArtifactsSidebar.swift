//
//  ZenArtifactsSidebar.swift
//  ZenApp
//
//  The artifacts sidebar of a window, on the right like Xcode's inspectors:
//  the file artifacts of the session grouped by turn with a sticky header
//  per turn, one collapsed card per file (unread ones stand out until the
//  operator opens them), and the toolbar button that shows and hides it,
//  with the number of unread entries as its badge.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript

/// The file artifacts of a window's session (``ZenWindowSession/fileArtifacts``),
/// oldest turn first: one `List` section per turn, whose header
/// (`Turn N · K files`) sticks at the top of the list while its section
/// scrolls, and one ``ZenFileArtifactCard`` per artifact. A card is unread
/// until the operator opens it (``ZenWindowSession/markArtifactRead(id:)``);
/// showing or scrolling the sidebar does not read it. It reads the
/// artifacts in its own body, so they update live without running the
/// conversation's body.
struct ZenArtifactsSidebar: View {
    let session: ZenWindowSession

    @Environment(\.zenPalette) private var palette

    /// The insets of every row of the list, headers included: the 12 pt
    /// leading and trailing margins the `ScrollView` gave the cards, and a
    /// 12 pt gap between the cards of a section and between a section and
    /// the next one.
    private static let rowInsets = EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)

    var body: some View {
        let groups = session.fileArtifacts
        if groups.isEmpty {
            Text("No file artifacts in this session.")
                .font(.callout)
                .foregroundStyle(palette.systemMessage)
                .multilineTextAlignment(.center)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(groups) { group in
                    Section(header: ZenArtifactTurnHeader(number: group.number, fileCount: group.entries.count)
                        .listRowInsets(Self.rowInsets)) {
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
            .listStyle(.plain)
        }
    }
}

/// The header of a turn in the artifacts sidebar: `Turn N · K files`.
struct ZenArtifactTurnHeader: View {
    let number: UInt64
    let fileCount: Int

    @Environment(\.zenPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Turn \(number)")
                .fontWeight(.bold)
                .foregroundStyle(palette.fileSummaryHeader)
            Text("· \(Self.fileCountText(fileCount))")
                .foregroundStyle(palette.textMuted)
        }
        .font(ZenFonts.monoSmall)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// `1 file` or `N files`.
    static func fileCountText(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count) files"
    }
}

/// What the toolbar's Artifacts button says about the unread entries, apart
/// from the view.
enum ZenArtifactsToolbarLogic {
    /// The most the badge counts: a larger number shows as `99+`.
    static let badgeLimit = 99

    /// The text of the badge: the number of unread entries, `99+` past
    /// ``badgeLimit``; `nil` at zero, when the badge does not show.
    static func badgeText(unreadCount: Int) -> String? {
        guard unreadCount > 0 else { return nil }
        return unreadCount > badgeLimit ? "\(badgeLimit)+" : "\(unreadCount)"
    }

    /// The accessibility value of the button: `N unread`; empty at zero.
    static func accessibilityValue(unreadCount: Int) -> String {
        unreadCount > 0 ? "\(unreadCount) unread" : ""
    }

    /// The help of the button: what a click does, then how many entries are
    /// unread, when some are.
    static func help(isPresented: Bool, unreadCount: Int) -> String {
        let action = isPresented
            ? "Hide the artifacts sidebar (/artifacts)"
            : "Show the artifacts sidebar (/artifacts)"
        guard unreadCount > 0 else { return action }
        return "\(action): \(unreadCount) unread"
    }
}

/// The toolbar button that shows and hides the artifacts sidebar, with a
/// badge of the entries the operator did not open yet
/// (``ZenWindowSession/unreadArtifactCount``), hidden at zero. It reads
/// whether the sidebar shows and the count in its own body, so a toggle or a
/// new artifact does not rebuild the toolbar, and the badge updates with the
/// sidebar closed too.
///
/// `.badge(_:)` is for list rows and tab items: it does nothing on a toolbar
/// button, so the badge is a small capsule over the icon's top corner, in
/// the palette's accent color, inside the button's bounds.
struct ZenArtifactsToolbarButton: View {
    let session: ZenWindowSession

    var body: some View {
        let unreadCount = session.unreadArtifactCount
        Button {
            session.toggleArtifactsSidebar()
        } label: {
            Label("Artifacts", systemImage: "sidebar.right")
                .overlay(alignment: .topTrailing) {
                    if let text = ZenArtifactsToolbarLogic.badgeText(unreadCount: unreadCount) {
                        ZenUnreadCountBadge(text: text)
                            .offset(x: 4, y: -4)
                    }
                }
        }
        .help(ZenArtifactsToolbarLogic.help(
            isPresented: session.isArtifactsSidebarPresented,
            unreadCount: unreadCount
        ))
        .accessibilityValue(Text(ZenArtifactsToolbarLogic.accessibilityValue(unreadCount: unreadCount)))
    }
}

/// The count of the toolbar's badge: a capsule in the accent color with the
/// number in the surface color (the contrast the palette gives both
/// variants). Decorative: the button carries the count as its accessibility
/// value.
struct ZenUnreadCountBadge: View {
    let text: String

    @Environment(\.zenPalette) private var palette

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(palette.surface)
            .padding(.horizontal, 4)
            .frame(minWidth: 14, minHeight: 14)
            .background(palette.accent, in: Capsule())
            .fixedSize()
            .accessibilityHidden(true)
    }
}
