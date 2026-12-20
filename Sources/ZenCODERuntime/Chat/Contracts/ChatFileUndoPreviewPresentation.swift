//
//  ChatFileUndoPreviewPresentation.swift
//  ZenCODE
//

/// What `/undo file <path>`, `/undo turn <n>` or `/undo task <id>` would
/// restore, as the channels present it
/// (``ChatSessionNotice/fileUndoPreview(_:)``). Nothing is written when it is
/// made: only `/undo confirm` with ``confirmationToken`` applies it.
///
/// The paths and the selection are the tracked ones, as they were typed or
/// recorded: ``ChatSessionNoticeText`` makes them terminal-safe when it
/// writes them.
public struct ChatFileUndoPreviewPresentation: Sendable, Equatable {
    /// What the undo would do to one file.
    public enum Action: Sendable, Equatable {
        /// The content before the changes is written back.
        case restore
        /// The changes created the file: it is deleted.
        case remove
        /// The changes deleted the file: it is created again.
        case recreate
        /// The changes created the file and deleted it again: nothing to write.
        case none
    }

    /// One file the undo would restore.
    public struct File: Sendable, Equatable {
        /// The path as the summary shows it.
        public let path: String
        public let action: Action
        /// The `/artifacts` numbers of the turns whose changes are reverted,
        /// newest first; empty for changes of unnumbered turns.
        public let turnNumbers: [UInt64]
    }

    /// The most files a preview lists for confirmation: a larger selection is
    /// shown as a count, and cannot be confirmed.
    public static let maximumConfirmableFiles = 50

    /// The selection as the operator named it: `file <path>`, `turn <n>`, or
    /// `task <id>`.
    public let selection: String
    /// The files the undo would restore, sorted by path.
    public let files: [File]
    /// For a task: the files changed in the task's turns without operation
    /// evidence (a shell command, an MCP tool), left out and never touched.
    public let excludedPaths: [String]
    /// The token of `/undo confirm`; `nil` when the selection has more files
    /// than ``maximumConfirmableFiles``, so it cannot be confirmed.
    public let confirmationToken: String?
    /// The tracked changes the undo reverts, as they were applied (never
    /// inverted), newest first: one entry per file and turn, for a channel
    /// that draws their diffs.
    public let trackedChanges: TurnFileChangeSummary

    init(
        selection: String,
        files: [File],
        excludedPaths: [String],
        confirmationToken: String?,
        trackedChanges: TurnFileChangeSummary
    ) {
        self.selection = selection
        self.files = files
        self.excludedPaths = excludedPaths
        self.confirmationToken = confirmationToken
        self.trackedChanges = trackedChanges
    }
}
