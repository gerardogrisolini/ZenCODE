//
//  ContextCompactionFormatting.swift
//  ZenCODE
//

/// Shared wording for the transcript, its search index and the terminal.
/// The terminal may choose a shorter form when the full text does not fit.
public enum ContextCompactionFormatting {
    public struct Row: Sendable, Equatable {
        public let label: String
        public let value: String
        public let isLoss: Bool
        package var shorterValues: [String] = []

        public init(label: String, value: String, isLoss: Bool = false) {
            self.label = label
            self.value = value
            self.isLoss = isLoss
        }
    }

    public static let title = "Context compacted"

    public static func reason(for trigger: DirectAgentContextCompaction.Trigger) -> String {
        switch trigger {
        case .automatic: "automatic"
        case .contextLimitRetry: "retry after context limit"
        }
    }

    package static func titleForms(for trigger: DirectAgentContextCompaction.Trigger) -> [String] {
        var forms = ["\(title) · \(reason(for: trigger))"]
        if trigger == .contextLimitRetry { forms.append("\(title) · retry") }
        return forms + [title, "Compacted"]
    }

    public static func rows(for compaction: DirectAgentContextCompaction) -> [Row] {
        let before = StatusMetricsFormatting.contextTokenCountText(compaction.originalEstimatedTokenCount)
        let after = StatusMetricsFormatting.contextTokenCountText(compaction.estimatedTokenCount)
        let change = "\(before) → \(after)"
        var tokens = "\(change) est."
        var shorter = [change]
        if let window = compaction.contextWindowTokens, window > 0 {
            shorter.insert(tokens, at: 0)
            tokens += " (window \(StatusMetricsFormatting.contextTokenCountText(window)))"
        }
        var tokenRow = Row(label: "Tokens", value: tokens)
        tokenRow.shorterValues = shorter

        // The summary may sample the older messages or even be empty.
        let removed = compaction.summarizedMessageCount
        let kept = compaction.keptRecentMessageCount
        var messages = Row(label: "Messages", value: "\(removed) removed · \(kept) recent kept")
        messages.shorterValues = ["\(removed) removed · \(kept) kept", "−\(removed) · \(kept) kept"]
        var rows = [tokenRow, messages]
        let attachments = [(compaction.removedImageCount, "image"), (compaction.removedFileCount, "file")]
            .compactMap { count, noun in count > 0 ? "\(count) \(noun)\(count == 1 ? "" : "s")" : nil }
        if !attachments.isEmpty {
            rows.append(Row(label: "Removed", value: attachments.joined(separator: " · "), isLoss: true))
        }
        return rows
    }

    public static func searchText(for compaction: DirectAgentContextCompaction) -> String {
        let header = "\(title) · \(reason(for: compaction.trigger))"
        let body = rows(for: compaction).map { "\($0.label) \($0.value)" }
        return ([header] + body).joined(separator: "\n")
    }
}
