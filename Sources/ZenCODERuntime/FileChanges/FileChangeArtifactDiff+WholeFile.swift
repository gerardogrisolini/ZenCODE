//
//  FileChangeArtifactDiff+WholeFile.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  The whole file of an artifact that kept only its patch, read again from the
//  worktree when the operator asks for it.
//

import Foundation
import ToolCore

extension FileChangeArtifactDiff {
    /// `artifact` with its complete old and new texts: the new one is the file
    /// as it is on disk now, the old one is that text with the captured patch
    /// taken back, so the changes are highlighted. When the file changed since
    /// and the patch no longer fits, both are the file as it is now. Nothing is
    /// kept: every call reads the file, unless the artifact holds both texts.
    /// `nil` when there is no text to read (a deleted or a binary file).
    public static func readingWholeFile(of artifact: FileChangeArtifact) -> FileChangeArtifact? {
        if artifact.oldText != nil, artifact.newText != nil { return artifact }
        let url = URL(fileURLWithPath: artifact.absolutePath)
        guard let newText = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return FileChangeArtifact(
            absolutePath: artifact.absolutePath, displayPath: artifact.displayPath,
            status: artifact.status, additions: artifact.additions, deletions: artifact.deletions,
            hasLineCounts: artifact.hasLineCounts, isBinary: artifact.isBinary,
            oldText: artifact.patch.flatMap { text(before: $0, in: newText) } ?? newText, newText: newText
        )
    }

    /// The text that `patch` turned into `newText`, with its line breaks as
    /// `\n`; `nil` when `newText` does not hold the new lines of the patch at
    /// their positions, or the patch changes nothing.
    static func text(before patch: String, in newText: String) -> String? {
        let newLines = FileChangeLineDiff.lines(of: newText)
        var oldLines: [String] = []
        oldLines.reserveCapacity(newLines.count)
        /// The first line of `newLines` not reached yet.
        var next = 0
        var endsWithLineBreak: Bool?
        var hasChanges = false
        var lastKind = UnifiedDiffLineKind.header
        var classifier = UnifiedDiffClassifier()

        for line in FileChangeLineDiff.lines(of: patch) {
            let kind = classifier.classify(line)
            switch kind {
            case .header, .hunk:
                break
            case .context, .addition:
                guard let number = classifier.sourceLineNumber, number > next, number <= newLines.count,
                      newLines[number - 1] == String(line.unicodeScalars.dropFirst()) else { return nil }
                // The lines between two hunks are in both texts.
                oldLines += newLines[next..<(number - 1)]
                next = number
                if kind == .context {
                    oldLines.append(newLines[number - 1])
                } else {
                    hasChanges = true
                }
            case .removal:
                guard let number = classifier.sourceLineNumber else { return nil }
                let unchanged = number - 1 - oldLines.count
                guard unchanged >= 0, next + unchanged <= newLines.count else { return nil }
                oldLines += newLines[next..<(next + unchanged)]
                next += unchanged
                oldLines.append(String(line.unicodeScalars.dropFirst()))
                hasChanges = true
            case .plain:
                // The note on a missing final line break belongs to the line
                // above it: the old text's, unless that line is only in the new one.
                guard line.hasPrefix("\\ ") else { return nil }
                endsWithLineBreak = lastKind == .addition ? endsWithLineBreak ?? true : false
            }
            lastKind = kind
        }
        guard hasChanges else { return nil }
        oldLines += newLines[next...]
        guard !oldLines.isEmpty else { return "" }
        let newEndsWithLineBreak = newText.utf8.last.map { $0 == 0x0A || $0 == 0x0D } ?? true
        return oldLines.joined(separator: "\n") + (endsWithLineBreak ?? newEndsWithLineBreak ? "\n" : "")
    }
}
