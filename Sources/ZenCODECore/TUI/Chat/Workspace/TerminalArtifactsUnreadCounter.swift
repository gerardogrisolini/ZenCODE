//
//  TerminalArtifactsUnreadCounter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The rows the `/artifacts` panel would list unread, for the `Artifacts N`
/// badge of the composer: the finished turns of the session history, plus the
/// turn in progress as its live artifacts reported it.
///
/// The rows and their ids are the panel's own
/// (``TerminalArtifactsPanelController/entries(_:readEntryIDs:)``), built from a
/// snapshot of the same shape: the finished turns, and at most one active turn
/// made of the absolute paths accumulated for the turn in progress. The count
/// is therefore the number of rows of that snapshot whose id is not in
/// ``TerminalArtifactsReadState`` and that the operator has not opened.
///
/// Counting the turn in progress from the paths its live artifacts reported is
/// an approximation, because nothing reads the worktree again while a turn runs
/// (`ChatSessionController/fileArtifactSnapshot()` would `peekNetSummary()`,
/// which re-reads the files and runs `git diff`):
///
/// - a file whose net balance went back to zero within the turn is still
///   counted until the turn ends, when the exact history takes over;
/// - a change attributed only by the final reconciliation — an edit made by a
///   shell command, for one — is not counted until then;
/// - a path a turn lists more than once counts once, while the panel lists one
///   row per occurrence of the finished turn.
///
/// The accumulation belongs to one incarnation (``epoch``): `/sessions new`
/// and `/sessions load` reset it, and a report of an older epoch is ignored,
/// so the ids of one incarnation never count in the next one.
///
/// The type is a value: it holds no reference and no task, and every read is
/// pure, so a terminal can count from it at any point and a test can drive it
/// directly.
struct TerminalArtifactsUnreadCounter: Sendable, Equatable {
    /// The incarnation the accumulated paths belong to; `nil` until a live
    /// artifact is recorded.
    private(set) var epoch: UInt64?
    /// The number of the turn in progress, as its live artifacts reported it:
    /// the number that turn reserved in ``SessionFileArtifactHistory``, which is
    /// the `activeTurnNumber` of the snapshot in progress.
    private(set) var activeTurnNumber: UInt64?
    /// The absolute paths of the turn in progress, in the order they first
    /// appeared, without repetitions.
    private(set) var activePaths: [String] = []

    init() {}

    /// Records the turn `turn` of ``epoch`` as the one in progress and adds the
    /// absolute paths of its artifacts. A newer epoch drops what a previous
    /// incarnation left behind; an older one, a report that arrived late, is
    /// ignored entirely.
    mutating func recordLiveTurn(_ turn: SessionFileArtifactHistory.Turn, epoch: UInt64) {
        if let known = self.epoch {
            guard epoch >= known else { return }
            if epoch > known {
                self.epoch = epoch
                activeTurnNumber = nil
                activePaths = []
            }
        } else {
            self.epoch = epoch
        }
        if activeTurnNumber != turn.number {
            activeTurnNumber = turn.number
            activePaths = []
        }
        for artifact in turn.artifacts {
            let path = artifact.absolutePath
            guard !path.isEmpty, !activePaths.contains(path) else { continue }
            activePaths.append(path)
        }
    }

    /// The turn in progress of `epoch` ended: its paths go, and the count comes
    /// from the finished turns of the history only. A turn cancelled with a
    /// zero net balance is never saved there, so its paths disappear with the
    /// accumulation. The end of a turn the counter does not hold (another
    /// incarnation, or a turn already finished) changes nothing.
    mutating func endTurn(epoch: UInt64) {
        guard self.epoch == epoch else { return }
        activeTurnNumber = nil
        activePaths = []
    }

    /// Forgets the accumulation, for an incarnation that is being replaced.
    mutating func reset() {
        epoch = nil
        activeTurnNumber = nil
        activePaths = []
    }

    /// The number of rows the `/artifacts` panel would list unread in `epoch`:
    /// the `readEntryIDs` it was told are read, none by default. The active
    /// turn of the accumulation is used only in the epoch it was recorded in;
    /// a finished turn of the same number wins over it, so a turn that ended
    /// while the read was in flight is counted once, as finished.
    func unreadCount(
        epoch: UInt64,
        finishedTurns: [SessionFileArtifactHistory.Turn],
        readEntryIDs: Set<String> = []
    ) -> Int {
        var turns = finishedTurns
        var activeTurnNumber: UInt64?
        if self.epoch == epoch,
           let liveTurn = self.activeTurnNumber,
           !activePaths.isEmpty,
           !turns.contains(where: { $0.number == liveTurn }) {
            turns.append(SessionFileArtifactHistory.Turn(
                number: liveTurn,
                artifacts: activePaths.map { path in
                    // Only the id the panel builds matters here: the turn
                    // number and the path. The rest of the artifact is the
                    // history's, never the badge's.
                    FileChangeArtifact(absolutePath: path, displayPath: path, status: .unknown)
                }
            ))
            activeTurnNumber = liveTurn
        }
        let snapshot = ChatFileArtifactSnapshot(
            turns: turns,
            activeTurnNumber: activeTurnNumber
        )
        return TerminalArtifactsPanelController.entries(snapshot, readEntryIDs: readEntryIDs)
            .filter { !$0.readed }
            .count
    }
}
