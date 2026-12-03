//
//  TerminalArtifactsReadState.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 17/11/26.
//

import Foundation

/// The `/artifacts` rows whose detail the operator opened, kept by the
/// terminal for one chat session incarnation.
///
/// The ids are ``TerminalArtifactsPanelController/Entry/id``s: the turn number
/// and the file's absolute path, which a new session (`/sessions new`, `/sessions
/// load`) starts over, so the ids of one incarnation never mean anything in the
/// next. The state is therefore bound to the ``ChatSessionIncarnation/epoch``
/// of the incarnation that wrote it: it answers to that epoch only, and the
/// first read of a newer epoch drops it. An epoch is strictly increasing and
/// never reused, so a state never serves an incarnation other than its own.
///
/// It outlives the panel (closing and reopening `/artifacts` keeps it) and is
/// never saved, in a session or anywhere else.
struct TerminalArtifactsReadState: Sendable, Equatable {
    /// The incarnation the ids belong to; `nil` until a row is first read.
    private(set) var epoch: UInt64?
    /// The ids of the rows opened in ``epoch``.
    private(set) var readIDs: Set<String> = []

    init() {}

    /// The ids read in the incarnation `epoch`: none when the state belongs to
    /// another one.
    func readEntryIDs(epoch: UInt64) -> Set<String> {
        self.epoch == epoch ? readIDs : []
    }

    /// Records that the row `entryID` was opened in the incarnation `epoch`. A
    /// newer epoch than the state's replaces it, dropping the ids of the
    /// previous incarnation; an older one, a panel of an incarnation that
    /// ended, records nothing.
    mutating func markRead(_ entryID: String, epoch: UInt64) {
        if let current = self.epoch {
            guard epoch >= current else { return }
            if epoch > current {
                readIDs = []
            }
        }
        self.epoch = epoch
        readIDs.insert(entryID)
    }
}
