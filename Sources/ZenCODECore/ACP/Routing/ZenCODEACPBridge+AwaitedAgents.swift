//
//  ZenCODEACPBridge+AwaitedAgents.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The agents the foreground work of a session waits for with `agent.wait`. For a
//  client that reads child sessions (`exposesChildSessions`) their work is part of
//  what it waits for, so a `session/cancel` of the session stops them too; the
//  agents in the background go on. Any other client is told nothing of it, and its
//  cancellation leaves them all running.
//
//  Who they are is known to the activity of the session (`ACPSessionActivity`), and
//  a cancellation takes them in the step that decides what it covers: the end of
//  the turn ends the wait. The end of the work comes after theirs. It waits for the
//  runtime alone, never for an answer of the client, and not for an agent that is
//  gone or that is at its next turn already.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    // MARK: - Who is awaited

    /// Follows the turn `turn` of an ACP v1 client that reads child sessions as the
    /// foreground work of the session, until its answer. A cancelled turn that
    /// still winds down took its agents already.
    func followForegroundWork(of turn: ACPPromptTurn) {
        guard exposesChildSessions else { return }
        updateLiveSession(id: turn.sessionID, epoch: turn.epoch) { live in
            if let previous = live.activity.foregroundWork {
                _ = live.activity.end(previous, .cancelled)
            }
            _ = live.activity.begin(turn.promptID)
        }
    }

    /// Follows the `agent.wait` `toolCall` of the session's own agent for that
    /// client. Nothing is written.
    func followWait(
        _ toolCall: DirectAgentToolCall,
        isRunning: Bool,
        sessionID: String,
        epoch: UInt64
    ) async {
        var awaitedAgentIDs: Set<String>?
        if isRunning {
            let agents = await sessionRunner.subAgentSnapshots()
            awaitedAgentIDs = Self.agentIDs(
                awaitedBy: toolCall,
                among: agents.filter { $0.rootSessionID == sessionID && $0.status != .closed }
            )
        }
        updateLiveSession(id: sessionID, epoch: epoch) { live in
            _ = live.activity.setAwaitedAgentIDs(awaitedAgentIDs, by: toolCall.id)
        }
    }

    /// The agents of `agents`, in the order they were created, that `toolCall`, an
    /// `agent.wait`, waits for: the one each identifier names, as the runtime reads
    /// it, or without any every one with work to do.
    static func agentIDs(
        awaitedBy toolCall: DirectAgentToolCall,
        among agents: [DirectSubAgentRuntime.AgentSnapshot]
    ) -> Set<String> {
        let identifiers = DirectSubAgentRuntime.requestedAgentIdentifiers(
            from: toolCall.argumentsObject.mapValues { JSONValue(jsonObject: $0) }
        )
        guard !identifiers.isEmpty else {
            return Set(agents.filter(\.status.isPending).map(\.id))
        }
        func folded(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        return Set(identifiers.compactMap { identifier in
            let named = agents.first { $0.id == identifier } ?? agents.first { agent in
                [agent.name, agent.id, agent.taskID].compactMap(\.self).map(folded).contains(folded(identifier))
            }
            return named?.id
        })
    }

    // MARK: - Stopping them

    /// Stops the agents `agentIDs`, which the cancelled work of `session` waited
    /// for (``ACPSessionActivity/takeAwaitedAgents()``), each as a `session/cancel`
    /// of its child session does (``stopSubAgent(_:rootSessionID:)``), and returns
    /// once the client was told of their ends.
    ///
    /// A delegated coordinator closes its own agents, so the awaited ones among
    /// them are left to it, unless it had ended already.
    func stopAwaitedAgents(_ agentIDs: Set<String>, of session: SessionState) async {
        guard !agentIDs.isEmpty else { return }
        let (sessionID, epoch) = (session.id, session.epoch)
        if agentIDs.contains(where: { sessions[sessionID]?.childSessions.knows($0) != true }) {
            await refreshSubAgentRows(sessionID: sessionID, epoch: epoch)
        }
        let children = liveSession(id: sessionID, epoch: epoch)?.childSessions.children ?? [:]
        let nestedIDs = agentIDs.filter { children[$0]?.parentAgentID.map(agentIDs.contains) == true }
        for agentIDs in [agentIDs.subtracting(nestedIDs), nestedIDs] {
            await withTaskGroup(of: Void.self) { tasks in
                for agentID in agentIDs {
                    tasks.addTask { await self.stopAwaitedAgent(agentID, sessionID: sessionID, epoch: epoch) }
                }
            }
        }
    }

    private func stopAwaitedAgent(_ agentID: String, sessionID: String, epoch: UInt64) async {
        let cancelled = await stopSubAgent(agentID, rootSessionID: sessionID)
        // Without one the agent was closed, or the turn the client was told of ended
        // by itself, and its end may still have to be told.
        if let execution = cancelled ?? sessions[sessionID]?.childSessions.children[agentID]?.turnRevision {
            await waitForEnd(of: execution, ofAgent: agentID, sessionID: sessionID, epoch: epoch)
        }
        // New work of the agent, if any, is in the background from here on.
        await presentActivity(sessionID: sessionID, epoch: epoch) { $0.didStopAgent(agentID) }
        foregroundDidChange()
    }

    /// Waits until the client was told of the end of the execution `execution` of
    /// the agent, whoever told it. The snapshots of the runtime lead there: the
    /// first is what it does now, every change makes another, and one follows the
    /// end of each turn. A known agent that is not in them is gone, with its backend
    /// for one, and ends here, because nothing else is sure to tell its end.
    private func waitForEnd(
        of execution: UInt64,
        ofAgent agentID: String,
        sessionID: String,
        epoch: UInt64
    ) async {
        let knownIDs = Set((sessions[sessionID]?.childSessions.children ?? [:]).keys)
        // Without a backend there are no agents.
        let snapshots = await sessionRunner.existingSubAgentSnapshotEvents(rootSessionID: sessionID)
            ?? AsyncStream {
                $0.yield([])
                $0.finish()
            }
        for await agents in snapshots {
            await applySubAgentSnapshots(
                agents,
                goneAgentIDs: knownIDs.subtracting(agents.map(\.id)),
                isComplete: false,
                sessionID: sessionID,
                epoch: epoch
            )
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
            guard let session = liveSession(id: sessionID, epoch: epoch),
                  !session.childSessions.hasEnded(execution, ofAgent: agentID) else { return }
        }
    }

    /// Waits until the client was told of the end of every agent that stops with
    /// the foreground work, so what follows names none of them. Returns at once
    /// when there is none, and when the session is gone or closes: the close ends
    /// every agent by itself, also one whose tool does not return.
    func waitForStoppedAgents(sessionID: String, epoch: UInt64) async {
        await waitForForeground {
            isClosing(sessionID)
                || liveSession(id: sessionID, epoch: epoch)?.activity.isStoppingAgents != true
        }
    }
}
