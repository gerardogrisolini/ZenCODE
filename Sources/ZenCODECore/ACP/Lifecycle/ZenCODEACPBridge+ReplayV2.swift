//
//  ZenCODEACPBridge+ReplayV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The history replay of an ACP v2 session/resume.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Replays the live incarnation `epoch` of `sessionID` and writes
    /// `replay_complete`, between the `beginReplay` and the `endReplay` of the
    /// caller. Throws, without the marker, when `operation` was fenced.
    ///
    /// The turns that ended come from the runtime's history, and the one still
    /// running from what the client was told of it (``ACPV2LiveTurn``), so its
    /// messages keep their ids and its tool calls their state. A turn that
    /// starts or goes on while this runs is on the wire after the marker, among
    /// the messages held back, and nothing of that is repeated here.
    ///
    /// The child sessions come first, because the root names them: each is
    /// announced with the turn it runs and its own marker
    /// (``ACPChildAnnouncements/replay(unansweredIDs:)``). What they can do and what they are
    /// doing now is no history, and follows the marker of the root
    /// (``presentCurrentActivity(sessionID:epoch:)``).
    func replayHistoryV2(sessionID: String, epoch: UInt64, operation: UInt64) async throws {
        try ensureLifecycleOperationLive(operation)
        await writer.replayChildSessions(
            of: sessionID,
            unansweredIDs: liveSession(id: sessionID, epoch: epoch)?.childSessions.unansweredSessionIDs ?? []
        )
        try ensureLifecycleOperationLive(operation)
        let snapshot = await sessionRunner.snapshotSession(id: sessionID)
        // Read after the history: a message the history holds has already
        // reached the writer.
        let (turn, laterMessageIDs) = await writer.replayedTurn(sessionID: sessionID)
        guard let session = liveSession(id: sessionID, epoch: epoch) else {
            throw lifecycleOperationFenceError()
        }
        let conversation = AgentRuntimeDynamicContext.separating(
            from: snapshot?.history ?? session.configuration.history
        ).history
        let messageIDs = session.userMessages.messageIDsByUserPosition(in: conversation)
        let history = Self.endedTurns(
            of: conversation,
            messageIDs: messageIDs,
            runningMessageID: turn.messageID,
            laterMessageIDs: laterMessageIDs
        )
        let entries = await replayEntries(
            history: history,
            sessionID: sessionID,
            displayTexts: session.promptDisplayTexts,
            userMessageIDs: messageIDs
        )
        // A turn of another channel is not on the wire: the history tells of it
        // as far as it went.
        let isLastTurnRunning = session.activity.foregroundWork != nil && history.count == conversation.count
            && turn.messageID == nil && laterMessageIDs.isEmpty
        let workingDirectory = URL(fileURLWithPath: session.cwd)
        let entities = ACPHistoryReplay.entities(of: entries, isLastTurnRunning: isLastTurnRunning)
        let backgroundJobIDs = ACPHistoryReplay.backgroundJobIDs(
            session.terminals.jobIDsByRootToolCallID,
            in: entities
        )
        for (position, entity) in entities.enumerated() {
            try ensureLifecycleOperationLive(operation)
            await writer.sendReplayUpdate(
                sessionID: sessionID,
                update: ACPHistoryReplay.update(
                    for: entity,
                    workingDirectory: workingDirectory,
                    backgroundJobID: backgroundJobIDs[position]
                )
            )
        }
        for update in turn.updates {
            try ensureLifecycleOperationLive(operation)
            await writer.sendReplayUpdate(sessionID: sessionID, update: update)
        }
        // The plan is not in the history: it is the task graph's.
        if let graph = try? await sessionRunner.taskGraphSnapshot(sessionID: sessionID) {
            let plan = ACPTaskPresentation.planUpdate(for: graph, protocolVersion: .v2)
            try ensureLifecycleOperationLive(operation)
            await writer.sendReplayUpdate(sessionID: sessionID, update: plan)
            // Nobody presents the plan of a session that is still opening: its
            // observer starts from this one. In an active session another plan
            // can be on its way, so what was replayed does not count.
            if session.taskGraphObserver == nil {
                await session.taskPresentation.acknowledge(plan)
            }
        }
        try ensureLifecycleOperationLive(operation)
        await writer.sendReplayUpdate(sessionID: sessionID, update: .object([
            "sessionUpdate": .string("replay_complete")
        ]))
    }

    /// The part of `conversation` that no other part of the resume tells: all
    /// of it, up to the message of the turn that is running, or of one that
    /// started since the replay did.
    static func endedTurns(
        of conversation: [AgentRuntimeMessage],
        messageIDs: [Int: String],
        runningMessageID: String?,
        laterMessageIDs: Set<String>
    ) -> [AgentRuntimeMessage] {
        let userIndices = conversation.indices.filter { conversation[$0].role == .user }
        let firstLive = userIndices.indices.first { position in
            guard let id = messageIDs[position] else { return false }
            return id == runningMessageID || laterMessageIDs.contains(id)
        }
        if let firstLive {
            return Array(conversation[..<userIndices[firstLive]])
        }
        // A compaction keeps the end of the conversation: when it dropped the
        // message of the running turn and every other, what is left is the
        // turn's own.
        if runningMessageID != nil, userIndices.isEmpty {
            return []
        }
        return conversation
    }
}
