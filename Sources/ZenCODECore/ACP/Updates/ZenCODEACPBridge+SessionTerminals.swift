//
//  ZenCODEACPBridge+SessionTerminals.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Reports the background processes of a session on ACP v2: each is a terminal
//  the client displays and can cancel, listed in the `background` of the
//  session's state while it runs. Nothing here runs on a v1 connection.
//
//  The processes belong to the runner, not to a turn or to a backend, so an
//  observer of the session's incarnation follows them (``ACPSessionTerminals``):
//  one that ends because its backend was replaced, or because a sub-agent
//  closed, is reported as any other. What they owe the client goes through one
//  writer per incarnation, as for the rows of the sub-agents: a terminal is
//  reported before the first list that names it, and its end, after all of its
//  output, before the list that drops it.
//
//  The process of an agent with a child session (`ACPChildSessions`) is a
//  terminal of that session, and in the background of that one alone.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// How often the output of a process that keeps writing is reported. What it
    /// wrote after a pause is reported at once.
    static let terminalOutputInterval: Duration = .milliseconds(100)

    /// Follows the background processes of the live incarnation of `sessionID`
    /// from now on; the ones that already run are reported too. Does nothing
    /// when the incarnation follows them, or stopped them.
    func observeTerminalsIfNeeded(sessionID: String, epoch: UInt64) {
        guard protocolVersion == .v2,
              liveSession(id: sessionID, epoch: epoch)?.terminals.canObserve == true else { return }
        let observation = sessionRunner.execJobRegistry.observeJobs(ofRootSession: sessionID)
        // The changes finish when the entry that holds the observation is gone.
        let changes = observation.changes
        let observer = Task(name: "ZenCODE.ACP.terminal-observer") { [weak self] in
            for await _ in changes {
                while await self?.writeTerminals(sessionID: sessionID, epoch: epoch) == true {
                    do {
                        try await Task.sleep(for: Self.terminalOutputInterval)
                    } catch {
                        return
                    }
                }
            }
        }
        sessions[sessionID]?.terminals.observe(observation, observer: observer)
    }

    /// Reports the processes that started, their new output, and the ones that
    /// ended, then the background list if it changed, and returns once it is
    /// written. A process that still runs reports one chunk at most: `true` when
    /// some output was written, and more may be waiting.
    @discardableResult
    func writeTerminals(sessionID: String, epoch: UInt64) async -> Bool {
        observeTerminalsIfNeeded(sessionID: sessionID, epoch: epoch)
        guard protocolVersion == .v2, let session = liveSession(id: sessionID, epoch: epoch) else { return false }
        let previous = session.terminals.writer
        let writer = Task(name: "ZenCODE.ACP.terminal-writer") {
            _ = await previous?.value
            return await writePendingTerminalUpdates(sessionID: sessionID, epoch: epoch)
        }
        sessions[sessionID]?.terminals.writer = writer
        return await writer.value
    }

    /// The body of the incarnation's writer: only one runs at a time.
    private func writePendingTerminalUpdates(sessionID: String, epoch: UInt64) async -> Bool {
        for job in liveSession(id: sessionID, epoch: epoch)?.terminals.takeNewJobs() ?? [] {
            var agentID: String?
            if let jobAgentID = job.agentID,
               await childSessionID(ofAgent: jobAgentID, sessionID: sessionID, epoch: epoch) != nil {
                agentID = jobAgentID
            }
            updateLiveSession(id: sessionID, epoch: epoch) { $0.terminals.add(job, agentID: agentID) }
        }
        var didWriteOutput = false
        for jobID in liveSession(id: sessionID, epoch: epoch)?.terminals.jobIDs ?? [] {
            while liveSession(id: sessionID, epoch: epoch) != nil,
                  let update = sessions[sessionID]?.terminals.takeUpdate(ofJob: jobID) {
                if let agentID = update.agentID {
                    await presentTerminal(update.json, ofAgent: agentID, sessionID: sessionID, epoch: epoch)
                } else {
                    await writer.sendSessionUpdate(sessionID: sessionID, update: update.json)
                }
                didWriteOutput = didWriteOutput || update.carriesOutput
                guard update.isFollowed else { break }
            }
        }
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return false }
        await presentActivity(sessionID: sessionID, epoch: epoch) {
            $0.setBackgroundTerminalIDs(session.terminals.liveIDs())
        }
        return didWriteOutput
    }

    /// Writes `update` of a terminal in the child session of the agent `agentID`,
    /// then the background list of that session if it changed with it.
    private func presentTerminal(
        _ update: JSONValue,
        ofAgent agentID: String,
        sessionID: String,
        epoch: UInt64
    ) async {
        let liveIDs = sessions[sessionID]?.terminals.liveIDs(ofAgent: agentID) ?? []
        updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
            children.presentTerminal(update, agentID: agentID)
            children.setBackgroundTerminalIDs(liveIDs, agentID: agentID)
        }
        await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
    }

    /// `terminal/cancel`: stops the process of one terminal, of the session or of
    /// a child session, and nothing else. The answer says that it was asked to:
    /// its end is reported as any other, by the observer.
    func cancelTerminalV2(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        guard let sessionID = Self.sessionIDV2(from: params),
              let terminalID = (params["terminalId"] as? String)?.nilIfBlank else {
            throw ACPError.invalidParams("terminal/cancel requires params.sessionId and params.terminalId.")
        }
        let child = ACPChildSessionID.parse(sessionID)
        guard let session = activeSessionV2(id: child?.rootSessionID ?? sessionID) else {
            throw ACPError.sessionNotFound(sessionID)
        }
        guard let job = session.terminals.cancellableJob(ofTerminal: terminalID, agentID: child?.agentID) else {
            throw ACPError.invalidParams("Terminal \(terminalID) does not run in session \(sessionID).")
        }
        await sessionRunner.execJobRegistry.stop(job, reason: "stopped by the user")
        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    /// Stops the background processes of the live incarnation `epoch` of
    /// `sessionID`, whichever of its agents started them, and returns once their
    /// end was reported to the client, and nothing follows them any more. For a
    /// session that closes, after its foreground work and its sub-agents ended.
    ///
    /// The wait is bounded: a process that ignores SIGTERM is killed after a
    /// grace period, and one that survives even that is reported as ended with
    /// no known status. Nothing is written once the bridge shut down, which ends
    /// the processes by itself. Nothing on a v1 connection.
    func stopBackgroundProcesses(sessionID: String, epoch: UInt64) async {
        guard protocolVersion == .v2, liveSession(id: sessionID, epoch: epoch) != nil else { return }
        await sessionRunner.execJobRegistry.stopJobs(ofRootSession: sessionID, reason: "session closed")
        await writeTerminals(sessionID: sessionID, epoch: epoch)
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return }
        await sessions[sessionID]?.terminals.stopObserving()?.value
    }
}
