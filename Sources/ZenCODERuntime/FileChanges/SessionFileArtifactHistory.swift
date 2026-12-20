//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation
import ToolCore

/// Runtime-only artifact history for one active terminal session.
/// It is deliberately not Codable and never participates in session snapshots,
/// checkpoints, transcripts, or ACP state.
public actor SessionFileArtifactHistory {
    public struct Turn: Sendable, Equatable, Hashable {
        public let number: UInt64
        public let artifacts: [FileChangeArtifact]

        public init(number: UInt64, artifacts: [FileChangeArtifact]) {
            self.number = number
            self.artifacts = artifacts
        }
    }

    private struct EventID: Hashable {
        let agentID: String?
        let callID: String
    }

    private struct PendingTurn {
        var number: UInt64?
        var latestChanges: [String: OperationFileChange] = [:]
        var seenEvents: Set<EventID> = []
        var isSealed = false
    }

    private var sessionID: String?
    private var nextTurnNumber: UInt64 = 1
    private var turns: [Turn] = []
    /// The same finished turns, in the same order, mapped with the per-file limit alone
    /// (see ``panelSnapshot()``). Costs up to 64 KiB of patch per file and turn.
    private var panelTurns: [Turn] = []
    private var pendingTurns: [UUID: PendingTurn] = [:]

    public init(sessionID: String? = nil) {
        self.sessionID = sessionID
    }

    private func reserveNumber() -> UInt64 {
        defer { nextTurnNumber += 1 }
        return nextTurnNumber
    }

    /// Opens a pending turn and returns its token; `nil` when `sessionID` is
    /// not the session of this history.
    func beginTurn(sessionID: String) -> UUID? {
        guard self.sessionID == nil || self.sessionID == sessionID else { return nil }
        self.sessionID = sessionID
        let id = UUID()
        pendingTurns[id] = PendingTurn()
        return id
    }

    /// Only the newly completed operation is returned; history remains net-final.
    func recordLive(
        _ changes: [OperationFileChange],
        agentID: String?,
        callID: String,
        turnID: UUID,
        workingDirectory: URL
    ) -> Turn? {
        guard var pending = pendingTurns[turnID], !pending.isSealed,
              !changes.isEmpty else { return nil }
        let event = EventID(agentID: agentID, callID: callID)
        guard pending.seenEvents.insert(event).inserted else { return nil }
        let artifacts = FileChangeArtifactMapper.artifacts(from: changes, workingDirectory: workingDirectory)
        guard !artifacts.isEmpty else { return nil }
        let number = pending.number ?? reserveNumber()
        pending.number = number
        // Match the mapper's first-path-wins semantics within one operation.
        var seenPaths = Set<String>()
        for change in changes where !change.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let path = FileChangeArtifactMapper.absolutePath(for: change.path, workingDirectory: workingDirectory)
            if seenPaths.insert(path).inserted {
                pending.latestChanges[path] = OperationFileChange(
                    path: path, oldText: change.oldText, newText: change.newText,
                    explanation: change.explanation, compactDiff: change.compactDiff
                )
            }
        }
        pendingTurns[turnID] = pending
        return Turn(number: number, artifacts: artifacts)
    }

    /// Checkpoints preserve the net-final history and share the live turn number.
    func recordLiveSummary(_ summary: TurnFileChangeSummary, turnID: UUID, workingDirectory: URL) -> Turn? {
        guard var pending = pendingTurns[turnID], !pending.isSealed else { return nil }
        let artifacts = FileChangeArtifactMapper.artifacts(from: summary, workingDirectory: workingDirectory)
        guard !artifacts.isEmpty else { return nil }
        let number = pending.number ?? reserveNumber()
        pending.number = number
        pendingTurns[turnID] = pending
        return Turn(number: number, artifacts: artifacts)
    }

    /// The number of a pending turn: the one it reserved, otherwise the one it
    /// would reserve now, provisionally. Reserves nothing; `nil` when `id` is
    /// not pending.
    func pendingTurnNumber(_ id: UUID) -> UInt64? {
        guard let pending = pendingTurns[id] else { return nil }
        return pending.number ?? nextTurnNumber
    }

    /// Stop admitting live events before final reconciliation suspends.
    func sealTurn(_ id: UUID) -> [OperationFileChange] {
        guard var pending = pendingTurns[id], !pending.isSealed else { return [] }
        pending.isSealed = true
        pendingTurns[id] = pending
        return pending.latestChanges.values.sorted { $0.path < $1.path }
    }

    /// Stores the complete net-final turn, but returns only evidence not already
    /// shown live in the same final state. A reverted live turn leaves a number gap.
    func finishTurn(
        _ id: UUID,
        summary: TurnFileChangeSummary?,
        matchingLivePaths: Set<String>,
        workingDirectory: URL
    ) -> Turn? {
        finishNumberedTurn(
            id, summary: summary, matchingLivePaths: matchingLivePaths, workingDirectory: workingDirectory
        ).unseen
    }

    /// ``finishTurn(_:summary:matchingLivePaths:workingDirectory:)``, with the
    /// number of the turn it stored: `nil` when it stored none.
    func finishNumberedTurn(
        _ id: UUID,
        summary: TurnFileChangeSummary?,
        matchingLivePaths: Set<String>,
        workingDirectory: URL
    ) -> (number: UInt64?, unseen: Turn?) {
        guard let pending = pendingTurns.removeValue(forKey: id), let summary else { return (nil, nil) }
        let artifacts = FileChangeArtifactMapper.artifacts(from: summary, workingDirectory: workingDirectory)
        guard !artifacts.isEmpty else { return (nil, nil) }
        let number = pending.number ?? reserveNumber()
        turns.append(Turn(number: number, artifacts: artifacts))
        turns.sort { $0.number < $1.number }
        // The same files, paths and order as `artifacts`: only the evidence differs.
        panelTurns.append(Turn(number: number, artifacts: FileChangeArtifactMapper.artifacts(
            from: summary, workingDirectory: workingDirectory,
            turnByteLimit: FileChangeArtifactMapper.noTurnByteLimit
        )))
        panelTurns.sort { $0.number < $1.number }
        let unseen = artifacts.filter { !matchingLivePaths.contains($0.absolutePath) }
        return (number, unseen.isEmpty ? nil : Turn(number: number, artifacts: unseen))
    }

    @discardableResult
    public func append(
        summary: TurnFileChangeSummary,
        sessionID: String,
        workingDirectory: URL
    ) -> Turn? {
        appendNumbered(summary: summary, sessionID: sessionID, workingDirectory: workingDirectory).unseen
    }

    /// ``append(summary:sessionID:workingDirectory:)``, with the number of the
    /// turn it stored: `nil` when it stored none.
    func appendNumbered(
        summary: TurnFileChangeSummary,
        sessionID: String,
        workingDirectory: URL
    ) -> (number: UInt64?, unseen: Turn?) {
        guard let id = beginTurn(sessionID: sessionID) else { return (nil, nil) }
        return finishNumberedTurn(id, summary: summary, matchingLivePaths: [], workingDirectory: workingDirectory)
    }

    public func snapshot() -> [Turn] {
        turns
    }

    /// The finished turns as ``snapshot()`` lists them, with each file's evidence limited
    /// to the per-file limit (``OperationFileChangeRecorder/maximumTextBytes``) and no
    /// byte budget for the turn: a patch that fits is whole, a longer one shows its
    /// beginning with the truncation explanation. For the terminal `/artifacts` panel,
    /// which shows one file at a time.
    package func panelSnapshot() -> [Turn] {
        panelTurns
    }

    /// Drops the finished turns while pending turns and numbering continue,
    /// for channels that never present the history.
    func discardFinishedTurns() {
        turns.removeAll(keepingCapacity: false)
        panelTurns.removeAll(keepingCapacity: false)
    }
}
