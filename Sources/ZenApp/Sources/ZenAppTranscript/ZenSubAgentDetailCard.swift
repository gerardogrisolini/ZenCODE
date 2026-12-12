//
//  ZenSubAgentDetailCard.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The views of a sub-agent tab from this package: the detail card, fixed at
//  its bottom, and the live activity after its transcript.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// The detail of one sub-agent, fixed at the bottom of its tab where the
/// conversation has the composer, on the glass container of the composer: the
/// row of the sub-agent card (``ZenSubAgentsCard``) without the activity, so
/// its status color, name and badge, the elapsed time (live while the agent
/// works, else its duration), the profile, the task and attempt, the
/// model and token counters, and the latest error. The tab shows the activity
/// after the transcript instead (``ZenSubAgentLiveActivityView``).
///
/// The container is the composer's: a rounded rectangle of radius 20 with the
/// `promptBackground` fill in Dark Mode only, a `promptBorder` border, and the
/// Liquid Glass tinted with the accent. The card sits outside the scroll view,
/// so the transcript scrolls under it, as it does under the composer.
public struct ZenSubAgentDetailCard: View {
    private let snapshot: DirectSubAgentRuntime.AgentSnapshot

    @Environment(\.zenPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    /// - Parameter snapshot: The agent's latest snapshot.
    public init(snapshot: DirectSubAgentRuntime.AgentSnapshot) {
        self.snapshot = snapshot
    }

    public var body: some View {
        // The row carries its own inset: the card adds the rest of its
        // padding.
        ZenSubAgentRow(snapshot: snapshot, showsActivity: false)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12 - ZenSubAgentRow.horizontalInset)
            .background(
                palette.promptBackground.opacity(colorScheme == .dark ? 0.65 : 0),
                in: .rect(cornerRadius: Self.cornerRadius)
            )
            // The border is part of the glass's content, as in the composer, so
            // the glass renders both alike.
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius)
                    .strokeBorder(palette.promptBorder.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .glassEffect(
                .regular.tint(palette.accent.opacity(0.06)),
                in: .rect(cornerRadius: Self.cornerRadius)
            )
    }

    /// The corner radius of the composer's container.
    private static let cornerRadius: CGFloat = 20
}

/// What a sub-agent tab shows after the transcript while the agent works.
/// The row is never empty while the agent is pending, except while a tool
/// runs: the transcript already has the row of that call.
public enum ZenSubAgentLiveActivity: Equatable, Sendable {
    /// The reasoning of the thinking phase in progress, every paragraph
    /// included.
    case thought(String)
    /// The thinking block before its reasoning streams: the agent works
    /// without reasoning to show (it reasons without any yet, writes a
    /// message without reasoning before it, or is queued).
    case thinkingPlaceholder
    /// Nothing: the agent is not pending, or a tool runs.
    case none

    /// The live activity of `snapshot`: while it is pending and no tool
    /// runs (a tool the transcript hides does not count, and neither does
    /// one that completed: the snapshot keeps its name until the next model
    /// state), the thinking block, with the reasoning of the phase growing
    /// with every paragraph (`currentThought`) and without text before the
    /// first one; `.none` otherwise and without a snapshot.
    public init(_ snapshot: DirectSubAgentRuntime.AgentSnapshot?) {
        guard let snapshot, snapshot.pending, !ZenSubAgentActivity(snapshot).toolIsRunning else {
            self = .none
            return
        }
        if snapshot.currentActivityKind == .thinking,
           let thought = ZenTranscriptText.nonBlank(snapshot.currentThought) {
            self = .thought(thought)
        } else {
            self = .thinkingPlaceholder
        }
    }

    /// The text of the thinking block: the reasoning streamed so far, empty
    /// while the phase has none yet; `nil` when there is no block.
    var thoughtText: String? {
        switch self {
        case let .thought(text): text
        case .thinkingPlaceholder: ""
        case .none: nil
        }
    }
}

/// The live activity of a sub-agent, after the transcript of its tab
/// (``ZenSubAgentLiveActivity``): the thinking block of the phase, opened as
/// soon as the phase appears, with its reasoning streaming inside it until
/// the transcript has it. It draws nothing while the agent is not pending or
/// a tool runs.
///
/// Which block is open can be up to the caller, as in the conversation
/// (``ZenThoughtExpansion`` of the tab): with `onToggleThought`, the block of
/// the live phase follows that state and the caller opens it. Without it, the
/// block opens on its own and the operator closes it (``ZenLiveThoughtView``).
public struct ZenSubAgentLiveActivityView: View {
    private let activity: ZenSubAgentLiveActivity
    private let isThoughtExpanded: Bool
    private let onToggleThought: (() -> Void)?

    /// - Parameters:
    ///   - snapshot: The agent's latest snapshot, if any.
    ///   - isThoughtExpanded: `true` while the reasoning of the live phase
    ///     shows its paragraphs instead of the one-line preview.
    ///   - onToggleThought: Called when the title of the reasoning is clicked;
    ///     `nil` leaves the block to the view, which opens it when the phase
    ///     appears and toggles it on its own.
    public init(
        snapshot: DirectSubAgentRuntime.AgentSnapshot?,
        isThoughtExpanded: Bool = true,
        onToggleThought: (() -> Void)? = nil
    ) {
        activity = ZenSubAgentLiveActivity(snapshot)
        self.isThoughtExpanded = isThoughtExpanded
        self.onToggleThought = onToggleThought
    }

    public var body: some View {
        if let text = activity.thoughtText {
            if let onToggleThought {
                ZenThoughtView(
                    text: text,
                    isStreaming: true,
                    isExpanded: isThoughtExpanded,
                    onToggleExpansion: onToggleThought
                )
            } else {
                ZenLiveThoughtView(text: text)
            }
        }
    }
}

/// The reasoning of a live phase of a sub-agent when nobody drives the
/// expansion: it opens when the phase appears and the operator closes it, so
/// every phase starts open. A caller that keeps the blocks of the transcript
/// (``ZenThoughtExpansion``) passes its state to ``ZenSubAgentLiveActivityView``
/// instead, so the block outlives the phase.
private struct ZenLiveThoughtView: View {
    let text: String

    @State private var isExpanded = true

    var body: some View {
        ZenThoughtView(
            text: text,
            isStreaming: true,
            isExpanded: isExpanded,
            onToggleExpansion: { isExpanded.toggle() }
        )
    }
}

#Preview("Sub-agent detail") {
    let now = Date.now
    VStack(alignment: .leading, spacing: 16) {
        ZenSubAgentDetailCard(snapshot: DirectSubAgentRuntime.AgentSnapshot(
            id: "agent_1",
            taskID: "transcript-views",
            taskAttemptOrdinal: 2,
            name: "transcript-dev",
            profileName: "Developer",
            status: .running,
            pending: true,
            configuredModelID: "claude-opus",
            currentActivity: "Checking the palette usage in every view.",
            currentActivityKind: .thinking,
            latestMetrics: DirectAgentGenerationMetrics(
                promptTokenCount: 1_250,
                cachedPromptTokenCount: 48_000,
                completionTokenCount: 312
            ),
            latestOutput: nil,
            latestError: nil,
            createdAt: now.addingTimeInterval(-95),
            updatedAt: now
        ))
        ZenSubAgentDetailCard(snapshot: DirectSubAgentRuntime.AgentSnapshot(
            id: "agent_2",
            name: "tester",
            status: .failed,
            pending: false,
            latestOutput: nil,
            latestError: "The build failed.",
            createdAt: now.addingTimeInterval(-400),
            updatedAt: now.addingTimeInterval(-30)
        ))
        ZenSubAgentLiveActivityView(snapshot: DirectSubAgentRuntime.AgentSnapshot(
            id: "agent_3",
            name: "planner",
            status: .running,
            pending: true,
            currentActivity: "Reading the tab bar and the conversation list.",
            currentActivityKind: .thinking,
            currentThought: "Checking the sub-agent tab first.\n\nReading the tab bar and the conversation list.",
            latestOutput: nil,
            latestError: nil,
            createdAt: now,
            updatedAt: now
        ))
        ZenSubAgentLiveActivityView(snapshot: DirectSubAgentRuntime.AgentSnapshot(
            id: "agent_4",
            name: "reviewer",
            status: .queued,
            pending: true,
            latestOutput: nil,
            latestError: nil,
            createdAt: now,
            updatedAt: now
        ))
    }
    .padding()
    .frame(width: 560)
}
