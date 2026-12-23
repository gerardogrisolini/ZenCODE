//
//  FileChangeArtifactDiff.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The unified diff of a file-change artifact and the Markdown code block that
//  carries it, independent of any channel.
//

import Foundation
import ToolCore

/// Presentation-only unified diff of a ``FileChangeArtifact`` and the fenced
/// Markdown block that holds a text, shared by the channels that show patches:
/// the terminal draws the diff with its numbered `artifact-diff` blocks, ACP
/// writes it in a plain `diff` block, and the macOS app draws the structured
/// rows of ``FileChangeLineDiff``. Only ``readingWholeFile(of:)`` reads the
/// worktree, and nothing here changes the persisted and wire shape of a diff.
public enum FileChangeArtifactDiff {
    /// What the evidence of an artifact establishes.
    public enum Evidence: Sendable, Equatable {
        /// The complete old and new texts.
        case texts(old: String, new: String)
        /// The captured unified patch, as stored. It is never blank.
        case patch(String)
    }

    /// How a complete old/new source snapshot becomes a diff. Captured patches
    /// are already compact and ignore this choice.
    package enum Scope {
        /// One hunk covering the whole file, unchanged lines included.
        case fullFile
        /// Unified-diff hunks limited to changed lines plus surrounding context.
        case changedLines(contextLines: Int)
    }

    /// The evidence of `artifact`. Missing evidence is not an empty file: only
    /// an added/deleted status establishes the absent side. Captured patches
    /// remain authoritative when complete source snapshots are unavailable.
    /// `nil` without evidence (a binary file is the caller's decision).
    public static func evidence(of artifact: FileChangeArtifact) -> Evidence? {
        if let oldText = artifact.oldText, let newText = artifact.newText {
            return .texts(old: oldText, new: newText)
        }
        if artifact.status == .added, let newText = artifact.newText {
            return .texts(old: "", new: newText)
        }
        if artifact.status == .deleted, let oldText = artifact.oldText {
            return .texts(old: oldText, new: "")
        }
        if let patch = artifact.patch, patch.nilIfBlank != nil {
            return .patch(patch)
        }
        return nil
    }

    /// The unchanged lines a changed-lines diff keeps around each change, as
    /// the terminal's `/artifacts` panel, ACP, and the macOS app show them. It
    /// is the context ``canShowWholeFile(_:contextLines:lineLimit:)`` compares
    /// the whole file with, so that the whole-file view is offered exactly when
    /// the changed lines leave lines out.
    public static let defaultContextLines = 3

    /// Whether the whole file of `artifact` can be shown with its changes
    /// highlighted, and doing so shows more than the changed lines with their
    /// context: the evidence holds the complete old and new texts (a captured
    /// patch does not hold the unchanged lines), the file is not binary, it
    /// has changes, and some of its lines fall outside the hunks of
    /// `contextLines` lines of context. A file whose changed lines already
    /// cover all of it (an added or deleted file, a short file) has nothing
    /// more to reveal, so there is no whole-file view to offer.
    ///
    /// `lineLimit` cuts both texts to their first lines before comparing
    /// them, as ``FileChangeLineDiff/rows(old:new:comparesFinalLineBreak:lineLimit:)``
    /// does, for a presentation that cuts them.
    public static func canShowWholeFile(
        _ artifact: FileChangeArtifact,
        contextLines: Int = defaultContextLines,
        lineLimit: Int? = nil
    ) -> Bool {
        guard !artifact.isBinary, case let .texts(old, new)? = evidence(of: artifact) else {
            return false
        }
        return canShowWholeFile(
            rows: FileChangeLineDiff.rows(old: old, new: new, lineLimit: lineLimit),
            contextLines: contextLines
        )
    }

    /// Whether the changed lines of `rows`, a line diff of the whole file, with
    /// `contextLines` lines of context, leave some of its lines out: there is
    /// at least one change, and the hunks do not cover every row. A presentation
    /// that already computed the rows asks it of them, without diffing again.
    public static func canShowWholeFile(
        rows: [FileChangeDiffRow],
        contextLines: Int = defaultContextLines
    ) -> Bool {
        let hunks = FileChangeLineDiff.hunkRanges(of: rows, context: contextLines)
        guard !hunks.isEmpty else { return false }
        return hunks.reduce(0) { $0 + $1.count } < rows.count
    }

    /// The unified diff of `artifact` (see ``evidence(of:)``), the captured
    /// patch trimmed. `nil` when there is nothing to show.
    package static func unifiedDiff(for artifact: FileChangeArtifact, scope: Scope) -> String? {
        switch evidence(of: artifact) {
        case nil:
            return nil
        case let .patch(patch):
            return patch.nilIfBlank
        case let .texts(old, new):
            return unifiedDiff(old: old, new: new, scope: scope)
        }
    }

    private static func unifiedDiff(old: String, new: String, scope: Scope) -> String? {
        // Retain line terminators in the comparison so a final-newline-only
        // edit is still visible, without manufacturing an extra blank line.
        let rows = FileChangeLineDiff.rows(old: old, new: new)
        let hunks: [Range<Int>]
        switch scope {
        case .fullFile:
            // One hunk keeps unchanged evidence once, rather than printing two files.
            hunks = rows.isEmpty ? [] : [rows.indices]
        case let .changedLines(contextLines):
            hunks = FileChangeLineDiff.hunkRanges(of: rows, context: contextLines)
        }
        guard !hunks.isEmpty else { return nil }

        var output: [String] = []
        for hunk in hunks {
            let slice = rows[hunk]
            let oldCount = slice.filter { $0.oldLineNumber != nil }.count
            let newCount = slice.filter { $0.newLineNumber != nil }.count
            // A side without lines in the hunk anchors to the last consumed
            // line before it (0 at the start), matching unified-diff convention.
            let oldStart = slice.first { $0.oldLineNumber != nil }?.oldLineNumber
                ?? rows[..<hunk.lowerBound].last { $0.oldLineNumber != nil }?.oldLineNumber ?? 0
            let newStart = slice.first { $0.newLineNumber != nil }?.newLineNumber
                ?? rows[..<hunk.lowerBound].last { $0.newLineNumber != nil }?.newLineNumber ?? 0
            output.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@")
            for row in slice {
                output.append(row.kind.rawValue + row.text)
                if !row.hasLineTerminator {
                    output.append(FileChangePresentationText.noNewlineAtEndOfFile)
                }
            }
        }
        return output.joined(separator: "\n")
    }

    /// The lines of a fenced Markdown code block holding `text`, opened with
    /// `language` when there is one. The fence is longer than any run of
    /// backticks in `text`, so a patch that quotes Markdown cannot close it.
    package static func markdownCodeBlock(_ text: String, language: String?) -> [String] {
        let fence = markdownCodeFence(for: text, language: language)
        var lines = [fence]
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var contentLines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        // The separator before the closing fence represents the source's
        // trailing newline; do not turn it into an extra blank source line.
        if normalized.hasSuffix("\n"), !contentLines.isEmpty {
            contentLines.removeLast()
        }
        lines.append(contentsOf: contentLines)
        lines.append(String(repeating: "`", count: fence.prefix(while: { $0 == "`" }).count))
        return lines
    }

    private static func markdownCodeFence(for text: String, language: String?) -> String {
        var longestBacktickRun = 0
        var currentBacktickRun = 0
        for character in text {
            if character == "`" {
                currentBacktickRun += 1
                longestBacktickRun = max(longestBacktickRun, currentBacktickRun)
            } else {
                currentBacktickRun = 0
            }
        }
        let length = max(3, longestBacktickRun + 1)
        return String(repeating: "`", count: length) + (language ?? "")
    }
}
