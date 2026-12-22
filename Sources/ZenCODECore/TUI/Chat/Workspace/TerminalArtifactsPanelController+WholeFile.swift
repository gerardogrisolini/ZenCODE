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

    /// Whether `artifact` can show its whole file, with the changes highlighted,
    /// and that shows more than its changed lines
    /// (``FileChangeArtifactDiff/canShowWholeFile(_:contextLines:lineLimit:)``).
    /// Kept for the file shown, so the diff is not computed for every key or
    /// frame.
    private func wholeFileIsAvailable(for artifact: FileChangeArtifact) -> Bool {
        if let wholeFileAvailability, wholeFileAvailability.artifact == artifact {
            return wholeFileAvailability.isAvailable
        }
        let isAvailable = FileChangeArtifactDiff.canShowWholeFile(artifact)
        wholeFileAvailability = WholeFileAvailability(artifact: artifact, isAvailable: isAvailable)
        return isAvailable
    }

    /// Whether the diff of `artifact` is drawn as the whole file: the operator
    /// asked for it (``showsWholeFile``) and the file can show it.
    func isShowingWholeFile(of artifact: FileChangeArtifact) -> Bool {
        showsWholeFile && wholeFileIsAvailable(for: artifact)
    }

    /// What the keys of the panel do now, as the terminal's reader routes them:
    /// the list (also while the panel loads), a file's diff that can show its
    /// whole file, with the view `F` switches to, or the plain diff of a file
    /// that cannot (``TerminalInteractiveLineReader/SubAgentDetailMode``).
    var readerMode: TerminalInteractiveLineReader.SubAgentDetailMode {
        if isLoading { return .list }
        switch panel.mode {
        case .choosing:
            return .list
        case .showing:
            guard let entry, wholeFileIsAvailable(for: entry.artifact) else { return .detail }
            return .artifactDetail(showsWholeFile: showsWholeFile)
        }
    }

    /// Switches the file shown between its changed lines and its whole file,
    /// and draws the other view from its first rows, which never follows the
    /// scroll position of the one left. Does nothing when no file is shown or
    /// the file cannot show its whole file.
    func toggleWholeFile() async {
        guard case .showing = panel.mode, let entry, wholeFileIsAvailable(for: entry.artifact) else { return }
        showsWholeFile.toggle()
        panel.apply(.top, frameRows: environment.viewport().rows)
        panel.isFollowing = false
        render()
        await notifyModeDidChange(isChoosing: false)
    }

    /// Tells the terminal that the keys of the panel changed
    /// (``Environment/modeDidChange``), and remembers which ones it was told.
    func notifyModeDidChange(isChoosing: Bool) async {
        reportedReaderMode = readerMode
        await environment.modeDidChange(isChoosing)
    }

    /// Tells the terminal when a read changed the keys of the file's diff: the
    /// file gained or lost the whole-file view.
    private func reportReaderModeIfChanged() async {
        guard !isStopped, !isLoading, case .showing = panel.mode,
              readerMode != reportedReaderMode else { return }
        await notifyModeDidChange(isChoosing: false)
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
        await reportReaderModeIfChanged()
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
                let wasShowingWholeFile = entry.map { isShowingWholeFile(of: $0.artifact) } ?? false
                entry = refreshed
                // A read can change the view by itself (the file gained or lost
                // the whole-file view while the choice was made): the other view
                // opens from its first rows, as a switch of the operator does,
                // rather than at the offset of the view left.
                if isShowingWholeFile(of: refreshed.artifact) != wasShowingWholeFile {
                    panel.apply(.top, frameRows: environment.viewport().rows)
                    panel.isFollowing = false
                }
            }
        }
        render()
    }
}
