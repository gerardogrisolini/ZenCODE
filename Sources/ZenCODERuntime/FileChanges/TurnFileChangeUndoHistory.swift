//
//  TurnFileChangeUndoHistory.swift
//  ZenCODE
//

import Crypto
import Foundation
import ToolCore

/// The exact content of one file at one moment, as selective undo compares
/// it: absent, or the SHA-256 digest of its bytes. In memory only.
package struct TurnFileChangeImage: Hashable, Sendable {
    /// `nil` when the file does not exist.
    let digest: Data?

    static let absent = TurnFileChangeImage(digest: nil)

    static func content(_ data: Data) -> TurnFileChangeImage {
        TurnFileChangeImage(digest: Data(SHA256.hash(data: data)))
    }

    var exists: Bool { digest != nil }
}

/// The image a turn left in one file of its summary, from the same read as
/// the summary entry (``TurnFileChangeTracker/makeSummary(matching:)``).
struct TurnFileChangeFinalImage: Sendable, Equatable {
    let absolutePath: String
    let image: TurnFileChangeImage
}

/// The file changes of one completed tool call, kept as the evidence of who
/// made them: the agent and the task of the call and, for each file, the
/// exact image the operation replaced and the one it wrote, when its
/// evidence carries them. Images are digests: no file content is retained.
struct TurnFileChangeUndoOperation: Sendable, Equatable {
    struct Change: Sendable, Equatable {
        let absolutePath: String
        /// `nil` when the evidence carries no exact image: truncated, binary,
        /// patch-only, or overlapped by an opaque operation.
        let before: TurnFileChangeImage?
        let after: TurnFileChangeImage?
    }

    /// `nil` for a call of the session's own agent.
    let agentID: String?
    /// The task the delegated agent is bound to, from the agent's record.
    let taskID: String?
    /// The graph of ``taskID``: the same ID in two graphs is not one task.
    let taskGraphID: String?
    let callID: String
    let changes: [Change]

    init(
        agentID: String?,
        taskID: String?,
        taskGraphID: String? = nil,
        callID: String,
        fileChanges: [OperationFileChange],
        workingDirectory: URL
    ) {
        self.agentID = agentID
        self.taskID = taskID
        self.taskGraphID = taskGraphID
        self.callID = callID
        changes = fileChanges.compactMap { change in
            guard !change.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let path = FileChangeArtifactMapper.absolutePath(for: change.path, workingDirectory: workingDirectory)
            // A local write records the whole replaced and written text, and
            // an explanation or a compact diff whenever it cannot.
            guard change.explanation == nil, change.compactDiff == nil,
                  change.oldText != nil || change.newText != nil else {
                return Change(absolutePath: path, before: nil, after: nil)
            }
            return Change(
                absolutePath: path,
                before: change.oldText.map { .content(Data($0.utf8)) } ?? .absent,
                after: change.newText.map { .content(Data($0.utf8)) } ?? .absent
            )
        }
    }

    var authorDescription: String {
        switch (agentID, taskID) {
        case (nil, _): "the session's agent"
        case let (agentID?, taskID?): "agent \(agentID) of task \(taskID)"
        case let (agentID?, nil): "agent \(agentID), bound to no task"
        }
    }
}

/// What a selective undo reverts (see ``TurnFileChangeUndoHistory/plan(_:workingDirectory:)``).
package enum TurnFileChangeUndoSelection: Sendable, Equatable {
    /// The remaining changes of the last turn that changed files: what `/undo`
    /// alone reverts.
    case latestTurn
    /// The last remaining tracked change of one file, by a path relative to
    /// the working directory or absolute.
    case file(String)
    /// The remaining changes of the turn with this `/artifacts` number.
    case turn(UInt64)
    /// The remaining changes that exact operation evidence attributes to the
    /// delegated agents of this task, and to nobody else.
    case task(String)
}

/// Why nothing was undone. ``details`` has one `path: why` line per file
/// concerned.
package struct TurnFileChangeUndoRefusal: Error, Sendable, Equatable, LocalizedError {
    package enum Reason: Sendable, Equatable {
        case noTrackedChanges
        case turnInProgress
        case unknownTurn(UInt64)
        case turnAlreadyUndone(UInt64)
        case untrackedFile(String)
        case noTaskChanges(String)
        case uncertainTaskAttribution(String)
        /// The task ID names tasks of more than one task graph.
        case ambiguousTask(String)
        /// A later tracked change of the same file is not selected.
        case changedLater
        /// A file is not exactly as the selected changes left it.
        case conflict
        /// A path outside the working directory, in `.git`, through a
        /// symbolic link, or not a regular file.
        case unsafePath
        /// No exact snapshot of a file before or after its change.
        case unavailable
        /// The confirmation does not match the current preview.
        case staleConfirmation
    }

    package let reason: Reason
    package let details: [String]

    package init(_ reason: Reason, details: [String] = []) {
        self.reason = reason
        self.details = details
    }

    package var headline: String {
        switch reason {
        case .noTrackedChanges:
            "No tracked file changes to undo."
        case .turnInProgress:
            "A turn is running: undo once it ends."
        case let .unknownTurn(number):
            "Turn \(number) has no tracked file changes in this session's undo history."
        case let .turnAlreadyUndone(number):
            "The file changes of turn \(number) were already undone."
        case let .untrackedFile(path):
            "No tracked change of \(path) to undo."
        case let .noTaskChanges(taskID):
            "No remaining file change is attributed to task \(taskID) by exact operation evidence."
        case let .uncertainTaskAttribution(taskID):
            "The file changes of task \(taskID) cannot be told apart from other changes, so nothing was undone:"
        case let .ambiguousTask(taskID):
            "Task ID \(taskID) names tasks of more than one task graph in this session, so nothing was undone:"
        case .changedLater:
            "Later tracked changes touch the same files, so nothing was undone; undo them first:"
        case .conflict:
            "Files changed after the tracked changes, so nothing was undone:"
        case .unsafePath:
            "Undo refuses these paths, so nothing was undone:"
        case .unavailable:
            "Undo is not available for these file changes:"
        case .staleConfirmation:
            "This undo preview is no longer valid: preview the undo again."
        }
    }

    package var errorDescription: String? {
        ([headline] + details.map { "- \($0)" }).joined(separator: "\n")
    }
}

/// The files a selective undo restores, made by
/// ``TurnFileChangeUndoHistory/plan(_:workingDirectory:)`` and checked again
/// against the worktree before every write.
package struct TurnFileChangeUndoPlan: Sendable, Equatable {
    package struct File: Sendable, Equatable {
        package enum Action: Sendable, Equatable {
            /// The file the changes created is removed.
            case remove
            /// The content before the changes is written back.
            case restore
            /// The file the changes deleted is created again.
            case recreate
            /// The changes created the file and deleted it again: nothing to write.
            case none
        }

        /// The path as the summary shows it.
        package let path: String
        package let action: Action
        /// The `/artifacts` numbers of the reverted turns, newest first.
        package let turnNumbers: [UInt64]
        /// The reverted summary entries, newest first: one per turn.
        package let entries: [TurnFileChangeSummary.Entry]
        let absolutePath: String
        /// The image the newest reverted change left, which the file must have.
        let expectedImage: TurnFileChangeImage
        /// The bytes written back; `nil` when the file must not exist.
        let restoredData: Data?
        let keys: [TurnFileChangeUndoHistory.EntryKey]
    }

    package let selection: TurnFileChangeUndoSelection
    /// Sorted by path.
    package let files: [File]
    /// For a task: the remaining changes of the task's turns that no recorded
    /// operation covers (a shell command, an MCP tool, a manual edit), shown
    /// as left out. Never attributed to the task, never reverted by the plan.
    package let unattributedPaths: [String]
    /// The history revision the plan was made from.
    let revision: UInt64

    /// The reverted entries as one summary, for presentation: a file that
    /// several turns changed appears once per turn, newest first.
    package var summary: TurnFileChangeSummary {
        TurnFileChangeSummary(entries: files.flatMap(\.entries))
    }
}

/// The tracked file changes of the session's turns that undo can still
/// revert: for each turn its summary, its `/artifacts` number, the image each
/// file was left with, and the evidence of its operations.
///
/// Runtime-only, never Codable: it lives with the controller and is replaced
/// with the artifact history (new, loaded or restored session). It keeps at
/// most ``maximumTurns`` turns and about ``maximumBytes`` of snapshots and
/// patches, dropping the oldest turns first and never the last one.
struct TurnFileChangeUndoHistory: Sendable {
    struct EntryKey: Hashable, Sendable {
        let sequence: UInt64
        let index: Int
    }

    struct Entry: Sendable {
        let entry: TurnFileChangeSummary.Entry
        /// `nil` when the final summary left no unambiguous image of the file.
        let absolutePath: String?
        let before: TurnFileChangeImage?
        let after: TurnFileChangeImage?
        var isUndone = false
    }

    struct Record: Sendable {
        let sequence: UInt64
        let turnNumber: UInt64?
        var entries: [Entry]
        let operations: [TurnFileChangeUndoOperation]
        let byteCount: Int

        var residualKeys: [EntryKey] {
            entries.indices.filter { !entries[$0].isUndone }.map { EntryKey(sequence: sequence, index: $0) }
        }

        /// The entries not undone yet; `nil` when none is left.
        var residualSummary: TurnFileChangeSummary? {
            let residual = entries.filter { !$0.isUndone }.map(\.entry)
            return residual.isEmpty ? nil : TurnFileChangeSummary(entries: residual)
        }

        var label: String {
            turnNumber.map { "in turn \($0)" } ?? "in an unnumbered turn"
        }
    }

    static let defaultMaximumTurns = 20
    static let defaultMaximumBytes = 32 * 1024 * 1024

    let sessionID: String?
    /// The identity of this history: a preview confirms only against it.
    let epoch = UUID()
    let maximumTurns: Int
    let maximumBytes: Int
    private(set) var records: [Record] = []
    /// Advances at every change, so a preview confirms only against the data it saw.
    private(set) var revision: UInt64 = 0
    private var nextSequence: UInt64 = 1

    init(
        sessionID: String? = nil,
        maximumTurns: Int = defaultMaximumTurns,
        maximumBytes: Int = defaultMaximumBytes
    ) {
        self.sessionID = sessionID
        self.maximumTurns = max(1, maximumTurns)
        self.maximumBytes = max(0, maximumBytes)
    }

    var byteCount: Int { records.reduce(0) { $0 + $1.byteCount } }

    /// The remaining entries of the last turn: the summary `/changes` and
    /// `/undo` alone read.
    var latestResidualSummary: TurnFileChangeSummary? {
        records.last?.residualSummary
    }

    /// Adds a finished turn. `finalImages` is keyed by the entries' paths.
    mutating func record(
        _ summary: TurnFileChangeSummary,
        turnNumber: UInt64?,
        finalImages: [String: TurnFileChangeFinalImage],
        operations: [TurnFileChangeUndoOperation]
    ) {
        let entries = summary.entries.map { entry in
            let final = finalImages[entry.path]
            return Entry(
                entry: entry,
                absolutePath: final?.absolutePath,
                before: Self.beforeImage(of: entry),
                after: final?.image
            )
        }
        let entryBytes = summary.entries.reduce(0) {
            $0 + ($1.beforeDataBase64?.utf8.count ?? 0) + ($1.patch?.utf8.count ?? 0) + $1.path.utf8.count + 128
        }
        let operationBytes = operations.reduce(0) { total, operation in
            total + operation.changes.reduce(0) { $0 + $1.absolutePath.utf8.count + 96 }
        }
        records.append(Record(
            sequence: nextSequence,
            turnNumber: turnNumber,
            entries: entries,
            operations: operations,
            byteCount: entryBytes + operationBytes
        ))
        nextSequence += 1
        while records.count > 1, records.count > maximumTurns || byteCount > maximumBytes {
            records.removeFirst()
        }
        revision &+= 1
    }

    mutating func markUndone(_ keys: [EntryKey]) {
        for key in keys {
            guard let recordIndex = records.firstIndex(where: { $0.sequence == key.sequence }),
                  records[recordIndex].entries.indices.contains(key.index) else { continue }
            records[recordIndex].entries[key.index].isUndone = true
        }
        revision &+= 1
    }

    static func beforeImage(of entry: TurnFileChangeSummary.Entry) -> TurnFileChangeImage? {
        switch entry.existedBefore {
        case false?: .absent
        case true?: entry.beforeData.map(TurnFileChangeImage.content)
        case nil: nil
        }
    }

    // MARK: - Selection

    /// The files `selection` reverts, from tracked data only. It reads no
    /// file: ``TurnFileChangeUndoPlan/verify(workspaceRoot:)`` compares them
    /// with the worktree.
    func plan(
        _ selection: TurnFileChangeUndoSelection,
        workingDirectory: URL
    ) -> Result<TurnFileChangeUndoPlan, TurnFileChangeUndoRefusal> {
        let keys: [EntryKey]
        var unattributedPaths: [String] = []
        switch selection {
        case .latestTurn:
            guard let record = records.last, !record.residualKeys.isEmpty else {
                return .failure(.init(.noTrackedChanges))
            }
            keys = record.residualKeys
        case let .turn(number):
            guard let record = records.last(where: { $0.turnNumber == number }) else {
                return .failure(.init(.unknownTurn(number)))
            }
            keys = record.residualKeys
            guard !keys.isEmpty else { return .failure(.init(.turnAlreadyUndone(number))) }
        case let .file(rawPath):
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, let key = latestResidualKey(
                atPath: FileChangeArtifactMapper.absolutePath(for: path, workingDirectory: workingDirectory),
                displayPath: path
            ) else {
                return .failure(.init(.untrackedFile(path)))
            }
            keys = [key]
        case let .task(taskID):
            switch taskKeys(taskID, workingDirectory: workingDirectory) {
            case let .success(task):
                keys = task.keys
                unattributedPaths = task.unattributedPaths
            case let .failure(refusal): return .failure(refusal)
            }
        }
        return makePlan(
            selection: selection,
            keys: keys,
            unattributedPaths: unattributedPaths,
            workspaceRoot: workingDirectory.standardizedFileURL.path
        )
    }

    private func record(of key: EntryKey) -> Record? {
        records.first { $0.sequence == key.sequence }
    }

    private func entry(_ key: EntryKey) -> Entry? {
        guard let record = record(of: key), record.entries.indices.contains(key.index) else { return nil }
        return record.entries[key.index]
    }

    private func latestResidualKey(atPath absolutePath: String, displayPath: String) -> EntryKey? {
        for record in records.reversed() {
            for key in record.residualKeys {
                let item = record.entries[key.index]
                if item.absolutePath == absolutePath || item.entry.path == displayPath { return key }
            }
        }
        return nil
    }

    private func makePlan(
        selection: TurnFileChangeUndoSelection,
        keys: [EntryKey],
        unattributedPaths: [String],
        workspaceRoot: String
    ) -> Result<TurnFileChangeUndoPlan, TurnFileChangeUndoRefusal> {
        var unsafe: [String] = []
        var unavailable: [String] = []
        var later: [String] = []
        var gaps: [String] = []
        var keysByPath: [String: [EntryKey]] = [:]
        for key in keys {
            guard let item = entry(key) else { continue }
            guard let path = item.absolutePath, item.before != nil, item.after != nil,
                  item.entry.existedBefore == false || item.entry.beforeData != nil else {
                unavailable.append("\(item.entry.path): no exact snapshot of the file before and after the change")
                continue
            }
            if let problem = TurnFileChangeUndoFileSystem.lexicalProblem(
                absolutePath: path, workspaceRoot: workspaceRoot
            ) {
                unsafe.append("\(item.entry.path): \(problem)")
                continue
            }
            keysByPath[path, default: []].append(key)
        }

        var files: [TurnFileChangeUndoPlan.File] = []
        for (path, pathKeys) in keysByPath {
            let ordered = pathKeys.sorted { $0.sequence > $1.sequence }
            guard let newestKey = ordered.first, let oldestKey = ordered.last,
                  let newest = entry(newestKey), let oldest = entry(oldestKey),
                  let expectedImage = newest.after else { continue }
            // Every remaining change of the file since the oldest selected one
            // is selected too, otherwise restoring would drop it.
            let selected = Set(pathKeys)
            let skipped = records
                .flatMap { record in record.residualKeys.filter { record.entries[$0.index].absolutePath == path } }
                .filter { $0.sequence > oldestKey.sequence && !selected.contains($0) }
                .max { $0.sequence < $1.sequence }
            if let skipped, let skippedRecord = record(of: skipped) {
                later.append("\(newest.entry.path): changed again \(skippedRecord.label)")
                continue
            }
            // Consecutive changes of the file chain exactly: nothing untracked
            // happened to it between them.
            let isChained = zip(ordered, ordered.dropFirst()).allSatisfy { newer, older in
                entry(older)?.after == entry(newer)?.before
            }
            guard isChained else {
                gaps.append("\(newest.entry.path): changed outside the tracked turns between its selected changes")
                continue
            }
            let restoredData = oldest.entry.existedBefore == true ? oldest.entry.beforeData : nil
            let action: TurnFileChangeUndoPlan.File.Action = switch (expectedImage.exists, restoredData != nil) {
            case (true, false): .remove
            case (true, true): .restore
            case (false, true): .recreate
            case (false, false): .none
            }
            files.append(TurnFileChangeUndoPlan.File(
                path: newest.entry.path,
                action: action,
                turnNumbers: ordered.compactMap { record(of: $0)?.turnNumber },
                entries: ordered.compactMap { entry($0)?.entry },
                absolutePath: path,
                expectedImage: expectedImage,
                restoredData: restoredData,
                keys: ordered
            ))
        }

        let problems: [(TurnFileChangeUndoRefusal.Reason, [String])] = [
            (.unsafePath, unsafe), (.unavailable, unavailable), (.changedLater, later), (.conflict, gaps)
        ]
        if let first = problems.first(where: { !$0.1.isEmpty }) {
            return .failure(.init(first.0, details: problems.flatMap { $0.1.sorted() }))
        }
        guard !files.isEmpty else { return .failure(.init(.noTrackedChanges)) }
        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return .success(TurnFileChangeUndoPlan(
            selection: selection, files: files,
            unattributedPaths: unattributedPaths, revision: revision
        ))
    }

    /// The remaining entries the delegated agents of `taskID` provably made.
    ///
    /// An entry is the task's when the operations recorded on its file in its
    /// turn are all of agents bound to `taskID`, each with exact images, and
    /// chain from the turn's baseline of the file to the image the turn left:
    /// nothing else changed the file in between. A file the task touched that
    /// fails any of these refuses the whole selection, and so does a task ID
    /// that the recorded operations bind to more than one task graph (or to a
    /// graph and to none).
    private func taskKeys(
        _ taskID: String,
        workingDirectory: URL
    ) -> Result<(keys: [EntryKey], unattributedPaths: [String]), TurnFileChangeUndoRefusal> {
        let graphIDs = Set(records.flatMap(\.operations).filter { $0.taskID == taskID }.map(\.taskGraphID))
        guard graphIDs.count <= 1 else {
            let details = graphIDs.map { $0.map { "task graph \($0)" } ?? "no task graph" }.sorted()
            return .failure(.init(.ambiguousTask(taskID), details: details))
        }
        var keys: [EntryKey] = []
        var problems: [String] = []
        var unattributed: [String] = []
        for record in records {
            var order: [String] = []
            var chains: [String: [(operation: TurnFileChangeUndoOperation, change: TurnFileChangeUndoOperation.Change)]] = [:]
            for operation in record.operations {
                for change in operation.changes {
                    if chains[change.absolutePath] == nil { order.append(change.absolutePath) }
                    chains[change.absolutePath, default: []].append((operation, change))
                }
            }
            if record.operations.contains(where: { $0.taskID == taskID }) {
                unattributed += record.residualKeys
                    .map { record.entries[$0.index] }
                    .filter { $0.absolutePath.map { chains[$0] == nil } ?? true }
                    .map(\.entry.path)
            }
            for path in order {
                guard let chain = chains[path],
                      chain.contains(where: { $0.operation.taskID == taskID }) else { continue }
                let changes = chain.map(\.change)
                guard let index = record.entries.firstIndex(where: { $0.absolutePath == path }) else {
                    // No tracked net change: nothing to undo only when the
                    // operations closed back exactly on their first image.
                    if let start = changes.first?.before, Self.chain(changes, from: start, reaches: start) { continue }
                    let displayPath = FileChangeArtifactMapper.displayPath(for: path, workingDirectory: workingDirectory)
                    problems.append("\(displayPath): changed by the task \(record.label), but the turn tracked no matching change")
                    continue
                }
                let item = record.entries[index]
                guard !item.isUndone else { continue }
                if let foreign = chain.first(where: { $0.operation.taskID != taskID }) {
                    problems.append("\(item.entry.path): also changed by \(foreign.operation.authorDescription) \(record.label)")
                    continue
                }
                guard let before = item.before, let after = item.after,
                      Self.chain(changes, from: before, reaches: after) else {
                    problems.append("\(item.entry.path): the task's recorded operations do not account exactly for the change tracked \(record.label)")
                    continue
                }
                keys.append(EntryKey(sequence: record.sequence, index: index))
            }
        }
        guard problems.isEmpty else {
            return .failure(.init(.uncertainTaskAttribution(taskID), details: problems))
        }
        guard !keys.isEmpty else { return .failure(.init(.noTaskChanges(taskID))) }
        return .success((keys, Array(Set(unattributed)).sorted()))
    }

    /// `true` when `changes`, in order, each have exact images, each start
    /// from the image the previous one left (the first from `start`), and the
    /// last leaves `end`.
    static func chain(
        _ changes: [TurnFileChangeUndoOperation.Change],
        from start: TurnFileChangeImage,
        reaches end: TurnFileChangeImage
    ) -> Bool {
        guard !changes.isEmpty else { return false }
        var current = start
        for change in changes {
            guard let before = change.before, let after = change.after, before == current else { return false }
            current = after
        }
        return current == end
    }
}
