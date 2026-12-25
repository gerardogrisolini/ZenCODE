//
//  ACPChildSessions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The delegated agents of a root session as its client knows them: each is a
/// child session, of the root or of the delegated coordinator that created it.
///
/// A value of the root's incarnation. It writes nothing: every change adds the
/// messages the client is owed to one queue, in the order they must be read,
/// and the one writer of the session's sub-agents takes them from there (see
/// `ZenCODEACPBridge+ChildSessions.swift`). What the queue guarantees:
///
/// - a child is announced, after its parent, before anything that names it;
/// - what made a turn start comes before its `running`, and its text and its
///   calls come before its `idle`;
/// - a state of a child is followed at once by its mirror in the parent, and by
///   the state of the parent when that lists it, before any later state;
/// - the client can cancel what a child does until its agent is gone.
///
/// ACP v1 has less to say: no `state_update`, so the parent alone tells what a
/// child does, and only in the foreground; and no call ends `cancelled`.
struct ACPChildSessions: Sendable {
    /// One thing the writer does for the client.
    enum Message: Sendable, Equatable {
        case update(JSONValue, sessionID: String)
        /// The text the session streams is over: what comes next is another
        /// message.
        case endText(sessionID: String)
        /// The requests of the session the client has not answered are
        /// cancelled; `forGood` when it can ask nothing more.
        case withdrawRequests(sessionID: String, forGood: Bool)
        /// Nothing more is told of the session, not even to a client that asks
        /// for the history.
        case forget(sessionID: String)
    }

    /// How many agents that are gone keep their session: a client that asks for
    /// the history hears of the last ones.
    static let maximumClosedSessions = 256

    /// How a turn ended that was not told to: its backend went away, or its agent
    /// is at the next one.
    private static let interruption = ACPSessionActivity.Stop.error(code: -32603, message: "Interrupted.", data: nil)

    let rootSessionID: String
    private let protocolVersion: ACPProtocolVersion
    private(set) var children: [String: ACPChildSession] = [:]
    /// The agents with a child session in the order they were created: a parent
    /// comes before its children.
    private(set) var agentIDs: [String] = []
    /// The agents that stay in the rows of the root session as long as they
    /// live: their parent or their directory is not known, or they were over
    /// before the client could hear of them. And the ones whose session is
    /// forgotten.
    private var unexposedAgentIDs = Set<String>()
    /// The ones of those that are over.
    private var goneAgentIDs = Set<String>()
    /// The agents of the latest complete snapshot: one that is not in the next
    /// one is gone.
    private var observedAgentIDs = Set<String>()
    /// The agents that are gone and still have a child session, the first to go
    /// first.
    private(set) var closedAgentIDs: [String] = []
    private var messages: [Message] = []

    init(rootSessionID: String, protocolVersion: ACPProtocolVersion = .v2) {
        self.rootSessionID = rootSessionID
        self.protocolVersion = protocolVersion
    }

    // MARK: - Reading

    /// The child session of each agent that has one, by agent id.
    var sessionIDs: [String: String] { children.mapValues(\.id) }

    /// The child session of the agent; `nil` when the client is told of the
    /// agent in the rows of the root session, or not yet.
    func sessionID(ofAgent agentID: String) -> String? {
        children[agentID]?.id
    }

    /// Whether the agent is gone for good; its session, if it has one, stays with
    /// what it shows.
    func isClosed(agentID: String) -> Bool {
        children[agentID]?.isClosed ?? goneAgentIDs.contains(agentID)
    }

    /// The id the client knows the call `callID` of the agent by, while it is not
    /// final.
    func openToolCallID(of callID: String, agentID: String) -> String? {
        children[agentID]?.toolCalls.openID(of: callID)
    }

    /// Whether the agent ends with its turn; `nil` when the client can cancel
    /// nothing of it, because it has no child session or is gone.
    func endsWithItsTurn(agentID: String) -> Bool? {
        children[agentID].flatMap { $0.isClosed ? nil : $0.endsWithItsTurn }
    }

    /// Whether `revision` is the execution the child session of the agent shows:
    /// the one that runs, or the last one that did.
    func shows(_ revision: UInt64, ofAgent agentID: String) -> Bool {
        children[agentID]?.turnRevision == revision
    }

    /// Whether the client was told of the end of the execution `revision` of the
    /// agent, or can hear nothing more of it.
    func hasEnded(_ revision: UInt64, ofAgent agentID: String) -> Bool {
        guard let child = children[agentID], !child.isClosed else { return true }
        return child.turnRevision > revision || child.turnRevision == revision && !child.isRunning
    }

    /// The execution each child session shows running, by agent id.
    var runningRevisions: [String: UInt64] {
        children.compactMapValues { $0.isRunning ? $0.turnRevision : nil }
    }

    func workingDirectory(ofAgent agentID: String) -> URL? {
        children[agentID]?.workingDirectory
    }

    func modelID(ofSession sessionID: String) -> String? {
        ACPChildSessionID.parse(sessionID).flatMap { children[$0.agentID]?.modelID }
    }

    /// Whether it is decided where the client is told of the agent.
    func knows(_ agentID: String) -> Bool {
        children[agentID] != nil || unexposedAgentIDs.contains(agentID)
    }

    /// The model of `snapshot`, when its agent has a child session that does not
    /// say it yet, or is about to get one.
    func unnamedModelID(of snapshot: DirectSubAgentRuntime.AgentSnapshot) -> String? {
        guard !unexposedAgentIDs.contains(snapshot.id), let modelID = ACPChildSession.modelID(of: snapshot),
              children[snapshot.id]?.modelID != modelID else { return nil }
        return modelID
    }

    /// Whether `snapshots` announces an agent that works on a task.
    func needsTaskTitles(for snapshots: [DirectSubAgentRuntime.AgentSnapshot]) -> Bool {
        snapshots.contains { $0.taskID != nil && !knows($0.id) }
    }

    /// The children of the root that run in the background, all of them already
    /// announced.
    var backgroundSessions: [ACPSessionActivity.BackgroundSession] { backgroundSessions(of: nil) }

    private func backgroundSessions(of parentAgentID: String?) -> [ACPSessionActivity.BackgroundSession] {
        agentIDs.compactMap { children[$0] }
            .filter { $0.parentAgentID == parentAgentID && !$0.activity.isQuiet }
            .map { .init(id: $0.id, agentID: $0.agentID) }
    }

    func parentSessionID(of child: ACPChildSession) -> String {
        child.parentAgentID.flatMap { children[$0]?.id } ?? rootSessionID
    }

    // MARK: - Writing

    var hasMessages: Bool { !messages.isEmpty }

    mutating func takeMessages() -> [Message] {
        defer { messages.removeAll() }
        return messages
    }

    mutating func write(_ update: JSONValue, to sessionID: String) {
        messages.append(.update(update, sessionID: sessionID))
    }

    /// Reports the state of the child, then its mirror in the parent, and then
    /// the parent's own when its background changed with it.
    private mutating func reportState(of agentID: String) {
        guard protocolVersion == .v2 else {
            if let state = children[agentID]?.tellForegroundState(), let child = children[agentID] {
                write(ACPChildSession.update(of: child.id, ["state": .object(state)]), to: parentSessionID(of: child))
            }
            return
        }
        guard let child = children[agentID] else { return }
        write(child.activity.update, to: child.id)
        write(ACPChildSession.update(of: child.id, ["state": .object(child.activity.snapshot)]),
              to: parentSessionID(of: child))
        guard let parentAgentID = child.parentAgentID else { return }
        let sessions = backgroundSessions(of: parentAgentID)
        if children[parentAgentID]?.activity.setBackgroundSessions(sessions) == true {
            reportState(of: parentAgentID)
        }
    }

    /// Announces the child again as it is now, with `state` if any, and says how
    /// its agent is configured.
    mutating func announceAgain(_ agentID: String, state: [String: JSONValue]? = nil) {
        guard var fields = children[agentID]?.tellCurrentAnnouncement(), let child = children[agentID] else { return }
        fields["state"] = state.map(JSONValue.object)
        write(ACPChildSession.update(of: child.id, fields), to: parentSessionID(of: child))
        if let configuration = child.configuration {
            write(configuration, to: child.id)
        }
    }

    // MARK: - Snapshots

    /// Tells that the next complete snapshot comes from another backend: the
    /// agents it does not have are gone, also the ones no complete snapshot of
    /// the previous one had.
    mutating func sourceDidChange() {
        observedAgentIDs.formUnion(agentIDs)
    }

    /// Announces the agents of `snapshots` that are new, reports what changed of
    /// the others, and ends the turns the snapshots say are over.
    ///
    /// Where an agent is shown is decided by the first snapshot that has it, for
    /// good. Nothing is guessed: an agent whose parent or directory is not known
    /// is not announced at all. `isComplete` tells that `snapshots` is the next
    /// element of the runtime's ordered stream: only then a missing agent is
    /// gone, besides `goneAgentIDs`, which the caller knows to be. One that was not
    /// closed first was interrupted: its backend shut down.
    mutating func apply(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        goneAgentIDs: Set<String> = [],
        taskTitles: [String: String] = [:],
        modelNames: [String: String] = [:],
        isComplete: Bool
    ) {
        for snapshot in snapshots.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
            if !knows(snapshot.id) {
                register(snapshot)
            }
            guard children[snapshot.id] != nil else { continue }
            describe(snapshot, taskTitle: snapshot.taskID.flatMap { taskTitles[$0] }, modelNames: modelNames)
            endTurn(accordingTo: snapshot)
        }
        for agentID in agentIDs where goneAgentIDs.contains(agentID) {
            close(agentID, stop: Self.interruption)
        }
        guard isComplete else { return }
        let presentAgentIDs = Set(snapshots.map(\.id))
        for agentID in agentIDs where observedAgentIDs.contains(agentID) && !presentAgentIDs.contains(agentID) {
            close(agentID, stop: Self.interruption)
        }
        observedAgentIDs = presentAgentIDs
        forgetOldestClosed()
    }

    private mutating func register(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) {
        guard snapshot.status != .closed,
              let workingDirectory = ACPChildSession.workingDirectory(of: snapshot),
              snapshot.parentAgentID.map({ children[$0] != nil }) ?? true else {
            unexposedAgentIDs.insert(snapshot.id)
            if snapshot.status == .closed { goneAgentIDs.insert(snapshot.id) }
            return
        }
        agentIDs.append(snapshot.id)
        children[snapshot.id] = ACPChildSession(
            id: ACPChildSessionID.make(rootSessionID: rootSessionID, agentID: snapshot.id),
            snapshot: snapshot,
            workingDirectory: workingDirectory
        )
    }

    private mutating func describe(
        _ snapshot: DirectSubAgentRuntime.AgentSnapshot,
        taskTitle: String?,
        modelNames: [String: String]
    ) {
        guard let changes = children[snapshot.id]?.describe(
            by: snapshot, taskTitle: taskTitle, modelNames: modelNames
        ), let child = children[snapshot.id] else { return }
        if !changes.announcement.isEmpty {
            write(ACPChildSession.update(of: child.id, changes.announcement), to: parentSessionID(of: child))
        }
        if changes.configurationDidChange, let configuration = child.configuration {
            write(configuration, to: child.id)
        }
    }

    /// Ends the turn that runs when `snapshot` leaves no doubt that it is over:
    /// the runtime tells nothing more of a closed agent, and the end of a turn
    /// can be read before it is told. An idle or queued agent alone proves
    /// nothing: a turn that was cancelled, or that failed, leaves one when more
    /// work was sent to it. Of an agent that runs the next turn only that is known:
    /// this one is over, and did not complete.
    private mutating func endTurn(accordingTo snapshot: DirectSubAgentRuntime.AgentSnapshot) {
        guard let child = children[snapshot.id] else { return }
        if child.isRunning {
            let isLatestTurn = snapshot.executionRevision == child.turnRevision
            if snapshot.completedExecutionRevision >= child.turnRevision {
                endTurn(of: snapshot.id, .completed)
            } else if isLatestTurn, snapshot.status == .failed {
                endTurn(of: snapshot.id, .failed(snapshot.latestError ?? ""))
            } else if isLatestTurn, snapshot.status == .idle,
                      snapshot.latestError == DirectSubAgentRuntime.turnCancelledText {
                endTurn(of: snapshot.id, .cancelled)
            } else if snapshot.executionRevision > child.turnRevision {
                endTurn(of: snapshot.id, stop: Self.interruption)
            }
        }
        if snapshot.status == .closed {
            close(snapshot.id, stop: .cancelled)
        }
    }

    /// Ends the child for good: the turn that runs stops for `stop`.
    private mutating func close(_ agentID: String, stop: ACPSessionActivity.Stop) {
        guard let child = children[agentID], !child.isClosed,
              let changes = children[agentID]?.close() else { return }
        closedAgentIDs.append(agentID)
        messages.append(.withdrawRequests(sessionID: child.id, forGood: true))
        endTurn(of: agentID, stop: stop)
        write(ACPChildSession.update(of: child.id, changes), to: parentSessionID(of: child))
    }

    /// Keeps the last ``maximumClosedSessions`` agents that are gone. One whose
    /// processes still run, or whose own agents have a session, stays.
    private mutating func forgetOldestClosed() {
        while closedAgentIDs.count > Self.maximumClosedSessions,
              let index = closedAgentIDs.firstIndex(where: { agentID in
                  children[agentID]?.activity.isQuiet == true
                      && !children.values.contains { $0.parentAgentID == agentID }
              }) {
            let agentID = closedAgentIDs.remove(at: index)
            agentIDs.removeAll { $0 == agentID }
            unexposedAgentIDs.insert(agentID)
            goneAgentIDs.insert(agentID)
            if let child = children.removeValue(forKey: agentID) {
                messages.append(.forget(sessionID: child.id))
            }
        }
    }

    // MARK: - Turns

    /// Starts the execution `revision` of the agent, after what it answers:
    /// `prompt`, but for the live messages, which are placed by
    /// ``receive(_:id:from:agentID:)``.
    mutating func beginTurn(
        of agentID: String,
        revision: UInt64,
        prompt: DirectSubAgentStreamEvent.TurnPrompt,
        messageID: String
    ) {
        guard let child = children[agentID], !child.isClosed else { return }
        switch prompt {
        case let .assignment(text):
            receive(text, id: messageID, from: parentSessionID(of: child), agentID: agentID)
        case let .direct(text):
            receive(text, id: messageID, from: nil, agentID: agentID)
        case .sharedChat:
            break
        }
        if children[agentID]?.beginTurn(revision) == true {
            reportState(of: agentID)
        }
    }

    /// Ends the turn of the agent; nothing when it is over already.
    mutating func endTurn(of agentID: String, _ outcome: DirectSubAgentStreamEvent.Outcome) {
        let stop: ACPSessionActivity.Stop = switch outcome {
        case .completed: .reason("end_turn")
        case let .failed(message): .error(code: -32603, message: message, data: nil)
        case .cancelled: .cancelled
        }
        endTurn(of: agentID, stop: stop)
    }

    /// Everything the turn owes comes before its end: its requests are
    /// withdrawn, its text is over, and the calls it leaves open are final.
    private mutating func endTurn(of agentID: String, stop: ACPSessionActivity.Stop) {
        guard let child = children[agentID], child.isRunning else { return }
        messages.append(.withdrawRequests(sessionID: child.id, forGood: false))
        messages.append(.endText(sessionID: child.id))
        let isCancelled = if case .error = stop { false } else { protocolVersion == .v2 }
        for id in children[agentID]?.toolCalls.finishAll() ?? [] {
            write(ACPChildSession.toolCallUpdate(id, status: isCancelled ? "cancelled" : "failed"), to: child.id)
        }
        if children[agentID]?.endTurn(stop) == true {
            reportState(of: agentID)
        }
    }

    /// Adds an update of the turn the agent runs: its text, or its usage.
    /// Dropped when none runs.
    mutating func present(_ update: JSONValue, ofTurnOf agentID: String) {
        guard let child = children[agentID], child.isRunning else { return }
        write(update, to: child.id)
    }

    // MARK: - Messages

    /// Puts the message `id` in the session of the agent that receives it.
    /// `senderID` is the session it comes from, when that is known.
    mutating func receive(_ text: String, id: String, from senderID: String?, agentID: String) {
        guard let child = children[agentID] else { return }
        write(ACPChildSession.message(id: id, from: senderID, to: child.id, text: text), to: child.id)
    }

    /// Puts the message `id` of the agent in the root session, which receives
    /// it.
    mutating func send(_ text: String, id: String, agentID: String) {
        guard let child = children[agentID] else { return }
        write(ACPChildSession.message(id: id, from: child.id, to: rootSessionID, text: text), to: rootSessionID)
    }

    // MARK: - Tool calls

    /// Presents the start of the call `callID` of the turn, as `creation`
    /// describes it with the id it is given. `awaitedAgentIDs` are the agents it
    /// waits for, which are not in the background meanwhile.
    mutating func startToolCall(
        _ callID: String,
        agentID: String,
        awaiting awaitedAgentIDs: Set<String>? = nil,
        creation: (_ id: String) -> JSONValue
    ) {
        guard let child = children[agentID], child.isRunning,
              let id = children[agentID]?.toolCalls.start(callID) else { return }
        write(creation(id), to: child.id)
        updateTurn(of: agentID) { child in
            child.activity.setAwaitedAgentIDs(awaitedAgentIDs, by: id)
        }
    }

    /// Presents the end of the call `callID`, after its `creation` when the
    /// client has not heard of it. Nothing for a call that is final already.
    mutating func completeToolCall(
        _ callID: String,
        agentID: String,
        creation: (_ id: String) -> JSONValue,
        completion: (_ id: String) -> JSONValue
    ) {
        guard let child = children[agentID], child.isRunning,
              let call = children[agentID]?.toolCalls.finish(callID) else { return }
        if call.isNew {
            write(creation(call.id), to: child.id)
        }
        write(completion(call.id), to: child.id)
        updateTurn(of: agentID) { child in
            child.activity.setAwaitedAgentIDs(nil, by: call.id)
        }
    }

    /// Applies `change` to the child, decides again whether its turn waits for
    /// the user, and reports the state when either changed it.
    private mutating func updateTurn(of agentID: String, _ change: (inout ACPChildSession) -> Bool) {
        guard var child = children[agentID] else { return }
        let didChange = change(&child)
        let didChangeBlock = child.activity.updateBlock(unfinishedToolCallIDs: child.toolCalls.openIDs)
        children[agentID] = child
        if didChange || didChangeBlock {
            reportState(of: agentID)
        }
    }

    // MARK: - Permissions

    /// Prepares the client for a permission request of the call `callID` of the
    /// turn: it knows the call, which `creation` describes when it did not, and
    /// that the turn waits for the user when nothing else can go on.
    mutating func willAskPermission(
        for callID: String,
        agentID: String,
        creation: (_ id: String) -> JSONValue
    ) {
        startToolCall(callID, agentID: agentID, creation: creation)
        guard let id = openToolCallID(of: callID, agentID: agentID) else { return }
        updateTurn(of: agentID) { child in
            child.activity.willAskPermission(toolCallID: id)
            return false
        }
    }

    /// Records the end of that request: an allowed call runs, and one that was
    /// not only has to end.
    mutating func didAskPermission(for callID: String, agentID: String, isAllowed: Bool) {
        guard let child = children[agentID], let id = openToolCallID(of: callID, agentID: agentID) else { return }
        if isAllowed {
            write(ACPChildSession.toolCallUpdate(id, status: "in_progress"), to: child.id)
        }
        updateTurn(of: agentID) { child in
            child.activity.didAskPermission(toolCallID: id, isAllowed: isAllowed)
            return false
        }
    }

    // MARK: - Terminals

    /// Adds an update of the terminal of a process the agent started. A process
    /// can outlive the turn, and end after the agent.
    mutating func presentTerminal(_ update: JSONValue, agentID: String) {
        guard let child = children[agentID] else { return }
        write(update, to: child.id)
    }

    /// Replaces the terminals of the processes the agent runs, all of them
    /// already reported.
    mutating func setBackgroundTerminalIDs(_ ids: [String], agentID: String) {
        if children[agentID]?.activity.setBackgroundTerminalIDs(ids) == true {
            reportState(of: agentID)
        }
    }
}
