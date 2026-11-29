import Foundation
import SwiftUI
import Testing

@testable import ZenCODEApp

/// The follow logic of the conversation and of a sub-agent tab: which scroll
/// geometry change pins the bottom, which stops or resumes following, and when
/// the "Jump to latest" button shows. The values are the ones the app reports
/// on macOS: a window 700 pt tall, a 90 pt top bar, a 220 pt bottom chrome,
/// and the taller top inset the scroll view reports once it bottom-aligns
/// content shorter than the view.
@Suite("Scroll following")
struct ZenScrollFollowTests {
    private let viewport: CGFloat = 700
    private let topBar: CGFloat = 90
    private let bottomChrome: CGFloat = 220

    /// The height between the bars.
    private var visibleHeight: CGFloat {
        viewport - topBar - bottomChrome
    }

    /// Content taller than the view, scrolled to its end.
    private func longAtBottom(content: CGFloat = 3000) -> ZenScrollMetrics {
        ZenScrollMetrics(
            offsetY: content + bottomChrome - viewport,
            contentHeight: content,
            viewportHeight: viewport,
            bottomInset: bottomChrome,
            topInset: topBar
        )
    }

    /// Content shorter than the view, as the scroll view reports it once it
    /// bottom-aligns it: the offset is negative and the empty region over the
    /// content is a taller top inset.
    /// (`visibleHeight - content` of them, over the top bar.)
    private func shortBottomAligned(content: CGFloat) -> ZenScrollMetrics {
        let overhang = visibleHeight - content
        return ZenScrollMetrics(
            offsetY: -(topBar + overhang),
            contentHeight: content,
            viewportHeight: viewport + overhang,
            bottomInset: bottomChrome,
            topInset: topBar + overhang
        )
    }

    /// Content shorter than the view in the frame before the scroll view
    /// bottom-aligns it, when the offset is still at the top.
    private func shortTopAligned(content: CGFloat) -> ZenScrollMetrics {
        ZenScrollMetrics(
            offsetY: -topBar,
            contentHeight: content,
            viewportHeight: viewport,
            bottomInset: bottomChrome,
            topInset: topBar
        )
    }

    @Test("a handoff needs the collapsed content pinned, not just near the bottom")
    func handoffPin() {
        var long = longAtBottom()
        #expect(long.isPinnedAfterCollapse)
        long.offsetY -= 10
        #expect(long.isAtBottom && !long.isPinnedAfterCollapse)
        long.offsetY += 20
        #expect(long.isPastEnd && !long.isPinnedAfterCollapse)

        var short = shortBottomAligned(content: 116)
        #expect(short.isPinnedAfterCollapse)
        short.offsetY = long.offsetY
        #expect(short.fitsInViewport && !short.isPinnedAfterCollapse)
    }

    @Test("content taller than the view is at the bottom only at its end")
    func longContentBottom() {
        let atBottom = longAtBottom()
        #expect(!atBottom.fitsInViewport)
        #expect(atBottom.isAtBottom)
        #expect(!atBottom.isPastEnd)
        #expect(!atBottom.isFarFromBottom)

        var scrolledUp = atBottom
        scrolledUp.offsetY = 0
        #expect(!scrolledUp.isAtBottom)
        #expect(!scrolledUp.isPastEnd)
        #expect(scrolledUp.isFarFromBottom)
    }

    @Test("short content counts as at the bottom, with the alignment's top inset")
    func shortContentIsAtBottom() {
        let metrics = shortBottomAligned(content: 116)
        #expect(metrics.fitsInViewport)
        #expect(metrics.isAtBottom)
        #expect(!metrics.isPastEnd)
        #expect(!metrics.isFarFromBottom)
    }

    @Test("the frame before short content is bottom-aligned counts as the bottom too")
    func shortContentBeforeAlignment() {
        let metrics = shortTopAligned(content: 116)
        #expect(metrics.fitsInViewport)
        #expect(metrics.isAtBottom)
        #expect(!metrics.isPastEnd)
    }

    @Test("a collapse that leaves short content keeps following without scrolling")
    func collapseToShortContent() {
        let metrics = shortBottomAligned(content: 116)
        #expect(
            ZenScrollMetrics.followStep(old: longAtBottom(), new: metrics, isFollowing: true)
                == .setFollowing(true)
        )
        #expect(
            ZenScrollMetrics.followStep(old: longAtBottom(), new: metrics, isFollowing: false)
                == .setFollowing(true)
        )
    }

    @Test("short content growing keeps the bottom through the alignment's inset change")
    func shortContentGrows() {
        let old = shortBottomAligned(content: 116)
        let new = shortBottomAligned(content: 132)
        #expect(new.fitsInViewport)
        #expect(new.hasLayoutChange(from: old))
        #expect(ZenScrollMetrics.followStep(old: old, new: new, isFollowing: true) == .setFollowing(true))
    }

    @Test("an offset past the end pins the bottom, whether following or not")
    func pastEndPinsTheBottom() {
        let old = longAtBottom()
        var new = old
        new.offsetY = old.offsetY + 480
        #expect(new.isPastEnd)
        #expect(ZenScrollMetrics.followStep(old: old, new: new, isFollowing: true) == .scrollToBottom)
        #expect(ZenScrollMetrics.followStep(old: old, new: new, isFollowing: false) == .scrollToBottom)
    }

    @Test("a block collapsing under the view pins the bottom at once")
    func shrinkUnderTheViewPins() {
        let old = longAtBottom()
        var new = old
        new.contentHeight = 500
        #expect(new.isPastEnd)
        #expect(ZenScrollMetrics.followStep(old: old, new: new, isFollowing: false) == .scrollToBottom)
    }

    @Test("content growing under the bottom is followed")
    func growthFollows() {
        let old = longAtBottom()
        var new = old
        new.contentHeight = old.contentHeight + 20
        #expect(!new.isPastEnd)
        #expect(ZenScrollMetrics.followStep(old: old, new: new, isFollowing: true) == .scrollToBottom)
    }

    @Test("a scroll up stops following and a scroll back down resumes it")
    func scrollUpAndDown() {
        let atBottom = longAtBottom()
        var scrolledUp = atBottom
        scrolledUp.offsetY = 1000
        #expect(ZenScrollMetrics.followStep(old: atBottom, new: scrolledUp, isFollowing: true) == .setFollowing(false))
        #expect(ZenScrollMetrics.followStep(old: scrolledUp, new: atBottom, isFollowing: false) == .setFollowing(true))
    }

    @Test("growth while scrolled up leaves the view where it is")
    func growthWhileScrolledUp() {
        var old = longAtBottom()
        old.offsetY = 1000
        var new = old
        new.contentHeight = old.contentHeight + 20
        #expect(ZenScrollMetrics.followStep(old: old, new: new, isFollowing: false) == .setFollowing(false))
    }

    @Test("pinning a bottom the operator was not following resumes following")
    func pinResumesFollowing() {
        var position = ScrollPosition(edge: .bottom)
        var isFollowing = false
        var isFarFromBottom = true
        let old = longAtBottom()
        var new = old
        new.contentHeight = old.contentHeight + 20
        new.offsetY = old.offsetY + 480
        ZenScrollMetrics.follow(
            old: old,
            new: new,
            position: &position,
            isFollowing: &isFollowing,
            isFarFromBottom: &isFarFromBottom
        )
        #expect(isFollowing)
        #expect(!isFarFromBottom)
    }

    @Test("content shrinking to the end hides the Jump to latest button")
    func shrinkHidesTheButton() {
        var position = ScrollPosition(edge: .bottom)
        var isFollowing = false
        var isFarFromBottom = true
        var old = longAtBottom()
        old.offsetY = 0
        #expect(old.isFarFromBottom)
        var new = old
        new.contentHeight = 500
        ZenScrollMetrics.follow(
            old: old,
            new: new,
            position: &position,
            isFollowing: &isFollowing,
            isFarFromBottom: &isFarFromBottom
        )
        #expect(isFollowing)
        #expect(!isFarFromBottom)
    }
}
