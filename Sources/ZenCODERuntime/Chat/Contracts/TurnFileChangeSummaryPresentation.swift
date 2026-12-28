//
//  TurnFileChangeSummaryPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

/// Plain-text presentation of a turn's file-change summary, shared by the
/// channels that show it as text.
package enum TurnFileChangeSummaryPresentation {
    /// The summary title, one line per file, and the `/undo` and `/changes` hint.
    package static func text(_ summary: TurnFileChangeSummary) -> String {
        let title = summary.fileCount == 1
            ? "1 file"
            : "\(summary.fileCount) files"

        var lines = ["", "🪬 Summary: \(title)  +\(summary.totalAdditions) -\(summary.totalDeletions)"]
        lines.append(contentsOf: summary.entries.map(entry))
        lines.append(FileChangePresentationText.commandHint(canUndo: summary.canUndo))
        return lines.joined(separator: "\n") + "\n"
    }

    package static func entry(_ entry: TurnFileChangeSummary.Entry) -> String {
        let path = oneRow(entry.path)
        if entry.isBinary {
            return "  \(entry.status.rawValue) \(path) (binary)"
        }

        return "  \(entry.status.rawValue) \(path)  +\(entry.additions) -\(entry.deletions)"
    }

    /// A path on the one row of its file: a tab, a line break, or another
    /// control character of a file name would break the row, or a frame drawn
    /// around it.
    private static func oneRow(_ path: String) -> String {
        String(
            LocalExecPermissionPolicy.sanitizedForTerminal(path)
                .map { $0 == "\t" || $0 == "\n" ? " " : $0 }
        )
    }
}
