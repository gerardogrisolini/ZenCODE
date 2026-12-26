//
//  ZenCODEACPBridge+ChildSessions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The delegated agents of a session as its child sessions, for a client that
//  reads them (`exposesChildSessions`): the text, the reasoning, and the turns of
//  each, which the runtime streams, and the writer of all they show.
//
//  Whatever is told of an agent goes through `ACPChildSessions`, which puts it in
//  one queue: its turns and its text from here, its tool calls and its
//  permissions from `ACPDelegatedToolPresentation.swift` and
//  `ACPDelegatedPermissionToolCalls.swift`, its terminals from
//  `ZenCODEACPBridge+SessionTerminals.swift`, its messages from
//  `ACPSharedChatPresentation.swift`, and who it is, and that it is gone, from
//  the snapshots (`ACPSubAgentObserver.swift`). One writer empties the queue
//  (`writeSubAgentPresentation`), so the client reads it in that order.
//
//  The runtime awaits what is told here, and the agent with it: an agent streams
//  as fast as the client is told, and nothing piles up. So nothing here waits for
//  the agent, for an answer of the client, or for the end of the session.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Follows the live turns of the delegated agents of every session, or stops
    /// following them, as ``exposesChildSessions`` says.
    func followSubAgentStreams() async {
        guard exposesChildSessions else {
            await sessionRunner.updateSubAgentStreamEventHandler(nil)
            return
        }
        await sessionRunner.updateSubAgentStreamEventHandler { [weak self] event in
            await self?.presentSubAgentStreamEvent(event)
        }
    }

    /// Presents one step of the turn of a delegated agent in its child session.
    /// Dropped when no live session has the agent.
    func presentSubAgentStreamEvent(_ event: DirectSubAgentStreamEvent) async {
        let sessionID = event.rootSessionID
        guard exposesChildSessions, !isShutDown, let epoch = sessions[sessionID]?.epoch else { return }
        switch event.kind {
        case let .turnStarted(prompt):
            // No prompt of the client may be running to follow the agent.
            await ensureSubAgentObserver(sessionID: sessionID, epoch: epoch)
            if prompt == .sharedChat {
                await presentSharedChatMessages(sessionID: sessionID, epoch: epoch)
            }
            await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
            updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
                children.beginTurn(
                    of: event.agentID,
                    revision: event.executionRevision,
                    prompt: prompt,
                    messageID: Self.newMessageID()
                )
            }
        case let .thought(delta):
            present(Self.textChunkJSONUpdate(kind: "agent_thought_chunk", text: delta), of: event, epoch: epoch)
        case let .content(delta):
            present(Self.textChunkJSONUpdate(kind: "agent_message_chunk", text: delta), of: event, epoch: epoch)
        case let .contextWindow(status):
            guard let update = Self.usageJSONUpdate(for: status) else { return }
            present(update, of: event, epoch: epoch)
        case .contextCompacted:
            guard clientReadsCompactions else { return }
            present(Self.compactionUpdate(), of: event, epoch: epoch)
        case let .turnEnded(outcome):
            // An agent the operator wrote to can answer with its last text,
            // which nothing else reads from the room while no prompt runs.
            await presentSharedChatMessages(sessionID: sessionID, epoch: epoch)
            // Its row ends with it.
            await refreshSubAgentRows(sessionID: sessionID, epoch: epoch, endedTurn: ACPEndedTurn(
                agentID: event.agentID, revision: event.executionRevision, outcome: outcome
            ))
        }
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
    }

    private func present(_ update: JSONValue, of event: DirectSubAgentStreamEvent, epoch: UInt64) {
        updateChildSessions(sessionID: event.rootSessionID, epoch: epoch) { children in
            children.present(update, ofTurnOf: event.agentID)
        }
    }

    /// Changes the child sessions of the live incarnation `epoch` in place: what
    /// they owe is written by ``writeSubAgentPresentation(sessionID:epoch:)``.
    /// `change` must not read ``sessions``: it holds access to them.
    func updateChildSessions(
        sessionID: String,
        epoch: UInt64,
        _ change: (inout ACPChildSessions) -> Void
    ) {
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        change(&sessions[sessionID]!.childSessions)
    }

    /// The child session that shows the agent `agentID`, announced from here on;
    /// `nil` for an agent the rows of the session show, or that is not its own.
    /// Reads the agents when it is the first the session hears of this one.
    func childSessionID(ofAgent agentID: String, sessionID: String, epoch: UInt64) async -> String? {
        guard exposesChildSessions, let session = liveSession(id: sessionID, epoch: epoch) else { return nil }
        if !session.childSessions.knows(agentID) {
            await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
        }
        return liveSession(id: sessionID, epoch: epoch)?.childSessions.sessionID(ofAgent: agentID)
    }

    /// The display names of the models of `snapshots` that the child sessions of
    /// `sessionID` do not have yet.
    func modelNames(
        for snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        sessionID: String
    ) -> [String: String] {
        let modelIDs = Set(snapshots.compactMap { sessions[sessionID]?.childSessions.unnamedModelID(of: $0) })
        return modelIDs.reduce(into: [:]) { names, modelID in
            names[modelID] = modelManifest(for: modelID)?.displayTitle
        }
    }

    // MARK: - Writing

    /// Writes `messages`, which the child sessions of the live incarnation owe,
    /// in order: the ones for the root through the prompt that presents it, if
    /// any, the ones for a child through its own pipeline.
    func write(_ messages: [ACPChildSessions.Message], sessionID: String, epoch: UInt64) async {
        for message in messages {
            guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
            switch message {
            case let .update(update, sessionID) where sessionID == ACPChildSessionID.rootSessionID(of: sessionID):
                await writeSessionPresentation([update], sessionID: sessionID, epoch: epoch)
            case let .update(update, childID):
                await childPipeline(of: childID, epoch: epoch)?.enqueue(.init(kind: .consume(update))).value
            case let .endText(childID):
                // What follows can be written in the parent: the text goes first.
                await childPipeline(of: childID, epoch: epoch)?.enqueue(.init(kind: .flush)).value
            case let .withdrawRequests(childID, forGood):
                await writer.cancelRequests(sessionID: childID, forGood: forGood)
            case let .forget(childID):
                await writer.removeChildSession(childID)
                updateLiveSession(id: sessionID, epoch: epoch) { $0.childPipelines[childID] = nil }
            }
        }
    }

    /// The way out of the child session `childID`, of the root's incarnation
    /// `epoch`: it joins the text the agent streams, as a prompt does.
    private func childPipeline(of childID: String, epoch: UInt64) -> ACPPromptUpdatePipeline? {
        let sessionID = ACPChildSessionID.rootSessionID(of: childID)
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return nil }
        if let pipeline = session.childPipelines[childID] {
            return pipeline
        }
        let isLive: @Sendable () async -> Bool = { [weak self] in
            await self?.isLive(sessionID, epoch: epoch) ?? false
        }
        let pipeline = ACPPromptUpdatePipeline(
            sessionID: childID,
            writer: writer,
            buffer: ACPPromptUpdateBuffer(),
            normalizesChatGPTThoughts: Self.streamsChatGPTThoughts(
                modelID: session.childSessions.modelID(ofSession: childID)
            ),
            isValid: isLive,
            canDeliver: isLive
        )
        sessions[sessionID]?.childPipelines[childID] = pipeline
        return pipeline
    }

    private func isLive(_ sessionID: String, epoch: UInt64) -> Bool {
        liveSession(id: sessionID, epoch: epoch) != nil
    }

    /// Writes the text the child sessions of `sessionID` still hold back, for a
    /// session that ends while it is live.
    func flushChildSessions(sessionID: String, epoch: UInt64) async {
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return }
        for pipeline in session.childPipelines.values {
            await pipeline.enqueue(.init(kind: .flush)).value
        }
    }
}
