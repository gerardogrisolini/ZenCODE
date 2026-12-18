//
//  ZenContextCompactionView.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 18/12/26.
//
//  The notice of an automatic compaction of the conversation, like the
//  terminal's `Context compacted` block.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// The card the app draws when the runtime compacts the conversation by
/// itself while a turn runs: the older messages became a memory summary, and
/// the card says how much was folded away.
///
/// The header has the compress icon and the title in the accent color, then
/// the reason (`automatic`, or `retry after context limit`) in the muted
/// color. The rows below it are the ones of ``ZenContextCompactionFormatting``:
/// `Tokens` (before → after, estimated, with the context window when it is
/// known), `Messages` (summarized and recent kept), and, only when the summary
/// dropped attachments, `Removed`, in the accent color because it is what the
/// model no longer receives. Labels are muted and values primary, in the
/// monospaced font of the other data rows, as in the terminal.
public struct ZenContextCompactionView: View {
    private let compaction: DirectAgentContextCompaction

    @Environment(\.zenPalette) private var palette

    /// - Parameter compaction: The compaction the runtime reported.
    public init(compaction: DirectAgentContextCompaction) {
        self.compaction = compaction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(ZenContextCompactionFormatting.rows(for: compaction), id: \.label) { row in
                    GridRow {
                        Text(row.label)
                            .foregroundStyle(palette.textMuted)
                        Text(row.value)
                            .foregroundStyle(row.isLoss ? palette.accent : palette.textPrimary)
                            .gridColumnAlignment(.leading)
                    }
                }
            }
            .font(ZenFonts.monoSmall)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .zenContentCard(cornerRadius: 14)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "rectangle.compress.vertical")
                .font(.headline)
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(headerText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The title in the accent color and the reason after it, in muted.
    private var headerText: AttributedString {
        var title = AttributedString(ZenContextCompactionFormatting.title)
        title.font = .headline
        title.foregroundColor = palette.accent
        var reason = AttributedString("  ·  \(ZenContextCompactionFormatting.reason(for: compaction.trigger))")
        reason.font = .callout
        reason.foregroundColor = palette.textMuted
        title.append(reason)
        return title
    }
}

#Preview("Context compaction") {
    VStack(alignment: .leading, spacing: 12) {
        ZenContextCompactionView(compaction: DirectAgentContextCompaction(
            trigger: .automatic,
            originalEstimatedTokenCount: 182_400,
            estimatedTokenCount: 41_200,
            contextWindowTokens: 200_000,
            summarizedMessageCount: 38,
            keptRecentMessageCount: 6,
            removedImageCount: 1,
            removedFileCount: 2
        ))
        ZenContextCompactionView(compaction: DirectAgentContextCompaction(
            trigger: .contextLimitRetry,
            originalEstimatedTokenCount: 131_072,
            estimatedTokenCount: 30_500,
            contextWindowTokens: nil,
            summarizedMessageCount: 21,
            keptRecentMessageCount: 4
        ))
    }
    .padding()
    .frame(width: 560)
}
