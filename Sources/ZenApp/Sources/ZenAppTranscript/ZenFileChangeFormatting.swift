//
//  ZenFileChangeFormatting.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Pure helpers of the file-change views: the summary hint, the lines of a
//  unified patch, and the diff of a file artifact. They mirror the terminal
//  UI's file-change summary (`TurnFileChangeSummaryPresentation`) and file
//  artifacts (`TerminalChat+FileChanges`).
//

import Foundation
import ToolCore
import ZenCODECore

/// One line of a unified patch, classified for coloring.
public struct ZenPatchLine: Sendable, Equatable {
    /// The role of the line, hunk-aware (``UnifiedDiffClassifier``). The
    /// `\ No newline at end of file` note is a ``UnifiedDiffLineKind/plain``
    /// line: see ``isNote``.
    public let kind: UnifiedDiffLineKind
    public let text: String

    public init(kind: UnifiedDiffLineKind, text: String) {
        self.kind = kind
        self.text = text
    }

    /// Whether the line is a note such as `\ No newline at end of file`: a
    /// ``UnifiedDiffLineKind/plain`` line that starts with a backslash.
    public var isNote: Bool {
        kind == .plain && text.hasPrefix("\\")
    }
}

/// Pure presentation helpers of file changes.
public enum ZenFileChangeFormatting {
    /// Patch lines a file shows before "Show more".
    public static let patchPreviewLineLimit = 400

    /// The hint under a summary, as the terminal writes it.
    public static func hintText(_ summary: TurnFileChangeSummary) -> String {
        FileChangePresentationText.commandHint(canUndo: summary.canUndo)
    }

    /// The lines of a unified patch, classified hunk-aware
    /// (``UnifiedDiffClassifier``): inside a hunk `+++ x` is an addition and
    /// `--- x` a removal rather than file headers.
    public static func patchLines(_ patch: String) -> [ZenPatchLine] {
        var classifier = UnifiedDiffClassifier()
        return ZenToolCallFormatting.lines(of: patch).map { line in
            ZenPatchLine(kind: classifier.classify(line), text: line)
        }
    }

    /// The path an artifact row shows: the display path, else the absolute one.
    public static func displayPath(of artifact: FileChangeArtifact) -> String {
        FileChangePresentationText.displayPath(of: artifact)
    }

    /// The syntax-highlighting language of an artifact's file, from the
    /// extension of its display path (else its absolute path), as the terminal
    /// UI chooses it (`TerminalChat.codeLanguageHint(forPath:)`). `nil` for
    /// text, documentation, configuration, and unknown files.
    public static func sourceLanguage(of artifact: FileChangeArtifact) -> String? {
        TerminalChat.codeLanguageHint(
            forPath: ZenTranscriptText.nonBlank(artifact.displayPath) ?? artifact.absolutePath
        )
    }

    /// The diff marker and the source of a patch line that carries source, as
    /// the terminal UI splits them before it colors the source: an addition, a
    /// deletion, or a context line that starts with a space. `nil` for hunk
    /// and file headers, notes, and any other line.
    public static func patchSource(of line: ZenPatchLine) -> (marker: String, source: String)? {
        switch line.kind {
        case .addition, .removal:
            break
        case .context:
            guard line.text.hasPrefix(" ") else { return nil }
        case .hunk, .header, .plain:
            return nil
        }
        // The marker is one ASCII scalar: a combining scalar after it stays
        // with the source.
        guard let marker = line.text.unicodeScalars.first else { return nil }
        return (String(marker), String(line.text.unicodeScalars.dropFirst()))
    }

    /// The source line number of each patch line, as the terminal's file
    /// artifacts number it (``UnifiedDiffClassifier/sourceLineNumbers(_:)``,
    /// hunk-aware): the old line of a removal, the new line of an addition or
    /// a context line, `nil` for file and hunk headers, notes, and any line
    /// outside a valid hunk. One element per line.
    public static func patchLineNumbers(_ lines: [ZenPatchLine]) -> [Int?] {
        UnifiedDiffClassifier.sourceLineNumbers(lines.map(\.text))
    }

    /// The diff of an artifact, when its evidence establishes one: the complete
    /// old and new texts (only an added or deleted status establishes the
    /// absent side), else the captured patch. `nil` without evidence. From the
    /// complete texts it is the changed lines with their context; see
    /// ``artifactDiffs(_:)`` for the whole file as well.
    public static func artifactDiff(_ artifact: FileChangeArtifact) -> ZenArtifactDiff? {
        artifactDiffs(artifact).changes
    }

    /// The diff of an artifact in its two views, from one line diff:
    /// ``ZenArtifactDiffs/changes`` is ``artifactDiff(_:)``, and
    /// ``ZenArtifactDiffs/wholeFile`` is the same diff as one hunk with every line
    /// of the file, the unchanged ones between the changed ones, when the
    /// evidence holds the complete texts and the changed lines leave some of
    /// them out (``FileChangeArtifactDiff/canShowWholeFile(rows:contextLines:)``).
    /// A captured patch does not hold the unchanged lines, so it has no whole
    /// file. Both are `nil` when the texts do not differ.
    public static func artifactDiffs(_ artifact: FileChangeArtifact) -> ZenArtifactDiffs {
        guard !artifact.isBinary, let evidence = FileChangeArtifactDiff.evidence(of: artifact) else {
            return ZenArtifactDiffs(changes: nil, wholeFile: nil)
        }
        switch evidence {
        case let .patch(patch):
            return ZenArtifactDiffs(changes: .patch(patchLines(patch)), wholeFile: nil)
        case let .texts(old, new):
            let rows = FileChangeLineDiff.rows(old: old, new: new, lineLimit: ZenToolCallFormatting.diffLineLimit)
            let hunks = ZenToolCallFormatting.contextHunks(rows)
            guard !hunks.isEmpty else { return ZenArtifactDiffs(changes: nil, wholeFile: nil) }
            return ZenArtifactDiffs(
                changes: .hunks(hunks),
                wholeFile: FileChangeArtifactDiff.canShowWholeFile(rows: rows) ? .hunks([rows]) : nil
            )
        }
    }
}

/// The diff a file artifact shows.
public enum ZenArtifactDiff: Sendable, Equatable {
    /// Changed lines with their context, or the whole file
    /// (``ZenArtifactDiffs/wholeFile``), from the complete old and new texts.
    case hunks([[ZenTranscriptDiffRow]])
    /// A captured unified patch.
    case patch([ZenPatchLine])
}

/// The two views of the diff of a file artifact
/// (``ZenFileChangeFormatting/artifactDiffs(_:)``).
public struct ZenArtifactDiffs: Sendable, Equatable {
    /// The changed lines with their context, or the captured patch.
    public let changes: ZenArtifactDiff?
    /// The whole file with its changes highlighted: only when it shows more
    /// than ``changes``.
    public let wholeFile: ZenArtifactDiff?

    public init(changes: ZenArtifactDiff?, wholeFile: ZenArtifactDiff?) {
        self.changes = changes
        self.wholeFile = wholeFile
    }
}
