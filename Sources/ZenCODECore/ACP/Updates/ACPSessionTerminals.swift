//
//  ACPSessionTerminals.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The background processes of a session incarnation (`local.exec` with
/// `background: true`, whichever of its agents started them) as an ACP v2
/// client knows them: display-only terminals, each of the session that shows
/// the agent.
///
/// It holds no output. Each terminal remembers how much of its process's output
/// the client has, and an update is built from the process when its turn to be
/// written comes: a client that reads slowly, a snapshot between two chunks, and
/// output the runtime already dropped cost no memory and never repeat or skip a
/// byte unnoticed. The secrets of ZenCODE are hidden in it
/// (`DirectExecJobRecord.output`). One writer takes the updates (see
/// `ZenCODEACPBridge+SessionTerminals.swift`), so what is taken is written.
struct ACPSessionTerminals: Sendable {
    /// The most bytes of the process one `terminal_output_chunk` stands for.
    static let maximumChunkBytes = 64 * 1_024
    /// The most bytes of the process a snapshot of the output stands for: its end.
    static let maximumSnapshotBytes = 256 * 1_024

    private struct Terminal: Sendable {
        let job: DirectExecJobRecord
        /// The delegated agent whose child session shows the terminal; `nil`
        /// for the root session. Decided once: nothing the client was told moves
        /// to another session.
        let agentID: String?
        var isAnnounced = false
        /// Whether the client needs the whole state of the terminal again.
        var needsSnapshot = false
        /// Where the output the client does not have starts.
        var nextOffset = 0
    }

    struct Update: Sendable {
        let json: JSONValue
        /// The delegated agent whose child session it is for; `nil` for the
        /// root session.
        let agentID: String?
        let carriesOutput: Bool
        /// Whether the terminal owes something more right after it. Otherwise it
        /// ended, or the rest waits for the next look at it.
        let isFollowed: Bool
    }

    /// Follows the session's processes. `nil` before the first look at them, and
    /// after ``stopObserving()``.
    private(set) var observation: DirectExecJobObservation?
    private var observer: Task<Void, Never>?
    private var didStop = false
    /// The latest write of what the terminals owe: the next one waits for it.
    /// Its value tells whether it wrote output.
    var writer: Task<Bool, Never>?
    private var terminals: [Terminal] = []

    var canObserve: Bool { observation == nil && !didStop }

    mutating func observe(_ observation: DirectExecJobObservation, observer: Task<Void, Never>) {
        self.observation = observation
        self.observer = observer
    }

    /// Ends the observation for good, and returns the observer, which is
    /// ending.
    mutating func stopObserving() -> Task<Void, Never>? {
        didStop = true
        observation = nil
        defer { observer = nil }
        observer?.cancel()
        return observer
    }

    // MARK: - Terminals

    /// The terminals of one session the client was told of and that have not
    /// reported their end, in the order their processes started: of the root, or
    /// of the child session that shows the agent `agentID`.
    func liveIDs(ofAgent agentID: String? = nil) -> [String] {
        terminals.filter { $0.isAnnounced && $0.agentID == agentID }.map { Self.terminalID(ofJob: $0.job.id) }
    }

    /// The process the terminal `terminalID` shows in the root session, or in the
    /// child session of the agent `agentID`, while the client can cancel it: it
    /// was told of it, and the process has not ended, reported or not.
    func cancellableJob(ofTerminal terminalID: String, agentID: String?) -> DirectExecJobRecord? {
        terminals.first {
            $0.isAnnounced && $0.agentID == agentID && $0.job.exit == nil
                && Self.terminalID(ofJob: $0.job.id) == terminalID
        }?.job
    }

    /// The live processes the session's own agent started, by its tool call.
    var jobIDsByRootToolCallID: [String: String] {
        Dictionary(terminals.compactMap { terminal in
            terminal.job.rootToolCallID.map { ($0, terminal.job.id) }
        }, uniquingKeysWith: { $1 })
    }

    /// The processes that started since the last call: ``add(_:agentID:)`` says
    /// where each is shown.
    func takeNewJobs() -> [DirectExecJobRecord] {
        observation?.takeNewJobs() ?? []
    }

    /// Follows the process `job`, which the root session shows, or the child
    /// session of the agent `agentID`.
    mutating func add(_ job: DirectExecJobRecord, agentID: String?) {
        terminals.append(Terminal(job: job, agentID: agentID))
    }

    /// The processes to look at now.
    var jobIDs: [String] { terminals.map(\.job.id) }

    /// Makes every terminal owe its whole state again, for a client that
    /// resumes the session.
    mutating func repeatAll() {
        for index in terminals.indices {
            terminals[index].needsSnapshot = true
        }
    }

    /// The next update the client is owed of the terminal of process `jobID`:
    /// what it runs, then its output, and its end last, after all of its output.
    /// `nil` when nothing is owed now.
    mutating func takeUpdate(ofJob jobID: String) -> Update? {
        guard let index = terminals.firstIndex(where: { $0.job.id == jobID }) else { return nil }
        let job = terminals[index].job
        // Read before the output: once the end is known, the output is whole.
        let exit = job.exit
        if terminals[index].needsSnapshot {
            return snapshot(at: index, isFollowed: exit != nil)
        }
        guard terminals[index].isAnnounced else {
            terminals[index].isAnnounced = true
            return Update(
                json: Self.update(ofJob: job), agentID: terminals[index].agentID, carriesOutput: false, isFollowed: true
            )
        }
        let output = job.output(from: terminals[index].nextOffset, maximumBytes: Self.maximumChunkBytes)
        guard output.offset == terminals[index].nextOffset else {
            // The process wrote faster than the client is told: what is
            // between the two is lost, so the client starts again from here.
            return snapshot(at: index, isFollowed: exit != nil)
        }
        if !output.data.isEmpty {
            terminals[index].nextOffset = output.nextOffset
            return Update(
                json: .object([
                    "sessionUpdate": .string("terminal_output_chunk"),
                    "terminalId": .string(Self.terminalID(ofJob: job.id)),
                    "data": .string(output.data.base64EncodedString()),
                ]),
                agentID: terminals[index].agentID,
                carriesOutput: true,
                isFollowed: exit != nil
            )
        }
        guard let exit else { return nil }
        let agentID = terminals.remove(at: index).agentID
        return Update(
            json: .object([
                "sessionUpdate": .string("terminal_update"),
                "terminalId": .string(Self.terminalID(ofJob: job.id)),
                "capabilities": .object([:]),
                "exitStatus": Self.exitStatus(exit),
            ]),
            agentID: agentID,
            carriesOutput: false,
            isFollowed: false
        )
    }

    private mutating func snapshot(at index: Int, isFollowed: Bool) -> Update {
        let job = terminals[index].job
        let output = job.outputTail(maximumBytes: Self.maximumSnapshotBytes)
        terminals[index].isAnnounced = true
        terminals[index].needsSnapshot = false
        terminals[index].nextOffset = output.nextOffset
        return Update(
            json: Self.update(ofJob: job, output: output.data),
            agentID: terminals[index].agentID,
            carriesOutput: true,
            isFollowed: isFollowed
        )
    }

    // MARK: - Wire

    /// The id of the terminal that shows the process `jobID`.
    static func terminalID(ofJob jobID: String) -> String {
        "acp:terminal:\(jobID)"
    }

    /// The content of a tool call that shows the terminal of the process it
    /// started.
    static func content(ofJob jobID: String) -> [String: Any] {
        ["type": "terminal", "terminalId": terminalID(ofJob: jobID)]
    }

    private static func update(ofJob job: DirectExecJobRecord, output: Data? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "sessionUpdate": .string("terminal_update"),
            "terminalId": .string(terminalID(ofJob: job.id)),
            "command": .string(job.command),
            "cwd": .string(job.workingDirectory),
            // Until it reports its end the client can cancel it.
            "capabilities": .object(["cancel": .object([:])]),
        ]
        if let output {
            fields["output"] = .object(["data": .string(output.base64EncodedString())])
        }
        return .object(fields)
    }

    /// What is known of the end: a concrete object also when nothing is.
    private static func exitStatus(_ exit: DirectExecJobExit) -> JSONValue {
        var fields: [String: JSONValue] = [:]
        if case let .exited(code) = exit {
            fields["exitCode"] = .number(Double(code))
        }
        fields["signal"] = exit.signalName.map(JSONValue.string)
        return .object(fields)
    }
}
