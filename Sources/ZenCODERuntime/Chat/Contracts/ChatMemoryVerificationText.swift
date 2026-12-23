//
//  ChatMemoryVerificationText.swift
//  ZenCODE
//
//  The operator's text of `/memory verify [id|page <n>]`.
//

import Foundation

/// What `/memory verify [id|page <n>]` shows: the outcome of the read-only check
/// (``MemoryVerification``) as a short, terminal-safe, bounded report.
///
/// The check's types stay in the runtime; a channel receives only the text, in
/// ``ChatSessionNotice/memoryVerification(_:)``, so nothing of the backend is
/// exported. The report is for the operator and goes nowhere else: it is no
/// prompt, no turn addition, no memory block.
///
/// - Everything the check reports is a signal to look at, never a verdict: a
///   cited file that was modified later only says it was written after the
///   entry, and no signal never says that an entry is correct or current. The
///   report never calls an entry confirmed, least of all by its date.
/// - It shows titles (80 characters), IDs as the memory records them, cited
///   paths (relative to the workspace), dates (UTC), reasons, and evidence
///   lines of 100 characters at most: never the full text of an entry, a
///   vector, or an entry that is not the agent's own, which the check does not
///   read. Every piece of text written by agents or tools is made
///   terminal-safe and put on one line.
/// - Its size is bounded by the lists it prints (``Bound``) and not by the
///   graph: the rest is counted, and the further entries with signals are
///   listed one page at a time.
enum ChatMemoryVerificationText {
    /// The bounds of the report.
    enum Bound {
        /// Characters of a title.
        static let title = 80
        /// Characters of an evidence line.
        static let evidence = 100
        /// Characters of a cited path.
        static let path = 100
        /// Characters of a failure description (a malformed ID is echoed there).
        static let failure = 200
        /// Entries with signals the summary lists, and each further page of
        /// them.
        static let summaryEntries = 6
        /// Paths of a kind (missing, modified) the summary lists per entry.
        static let summaryPaths = 2
        /// Pairs of each list the summary shows.
        static let summaryPairs = 4
        /// Paths of a list the detail of one entry shows.
        static let detailPaths = 6
        /// Pairs of each list the detail of one entry shows.
        static let detailPairs = 5
    }

    // MARK: - Notice

    /// The notice `/memory verify [id|page <n>]` answers with.
    ///
    /// - Parameters:
    ///   - author: The agent whose entries were checked.
    ///   - requestedID: The ID as it was typed, for the answer of an entry that
    ///     is not there (unknown, archived, or another agent's, which the
    ///     check does not tell apart).
    ///   - page: The page of the entries with signals that was asked for, from
    ///     1; the summary of `outcome` then skips ``pageOffset(_:)`` of them.
    static func notice(
        for outcome: MemoryVerification.Outcome,
        author: String,
        requestedID: String?,
        page: Int? = nil
    ) -> ChatSessionNotice {
        switch outcome {
        case let .summary(summary):
            if let page {
                return pageNotice(summary, page: page, author: author)
            }
            return .memoryVerification(summaryText(summary, author: author))
        case let .entry(entry):
            return .memoryVerification(entryText(entry, author: author))
        case .notFound:
            let id = inline(requestedID ?? "", limit: Bound.title)
            return .operationFailed(
                description: "No active memory entry with ID \(id) for agent \(inline(author, limit: Bound.title))."
            )
        case .globalGraphNotVerified:
            return .memoryVerification(globalMemoryText)
        }
    }

    /// The answer for the global memory of the Assistant, which belongs to no
    /// checkout: it is not opened.
    static let globalMemoryText = """
        The global memory is not verified: it belongs to no checkout, so there are no cited paths to look up. \
        Nothing was read or changed.
        """

    // MARK: - Summary

    /// `/memory verify`.
    static func summaryText(_ summary: MemoryVerification.Summary, author: String) -> String {
        let author = inline(author, limit: Bound.title)
        guard summary.entryCount > 0 else {
            return "No active project memory entries for agent \(author) to verify. Nothing was changed.\n"
        }
        var lines = [
            "Memory verification for agent \(author): \(count(summary.entryCount, "active entry", "active entries")). "
                + "Read-only: nothing was changed or deleted, and the report is not sent to the model.",
            "",
            "Entries: \(summary.entryCount) (\(count(summary.decisionCount, "decision", "decisions")), "
                + "\(count(summary.observationCount, "observation", "observations")), "
                + "\(max(summary.entryCount - summary.decisionCount - summary.observationCount, 0)) other; "
                + "the type comes from the tags decision/decisione and observation/osservazione).",
            "Sources: \(summary.signalEntryCount) with signals (\(summary.missingSourceEntryCount) cite a missing path, "
                + "\(summary.changedSourceEntryCount) cite a file modified after the entry), "
                + "\(summary.noSignalEntryCount) with no signal, "
                + "\(summary.noCheckableSourceEntryCount) citing no checkable path, "
                + "\(summary.notCheckedEntryCount) not checked\(summary.notCheckedEntryCount > 0 ? " (the lookup time ran out)" : "").",
            "Signals are hints to check, not verdicts: a modified file only says it was written after the entry, "
                + "and no signal does not make an entry correct or current.",
            "",
        ]

        // Entries with signals.
        if summary.signalEntryCount == 0 {
            lines.append("Entries with signals: none.")
        } else {
            lines.append("Entries with signals (\(summary.signalEntryCount), newest first):")
            let listed = summary.flaggedEntries.prefix(Bound.summaryEntries)
            appendFlagged(listed, after: 0, to: &lines)
            let hidden = summary.signalEntryCount - listed.count
            if hidden > 0 {
                lines.append(
                    "   ... and \(hidden) more with signals: /memory verify page 2 lists the next ones "
                        + "(\(pageCount(summary.signalEntryCount)) pages of \(Bound.summaryEntries))."
                )
            }
        }

        // Possible conflicts.
        lines.append("")
        let conflictTotal = summary.conflicts.count + summary.omittedConflictCount
        if conflictTotal == 0 {
            lines.append("Possible conflicts: none found.")
        } else {
            lines.append("Possible conflicts (\(conflictTotal)): entries to compare, not proven contradictions.")
            appendPairs(
                summary.conflicts, total: conflictTotal, limit: Bound.summaryPairs,
                perspective: .summary, to: &lines
            )
        }

        // Consolidation proposal.
        lines.append("")
        let consolidationTotal = summary.consolidation.count + summary.omittedConsolidationCount
        if consolidationTotal == 0 {
            lines.append("Consolidation proposal: none.")
        } else {
            lines.append(
                "Consolidation proposal (\(consolidationTotal)): pairs that may say the same thing. "
                    + "Nothing is merged or deleted by this command; compare each pair and merge by hand."
            )
            appendPairs(
                summary.consolidation, total: consolidationTotal, limit: Bound.summaryPairs,
                perspective: .summary, to: &lines
            )
        }

        lines.append("")
        lines.append("/memory verify <id> shows the sources, dates and reasons of one entry.")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Pages of the entries with signals

    /// How many entries with signals come before page `page` (from 1). It
    /// saturates instead of overflowing, so any page number is safe.
    static func pageOffset(_ page: Int) -> Int {
        let (offset, overflow) = (max(page, 1) - 1).multipliedReportingOverflow(by: Bound.summaryEntries)
        return overflow ? Int.max : offset
    }

    /// The pages `entries` entries with signals take; one, empty, without any.
    private static func pageCount(_ entries: Int) -> Int {
        max(entries / Bound.summaryEntries + (entries % Bound.summaryEntries == 0 ? 0 : 1), 1)
    }

    /// `/memory verify page <n>`: the page of `summary`, checked with
    /// ``pageOffset(_:)`` entries skipped. A page past the last one is a
    /// failure that says how many there are.
    private static func pageNotice(
        _ summary: MemoryVerification.Summary,
        page: Int,
        author: String
    ) -> ChatSessionNotice {
        let author = inline(author, limit: Bound.title)
        let total = summary.signalEntryCount
        let pages = pageCount(total)
        guard page <= pages else {
            let available = total == 0
                ? "there are no entries with signals"
                : "\(count(total, "entry", "entries")) with signals \(total == 1 ? "makes" : "make") \(count(pages, "page", "pages"))"
            return .operationFailed(description: "No page \(page) for agent \(author): \(available).")
        }
        var lines = [
            "Memory verification for agent \(author), entries with signals: page \(page) of \(pages). "
                + "Read-only: nothing was changed or deleted, and the report is not sent to the model.",
            "",
        ]
        let listed = summary.flaggedEntries.prefix(Bound.summaryEntries)
        if listed.isEmpty {
            lines.append("Entries with signals: none.")
        } else {
            let offset = pageOffset(page)
            lines.append("Entries with signals \(offset + 1)-\(offset + listed.count) of \(total), newest first:")
            appendFlagged(listed, after: offset, to: &lines)
        }
        if summary.notCheckedEntryCount > 0 {
            lines.append(
                "\(count(summary.notCheckedEntryCount, "entry was", "entries were")) not checked (the lookup time ran out), "
                    + "so the list may be incomplete."
            )
        }
        lines.append("")
        if page < pages {
            lines.append("Next: /memory verify page \(page + 1). Each page is checked again, so entries can move between pages.")
        }
        lines.append("/memory verify <id> shows the sources, dates and reasons of one entry.")
        return .memoryVerification(lines.joined(separator: "\n") + "\n")
    }

    /// The flagged `entries`, numbered after the `offset` that precede them.
    private static func appendFlagged(
        _ entries: ArraySlice<MemoryVerification.Entry>,
        after offset: Int,
        to lines: inout [String]
    ) {
        for (position, entry) in entries.enumerated() {
            lines.append("\(offset + position + 1). [\(kindLabel(entry.kind))] \(title(of: entry.reference))")
            lines.append("   ID: \(entry.reference.id.uuidString)")
            if !entry.sources.missing.isEmpty {
                lines.append("   Missing: \(pathList(entry.sources.missing, limit: Bound.summaryPaths))")
            }
            if !entry.sources.changed.isEmpty {
                lines.append(
                    "   Modified after the entry: "
                        + pathList(entry.sources.changed.map(\.path), limit: Bound.summaryPaths)
                )
            }
        }
    }

    // MARK: - Detail

    /// `/memory verify <id>`.
    static func entryText(_ entry: MemoryVerification.Entry, author: String) -> String {
        var lines = [
            "Memory entry check for agent \(inline(author, limit: Bound.title)). "
                + "Read-only: nothing was changed or deleted, and the report is not sent to the model.",
            "",
            title(of: entry.reference),
            "ID: \(entry.reference.id.uuidString)",
            "Type: \(kindLabel(entry.kind)) (from its tags only)",
            "Last changed: \(date(entry.lastModified))",
            "",
            "Cited sources, looked up under the workspace root without opening any file:",
        ]
        appendSources(entry.sources, to: &lines)

        lines.append("")
        if entry.conflicts.isEmpty {
            lines.append("Possible conflicts: none found.")
        } else {
            lines.append("Possible conflicts (\(entry.conflicts.count)): entries to compare, not proven contradictions.")
            appendPairs(
                entry.conflicts, total: entry.conflicts.count, limit: Bound.detailPairs,
                perspective: .detail, to: &lines
            )
        }

        lines.append("")
        if entry.consolidation.isEmpty {
            lines.append("Consolidation proposal: none.")
        } else {
            lines.append(
                "Consolidation proposal (\(entry.consolidation.count)): entries that may say the same thing. "
                    + "Nothing is merged or deleted by this command; compare and merge by hand."
            )
            appendPairs(
                entry.consolidation, total: entry.consolidation.count, limit: Bound.detailPairs,
                perspective: .detail, to: &lines
            )
        }
        if entry.omittedPairCount > 0 {
            lines.append("(\(count(entry.omittedPairCount, "more pair", "more pairs")) not listed.)")
        }

        lines.append("")
        lines.append(
            "Signals are hints to check, not verdicts: they say where to look, and no signal does not make the entry "
                + "correct or current. This command only reads; to act on an entry, review it in /memory and change it yourself."
        )
        return lines.joined(separator: "\n") + "\n"
    }

    private static func appendSources(_ sources: MemoryVerification.Sources, to lines: inout [String]) {
        switch sources.status {
        case .notChecked:
            lines.append("  Not checked: the lookup time ran out or the command was cancelled, so nothing is said about its sources.")
            return
        case .noCheckableSource:
            lines.append("  No checkable source: the entry cites no path that could be looked up.")
        case .noSignal:
            lines.append(
                "  No signal found: no cited path is missing and no cited file was modified after the entry. "
                    + "That does not make the entry correct or current."
            )
        case .signals:
            lines.append("  Signals to check:")
        }
        appendPaths(
            sources.missing, "Missing", to: &lines
        )
        appendPaths(
            sources.changed.map { "\(path($0.path)) (modified \(date($0.modifiedAt)))" },
            "Modified after the entry's last change, \(date(sources.comparedWith))", alreadyInline: true, to: &lines
        )
        appendPaths(sources.unchanged, "Not modified since the entry", to: &lines)
        appendPaths(sources.otherItems, "Directories or other items, not compared", to: &lines)
        appendPaths(
            sources.excluded,
            "Not looked up: a symbolic link on the way, or a directory that cannot be read", to: &lines
        )
        if sources.uncheckedPathCount > 0 {
            lines.append(
                "  Cited beyond the lookup limit and not looked up: \(count(sources.uncheckedPathCount, "more path", "more paths"))."
            )
        }
    }

    private static func appendPaths(
        _ paths: [String],
        _ heading: String,
        alreadyInline: Bool = false,
        to lines: inout [String]
    ) {
        guard !paths.isEmpty else { return }
        lines.append("  \(heading) (\(paths.count)):")
        for entry in paths.prefix(Bound.detailPaths) {
            lines.append("    - \(alreadyInline ? entry : path(entry))")
        }
        if paths.count > Bound.detailPaths {
            lines.append("    - ... and \(paths.count - Bound.detailPaths) more")
        }
    }

    // MARK: - Pairs

    /// Whose point of view a pair is read from.
    private enum Perspective {
        /// The summary: the first entry of a pair is the newer one.
        case summary
        /// The detail: the first entry of a pair is the one being checked.
        case detail
    }

    private static func appendPairs(
        _ pairs: [MemoryVerification.Pair],
        total: Int,
        limit: Int,
        perspective: Perspective,
        to lines: inout [String]
    ) {
        for pair in pairs.prefix(limit) {
            switch perspective {
            case .summary:
                lines.append("  - \(label(of: pair.first))")
                lines.append("    with \(label(of: pair.second))")
                lines.append("    Why: \(reasonText(pair, firstNoun: "the first", secondNoun: "the second"))")
            case .detail:
                lines.append("  - \(label(of: pair.second))")
                lines.append("    Why: \(reasonText(pair, firstNoun: "this entry", secondNoun: "the other"))")
            }
        }
        let hidden = total - min(limit, pairs.count)
        if perspective == .summary, hidden > 0 {
            lines.append("  ... and \(hidden) more.")
        } else if perspective == .detail, pairs.count > limit {
            lines.append("  ... and \(pairs.count - limit) more.")
        }
    }

    private static func reasonText(
        _ pair: MemoryVerification.Pair,
        firstNoun: String,
        secondNoun: String
    ) -> String {
        switch pair.reason {
        case let .supersedes(superseding):
            return superseding == pair.first.id
                ? "an explicit link says \(firstNoun) supersedes \(secondNoun)"
                : "an explicit link says \(secondNoun) supersedes \(firstNoun)"
        case .sameTitle:
            return "the same title"
        case let .lexicalOverlap(share):
            return "similar wording (lexical overlap \(percent(share)))"
        case .contradicts:
            return "an explicit link marks them as contradicting"
        case let .oppositeValues(first, second):
            return "opposite values: \(firstNoun) line \(first.number) \"\(inline(first.text, limit: Bound.evidence))\", "
                + "\(secondNoun) line \(second.number) \"\(inline(second.text, limit: Bound.evidence))\""
        }
    }

    // MARK: - Pieces

    private static func kindLabel(_ kind: MemoryVerification.Kind) -> String {
        switch kind {
        case .decision: "decision"
        case .observation: "observation"
        case .ordinary: "other"
        }
    }

    /// The title of an entry, on one line, with a fallback for an empty one.
    private static func title(of reference: MemoryVerification.Reference) -> String {
        let text = inline(reference.title, limit: Bound.title)
        return text.isEmpty ? "Memory" : text
    }

    private static func path(_ text: String) -> String {
        let text = inline(text, limit: Bound.path)
        return text.isEmpty ? "(unnamed)" : text
    }

    /// A title with its ID, as the pairs list an entry.
    private static func label(of reference: MemoryVerification.Reference) -> String {
        "\(title(of: reference)) (\(reference.id.uuidString))"
    }

    /// At most `limit` paths, then how many more there are.
    private static func pathList(_ paths: [String], limit: Int) -> String {
        let listed = paths.prefix(limit).map(path).joined(separator: ", ")
        let more = paths.count - limit
        return more > 0 ? "\(listed) (+\(more) more)" : listed
    }

    /// `1 entry`, `2 entries`.
    private static func count(_ number: Int, _ singular: String, _ plural: String) -> String {
        "\(number) \(number == 1 ? singular : plural)"
    }

    /// A share as a percentage; a value that is not a number is not shown.
    private static func percent(_ share: Double) -> String {
        guard share.isFinite else { return "unknown" }
        return "\(Int((min(max(share, 0), 9.99) * 100).rounded()))%"
    }

    /// `2026-12-12 10:00 UTC`: the minute, in a fixed time zone and calendar,
    /// so the text does not depend on the host.
    private static func date(_ value: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: value)
        return String(
            format: "%04ld-%02ld-%02ld %02ld:%02ld UTC",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0
        )
    }

    /// `text` made terminal-safe (``SharedChatMentionParser/terminalSafeText(_:)``),
    /// on one line, and cut to `limit` characters with an ellipsis. Empty when
    /// nothing is left.
    static func inline(_ text: String, limit: Int) -> String {
        let line = SharedChatMentionParser.terminalSafeText(text)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard line.count > limit else {
            return line
        }
        return String(line.prefix(max(limit - 1, 0))) + "…"
    }
}
