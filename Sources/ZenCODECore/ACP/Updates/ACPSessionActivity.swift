//
//  ACPSessionActivity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// What an ACP v2 client is told a session is doing: its foreground work, why
/// the last one ended, and the work that goes on in the background. It is the
/// content of the `state_update` notifications, which ACP v1 does not have.
///
/// A value of the session incarnation, and of each of its child sessions
/// (``ACPChildSessions``). It holds no task and writes nothing: every change
/// says whether the client is owed a new snapshot, and the caller writes
/// ``update`` (see `ZenCODEACPBridge+SessionActivity.swift`).
struct ACPSessionActivity: Sendable {
    /// Why foreground work ended.
    enum Stop: Equatable, Sendable {
        /// An ACP stop reason (`end_turn`, `cancelled`, …).
        case reason(String)
        /// A failure, as a JSON-RPC error.
        case error(code: Int, message: String, data: JSONValue?)

        static let cancelled = Stop.reason("cancelled")
    }

    /// A tool call the client was told of and that is not final: it goes on
    /// without the foreground.
    struct DetachedToolCall: Equatable, Sendable {
        let id: String
        /// The agent that does the work.
        let agentID: String
    }

    /// A child session the client was told of and that is not quiet.
    struct BackgroundSession: Equatable, Sendable {
        let id: String
        /// The agent it shows.
        let agentID: String
    }

    /// The foreground work that runs now, by the id its owner gave it.
    private(set) var foregroundWork: UUID?
    /// Whether that work was cancelled and is winding down.
    private(set) var isCancelled = false
    /// Whether that work, as a whole, waits for the user.
    private(set) var isBlockedOnUser = false
    /// Why the previous foreground work ended.
    private(set) var lastStop: Stop?
    /// Whether the client was shown a message while nothing ran, and the turn
    /// that follows it has not started yet (``expectTurn()``).
    private var expectsTurn = false

    /// The tool calls of the foreground work that wait for a permission, one
    /// entry per request.
    private var callsAwaitingPermission: [String] = []
    /// The tool calls that were refused their permission: they only have to
    /// end.
    private var refusedCalls = Set<String>()
    /// The agents each tool call of the foreground work waits for.
    private var awaitedAgentIDsByCall: [String: Set<String>] = [:]
    /// The agents the cancellation of the foreground work stops because it
    /// waited for them, each until the client was told of its end.
    private var stoppingAgentIDs = Set<String>()
    private var detachedToolCalls: [DetachedToolCall] = []
    private var backgroundSessions: [BackgroundSession] = []
    /// The terminals of the processes that run in the background, all of them
    /// already reported to the client. No foreground work ever waits for one:
    /// `exec.job` reads or stops a process and returns at once.
    private var backgroundTerminalIDs: [String] = []

    /// The ids of the tool calls that run in the background, all of them
    /// already reported to the client. One the foreground waits for is not in
    /// the background meanwhile, nor is one that stops with it.
    var backgroundToolCallIDs: [String] {
        let foreground = awaitedAgentIDs.union(stoppingAgentIDs)
        return detachedToolCalls.filter { !foreground.contains($0.agentID) }.map(\.id)
    }

    /// The ids of the child sessions that run in the background, by the same
    /// rule.
    var backgroundSessionIDs: [String] {
        let foreground = awaitedAgentIDs.union(stoppingAgentIDs)
        return backgroundSessions.filter { !foreground.contains($0.agentID) }.map(\.id)
    }

    /// The agents the foreground work waits for.
    var awaitedAgentIDs: Set<String> {
        awaitedAgentIDsByCall.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    /// Whether an agent the cancellation stops has not ended yet, as far as the
    /// client was told.
    var isStoppingAgents: Bool { !stoppingAgentIDs.isEmpty }

    /// Whether nothing runs, in the foreground or behind it: the session of an
    /// agent that is quiet is not in the background of its parent.
    var isQuiet: Bool {
        foregroundWork == nil && detachedToolCalls.isEmpty && backgroundSessions.isEmpty
            && backgroundTerminalIDs.isEmpty
    }

    // MARK: - Foreground

    /// Starts the foreground work `work`. `false` when other work still runs:
    /// its end must be reported first.
    mutating func begin(_ work: UUID) -> Bool {
        guard foregroundWork == nil else { return false }
        foregroundWork = work
        lastStop = nil
        expectsTurn = false
        return true
    }

    /// Records that the client is shown a message now, and that a turn follows
    /// it. While no foreground work runs, the next state it is owed is the
    /// `running` of that turn, or of any other that comes first: an `idle` with
    /// a new background list would read as the end of the turn.
    mutating func expectTurn() {
        expectsTurn = foregroundWork == nil
    }

    /// Records that the turn of ``expectTurn()`` does not come, because of
    /// `stop`, and returns the snapshots the client is owed for its message: a
    /// whole interval, or none when other work started since.
    mutating func giveUpExpectedTurn(_ stop: Stop) -> [JSONValue] {
        guard expectsTurn else { return [] }
        expectsTurn = false
        return handleAtOnce(stop)
    }

    /// Records that the foreground work was cancelled, and returns it. It runs
    /// until ``end(_:_:)``, and its state does not change meanwhile.
    mutating func cancel() -> UUID? {
        isCancelled = foregroundWork != nil
        return foregroundWork
    }

    /// Takes the agents the foreground work waits for, which its cancellation
    /// covers: before ``cancel()``, in the same step. None once the work was
    /// cancelled, because it waits for nobody any more. They do not go to the
    /// background until ``didStopAgent(_:)``.
    mutating func takeAwaitedAgents() -> Set<String> {
        guard foregroundWork != nil, !isCancelled else { return [] }
        stoppingAgentIDs.formUnion(awaitedAgentIDs)
        return awaitedAgentIDs
    }

    /// Records that the client was told of the end of the agent, or that it can
    /// hear nothing more of it. `false` when the background list stays the same.
    mutating func didStopAgent(_ agentID: String) -> Bool {
        updatingBackground { $0.stoppingAgentIDs.remove(agentID) }
    }

    /// Ends `work`; work that was cancelled ends `cancelled`, whatever it
    /// failed with while it wound down. `false` when it is not the one that
    /// runs.
    mutating func end(_ work: UUID, _ stop: Stop) -> Bool {
        guard foregroundWork == work else { return false }
        lastStop = isCancelled ? .cancelled : stop
        foregroundWork = nil
        isCancelled = false
        isBlockedOnUser = false
        callsAwaitingPermission.removeAll()
        refusedCalls.removeAll()
        awaitedAgentIDsByCall.removeAll()
        return true
    }

    /// Handles something that is over at once, such as a message for a
    /// sub-agent, and returns the snapshots the client is owed for it: a whole
    /// interval, `running` and then `idle`, or none while foreground work runs
    /// or is about to, which it is then part of.
    mutating func handleAtOnce(_ stop: Stop = .reason("end_turn")) -> [JSONValue] {
        let work = UUID()
        guard !expectsTurn, begin(work) else { return [] }
        let running = update
        _ = end(work, stop)
        return [running, update]
    }

    // MARK: - Waiting for the user

    /// Records that the call `toolCallID` of the foreground work is about to
    /// ask a permission.
    mutating func willAskPermission(toolCallID: String) {
        guard foregroundWork != nil else { return }
        callsAwaitingPermission.append(toolCallID)
    }

    /// Records that a permission request of the call `toolCallID` ended.
    mutating func didAskPermission(toolCallID: String, isAllowed: Bool) {
        guard let index = callsAwaitingPermission.firstIndex(of: toolCallID) else { return }
        callsAwaitingPermission.remove(at: index)
        if isAllowed {
            refusedCalls.remove(toolCallID)
        } else {
            refusedCalls.insert(toolCallID)
        }
    }

    /// Decides again whether the foreground work, whose tool calls
    /// `unfinishedToolCallIDs` are not finished, waits for the user: it does
    /// when a call asks a permission and no other call can go on. `false` when
    /// nothing changed.
    mutating func updateBlock(unfinishedToolCallIDs: [String]) -> Bool {
        guard foregroundWork != nil, !isCancelled else { return false }
        let isBlocked = !callsAwaitingPermission.isEmpty && unfinishedToolCallIDs.allSatisfy { id in
            callsAwaitingPermission.contains(id) || refusedCalls.contains(id)
        }
        guard isBlocked != isBlockedOnUser else { return false }
        isBlockedOnUser = isBlocked
        return true
    }

    // MARK: - Background
    //
    // Every change here is `false` also while a turn is expected: the state that
    // turn starts with has the new list.

    /// Replaces the tool calls that go on without the foreground. `false` when
    /// the background list stays the same.
    mutating func setDetachedToolCalls(_ toolCalls: [DetachedToolCall]) -> Bool {
        updatingBackground { $0.detachedToolCalls = toolCalls }
    }

    /// Replaces the child sessions that are not quiet. `false` when the
    /// background list stays the same.
    mutating func setBackgroundSessions(_ sessions: [BackgroundSession]) -> Bool {
        updatingBackground { $0.backgroundSessions = sessions }
    }

    /// Records the agents the call `toolCallID` of the foreground work waits
    /// for; `nil` when it does not wait any more. Work that was cancelled waits
    /// for nobody new. `false` when the background list stays the same.
    mutating func setAwaitedAgentIDs(_ agentIDs: Set<String>?, by toolCallID: String) -> Bool {
        guard foregroundWork != nil, agentIDs == nil || !isCancelled else { return false }
        return updatingBackground { $0.awaitedAgentIDsByCall[toolCallID] = agentIDs }
    }

    /// Replaces the terminals that run in the background. `false` when the
    /// background list stays the same.
    mutating func setBackgroundTerminalIDs(_ ids: [String]) -> Bool {
        guard ids != backgroundTerminalIDs else { return false }
        backgroundTerminalIDs = ids
        return !expectsTurn
    }

    private mutating func updatingBackground(_ change: (inout Self) -> Void) -> Bool {
        let previousIDs = (backgroundToolCallIDs, backgroundSessionIDs)
        change(&self)
        return !expectsTurn && (backgroundToolCallIDs, backgroundSessionIDs) != previousIDs
    }

    // MARK: - Snapshot

    /// The `state_update` of the activity as it is now. It always carries the
    /// `background` list: an agent that reports background work must.
    var update: JSONValue {
        .object(snapshot.merging(
            ["sessionUpdate": .string("state_update")]
        ) { $1 })
    }

    /// The same snapshot as a value of its own: what the `subagent_update` of a
    /// parent mirrors.
    var snapshot: [String: JSONValue] {
        let toolCalls: [JSONValue] = backgroundToolCallIDs.map { id in
            .object(["type": .string("tool_call"), "toolCallId": .string(id)])
        }
        let sessions: [JSONValue] = backgroundSessionIDs.map { id in
            .object(["type": .string("subagent"), "sessionId": .string(id)])
        }
        let terminals: [JSONValue] = backgroundTerminalIDs.map { id in
            .object(["type": .string("terminal"), "terminalId": .string(id)])
        }
        var fields: [String: JSONValue] = ["background": .array(toolCalls + sessions + terminals)]
        if foregroundWork != nil {
            fields["state"] = .string(isBlockedOnUser ? "requires_action" : "running")
            return fields
        }
        fields["state"] = .string("idle")
        switch lastStop {
        case let .reason(reason):
            fields["stopReason"] = .string(reason)
        case let .error(code, message, data):
            var error: [String: JSONValue] = [
                "code": .number(Double(code)),
                "message": .string(message)
            ]
            error["data"] = data
            fields["stopReason"] = .string("error")
            fields["error"] = .object(error)
        case nil:
            break
        }
        return fields
    }
}
