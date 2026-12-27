//
//  ZenConversationList.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The scrolling conversation of a window: the closed rows, the block still
//  streaming after them, the welcome view of an empty session, the overview
//  cards pinned after the rows, the bottom-following scroll with its "jump
//  to latest" button, and the loading indicator that takes the place of the
//  conversation while the sidebar loads a saved session.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript
import ZenCODECore

/// What the follow logic reads from the scroll view.
struct ZenScrollMetrics: Equatable {
    var offsetY: CGFloat
    var contentHeight: CGFloat
    /// The height of the whole scroll view, the insets of the bars over its
    /// edges included (the bottom chrome, the tab bar, the toolbar).
    var viewportHeight: CGFloat
    var bottomInset: CGFloat
    var topInset: CGFloat

    /// How far the visible region ends above the end of the content
    /// (`0` or less at the bottom, or when the content fits). At the bottom
    /// the end of the content sits right above the bottom inset, so the last
    /// line stays above the composer.
    var distanceFromBottom: CGFloat {
        contentHeight + bottomInset - viewportHeight - offsetY
    }

    /// The distance under which the view counts as at the bottom.
    static let bottomThreshold: CGFloat = 24
    /// The distance from the bottom a followed layout change leaves without
    /// scrolling: the bottom stays pinned, so a streamed line is never
    /// half-hidden while it grows.
    static let pinTolerance: CGFloat = 1

    /// The height of the chat that shows between the bars: above the bottom
    /// chrome, under the tab bar and the toolbar.
    var visibleHeight: CGFloat {
        max(0, viewportHeight - topInset - bottomInset)
    }

    /// The whole content fits between the bars: there is nothing to scroll,
    /// and the view is at the bottom by definition.
    ///
    /// Short content is bottom-aligned
    /// (`.defaultScrollAnchor(.bottom, for: .alignment)`), and the scroll
    /// view reports that alignment as a taller top inset: the offset turns
    /// negative and ``distanceFromBottom`` is not `0` even at the bottom.
    /// The height between the bars is what tells the two apart.
    var fitsInViewport: Bool {
        contentHeight <= visibleHeight + Self.pinTolerance
    }

    var isAtBottom: Bool {
        fitsInViewport || distanceFromBottom <= Self.bottomThreshold
    }

    /// A replacement needs a pin, not the looser threshold for resuming
    /// follow. Even short content can still have the old, overscrolled offset.
    var isPinnedAfterCollapse: Bool {
        if fitsInViewport {
            return abs(offsetY + topInset) <= Self.pinTolerance
        }
        return abs(distanceFromBottom) <= Self.pinTolerance
    }

    /// The offset is past the end of the content: nothing is under the view,
    /// so it stays blank until something else changes the layout. The content
    /// shrank under the view (a `Thinking` block closing, a resized window),
    /// or the bottom was pinned to a height the lazy list measured before it
    /// remeasured its rows. Short content, which bottom-alignment puts above
    /// the bottom inset, is never past the end.
    var isPastEnd: Bool {
        !fitsInViewport
            && offsetY > max(0, contentHeight + bottomInset - viewportHeight) + Self.pinTolerance
    }

    /// More than a whole visible height of chat is left under the view: the
    /// "Jump to latest" button shows only then (and only while the view does
    /// not follow the bottom).
    var isFarFromBottom: Bool {
        distanceFromBottom > visibleHeight
    }

    init(
        offsetY: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        bottomInset: CGFloat,
        topInset: CGFloat = 0
    ) {
        self.offsetY = offsetY
        self.contentHeight = contentHeight
        self.viewportHeight = viewportHeight
        self.bottomInset = bottomInset
        self.topInset = topInset
    }

    /// The metrics of `geometry`. Its `containerSize` leaves the insets out
    /// (on macOS the scroll view reports the height between the bars), so
    /// the insets are added back: counting the bottom inset only in
    /// ``distanceFromBottom`` keeps the bottom where the scroll view stops.
    /// Content shorter than the view is bottom-aligned, and the empty region
    /// over it is reported as a taller `topInset`
    /// (``fitsInViewport``).
    init(_ geometry: ScrollGeometry) {
        self.init(
            offsetY: geometry.contentOffset.y,
            contentHeight: geometry.contentSize.height,
            viewportHeight: geometry.containerSize.height
                + geometry.contentInsets.top
                + geometry.contentInsets.bottom,
            bottomInset: geometry.contentInsets.bottom,
            topInset: geometry.contentInsets.top
        )
    }

    /// The layout changed (content or viewport), not only the offset.
    func hasLayoutChange(from old: ZenScrollMetrics) -> Bool {
        contentHeight != old.contentHeight
            || viewportHeight != old.viewportHeight
            || bottomInset != old.bottomInset
    }

    /// What following the bottom does after a scroll-geometry change.
    enum FollowStep: Equatable {
        /// Follow the bottom again: scroll to it now.
        case scrollToBottom
        /// Set whether the view follows the bottom.
        case setFollowing(Bool)
    }

    /// While following, a layout change that the operator did not scroll
    /// against (the content growing as a block streams, a new row, a resized
    /// window) keeps the bottom pinned; any other change follows the bottom
    /// only when the view is at the bottom, so a scroll up stops the
    /// following and a scroll back down resumes it.
    ///
    /// Content that shrinks under the view (a `Thinking` block closing to
    /// its one-line preview, its title clicked or a later block opening)
    /// leaves the offset past the end of the content, so the visible region
    /// would stay blank until something else changes the layout. There is no
    /// content under the view to keep: the bottom is pinned at once, whether
    /// or not the view was following it.
    ///
    /// Content shorter than the view is bottom-aligned by the scroll views,
    /// so the rows that remain after the collapse sit just above the composer
    /// instead of at the top, with the empty region under them. There is
    /// nothing to scroll, and the view keeps following.
    static func followStep(old: ZenScrollMetrics, new: ZenScrollMetrics, isFollowing: Bool) -> FollowStep {
        if new.isPastEnd {
            return .scrollToBottom
        }
        if new.fitsInViewport {
            return .setFollowing(true)
        }
        if new.contentHeight < old.contentHeight, new.distanceFromBottom < -pinTolerance {
            return .scrollToBottom
        }
        if isFollowing, new.hasLayoutChange(from: old), new.offsetY >= old.offsetY - 0.5 {
            return new.distanceFromBottom > pinTolerance ? .scrollToBottom : .setFollowing(true)
        }
        return .setFollowing(new.isAtBottom)
    }

    /// Applies the ``followStep(old:new:isFollowing:)`` of a geometry change
    /// to a scroll view's state, without animation: scrolls `position` to the
    /// bottom or updates `isFollowing`, then records `isFarFromBottom`. Each
    /// value is written only when it changes, so the view is not invalidated
    /// for nothing.
    static func follow(
        old: ZenScrollMetrics,
        new: ZenScrollMetrics,
        position: inout ScrollPosition,
        isFollowing: inout Bool,
        isFarFromBottom: inout Bool
    ) {
        switch followStep(old: old, new: new, isFollowing: isFollowing) {
        case .scrollToBottom:
            position.scrollTo(edge: .bottom)
            // A bottom pinned after the content shrank under a view that was
            // not following it is followed again, as after a jump to the
            // latest message.
            if !isFollowing {
                isFollowing = true
            }
        case let .setFollowing(following):
            if isFollowing != following {
                isFollowing = following
            }
        }
        if isFarFromBottom != new.isFarFromBottom {
            isFarFromBottom = new.isFarFromBottom
        }
    }
}

private struct ZenVisibleTranscriptEnd: PreferenceKey {
    static let defaultValue: ZenThoughtExpansion.Pending? = nil

    static func reduce(value: inout ZenThoughtExpansion.Pending?, nextValue: () -> ZenThoughtExpansion.Pending?) {
        value = nextValue() ?? value
    }
}

/// Measures the last two points of the bottom padding. Keep it with the live
/// rows, outside the lazy history: an estimated bottom can still be blank.
struct ZenTranscriptEnd: View {
    let pending: ZenThoughtExpansion.Pending?

    var body: some View {
        Color.clear.frame(height: 2)
            .background {
                if let pending {
                    GeometryReader { proxy in
                        let viewport = proxy.bounds(of: .scrollView)
                        let visible = viewport.map { $0.minY <= 1 && $0.maxY >= proxy.size.height - 1 } ?? false
                        Color.clear.preference(key: ZenVisibleTranscriptEnd.self, value: visible ? pending : nil)
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

/// Tags scroll samples with the switch in the layout being measured. A
/// bottom sample from *before* the collapse must never open the next block.
struct ZenTranscriptScrollFollow: ViewModifier {
    @Binding var expansion: ZenThoughtExpansion
    @Binding var position: ScrollPosition
    @Binding var isFollowing: Bool
    @Binding var isFarFromBottom: Bool

    @State private var visibleEnd: ZenThoughtExpansion.Pending?

    private struct Sample: Equatable {
        let metrics: ZenScrollMetrics
        let pending: ZenThoughtExpansion.Pending?
        let endIsVisible: Bool
    }

    func body(content: Content) -> some View {
        let pending = expansion.pending
        let endIsVisible = pending != nil && visibleEnd == pending
        content.onScrollGeometryChange(for: Sample.self) { geometry in
            Sample(metrics: ZenScrollMetrics(geometry), pending: pending, endIsVisible: endIsVisible)
        } action: { old, new in
            guard new.pending == expansion.pending else { return }
            if let measured = new.pending {
                isFollowing = true
                if new.endIsVisible && new.metrics.isPinnedAfterCollapse {
                    isFarFromBottom = false
                    expansion.finish(measured)
                } else {
                    position.scrollTo(edge: .bottom)
                }
            } else {
                ZenScrollMetrics.follow(
                    old: old.metrics, new: new.metrics, position: &position,
                    isFollowing: &isFollowing, isFarFromBottom: &isFarFromBottom
                )
            }
        }
        .onPreferenceChange(ZenVisibleTranscriptEnd.self) { visibleEnd = $0 }
    }
}

/// The scrolling transcript of a window.
///
/// Its body reads the closed rows (``ZenWindowSession/transcript``, changed
/// only when a row closes or changes), the epoch, and whether the sidebar
/// loads a saved session; the live text, the status, the overviews, and the
/// step of a load are read by the small views that show them. A streamed
/// token runs ``ZenLiveRows`` alone, and the content it grows is followed
/// through the scroll geometry, without work per row.
///
/// While the sidebar loads a saved session
/// (``ZenWindowSession/loadingSavedSessionName``) the scroll view stays, so
/// its position and its following go on as usual, but hidden and inert: the
/// loading indicator (``ZenSavedSessionLoadingSlot``) shows in its place,
/// centered between the bars, until the window shows how the load ended.
struct ZenConversationList: View {
    let session: ZenWindowSession
    /// Changes when the view must jump to the bottom and follow it again
    /// (the operator sent a line).
    let followToken: Int
    @Binding var search: ZenTranscriptSearchState

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isFollowing = true
    /// ``ZenScrollMetrics/isFarFromBottom``, set only when it changes.
    @State private var isFarFromBottom = false
    @State private var durations = ZenToolDurations()
    @State private var rowCache = ZenConversationRowCache()
    /// Which reasoning block of the transcript is open
    /// (``ZenThoughtExpansion``).
    @State private var thoughtExpansion = ZenThoughtExpansion()

    var body: some View {
        let transcript = session.transcript
        let rows = rowCache.rows(for: transcript)
        let liveThoughtOrdinal = rowCache.thoughtCount
        let isLoadingSavedSession = session.loadingSavedSessionName != nil
        let showsJumpToLatest = !isFollowing && isFarFromBottom && !isLoadingSavedSession
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if transcript.isEmpty {
                        ZenWelcomeSlot(session: session)
                    }
                    if !rows.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ZenTranscriptRowList(
                                rows: rows,
                                durations: durations,
                                selectedRowID: search.selectedMatchID,
                                thoughtExpansion: thoughtExpansion,
                                onToggleThought: { ordinal in thoughtExpansion.toggle(ordinal) }
                            )
                        }
                    }
                    ZenLiveRows(
                        session: session,
                        search: $search,
                        thoughtExpansion: $thoughtExpansion,
                        thoughtOrdinal: liveThoughtOrdinal
                    )
                    ZenOverviewCards(session: session)
                    ZenTranscriptEnd(pending: thoughtExpansion.pending)
                }
                .padding(.horizontal, ZenConversationScreen.contentInset)
                .padding(.top, 16)
            }
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // Short content sits just above the composer, with the empty
            // region over it: after a tall `Thinking` block collapses, the
            // remaining rows stay where the operator looks instead of at the
            // top of the view. The welcome view stays at the top.
            .defaultScrollAnchor(transcript.isEmpty ? .top : .bottom, for: .alignment)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .modifier(ZenTranscriptScrollFollow(
                expansion: $thoughtExpansion, position: $position,
                isFollowing: $isFollowing, isFarFromBottom: $isFarFromBottom
            ))
            .onChange(of: followToken) { _, _ in
                jumpToLatest(animated: false)
            }
            // A new or loaded session starts at its latest row, with every
            // reasoning block closed (nothing of it streamed in this view).
            .onChange(of: session.epoch) { _, _ in
                thoughtExpansion = ZenThoughtExpansion()
                jumpToLatest(animated: false)
            }
            // A loaded session's rows may come after its epoch (a first load
            // switches the incarnation before the model preload ends): its first
            // rows jump to the latest one again, as when both come together.
            // Following the content as it grows does not reach the end of a long
            // list whose rows are not measured yet.
            .onChange(of: transcript.isEmpty) { wasEmpty, isEmpty in
                if wasEmpty, !isEmpty {
                    jumpToLatest(animated: false)
                }
            }
            .onChange(of: search.selectedMatchID) { _, id in
                guard let id else { return }
                isFollowing = false
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .opacity(isLoadingSavedSession ? 0 : 1)
            .allowsHitTesting(!isLoadingSavedSession)
            .accessibilityHidden(isLoadingSavedSession)
            .overlay {
                ZenSavedSessionLoadingSlot(session: session)
            }
            .overlay(alignment: .bottom) {
                if showsJumpToLatest {
                    ZenJumpToLatestButton {
                        jumpToLatest(animated: true)
                    }
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.15), value: showsJumpToLatest)
        }
        // A bar: the rows fade as they scroll under its glass.
        .safeAreaBar(edge: .top, spacing: 0) {
            if search.isPresented {
                ZenTranscriptSearchBar(state: $search)
            }
        }
        .onChange(of: rows, initial: true) { _, rows in
            search.update(rows: rows)
        }
    }

    private func jumpToLatest(animated: Bool) {
        isFollowing = true
        if animated {
            withAnimation(.easeOut(duration: 0.25)) {
                position.scrollTo(edge: .bottom)
            }
        } else {
            position.scrollTo(edge: .bottom)
        }
    }
}

/// The "Jump to latest" button of a list that stopped following its bottom
/// and has more than a visible height of content left under the view
/// (``ZenScrollMetrics/isFarFromBottom``): the conversation and the
/// transcript of a sub-agent tab.
struct ZenJumpToLatestButton: View {
    let action: @MainActor () -> Void

    @Environment(\.zenPalette) private var palette

    var body: some View {
        Button {
            action()
        } label: {
            Label("Jump to latest", systemImage: "arrow.down")
                .font(ZenFonts.text.weight(.medium))
        }
        .buttonStyle(.glass)
        .tint(palette.accent)
        .help("Scroll to the latest message")
    }
}

/// The welcome view of an empty session, until a block streams. Its own
/// view, so only it reads the live block id and the startup summary. Live has
/// no folder to name.
struct ZenWelcomeSlot: View {
    let session: ZenWindowSession

    var body: some View {
        if session.liveBlockID == nil {
            let summary = session.startupSummary
            // At the top left, where the rows start, as the terminal's banner.
            ZenWelcomeView(
                workspace: session.isLive ? nil : session.workspace,
                agentName: summary?.agentName,
                activeTools: summary?.activeTools,
                activeSkills: summary?.activeSkills,
                commands: session.commandDescriptors.map(\.command)
            )
                .padding(.top, 8)
        }
    }
}

/// The loading indicator of a saved session the sidebar loads
/// (``ZenWindowSession/loadingSavedSessionName``), with the step the load is
/// at (``ZenWindowSession/loadingSavedSessionStep``), over the conversation
/// it takes the place of. Its own view, so only it reads the step.
struct ZenSavedSessionLoadingSlot: View {
    let session: ZenWindowSession

    var body: some View {
        if let name = session.loadingSavedSessionName {
            ZenSessionLoadingView(name: name, step: session.loadingSavedSessionStep?.text)
        }
    }
}

/// The overview card after the rows: the sub-agents in progress, whose rows
/// open the sub-agent's tab. Its own view, so an overview update does not run
/// the list's body. The task graph is not here: its cards are rows of the
/// conversation (``ZenTranscriptItem/Content/taskGraph(_:)``).
struct ZenOverviewCards: View {
    let session: ZenWindowSession

    var body: some View {
        if session.subAgents.snapshots.contains(where: \.pending) {
            ZenSubAgentsCard(overview: session.subAgents) { agentID in
                session.openSubAgentTab(agentID)
            }
        }
    }
}
