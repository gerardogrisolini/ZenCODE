import AppKit
import SwiftUI
import Testing
import ZenAppTranscript

@testable import ZenCODEApp

/// Exercise the real SwiftUI geometry callback, including when the collapsed
/// layout has exactly the same height (no natural scroll event to wait for).
@Suite("Thinking handoff layout")
@MainActor
struct ZenThinkingHandoffLayoutTests {
    @MainActor @Observable fileprivate final class Model {
        var expansion = ZenThoughtExpansion()
        var measuredFirst = false
        var measuredCollapsed = false
    }

    private struct Transcript: View {
        @Bindable var model: Model
        let firstHeight: CGFloat
        let historyHeight: CGFloat
        @State private var position = ScrollPosition()
        @State private var following = false
        @State private var far = false

        var body: some View {
            let expansion = model.expansion
            ScrollView {
                VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                        Color.clear.frame(height: historyHeight)
                        Color.gray.frame(height: model.expansion.isExpanded(0) ? firstHeight : 24)
                    }
                    Color.blue.frame(height: model.expansion.isExpanded(1) ? 400 : 24)
                        .onGeometryChange(for: ZenThoughtExpansion.self) { proxy in
                            guard let visible = proxy.bounds(of: .scrollView),
                                  visible.maxY >= proxy.size.height - 1, visible.minY <= 0
                            else { return ZenThoughtExpansion() }
                            return expansion
                        } action: { layout in
                            if layout.pending != nil { model.measuredCollapsed = true }
                        }
                    ZenTranscriptEnd(pending: expansion.pending)
                }
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.height > 0 && expansion.isExpanded(0)
                } action: { first in
                    if first { model.measuredFirst = true }
                }
            }
            .scrollPosition($position)
            .defaultScrollAnchor(firstHeight > 250 ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .modifier(ZenTranscriptScrollFollow(
                expansion: $model.expansion, position: $position,
                isFollowing: $following, isFarFromBottom: $far
            ))
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 48) }
        }
    }

    @Test("a measured collapse releases its successor", arguments: [CGFloat(24), 2000], [CGFloat(0), 500])
    func successorOpens(firstHeight: CGFloat, historyHeight: CGFloat) async throws {
        let model = Model()
        model.expansion.open(streamingRow: "first", ordinal: 0)
        let host = NSHostingView(rootView: Transcript(model: model, firstHeight: firstHeight, historyHeight: historyHeight))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 250),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        func wait(until done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while !done() && ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(done())
        }
        try await wait { model.measuredFirst }
        model.expansion.open(streamingRow: "second", ordinal: 1)
        #expect(model.expansion.expandedOrdinal == nil)
        try await wait { model.expansion.isExpanded(1) }
        #expect(model.measuredCollapsed)
        withExtendedLifetime(window) {}
    }
}
