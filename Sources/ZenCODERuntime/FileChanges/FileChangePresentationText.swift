//
//  FileChangePresentationText.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The wording of the file-change surfaces that the terminal and the macOS app
//  show in the same words.
//

import ToolCore

/// The texts of a turn's file-change summary and of the file artifacts, shared
/// by the terminal and the macOS app.
public enum FileChangePresentationText {
    /// The body of the detail of a binary file.
    package static let binaryFileDiff = "Binary file: no diff to show."
    /// The body of the detail of a file without a diff to show.
    package static let noDiff = "No diff to show for this file."
    /// The path of an artifact that has neither a display nor an absolute path.
    package static let unknownPath = "(unknown path)"
    /// The note after the last line of a text that does not end with a line
    /// terminator, in the form git writes it in a unified diff.
    public static let noNewlineAtEndOfFile = "\\ No newline at end of file"

    /// The hint under a summary: the commands that revert or show the changes,
    /// or why they cannot be reverted.
    public static func commandHint(canUndo: Bool) -> String {
        canUndo
            ? "Use /undo to revert, /changes diff to show patches."
            : "Undo is not available for this summary."
    }

    /// What the detail of `artifact` says in place of a diff it does not
    /// have: ``binaryFileDiff`` for a binary file, ``noDiff`` otherwise.
    public static func diffUnavailableMessage(for artifact: FileChangeArtifact) -> String {
        artifact.isBinary ? binaryFileDiff : noDiff
    }

    /// The path an artifact shows: its display path, else its absolute path,
    /// else ``unknownPath``.
    public static func displayPath(of artifact: FileChangeArtifact) -> String {
        artifact.displayPath.nilIfBlank ?? artifact.absolutePath.nilIfBlank ?? unknownPath
    }
}
