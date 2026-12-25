//
//  ZenCODEACPBridge+SessionTerminals.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Reports the background processes of a session on ACP v2: each is a terminal
//  the client only displays, listed in the `background` of the session's state
//  while it runs. Nothing here runs on a v1 connection.
//
//  The processes belong to the runner, not to a turn or to a backend, so an
//  observer of the session's incarnation follows them (``ACPSessionTerminals``):
//  one that ends because its backend was replaced, or because a sub-agent
//  closed, is reported as any other. What they owe the client goes through one
//  writer per incarnation, as for the rows of the sub-agents: a terminal is
//  reported before the first list that names it, and its end, after all of its
//  output, before the list that drops it.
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
        guard liveSession(id: sessionID, epoch: epoch) != nil else { return false }
        var didWriteOutput = false
        for jobID in sessions[sessionID]?.terminals.jobIDsToWrite() ?? [] {
            while liveSession(id: sessionID, epoch: epoch) != nil,
                  let update = sessions[sessionID]?.terminals.takeUpdate(ofJob: jobID) {
                await writer.sendSessionUpdate(sessionID: sessionID, update: update.json)
                didWriteOutput = didWriteOutput || update.carriesOutput
                guard update.isFollowed else { break }
            }
        }
        guard let session = liveSession(id: sessionID, epoch: epoch) else { return false }
        await presentActivity(sessionID: sessionID, epoch: epoch) {
            $0.setBackgroundTerminalIDs(session.terminals.liveIDs)
        }
        return didWriteOutput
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
