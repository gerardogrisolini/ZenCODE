//
//  ZenTranscriptRows.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The rows of the conversation: which transcript items show, where the turn
//  separators go, the closed rows and the block still streaming, and the
//  view of each item.
//

import Foundation
import Observation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript
import ZenCODECore

/// One row of the conversation list.
struct ZenConversationRow: Identifiable, Equatable {
    let item: ZenTranscriptItem
    /// A turn separator precedes the row: it starts a visible turn after the
    /// first one.
    let showsSeparator: Bool
    /// The ordinal of the row's reasoning block among the reasoning rows of
    /// the transcript (`0` for the first one); `nil` for the other rows. The
    /// live block takes the ordinal after the last closed reasoning row, which
    /// is the one its closed row takes when the reasoning ends.
    let thoughtOrdinal: Int?

    var id: String { item.id }

    init(item: ZenTranscriptItem, showsSeparator: Bool, thoughtOrdinal: Int? = nil) {
        self.item = item
        self.showsSeparator = showsSeparator
        self.thoughtOrdinal = thoughtOrdinal
    }

    /// The rows of `transcript`: hidden tool calls (`agent.message`) and the
    /// file artifacts (they show in the artifacts sidebar) are left out, and
    /// every row that starts a visible turn (``ZenTranscriptItem/startsTurn``)
    /// after the first one starts with a separator. A prompt a command built
    /// is not a row, so no separator marks it.
    static func rows(for transcript: [ZenTranscriptItem]) -> [ZenConversationRow] {
        var rows: [ZenConversationRow] = []
        rows.reserveCapacity(transcript.count)
        var hasSeenTurnStart = false
        var thoughtCount = 0
        for item in transcript {
            switch item.content {
            case let .toolCall(call, _) where ToolRenderingPolicy.shouldSuppressToolRendering(for: call.name):
                continue
            case .fileArtifacts:
                continue
            default:
                break
            }
            var thoughtOrdinal: Int?
            if case .thought = item.content {
                thoughtOrdinal = thoughtCount
                thoughtCount += 1
            }
            rows.append(ZenConversationRow(
                item: item,
                showsSeparator: item.startsTurn && hasSeenTurnStart,
                thoughtOrdinal: thoughtOrdinal
            ))
            if item.startsTurn {
                hasSeenTurnStart = true
            }
        }
        return rows
    }
}

/// The rows of the latest transcript, computed again only when the
/// transcript changes. The session reassigns its transcript only when a
/// closed row changes, so the comparison of an unchanged transcript is one
/// buffer identity check, and a body that runs again (a scroll, the content
/// growing while a block streams) does no work per row.
@MainActor
final class ZenConversationRowCache {
    private var transcript: [ZenTranscriptItem] = []
    private var rows: [ZenConversationRow] = []
    /// The ordinal the reasoning block of the live rows takes: the count of
    /// the reasoning rows of the transcript.
    private(set) var thoughtCount = 0

    init() {}

    /// The rows of `transcript` (``ZenConversationRow/rows(for:)``).
    func rows(for transcript: [ZenTranscriptItem]) -> [ZenConversationRow] {
        if transcript != self.transcript {
            self.transcript = transcript
            rows = ZenConversationRow.rows(for: transcript)
            thoughtCount = rows.reduce(0) { $1.thoughtOrdinal == nil ? $0 : $0 + 1 }
        }
        return rows
    }
}

/// The closed rows of the conversation, with the reasoning block that is
/// open. The equality covers the rows, the durations, the search selection,
/// and the expansion, so a wrapper that compares it (`.equatable()`) runs the
/// body only when one of them changes; the list is placed as is, so SwiftUI
/// runs its body with the list that holds it.
struct ZenTranscriptRowList: View, Equatable {
    let rows: [ZenConversationRow]
    let durations: ZenToolDurations
    var selectedRowID: String?
    /// Which reasoning block of the conversation is open
    /// (``ZenThoughtExpansion``).
    var thoughtExpansion = ZenThoughtExpansion()
    /// The operator clicked the title of the reasoning block at `ordinal`.
    /// Not part of the equality: it changes only what the click does, with the
    /// state the view reads.
    var onToggleThought: (Int) -> Void = { _ in }

    var body: some View {
        ForEach(rows) { row in
            ZenConversationRowView(
                row: row,
                durations: durations,
                isSearchSelected: row.id == selectedRowID,
                isThoughtExpanded: thoughtExpansion.isExpanded(row.thoughtOrdinal),
                onToggleThought: toggleAction(for: row)
            )
            .id(row.id)
        }
    }

    /// What clicking the title of the row's reasoning block does: it opens or
    /// closes that block, and nothing for a row that is not reasoning.
    private func toggleAction(for row: ZenConversationRow) -> (() -> Void)? {
        guard let ordinal = row.thoughtOrdinal else { return nil }
        return { onToggleThought(ordinal) }
    }

    nonisolated static func == (lhs: ZenTranscriptRowList, rhs: ZenTranscriptRowList) -> Bool {
        lhs.durations === rhs.durations
            && lhs.selectedRowID == rhs.selectedRowID
            && lhs.rows == rhs.rows
            && lhs.thoughtExpansion == rhs.thoughtExpansion
    }
}

/// The block still streaming (``ZenWindowSession/liveItems``), after the
/// closed rows. It is the only view that reads the live text, so a streamed
/// token runs this body alone; the list follows the content growing through
/// its scroll geometry.
struct ZenLiveRows: View {
    let session: ZenWindowSession
    @Binding var search: ZenTranscriptSearchState
    @Binding var thoughtExpansion: ZenThoughtExpansion
    let thoughtOrdinal: Int
    @State private var coalescer = ZenLiveTranscriptCoalescer()
    @Environment(\.zenPalette) private var palette

    private var input: ZenLiveTranscriptInput {
        ZenLiveTranscriptInput(
            items: session.liveItems,
            isGenerating: session.isGenerating,
            blockID: session.liveBlockID
        )
    }

    var body: some View {
        ForEach(coalescer.items) { item in
            ZenTranscriptItemView(
                content: item.content,
                toolDuration: nil,
                isThoughtExpanded: thoughtExpansion.isExpanded(thoughtOrdinal),
                onToggleThought: { thoughtExpansion.toggle(thoughtOrdinal) }
            )
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if item.id == search.selectedMatchID {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.accent.opacity(0.12))
                    }
                }
                .id(item.id)
        }
        .onChange(of: input, initial: true) { _, input in
            coalescer.update(input)
        }
        .onChange(of: coalescer.items, initial: true) { _, items in
            search.update(liveItems: items)
            openStreamingThought(in: items)
        }
        .onDisappear {
            coalescer.stop()
        }
    }

    /// Opens the reasoning block the live rows stream, once per block: the
    /// tokens that follow do not reopen a block the operator closed.
    private func openStreamingThought(in items: [ZenTranscriptItem]) {
        guard let thought = items.first(where: { $0.content.isThought }),
              thought.id != thoughtExpansion.streamingRowID
        else { return }
        thoughtExpansion.open(streamingRow: thought.id, ordinal: thoughtOrdinal)
    }
}

/// The view of one conversation row: the turn separator, then the item.
struct ZenConversationRowView: View {
    let row: ZenConversationRow
    let durations: ZenToolDurations
    var isSearchSelected = false
    var isThoughtExpanded = false
    var onToggleThought: (() -> Void)?

    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if row.showsSeparator {
                Rectangle()
                    .fill(palette.turnSeparator)
                    .frame(height: 1)
                    .padding(.vertical, 6)
                    .accessibilityHidden(true)
            }
            // Only a completed tool call reads the durations.
            ZenTranscriptItemView(
                content: row.item.content,
                toolDuration: durations.duration(for: row.item),
                isThoughtExpanded: isThoughtExpanded,
                onToggleThought: onToggleThought
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isSearchSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.accent.opacity(0.12))
            }
        }
    }
}

/// The view of a transcript item's content. The content is an enum of this
/// package (`ZenAppSession`), so the switch stays exhaustive: a new case is a
/// build error here, not a silent blank row.
struct ZenTranscriptItemView: View {
    let content: ZenTranscriptItem.Content
    let toolDuration: Duration?
    var isThoughtExpanded = false
    var onToggleThought: (() -> Void)? = nil

    var body: some View {
        switch content {
        case let .userPrompt(text, attachments, origin):
            ZenUserPromptView(text: text, attachments: attachments, origin: origin)
        case let .commandLine(text):
            ZenCommandLineView(text: text)
        case let .assistantText(text, isStreaming):
            ZenAssistantTextView(text: text, isStreaming: isStreaming)
        case let .thought(text, isStreaming):
            ZenThoughtView(
                text: text,
                isStreaming: isStreaming,
                isExpanded: isThoughtExpanded,
                onToggleExpansion: onToggleThought
            )
        case let .toolCall(call, result):
            ZenToolCallView(call: call, result: result, duration: toolDuration)
        case .fileArtifacts:
            // Not a row of the conversation (see `ZenConversationRow`): the
            // artifacts show in the sidebar.
            EmptyView()
        case let .notice(notice):
            ZenNoticeView(notice: notice)
        case let .workflowNotice(notice):
            ZenWorkflowNoticeView(notice: notice)
        case let .contextCompaction(compaction):
            ZenContextCompactionView(compaction: compaction)
        case let .fileChangeSummary(summary):
            ZenFileChangeSummaryView(summary: summary, includesDiff: false)
        case let .local(text, isFailure):
            ZenLocalMessageView(text: text, isFailure: isFailure)
        case let .taskGraph(overview):
            ZenTaskGraphCard(overview: overview)
        }
    }
}

/// The durations of the completed tool calls, as the Core measured them: the
/// time a call's result carries (`DirectAgentToolResult.elapsed`), measured
/// once by the tool executor. A result the executor did not produce (a call
/// cancelled before its dispatch, a restored session) has none, and the row
/// shows no time.
///
/// A sub-agent tab rebuilds its rows from the agent's history, whose results
/// carry no time: it shows the durations the Core kept for the agent instead
/// (``replace(with:)``, by row id, from
/// `ZenSubAgentTranscriptModel.toolDurations`), which win over the result's.
@MainActor
@Observable
final class ZenToolDurations {
    /// The durations given by ``replace(with:)``, by row id.
    private(set) var durations: [String: Duration] = [:]

    init() {}

    /// The duration of the call of `item` once it completed: the one given
    /// for its row by ``replace(with:)``, else the one its result carries.
    func duration(for item: ZenTranscriptItem) -> Duration? {
        guard case let .toolCall(_, result) = item.content, let result else { return nil }
        return durations[item.id] ?? result.elapsed
    }

    /// Shows `durations` (by row id), measured elsewhere, instead of the
    /// ones held; assigned only when they differ.
    func replace(with durations: [String: Duration]) {
        if self.durations != durations {
            self.durations = durations
        }
    }
}

private extension ZenTranscriptItem.Content {
    /// The row is model reasoning.
    var isThought: Bool {
        if case .thought = self { return true }
        return false
    }
}
