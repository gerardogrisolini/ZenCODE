//
//  TerminalMemoryPanelController+Writes.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalMemoryPanelController {
    // MARK: - Writes

    /// The record of the entry shown, `nil` while the operator chooses one.
    private var shownRecord: Record? {
        shownID.flatMap { id in records.first { $0.id == id } }
    }

    /// The id of the entry the list focuses, `nil` outside the list.
    var focusedID: String? {
        guard case let .choosing(entries, focusedIndex) = panel.mode, !entries.isEmpty else { return nil }
        return entries[min(max(0, focusedIndex), entries.count - 1)].id
    }

    /// The actions that apply to the entry shown right now: the ones the grant
    /// allows (``permitted``) of archiving it (an active one) or restoring it
    /// (an archived one), and deleting it. None while a write is in flight,
    /// while the delete is being confirmed, in the list and while loading.
    var availableActions: Actions {
        guard !isStopped, !isLoading, pending == nil, confirmingID == nil,
              let record = shownRecord else { return [] }
        return permitted.intersection([record.isArchived ? .restore : .archive, .delete])
    }

    /// How the terminal routes the keys of the panel now, and so which keys
    /// its bottom border shows (``border``): the plain list while loading, the
    /// entry list with its search (whether it is typed, and whether it filters
    /// the list), the delete confirmation, an entry's detail with the actions
    /// that apply (``availableActions``), or the plain detail without any.
    var readerMode: TerminalInteractiveLineReader.SubAgentDetailMode {
        if confirmingID != nil { return .memoryDeleteConfirmation }
        if isLoading { return .list }
        switch panel.mode {
        case .choosing:
            return .memoryList(isEditingSearch: isEditingSearch, isFiltered: !searchQuery.isEmpty)
        case .showing:
            let actions = availableActions
            return actions.isEmpty ? .detail : .memoryDetail(actions)
        }
    }

    /// Applies a key of the actions of the entry shown: only the ones that
    /// apply now do anything, whatever the routing let through.
    func handleEntryAction(_ action: EntryAction) async {
        guard let record = shownRecord else { return }
        switch action {
        case .archive where availableActions.contains(.archive):
            await start(.archive, on: record)
        case .restore where availableActions.contains(.restore):
            await start(.restore, on: record)
        case .delete where availableActions.contains(.delete):
            confirmingID = record.id
            status = nil
            render()
            await environment.modeDidChange(false)
        case .confirmDelete where confirmingID == record.id:
            confirmingID = nil
            await start(.delete, on: record)
        case .cancelDelete where confirmingID != nil:
            await cancelDeleteConfirmation()
        default:
            return
        }
    }

    /// Leaves the delete confirmation for the detail it came from.
    func cancelDeleteConfirmation() async {
        confirmingID = nil
        render()
        await environment.modeDidChange(false)
    }

    /// Starts `write` on the entry `record`, unless one is in flight or the
    /// grant does not allow it. The write is marked in flight before anything
    /// suspends, so a second request finds it and does nothing; the terminal is
    /// told that the keys changed, and the write runs in the background.
    private func start(_ write: Write, on record: Record) async {
        guard pending == nil, confirmingID == nil, permitted.contains(write.action),
              let operations = environment.operations,
              let uuid = UUID(uuidString: record.id) else { return }
        let job = PendingWrite(write: write, id: record.id)
        pending = job
        status = nil
        render()
        await environment.modeDidChange(false)
        // The panel may have closed while the terminal was told: nothing is written then.
        guard !isStopped, pending == job else { return }
        writeTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.perform(write, on: record, uuid: uuid, operations: operations)
            await self.finishWrite(job, outcome)
        }
    }

    /// What a write came to.
    private enum WriteOutcome: Sendable {
        /// The panel closed before the write started.
        case cancelled
        /// `archive` or `restore`: the entry as the service answered it.
        case updated(Record)
        case deleted
        /// A delete that found the entry changed since the detail showed it:
        /// the entry as it is now, nothing deleted.
        case changed(Record)
        /// The grant read right before the write does not allow it.
        case denied(Actions)
        /// The entry is gone, with the entries read again (`nil` without a read).
        case vanished(LoadOutcome?)
        case failed(String)
    }

    /// Reads the grant again, then writes.
    private func perform(
        _ write: Write,
        on record: Record,
        uuid: UUID,
        operations: Operations
    ) async -> WriteOutcome {
        let granted = await environment.permissions()
        guard !isStopped, !Task.isCancelled else { return .cancelled }
        guard granted.contains(write.action) else { return .denied(granted) }
        return await Self.run(
            write,
            expected: record,
            uuid: uuid,
            operations: operations,
            reader: reader,
            timeZone: environment.timeZone
        )
    }

    /// Runs `write` through `operations`, off the session actor. A delete
    /// reads the entry first and deletes it only if it is still the one the
    /// detail showed (`expected`: same last change, state and content). An
    /// entry the service does not find is reported as gone, with the entries
    /// read again through `reader`.
    private nonisolated static func run(
        _ write: Write,
        expected: Record,
        uuid: UUID,
        operations: Operations,
        reader: (@Sendable () async throws -> [MemoryEntry])?,
        timeZone: TimeZone
    ) async -> WriteOutcome {
        func vanished() async -> WriteOutcome {
            guard let reader else { return .vanished(nil) }
            return .vanished(await readOutcome(reader, timeZone: timeZone))
        }
        do {
            switch write {
            case .archive, .restore:
                let entry = try await operations.setArchived(write == .archive, uuid)
                return .updated(Record(entry, timeZone: timeZone))
            case .delete:
                let outcome = try await expected.revision.deleteIfCurrent(
                    read: { try await operations.entry(uuid) },
                    delete: { try await operations.delete(uuid) },
                    // The panel may have closed while the entry was read: nothing is deleted then.
                    proceed: { !Task.isCancelled }
                )
                switch outcome {
                case .deleted: return .deleted
                case let .changed(entry): return .changed(Record(entry, timeZone: timeZone))
                case .gone: return await vanished()
                case .interrupted: return .cancelled
                }
            }
        } catch MemoryServiceError.entryNotFound(_) {
            return await vanished()
        } catch {
            return .failed(safeLine(error.localizedDescription))
        }
    }

    /// Applies what the write in flight came to: the entry as the service
    /// answered it, the entry removed, or the status line that says why
    /// nothing changed. An answer that arrives once the panel closed, or that
    /// is not the one of the write in flight, is dropped.
    private func finishWrite(_ job: PendingWrite, _ outcome: WriteOutcome) async {
        guard !isStopped, pending == job else { return }
        pending = nil
        writeTask = nil
        let index = records.firstIndex { $0.id == job.id }
        // The adjacent entry of a delete is the one of the list as the search shows it.
        let listedIndex = listedRecords.firstIndex { $0.id == job.id }
        func replace(with record: Record) {
            if let index { records[index] = record }
        }
        func remove() {
            if let index { records.remove(at: index) }
        }
        switch outcome {
        case .cancelled:
            break
        case let .updated(record):
            replace(with: record)
            status = Status(kind: .info, text: job.write.doneText)
        case .deleted:
            remove()
            status = Status(kind: .info, text: job.write.doneText)
        case let .changed(record):
            replace(with: record)
            status = Status(
                kind: .failure,
                text: "The entry changed since it was shown, so nothing was deleted. Check it, then press D again."
            )
        case let .denied(granted):
            permitted = granted
            status = Status(kind: .failure, text: "\(job.write.failureText): the tools of this agent do not allow it.")
        case let .failed(description):
            status = Status(kind: .failure, text: "\(job.write.failureText): \(description)")
        case let .vanished(reread):
            switch reread {
            case let .records(fresh)? where !fresh.isEmpty:
                records = fresh
                status = Status(kind: .failure, text: "The entry no longer exists: the entries were read again.")
            case .records?:
                // The author has no entry left: the panel has nothing to show.
                await environment.loadDidFail(.noEntries)
                return
            case let .failed(description)?:
                remove()
                status = Status(
                    kind: .failure,
                    text: "The entry no longer exists, and reading the entries again failed: \(description)"
                )
            case nil:
                remove()
                status = Status(kind: .failure, text: "The entry no longer exists.")
            }
        }
        await settleView(adjacentTo: listedIndex ?? 0)
    }

    /// Draws the view that goes with ``records`` once a write changed them, and
    /// tells the terminal the keys. The detail shown stays open while its entry
    /// is in ``records``, even if the search no longer finds it; the entry the
    /// list focuses keeps the focus while it is listed. Otherwise the view
    /// goes to the adjacent entry of ``listedRecords``, the one now at
    /// `removedIndex` (the next one, else the previous): in the list when the
    /// panel is one, even an empty list of a search, in the detail of the only
    /// entry otherwise. The search is kept. Only with no entry left in
    /// ``records`` does the panel close.
    private func settleView(adjacentTo removedIndex: Int) async {
        guard !records.isEmpty else {
            await close(reason: .dismissed)
            return
        }
        detailRows = nil
        let listed = listedRecords
        if let shownID, records.contains(where: { $0.id == shownID }) {
            render()
        } else if shownID == nil, let focusedID, let index = listed.firstIndex(where: { $0.id == focusedID }) {
            showList(focusing: index)
        } else if returnsToList || records.count > 1 {
            returnsToList = true
            showList(focusing: min(max(0, removedIndex), max(0, listed.count - 1)))
        } else {
            show(id: records[0].id)
        }
        await environment.modeDidChange(shownID == nil)
    }
}
