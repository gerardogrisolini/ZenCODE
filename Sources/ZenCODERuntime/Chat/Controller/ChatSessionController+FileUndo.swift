//
//  ChatSessionController+FileUndo.swift
//  ZenCODE
//

import Foundation

/// What the arguments of a `/undo` line ask for
/// (``ChatSessionController/fileUndoRequest(fromArguments:)``).
enum ChatFileUndoRequest: Sendable, Equatable {
    /// `/undo` alone, or `/undo file|turn|task`: the undo of `selection`, at once.
    case selection(TurnFileChangeUndoSelection)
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
/// or restored session.
extension ChatSessionController {
    /// `true` while a turn runs or records file changes: undo neither plans
    /// nor writes then, since its writes would become the turn's changes.
    var isRecordingFileChanges: Bool {
        activeFileArtifactTurn != nil || runningTurnPresenter != nil || realtimeVoiceTurn != nil
    }

    /// Plans `selection`, checks every file of it, and applies it at once: the
    /// remaining changes of the last turn that changed files for `/undo`
    /// alone, or what `/undo file|turn|task` names. A refusal writes nothing.
    package func undoFileChanges(_ selection: TurnFileChangeUndoSelection) -> TurnFileChangeUndoResult {
        switch verifiedFileUndoPlan(selection) {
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
