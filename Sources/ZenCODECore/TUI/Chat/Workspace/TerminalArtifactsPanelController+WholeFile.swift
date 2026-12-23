//
//  TerminalArtifactsPanelController+WholeFile.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 08/11/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalArtifactsPanelController {
    // MARK: - Whole file

    /// `artifact` with the texts its whole file is drawn from, when the operator
    /// asked for it (``showsWholeFile``): the file read from disk, once for each
    /// time it is asked (``wholeFileRead``). `nil` when there is no file to
    /// read, and the diff stays on the changed lines.
    func wholeFileArtifact(of artifact: FileChangeArtifact) -> FileChangeArtifact? {
        guard showsWholeFile else { return nil }
        if let wholeFileRead, wholeFileRead.artifact == artifact { return wholeFileRead.complete }
        let complete = FileChangeArtifactDiff.readingWholeFile(of: artifact)
        wholeFileRead = WholeFileRead(artifact: artifact, complete: complete)
        return complete
    }

    /// What the keys of the panel do now, as the terminal's reader routes them:
    /// the list (also while the panel loads), or a file's diff, with the view
    /// `F` switches to (``TerminalInteractiveLineReader/SubAgentDetailMode``).
    var readerMode: TerminalInteractiveLineReader.SubAgentDetailMode {
        if isLoading { return .list }
        return switch panel.mode {
        case .choosing: .list
        case .showing: .artifactDetail(showsWholeFile: showsWholeFile)
        }
    }

    /// Switches the file shown between its changed lines and its whole file,
    /// read again from disk, and draws the other view from its first rows. Does
    /// nothing when no file is shown.
    func toggleWholeFile() async {
        guard !isLoading, case .showing = panel.mode else { return }
        showsWholeFile.toggle()
        wholeFileRead = nil
        panel.apply(.top, frameRows: environment.viewport().rows)
        panel.isFollowing = false
        render()
        await environment.modeDidChange(false)
    }

    /// Records the reading of the entry `entryID` and flags it read in the
    /// entries, so that the list drawn when the diff is left shows it so. An
    /// id no entry has records nothing.
    func markRead(_ entryID: String) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }), !entries[index].readed else { return }
        entries[index].readed = true
        environment.markEntryRead(entryID)
    }

    /// Runs the read asked, if any. `false` ends the reads: none was asked
    /// (the reads are idle again), or the controller stopped.
    func readIfRequested() async -> Bool {
        guard !isStopped else { return false }
        guard reloadRequested else {
            reloadTask = nil
            return false
        }
        reloadRequested = false
        await read()
        return !isStopped
    }

    /// Reads the snapshot and applies it, unless a later read was applied.
    private func read() async {
        startedReadCount &+= 1
        let read = startedReadCount
        let snapshot = await environment.snapshot()
        guard !isStopped, !Task.isCancelled, read > appliedRead else { return }
        appliedRead = read
        apply(snapshot)
    }

    /// Replaces the entries with those of `snapshot` and draws them: the list
    /// keeps its focus on the same entry (on the same position when that
    /// entry is gone), a file's diff takes the file's new entry, if any.
    private func apply(_ snapshot: ChatFileArtifactSnapshot) {
        entries = Self.entries(snapshot, readEntryIDs: environment.readEntryIDs())
        switch panel.mode {
        case let .choosing(choices, focusedIndex):
            let focusedID = choices.indices.contains(focusedIndex) ? choices[focusedIndex].id : nil
            let refreshed = Self.choiceEntries(entries, standardErrorIsTerminal: environment.standardErrorIsTerminal)
            let index = focusedID.flatMap { id in refreshed.firstIndex { $0.id == id } }
                ?? min(max(0, focusedIndex), max(0, refreshed.count - 1))
            panel.mode = .choosing(entries: refreshed, focusedIndex: index)
            panel.title = listTitle
        case .showing:
            if let entryID, let refreshed = entries.first(where: { $0.id == entryID }) {
                entry = refreshed
            }
        }
        render()
    }
}
