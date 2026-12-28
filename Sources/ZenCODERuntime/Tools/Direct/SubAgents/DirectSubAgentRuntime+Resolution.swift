//
//  DirectSubAgentRuntime+Resolution.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension DirectSubAgentRuntime {
    static func boundedTerminalOutput(_ output: String?) -> String? {
        guard let output else { return nil }
        let limit = maximumRetainedTerminalOutputBytes
        guard output.utf8.count > limit else { return output }
        let notice = "[Earlier delegated output discarded to bound memory.]\n"
        let retainedByteCount = max(1, limit - notice.utf8.count)
        let bytes = output.utf8
        var start = bytes.index(
            bytes.endIndex,
            offsetBy: -retainedByteCount
        )
        // Move off a UTF-8 continuation byte so the retained tail starts at a
        // scalar boundary and never needs to keep the original large storage.
        while start < bytes.endIndex,
              (bytes[start] & 0b1100_0000) == 0b1000_0000 {
            start = bytes.index(after: start)
        }
        return notice + String(decoding: bytes[start...], as: UTF8.self)
    }

    /// Keeps only the newest terminal tombstones. Live/idle/standby agents are
    /// never evicted here; their lifecycle remains controlled by normal commands
    /// and the standby reaper. A failed agent is terminal when it was bound to
    /// a task; a failed agent without a task stays retryable and is kept.
    func pruneTerminalAgentRecords() {
        let terminal = agents.values
            .filter {
                $0.status == .closed || ($0.status == .failed && $0.taskID != nil)
            }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id > rhs.id
            }
        guard terminal.count > Self.maximumRetainedTerminalAgents else { return }
        let evictedIDs = terminal.dropFirst(Self.maximumRetainedTerminalAgents).map(\.id)
        mutateAgents { registry in
            for id in evictedIDs {
                registry.removeValue(forKey: id)
            }
        }
    }

    /// The agents of `rootSessionID`, in ``agentSortOrder``: the only ones a
    /// tool call of that root session may reach. Root sessions share this
    /// runtime, so the resolutions of a tool call start from here.
    func agentRecords(rootSessionID: String) -> [AgentRecord] {
        agents.values
            .filter { $0.rootSessionID == rootSessionID }
            .sorted(by: Self.agentSortOrder)
    }

    public func resolveInspectableAgents(
        arguments: [String: JSONValue],
        rootSessionID: String
    ) -> [AgentSnapshot] {
        let identifiers = Self.requestedAgentIdentifiers(from: arguments)
        guard !identifiers.isEmpty else {
            let records = agentRecords(rootSessionID: rootSessionID)
            let currentRecords = records.filter { $0.status != .closed }
            return (currentRecords.isEmpty ? records : currentRecords).map(snapshot(from:))
        }

        return snapshots(for: identifiers.compactMap {
            agentID(matching: $0, rootSessionID: rootSessionID)
        })
    }

    public func resolveMessageTargetIDs(
        arguments: [String: JSONValue],
        rootSessionID: String
    ) throws -> [String] {
        let identifiers = Self.requestedAgentIdentifiers(from: arguments)
        if !identifiers.isEmpty {
            let ids = identifiers.compactMap {
                agentID(matching: $0, rootSessionID: rootSessionID)
            }
            guard !ids.isEmpty else {
                throw DirectSubAgentRuntimeError.agentNotFound(identifiers.joined(separator: ", "))
            }
            return ids
        }

        let nonClosedAgents = agentRecords(rootSessionID: rootSessionID)
            .filter { $0.status != .closed }
        // An unaddressed message keeps the established coordinator ergonomics:
        // it targets the live idle agents. Standby agents are only the fallback
        // tier, so a coordinator that still has working agents does not fan an
        // unaddressed follow-up out over every standby budget in the session.
        let idleAgents = nonClosedAgents.filter { $0.status == .idle }
        if !idleAgents.isEmpty {
            return idleAgents.map(\.id)
        }
        let standbyAgents = nonClosedAgents.filter { $0.status == .standby }
        if !standbyAgents.isEmpty {
            return standbyAgents.map(\.id)
        }
        if nonClosedAgents.count == 1,
           let id = nonClosedAgents.first?.id {
            return [id]
        }

        throw DirectSubAgentRuntimeError.missingArgument("id")
    }

    /// The agents of `rootSessionID` that `agent.wait` waits for: the ones its
    /// identifiers name, else those with work in flight, else every agent that
    /// is not closed.
    public func resolveWaitTargetIDs(
        arguments: [String: JSONValue],
        rootSessionID: String
    ) -> [String] {
        let identifiers = Self.requestedAgentIdentifiers(from: arguments)
        if !identifiers.isEmpty {
            return identifiers.compactMap {
                agentID(matching: $0, rootSessionID: rootSessionID)
            }
        }

        let records = agentRecords(rootSessionID: rootSessionID)
        let pendingIDs = records
            .filter { $0.status.isPending || !$0.pendingPrompts.isEmpty }
            .map(\.id)
        if !pendingIDs.isEmpty {
            return pendingIDs
        }

        return records
            .filter { $0.status != .closed }
            .map(\.id)
    }

    public func resolveCloseTargetID(
        arguments: [String: JSONValue],
        rootSessionID: String
    ) throws -> String? {
        let identifiers = Self.requestedAgentIdentifiers(from: arguments)
        guard let identifier = identifiers.first else {
            let nonClosedAgents = agentRecords(rootSessionID: rootSessionID)
                .filter { $0.status != .closed }
            return nonClosedAgents.count == 1 ? nonClosedAgents.first?.id : nil
        }
        guard let id = agentID(matching: identifier, rootSessionID: rootSessionID) else {
            throw DirectSubAgentRuntimeError.agentNotFound(identifier)
        }
        return id
    }

    /// The ID of the agent of `rootSessionID` that `identifier` names: its
    /// exact ID, else the first agent, in ``agentSortOrder``, whose name, ID, or
    /// task ID matches it case- and diacritic-insensitively. An agent of another
    /// root session is not found, not even by its exact ID.
    public func agentID(matching identifier: String, rootSessionID: String) -> String? {
        let normalizedIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedIdentifier.isEmpty else {
            return nil
        }
        if agents[normalizedIdentifier]?.rootSessionID == rootSessionID {
            return normalizedIdentifier
        }

        let foldedIdentifier = normalizedIdentifier.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        return agentRecords(rootSessionID: rootSessionID)
            .first { agent in
                agent.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == foldedIdentifier
                    || agent.id.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == foldedIdentifier
                    || agent.taskID?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == foldedIdentifier
            }?
            .id
    }

    public func snapshots() -> [AgentSnapshot] {
        agents.values.sorted(by: Self.agentSortOrder).map(snapshot(from:))
    }

    /// Returns the sub-agents of the current transient overview wave: the
    /// agents that started working together, plus any agent that still has work
    /// in flight. The full registry remains available through `snapshots()`,
    /// `agent.list`, and the targeted agent commands.
    public func overviewSnapshots() -> [AgentSnapshot] {
        guard let latestOverviewBatchID else {
            return []
        }
        return agents.values
            .filter { $0.overviewBatchID == latestOverviewBatchID || $0.hasWorkInFlight || $0.status == .standby }
            .sorted(by: Self.agentSortOrder)
            .map(snapshot(from:))
    }

    /// Identity that newly started work must adopt to stay visible in the
    /// transient overview.
    ///
    /// `agent.create` and `agent.message` calls issued while an earlier wave is
    /// still working join that wave, so sub-agents started one call at a time
    /// are presented together exactly like a single parallel batch. Work that
    /// starts when nothing is in flight opens a fresh wave, which keeps the
    /// section transient instead of accumulating every agent of the session.
    func currentOverviewWaveID() -> UUID {
        guard let latestOverviewBatchID,
              agents.values.contains(where: {
                  $0.overviewBatchID == latestOverviewBatchID && $0.hasWorkInFlight
              }) else {
            return UUID()
        }
        return latestOverviewBatchID
    }

    public func snapshots(for ids: [String]) -> [AgentSnapshot] {
        ids.compactMap { id in
            agents[id].map(snapshot(from:))
        }
    }

    func snapshot(from agent: AgentRecord) -> AgentSnapshot {
        AgentSnapshot(
            id: agent.id,
            rootSessionID: agent.rootSessionID,
            taskID: agent.taskID,
            taskAttemptID: agent.taskAttemptID,
            taskAttemptOrdinal: agent.taskAttemptOrdinal,
            name: agent.name,
            profileID: agent.profileID,
            profileName: agent.profileName,
            profileRole: agent.profileRole,
            overviewBatchID: agent.overviewBatchID,
            isInCurrentOverviewWave: latestOverviewBatchID.map {
                agent.overviewBatchID == $0
            } ?? false,
            status: agent.status,
            pending: agent.hasWorkInFlight,
            configuredModelID: agent.configuredModelID,
            thinkingSelection: agent.thinkingSelection,
            modelID: agent.modelID,
            currentActivity: agent.currentActivity,
            currentActivityKind: agent.currentActivityKind,
            currentThought: agent.currentThought,
            currentMessage: agent.pendingContentBuffer,
            currentActivityRevision: agent.currentActivityRevision,
            currentToolName: agent.currentToolName,
            currentToolTarget: agent.currentToolTarget,
            currentToolIsRunning: agent.currentToolIsRunning,
            latestMetrics: agent.latestMetrics,
            latestContentPreview: agent.latestContentPreview,
            latestEventAt: agent.latestEventAt,
            latestOutput: agent.latestOutput,
            executionRevision: agent.executionRevision,
            completedExecutionRevision: agent.completedExecutionRevision,
            latestOutputRevision: agent.latestOutputRevision,
            latestError: agent.latestError,
            createdAt: agent.createdAt,
            updatedAt: agent.updatedAt,
            workingDirectory: agent.workingDirectory
        )
    }
}
