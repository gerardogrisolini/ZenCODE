//
//  TerminalArtifactsPanelController+Rows.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 08/11/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalArtifactsPanelController {
    // MARK: - Entries and rows

    /// ``loadingRow``, muted on a terminal, as the `/tools logs` panel draws it.
    nonisolated static func loadingBodyRow(standardErrorIsTerminal: Bool) -> String {
        TerminalToolLogPanelController.loadingBodyRow(standardErrorIsTerminal: standardErrorIsTerminal)
    }

    /// One entry per file of each turn of `snapshot`, from the oldest to the
    /// newest: the finished turns, the oldest first, then the turn in progress;
    /// within a turn, the files in the order of the snapshot. An entry's id joins the turn
    /// number and the file's absolute path, with `#2`, `#3`… on a path a turn
    /// lists more than once. An entry is read (``Entry/readed``) when its id is
    /// in `readEntryIDs`, none by default: every entry is unread.
    nonisolated static func entries(
        _ snapshot: ChatFileArtifactSnapshot,
        readEntryIDs: Set<String> = []
    ) -> [Entry] {
        let turns = snapshot.turns.enumerated().sorted { lhs, rhs in
            let lhsInProgress = lhs.element.number == snapshot.activeTurnNumber
            let rhsInProgress = rhs.element.number == snapshot.activeTurnNumber
            if lhsInProgress != rhsInProgress { return rhsInProgress }
            if lhs.element.number != rhs.element.number { return lhs.element.number < rhs.element.number }
            return lhs.offset < rhs.offset
        }.map(\.element)
        var occurrences: [String: Int] = [:]
        var entries: [Entry] = []
        for turn in turns {
            for artifact in turn.artifacts {
                let base = "\(turn.number):\(artifact.absolutePath)"
                let occurrence = occurrences[base, default: 0] + 1
                occurrences[base] = occurrence
                let id = occurrence == 1 ? base : "\(base)#\(occurrence)"
                entries.append(Entry(
                    id: id,
                    turnNumber: turn.number,
                    isInProgress: turn.number == snapshot.activeTurnNumber,
                    artifact: artifact,
                    readed: readEntryIDs.contains(id)
                ))
            }
        }
        return entries
    }

    /// The list's entries: one row per file, without detail rows. The rows
    /// are the lines of a table whose columns are completed to the widest cell
    /// of the list, so that each column starts at the same place in every row:
    ///
    /// - the read marker, first: ``unreadMarker`` (accent-colored on a terminal)
    ///   on a file whose diff was not opened (``Entry/readed``), a space on one
    ///   that was; both one column wide and followed by a space, so that the
    ///   others do not move, and none of them the focus cursor the panel draws
    ///   before it, which this table does not know;
    /// - the turn (``turnText(_:standardErrorIsTerminal:)``), because the list
    ///   is ordered by it;
    /// - the file's status (`added`, `modified`, `deleted`, `unknown`);
    /// - the `+`/`-` counts, their numbers aligned on the right; blank for a
    ///   file whose evidence has none, and no column when no file has them;
    /// - the file's path, last, followed by ` (binary)` for a binary file: a
    ///   row wider than the panel loses the end of its path, never a column.
    ///
    /// What an artifact explains of itself is not listed: it heads the file's
    /// detail (``headerRows(_:width:standardErrorIsTerminal:)``).
    nonisolated static func choiceEntries(
        _ entries: [Entry],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        let turns = entries.map { turnText($0, standardErrorIsTerminal: standardErrorIsTerminal) }
        let turnWidth = turns.map(TerminalANSIText.visibleWidth).max() ?? 0
        let statusWidth = entries.map { $0.artifact.status.rawValue.count }.max() ?? 0
        let counted = entries.map(\.artifact).filter(\.hasLineCounts)
        let additionsWidth = counted.map { additionsText($0).count }.max() ?? 0
        let deletionsWidth = counted.map { deletionsText($0).count }.max() ?? 0

        func leading(_ text: String, width: Int) -> String {
            String(repeating: " ", count: max(0, width - text.count))
        }
        func countsCell(_ artifact: FileChangeArtifact) -> String {
            guard artifact.hasLineCounts else {
                return String(repeating: " ", count: additionsWidth + 1 + deletionsWidth)
            }
            return leading(additionsText(artifact), width: additionsWidth)
                + styledAdditions(artifact, standardErrorIsTerminal: standardErrorIsTerminal)
                + " "
                + leading(deletionsText(artifact), width: deletionsWidth)
                + styledDeletions(artifact, standardErrorIsTerminal: standardErrorIsTerminal)
        }
        return zip(entries, turns).map { entry, turn in
            var cells = [
                TerminalCheckboxMenu.padded(turn, width: turnWidth),
                TerminalCheckboxMenu.padded(entry.artifact.status.rawValue, width: statusWidth),
            ]
            if additionsWidth > 0 {
                cells.append(countsCell(entry.artifact))
            }
            cells.append(pathText(entry.artifact))
            let marker = readMarker(entry, standardErrorIsTerminal: standardErrorIsTerminal)
            return TerminalSubAgentDetailPanel.ChoiceEntry(
                id: entry.id,
                title: marker + " " + cells.joined(separator: "  ")
            )
        }
    }

    /// The first column of a list row: ``unreadMarker`` for an unread entry,
    /// styled on a terminal, a space for a read one.
    private nonisolated static func readMarker(_ entry: Entry, standardErrorIsTerminal: Bool) -> String {
        guard !entry.readed else { return " " }
        guard standardErrorIsTerminal else { return unreadMarker }
        return "\(TerminalStyle.Status.active)\(unreadMarker)\(TerminalStyle.reset)"
    }

    /// The header of a file's diff: the file's title, its turn (followed by
    /// `whole file` while the diff shows the whole file), then its
    /// explanation, if any, wrapped at `width`.
    nonisolated static func headerRows(
        _ entry: Entry,
        width: Int,
        showsWholeFile: Bool = false,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        var turn = turnText(entry, standardErrorIsTerminal: standardErrorIsTerminal)
        if showsWholeFile {
            turn += muted(" · whole file", standardErrorIsTerminal: standardErrorIsTerminal)
        }
        var rows = [
            titleText(entry.artifact, standardErrorIsTerminal: standardErrorIsTerminal),
            turn,
        ]
        if let explanation = explanationText(entry.artifact) {
            rows += TerminalChat.wrapInline(explanation, width: max(1, width)).map {
                muted($0, standardErrorIsTerminal: standardErrorIsTerminal)
            }
        }
        return rows
    }

    /// The body of a file's diff: the changed lines with their context, or
    /// with `showsWholeFile` the whole file with its changes highlighted,
    /// numbered and rendered as the chat renders a file artifact
    /// (``TerminalChat/fileArtifactDiffMarkdown(_:presentation:)``, drawn with
    /// ``TerminalChat/detailPanelMarkdownRows(_:width:standardErrorIsTerminal:)``);
    /// ``binaryRow`` for a binary file, ``noDiffRow`` without a diff. A file
    /// whose evidence is a captured patch has no whole file to show, and
    /// `showsWholeFile` leaves its patch as it is.
    nonisolated static func bodyRows(
        _ artifact: FileChangeArtifact,
        width: Int,
        showsWholeFile: Bool = false,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        guard !artifact.isBinary else { return [binaryRow] }
        let presentation: TerminalChat.FileArtifactDiffPresentation = showsWholeFile ? .fullFile : .changedLines()
        guard let markdown = TerminalChat.fileArtifactDiffMarkdown(artifact, presentation: presentation) else {
            return [noDiffRow]
        }
        return TerminalChat.detailPanelMarkdownRows(
            markdown,
            width: width,
            standardErrorIsTerminal: standardErrorIsTerminal
        )
    }

    /// The status of the file, its displayed path, and the counts as the
    /// header of a chat artifact shows them (`+n` green, `-n` red, left out
    /// when the evidence has no counts), then ` (binary)` for a binary file.
    nonisolated static func titleText(
        _ artifact: FileChangeArtifact,
        standardErrorIsTerminal: Bool
    ) -> String {
        var text = "\(artifact.status.rawValue) \(displayedPath(artifact))"
        if artifact.hasLineCounts {
            text += "  \(styledAdditions(artifact, standardErrorIsTerminal: standardErrorIsTerminal))"
                + " \(styledDeletions(artifact, standardErrorIsTerminal: standardErrorIsTerminal))"
        }
        if artifact.isBinary {
            text += " (binary)"
        }
        return text
    }

    /// The artifact's displayed path on one line; `(unknown path)` when it has
    /// none.
    private nonisolated static func displayedPath(_ artifact: FileChangeArtifact) -> String {
        let path = InlineTextTruncation.inlineText(FileChangePresentationText.displayPath(of: artifact))
        return path.nilIfBlank ?? FileChangePresentationText.unknownPath
    }

    /// The displayed path, followed by ` (binary)` for a binary file.
    private nonisolated static func pathText(_ artifact: FileChangeArtifact) -> String {
        displayedPath(artifact) + (artifact.isBinary ? " (binary)" : "")
    }

    private nonisolated static func additionsText(_ artifact: FileChangeArtifact) -> String {
        "+\(artifact.additions)"
    }

    private nonisolated static func deletionsText(_ artifact: FileChangeArtifact) -> String {
        "-\(artifact.deletions)"
    }

    /// ``additionsText(_:)``, green on a terminal as in a chat artifact's header.
    private nonisolated static func styledAdditions(
        _ artifact: FileChangeArtifact,
        standardErrorIsTerminal: Bool
    ) -> String {
        guard standardErrorIsTerminal else { return additionsText(artifact) }
        return "\(TerminalMarkdownPalette.detected.diffAddition)\(additionsText(artifact))\(TerminalStyle.reset)"
    }

    /// ``deletionsText(_:)``, red on a terminal as in a chat artifact's header.
    private nonisolated static func styledDeletions(
        _ artifact: FileChangeArtifact,
        standardErrorIsTerminal: Bool
    ) -> String {
        guard standardErrorIsTerminal else { return deletionsText(artifact) }
        return "\(TerminalMarkdownPalette.detected.diffRemoval)\(deletionsText(artifact))\(TerminalStyle.reset)"
    }

    /// `turn N`, muted, followed by `· in progress` for the turn in progress.
    nonisolated static func turnText(_ entry: Entry, standardErrorIsTerminal: Bool) -> String {
        let turn = "turn \(entry.turnNumber)"
        guard entry.isInProgress else {
            return muted(turn, standardErrorIsTerminal: standardErrorIsTerminal)
        }
        guard standardErrorIsTerminal else { return "\(turn) · in progress" }
        return muted("\(turn) ·", standardErrorIsTerminal: true)
            + " \(TerminalStyle.Status.active)in progress\(TerminalStyle.reset)"
    }

    /// The artifact's explanation on one line; `nil` when it has none.
    private nonisolated static func explanationText(_ artifact: FileChangeArtifact) -> String? {
        artifact.explanation.map(InlineTextTruncation.inlineText)?.nilIfBlank
    }

    private nonisolated static func muted(_ text: String, standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(text)\(TerminalStyle.reset)" : text
    }

    struct DiffRows {
        let artifact: FileChangeArtifact
        let width: Int
        let showsWholeFile: Bool
        let rows: [String]
    }

    /// The outcome of reading the file of `artifact` again: `complete` is `nil`
    /// when there is no file to read.
    struct WholeFileRead {
        let artifact: FileChangeArtifact
        let complete: FileChangeArtifact?
    }
}
