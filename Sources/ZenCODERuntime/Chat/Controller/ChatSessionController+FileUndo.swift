//
//  ChatSessionController+FileUndo.swift
//  ZenCODE
//

import Foundation

/// The plan of the last undo preview, bound to the session and to the undo
/// history it was made from (its identity and, in the plan, its revision).
struct ChatPendingFileUndo: Sendable {
    let token: String
    let sessionID: String
    let historyEpoch: UUID
    let plan: TurnFileChangeUndoPlan
}

/// An undo preview: the files ``ChatSessionController/confirmFileUndo(token:)``
/// restores when it receives ``token``.
package struct ChatFileUndoPreview: Sendable, Equatable {
    /// Confirms this preview only, while the session and the tracked changes
    /// are the ones it was made from.
    package let token: String
    package let plan: TurnFileChangeUndoPlan
}

/// What the arguments of a `/undo` line ask for
/// (``ChatSessionController/fileUndoRequest(fromArguments:)``).
enum ChatFileUndoRequest: Sendable, Equatable {
    /// `/undo` alone: the last turn, at once.
    case latestTurn
    /// `/undo file|turn|task`: a preview of `selection`, named `label`.
    case preview(TurnFileChangeUndoSelection, label: String)
    /// `/undo confirm <token>`.
    case confirm(token: String)
    /// Arguments `/undo` does not read; `problem` is terminal-safe.
    case invalid(problem: String)
}

/// Selective undo of the session's tracked file changes, for the commands of
/// every channel.
///
/// A selection (``TurnFileChangeUndoSelection``) is planned from tracked data
/// only: the summaries of the turns, the image each turn left in its files,
/// and the evidence of the turns' operations. Every file is then read and
/// must be exactly as the newest reverted change left it, inside the working
/// directory, reached without a symbolic link and outside `.git`; the same
/// check runs again when the undo is applied, for every file and once more
/// right before each write. Nothing runs Git, so the index is untouched.
///
/// The history is runtime-only and bounded; it is replaced at a new, loaded
/// or restored session, which also invalidates a pending preview.
extension ChatSessionController {
    /// `true` while a turn runs or records file changes: undo neither plans
    /// nor writes then, since its writes would become the turn's changes.
    var isRecordingFileChanges: Bool {
        activeFileArtifactTurn != nil || runningTurnPresenter != nil || realtimeVoiceTurn != nil
    }

    /// Plans `selection` and checks every file of it, writing nothing. The
    /// preview replaces the previous one, and ``confirmFileUndo(token:)``
    /// applies it with its token while nothing changed meanwhile.
    package func previewFileUndo(
        _ selection: TurnFileChangeUndoSelection
    ) -> Result<ChatFileUndoPreview, TurnFileChangeUndoRefusal> {
        pendingFileUndo = nil
        switch verifiedFileUndoPlan(selection) {
        case let .failure(refusal):
            return .failure(refusal)
        case let .success(plan):
            let token = String(UUID().uuidString.lowercased().prefix(8))
            pendingFileUndo = ChatPendingFileUndo(
                token: token, sessionID: sessionID,
                historyEpoch: fileUndoHistory.epoch, plan: plan
            )
            return .success(ChatFileUndoPreview(token: token, plan: plan))
        }
    }

    /// Applies the pending preview whose token is `token`: refused, writing
    /// nothing, when there is none, when the session or the tracked changes
    /// changed since the preview (a turn, another undo, a session change), or
    /// while a turn runs. A matching preview is consumed either way.
    package func confirmFileUndo(token: String) -> TurnFileChangeUndoResult {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let pending = pendingFileUndo, !token.isEmpty, pending.token == token else {
            return .refused(.init(.staleConfirmation))
        }
        pendingFileUndo = nil
        guard pending.sessionID == sessionID,
              pending.historyEpoch == fileUndoHistory.epoch,
              pending.plan.revision == fileUndoHistory.revision else {
            return .refused(.init(.staleConfirmation))
        }
        guard !isRecordingFileChanges else { return .refused(.init(.turnInProgress)) }
        return applyFileUndo(pending.plan)
    }

    /// Forgets the pending preview, if any.
    package func discardFileUndoPreview() {
        pendingFileUndo = nil
    }

    /// `/undo file|turn|task`: the preview of `selection`, named `label`, as
    /// the notice the channels present, or the refusal of the selection, with
    /// its paths terminal-safe. Nothing is written. A selection of more files
    /// than ``ChatFileUndoPreviewPresentation/maximumConfirmableFiles`` gets no
    /// token and its preview is discarded, so it cannot be confirmed blindly.
    func fileUndoPreviewNotice(
        _ selection: TurnFileChangeUndoSelection,
        label: String
    ) -> ChatSessionNotice {
        switch previewFileUndo(selection) {
        case let .failure(refusal):
            return .fileChangesNotUndone(description: ChatSessionNoticeText.fileUndoRefusalText(refusal))
        case let .success(preview):
            let plan = preview.plan
            let isConfirmable = plan.files.count <= ChatFileUndoPreviewPresentation.maximumConfirmableFiles
            if !isConfirmable {
                discardFileUndoPreview()
            }
            return .fileUndoPreview(ChatFileUndoPreviewPresentation(
                selection: label,
                files: plan.files.map { file in
                    ChatFileUndoPreviewPresentation.File(
                        path: file.path,
                        action: Self.previewAction(file.action),
                        turnNumbers: file.turnNumbers
                    )
                },
                excludedPaths: plan.unattributedPaths,
                confirmationToken: isConfirmable ? preview.token : nil,
                trackedChanges: plan.summary
            ))
        }
    }

    private static func previewAction(
        _ action: TurnFileChangeUndoPlan.File.Action
    ) -> ChatFileUndoPreviewPresentation.Action {
        switch action {
        case .restore: .restore
        case .remove: .remove
        case .recreate: .recreate
        case .none: .none
        }
    }

    /// `/undo` alone: the remaining changes of the last turn that changed
    /// files, planned, checked and applied at once.
    package func undoLatestFileChanges() -> TurnFileChangeUndoResult {
        switch verifiedFileUndoPlan(.latestTurn) {
        case let .failure(refusal):
            return .refused(refusal)
        case let .success(plan):
            return applyFileUndo(plan)
        }
    }

    private func verifiedFileUndoPlan(
        _ selection: TurnFileChangeUndoSelection
    ) -> Result<TurnFileChangeUndoPlan, TurnFileChangeUndoRefusal> {
        guard !isRecordingFileChanges else { return .failure(.init(.turnInProgress)) }
        guard fileUndoHistory.sessionID == nil || fileUndoHistory.sessionID == sessionID else {
            return .failure(.init(.noTrackedChanges))
        }
        let planned = fileUndoHistory.plan(selection, workingDirectory: workingDirectory)
        guard case let .success(plan) = planned else { return planned }
        if let refusal = plan.verify(workspaceRoot: workingDirectory.standardizedFileURL.path) {
            return .failure(refusal)
        }
        return .success(plan)
    }

    /// Applies `plan`, then marks the entries of the restored files undone,
    /// so ``lastFileChangeSummary`` keeps only the remaining part of the last
    /// turn for `/changes`, `/review` and the next `/undo`.
    private func applyFileUndo(_ plan: TurnFileChangeUndoPlan) -> TurnFileChangeUndoResult {
        let (result, revertedKeys) = plan.apply(workspaceRoot: workingDirectory.standardizedFileURL.path)
        if !revertedKeys.isEmpty {
            fileUndoHistory.markUndone(revertedKeys)
            lastFileChangeSummary = fileUndoHistory.latestResidualSummary
            pendingFileUndo = nil
        }
        return result
    }

    /// Adds a finished turn to the undo history: what undo can revert from it.
    func recordFileUndoTurn(
        _ summary: TurnFileChangeSummary,
        turnNumber: UInt64?,
        finalImages: [String: TurnFileChangeFinalImage],
        operations: [TurnFileChangeUndoOperation]
    ) {
        if fileUndoHistory.sessionID != sessionID {
            fileUndoHistory = TurnFileChangeUndoHistory(sessionID: sessionID)
        }
        fileUndoHistory.record(
            summary, turnNumber: turnNumber,
            finalImages: finalImages, operations: operations
        )
    }
}
