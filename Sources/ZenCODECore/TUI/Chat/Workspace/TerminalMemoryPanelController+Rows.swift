//
//  TerminalMemoryPanelController+Rows.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalMemoryPanelController {
    // MARK: - Rows

    /// ``loadingRow``, muted on a terminal.
    nonisolated static func loadingBodyRow(standardErrorIsTerminal: Bool) -> String {
        muted(loadingRow, standardErrorIsTerminal: standardErrorIsTerminal)
    }

    /// The rows of the list's search (``searchRows(_:isEditing:isSearching:listedCount:totalCount:width:standardErrorIsTerminal:)``),
    /// then the failure of its last answer (``searchStatus``), if any; none
    /// while the search is neither typed nor applied to the list.
    func searchRows(width: Int) -> [String] {
        guard isEditingSearch || !searchQuery.isEmpty else { return [] }
        let isTerminal = environment.standardErrorIsTerminal
        let rows = Self.searchRows(
            searchText,
            isEditing: isEditingSearch,
            isSearching: searchTask != nil,
            listedCount: listedRecords.count,
            totalCount: records.count,
            width: width,
            standardErrorIsTerminal: isTerminal
        )
        return rows + (searchStatus.map { Self.statusRows($0, width: width, standardErrorIsTerminal: isTerminal) } ?? [])
    }

    /// The rows of the list's search `text`:
    ///
    /// - `Search: ` and the text (``safeText(_:)``), which ends with
    ///   ``searchCursor`` while it is typed (`isEditing`). A row wider than
    ///   `width` shows ``searchCutMarker`` and the end of the text, so the
    ///   characters just typed stay in sight.
    /// - Muted, ``searchingRow`` while the search waits for the typing delay
    ///   or runs (`isSearching`); otherwise `Matches: N of M` (`listedCount`,
    ///   the entries the list shows, of `totalCount`, the entries the panel
    ///   read), or ``noMatchesRow`` when the list shows no entry.
    nonisolated static func searchRows(
        _ text: String,
        isEditing: Bool,
        isSearching: Bool,
        listedCount: Int,
        totalCount: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        let prefix = "Search: "
        let cursor = isEditing ? searchCursor : ""
        let query = safeText(text)
        var row = prefix + query + cursor
        if TerminalANSIText.visibleWidth(row) > width {
            // The end of the text that fits after the prefix, the marker and the cursor.
            var room = width - TerminalANSIText.visibleWidth(prefix + searchCutMarker + cursor)
            var tail: [Character] = []
            for character in query.reversed() {
                let characterWidth = TerminalANSIText.visibleWidth(of: character)
                guard characterWidth <= room else { break }
                room -= characterWidth
                tail.append(character)
            }
            row = prefix + searchCutMarker + String(tail.reversed()) + cursor
        }
        let matches = if isSearching {
            searchingRow
        } else if listedCount == 0 {
            noMatchesRow
        } else {
            "Matches: \(listedCount) of \(totalCount)"
        }
        return [row, muted(matches, standardErrorIsTerminal: standardErrorIsTerminal)]
    }

    /// The cursor that ends the search row while the search is typed.
    nonisolated static let searchCursor = "\u{258F}"
    /// What stands for the beginning of a search too wide for its row.
    nonisolated static let searchCutMarker = "..."
    /// The second row of the search when it lists no entry.
    nonisolated static let noMatchesRow = "No entry matches the search."
    /// The second row of the search while it waits for the typing delay or
    /// runs.
    nonisolated static let searchingRow = "Searching…"

    /// The list's entries, in the order of `records`: a block of two rows per
    /// entry, whose id is the id (UUID) of its record.
    ///
    /// - The title row is ``entryMarker`` and the entry's ``Record/summary``,
    ///   whole: the panel cuts it only at its own width, so a wide terminal
    ///   shows more of it.
    /// - The detail row, which the panel indents under the summary, is the
    ///   creation time, the category and the tags, joined by ` · `
    ///   (``choiceDetail(_:standardErrorIsTerminal:)``).
    ///
    /// On a terminal the title row opens with a reset: the panel draws the
    /// focused entry in its accent, which so colors its `▸` alone. The dot is
    /// orange for an active entry and grey for an archived one, whose summary
    /// is muted too; the detail row is muted for every entry, so an archived
    /// entry stays quieter than the others whether it is focused or not.
    /// Without colors the dot cannot tell the states apart, and the detail row
    /// of an archived entry ends with ``MemoryEntry/archivedLabel`` instead.
    nonisolated static func choiceEntries(
        _ records: [Record],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        records.map { record in
            let detail = choiceDetail(record, standardErrorIsTerminal: standardErrorIsTerminal)
            guard standardErrorIsTerminal else {
                return TerminalSubAgentDetailPanel.ChoiceEntry(
                    id: record.id,
                    title: entryMarker + " " + record.summary,
                    details: [detail]
                )
            }
            let dotColor = record.isArchived ? TerminalStyle.Text.muted : TerminalStyle.Status.active
            let summary = record.isArchived ? muted(record.summary, standardErrorIsTerminal: true) : record.summary
            return TerminalSubAgentDetailPanel.ChoiceEntry(
                id: record.id,
                title: TerminalStyle.reset + dotColor + entryMarker + TerminalStyle.reset + " " + summary,
                details: [muted(detail, standardErrorIsTerminal: true)]
            )
        }
    }

    /// The detail row of an entry of the list, unstyled: its creation time,
    /// its category and its tags (left out when it has none), joined by
    /// ` · `; without colors (`standardErrorIsTerminal` false),
    /// ``MemoryEntry/archivedLabel`` ends the row of an archived entry.
    nonisolated static func choiceDetail(_ record: Record, standardErrorIsTerminal: Bool) -> String {
        MemoryEntry.metadataLine(
            time: record.time,
            category: record.category,
            tags: record.tags,
            trailing: record.isArchived && !standardErrorIsTerminal ? [MemoryEntry.archivedLabel] : []
        )
    }

    /// The header of an entry's detail: its title, in full (wrapped at
    /// `width`), then its place among the entries, muted, with the indicator
    /// ``MemoryEntry/archivedLabel`` after it for an archived entry (whose
    /// title is muted too on a terminal).
    nonisolated static func headerRows(
        _ record: Record,
        position: Int,
        count: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        var place = "Entry \(position) of \(count)"
        if record.isArchived {
            place += " · \(MemoryEntry.archivedLabel)"
        }
        let title = record.isArchived
            ? muted(record.title, standardErrorIsTerminal: standardErrorIsTerminal)
            : record.title
        return TerminalANSIText.wrapPreservingWhitespace(title, width: max(1, width))
            + [muted(place, standardErrorIsTerminal: standardErrorIsTerminal)]
    }

    /// The body of an entry's detail: its metadata, one `Label: value` line
    /// each (the labels in the color of the JSON keys on a terminal), a blank
    /// row, then the whole content, every line wrapped at `width` with its
    /// indentation and blank lines kept; ``noContentRow`` for an entry whose
    /// content is blank.
    nonisolated static func bodyRows(
        _ record: Record,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        let palette = standardErrorIsTerminal ? TerminalMarkdownPalette.detected : nil
        var rows: [String] = []
        for field in record.fields {
            let label = field.label + ":"
            let line = palette.map { "\($0.syntaxProperty)\(label)\(TerminalStyle.reset)" } ?? label
            rows += TerminalANSIText.wrapPreservingWhitespace(line + " " + field.value, width: width)
        }
        rows.append("")
        guard !record.content.allSatisfy(\.isWhitespace) else { return rows + [noContentRow] }
        return rows + TerminalANSIText.wrapPreservingWhitespace(record.content, width: width)
    }

    private nonisolated static func muted(_ text: String, standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(text)\(TerminalStyle.reset)" : text
    }

    /// The rows of `status`, wrapped at `width`: the failures in the color of
    /// the failure messages, the rest in the one of the system messages.
    nonisolated static func statusRows(
        _ status: Status,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let rows = TerminalANSIText.wrapPreservingWhitespace(status.text, width: max(1, width))
        guard standardErrorIsTerminal else { return rows }
        let color = status.kind == .failure ? TerminalStyle.Text.failureMessage : TerminalStyle.Text.systemMessage
        return rows.map { "\(color)\($0)\(TerminalStyle.reset)" }
    }

    /// The header of the delete confirmation: the question.
    nonisolated static func deleteConfirmationHeaderRows(standardErrorIsTerminal: Bool) -> [String] {
        let question = "Delete this entry?"
        return [
            standardErrorIsTerminal
                ? "\(TerminalStyle.Text.failureMessage)\(question)\(TerminalStyle.reset)"
                : question
        ]
    }

    /// The body of the delete confirmation: the entry's title in full (wrapped
    /// at `width`), its id, and what deleting means. The keys are in the bottom
    /// border (``deleteConfirmationOverride``).
    nonisolated static func deleteConfirmationBodyRows(_ record: Record, width: Int) -> [String] {
        let width = max(1, width)
        return TerminalANSIText.wrapPreservingWhitespace(record.title, width: width)
            + ["", "ID: \(record.id)", ""]
            + TerminalANSIText.wrapPreservingWhitespace(
                "This removes the entry from the project memory for good: it cannot be undone, and archiving keeps it. Press Y to delete it, N or Esc to keep it.",
                width: width
            )
    }

    // MARK: - Text of the entries

    /// `text` as safe to draw as it is on the terminal: the lines kept, every
    /// control character replaced with a visible inert text
    /// (`SharedChatMentionParser.terminalSafeText`). That sanitizer stops at
    /// the size of a shared-chat message (`AgentSharedChat.maximumMessageLength`
    /// scalars, at most `AgentSharedChat.maximumMessageUTF8Length` bytes) with
    /// an ellipsis, which would cut a long entry short. It works one scalar at
    /// a time, so `text` goes through it in blocks of that many scalars, each
    /// within both limits, and the results join: the whole text, sanitized as
    /// it would be in one piece.
    nonisolated static func safeText(_ text: String) -> String {
        let blockSize = AgentSharedChat.maximumMessageLength
        var result = ""
        var block = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            block.append(scalar)
            count += 1
            if count == blockSize {
                result += SharedChatMentionParser.terminalSafeText(String(block))
                block = String.UnicodeScalarView()
                count = 0
            }
        }
        if count > 0 {
            result += SharedChatMentionParser.terminalSafeText(String(block))
        }
        return result
    }

    /// ``safeText(_:)`` on one line: every whitespace run becomes one space,
    /// and the ends are trimmed.
    nonisolated static func safeLine(_ text: String) -> String {
        safeText(text)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    struct DetailRows {
        let id: String
        let width: Int
        let rows: [String]
    }
}
