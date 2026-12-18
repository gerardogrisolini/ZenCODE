//
//  ZenContextCompactionFormatting.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 18/12/26.
//
//  Pure text of the context-compaction card: the title, the reason, and the
//  rows. The contents and the wording are those of the terminal UI's block
//  (`TerminalContextCompactionBlock`, in its long form), and the token counts
//  use the same formatting as the status bar (`StatusMetricsFormatting`), so
//  both channels read the same numbers.
//

import Foundation
import ZenCODECore

/// The text of a ``ZenContextCompactionView``, shared with the transcript
/// search so what the card shows is what the search finds.
public enum ZenContextCompactionFormatting {
    /// One line of the body of the card.
    public struct Row: Sendable, Equatable {
        /// `Tokens`, `Messages`, or `Removed`.
        public let label: String
        public let value: String
        /// The row says what the model no longer receives: the card draws it
        /// in the accent color.
        public let isLoss: Bool

        public init(label: String, value: String, isLoss: Bool = false) {
            self.label = label
            self.value = value
            self.isLoss = isLoss
        }
    }

    /// The title of the card.
    public static let title = "Context compacted"

    /// Why the runtime compacted, as the terminal writes it after the title.
    public static func reason(for trigger: DirectAgentContextCompaction.Trigger) -> String {
        switch trigger {
        case .automatic:
            "automatic"
        case .contextLimitRetry:
            "retry after context limit"
        @unknown default:
            // A reason newer than the app: its raw value.
            trigger.rawValue
        }
    }

    /// The rows of the card, in order:
    /// - `Tokens`: `182.4k → 41.2k est.`, followed by `(window 200.0k)` when
    ///   the context window the compaction aimed at is known;
    /// - `Messages`: `38 summarized · 6 recent kept`;
    /// - `Removed`, only when the summary dropped an attachment: `1 image`,
    ///   `2 files`, or both joined with `·`. It is what the model lost, so it
    ///   is the one row marked ``Row/isLoss``.
    public static func rows(for compaction: DirectAgentContextCompaction) -> [Row] {
        let before = StatusMetricsFormatting.contextTokenCountText(compaction.originalEstimatedTokenCount)
        let after = StatusMetricsFormatting.contextTokenCountText(compaction.estimatedTokenCount)
        var tokens = "\(before) → \(after) est."
        if let window = compaction.contextWindowTokens, window > 0 {
            tokens += " (window \(StatusMetricsFormatting.contextTokenCountText(window)))"
        }

        var rows = [
            Row(label: "Tokens", value: tokens),
            Row(
                label: "Messages",
                value: "\(compaction.summarizedMessageCount) summarized · \(compaction.keptRecentMessageCount) recent kept"
            )
        ]

        var removed: [String] = []
        if compaction.removedImageCount > 0 {
            removed.append(counted(compaction.removedImageCount, "image"))
        }
        if compaction.removedFileCount > 0 {
            removed.append(counted(compaction.removedFileCount, "file"))
        }
        if !removed.isEmpty {
            rows.append(Row(label: "Removed", value: removed.joined(separator: " · "), isLoss: true))
        }
        return rows
    }

    /// The text of the whole card, one line per row after the title line, for
    /// the transcript search.
    public static func searchText(for compaction: DirectAgentContextCompaction) -> String {
        let header = "\(title) · \(reason(for: compaction.trigger))"
        let body = rows(for: compaction).map { "\($0.label) \($0.value)" }
        return ([header] + body).joined(separator: "\n")
    }

    /// `1 image`, `2 images`.
    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
