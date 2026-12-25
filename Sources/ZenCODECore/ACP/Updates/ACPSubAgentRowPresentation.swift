//
//  ACPSubAgentRowPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  One row per execution of a sub-agent: a `tool_call` updated in place until
//  its final state, with the agent's activity (tools, comments, the shared-chat
//  messages it receives) and its result as content.
//
//  ACP has no sub-agent contract, so a sub-agent's work is a standard tool
//  call of the session that owns the agent, the same for every client. Its id
//  is `acp:work:<agent>:<execution revision>`: an agent woken up by a message
//  runs another execution, which is another row. The runtime's snapshots
//  (`DirectSubAgentRuntime.AgentSnapshot`) say which executions exist and in
//  which state they are, the tool events and the shared chat fill them.
//
//  An agent whose work the client reads in a child session (`ACPChildSessions`)
//  has the same rows without the activity: a link to that session, and the
//  result.
//
//  The projection only decides what the client is owed. The bridge writes it,
//  one update at a time (see `ACPSubAgentObserver.swift`).
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The sub-agent rows of one session incarnation, with the updates that go
/// with them: the delegated agents' own tool calls and the messages written on
/// their own. Presentation state only: nothing of it is persisted.
struct ACPSubAgentRowPresentation: Sendable {
    typealias Row = ACPSubAgentRow

    /// An update taken to be written (see ``takeUpdate()``).
    struct PendingUpdate: Sendable {
        fileprivate enum Source {
            /// The row with this id.
            case row(String)
            /// The first of the updates that are no row's; `agentID` is the
            /// agent whose tool call it describes.
            case own(agentID: String?)
            /// A call the client already has, reported again.
            case repeated
        }

        let update: JSONValue
        fileprivate let source: Source
    }

    /// An update that is no row's.
    private struct OwnUpdate: Sendable {
        let update: JSONValue
        /// The agent whose tool call it describes, if it is one.
        let agentID: String?
    }

    /// A delegated agent's own tool call the client received and that is not
    /// final, as it was last described.
    private struct OpenCall: Sendable {
        let id: String
        let agentID: String
        var fields: [String: JSONValue]
    }

    private struct Agent: Sendable {
        /// The newest execution that has, or had, a row.
        var latestRevision: UInt64 = 0
        /// The title of the agent's task, once it was found.
        var taskTitle: String?
    }

    /// A message for agents that are not running: the rows their next
    /// executions open show it.
    private struct WaitingMessage: Sendable {
        let text: String
        /// The message on its own, for when no row opens; `nil` for one the
        /// client already shows.
        let update: JSONValue?
        var agentIDs: Set<String>
        var isShown: Bool
    }

    /// The instant the incarnation started: an execution that ended before it
    /// has no row.
    private let startedAt: Date
    /// The rows still owed something, in the order they opened. A row leaves
    /// once its final state is written.
    private var rows: [Row] = []
    private var agents: [String: Agent] = [:]
    /// The agents of the latest complete snapshot: one that is not in the next
    /// one is gone.
    private var observedAgentIDs = Set<String>()
    private var waitingMessages: [WaitingMessage] = []
    /// The updates that are no row's, in order.
    private var ownUpdates: [OwnUpdate] = []
    private var openCalls: [OpenCall] = []
    /// The rows and the calls to report again as they are.
    private var repeatedIDs: [String] = []

    init(startedAt: Date = Date()) {
        self.startedAt = startedAt
    }

    // MARK: - Snapshots

    /// Whether applying `snapshots` opens the row of an agent whose task title
    /// is not known yet.
    func needsTaskTitles(for snapshots: [DirectSubAgentRuntime.AgentSnapshot]) -> Bool {
        snapshots.contains { snapshot in
            let agent = agents[snapshot.id]
            return snapshot.taskID != nil && agent?.taskTitle == nil
                && Self.newestRevision(of: snapshot, isComplete: true) > agent?.latestRevision ?? 0
        }
    }

    /// Tells that the next complete snapshot comes from another backend: the
    /// agents it does not have are gone.
    mutating func sourceDidChange() {
        observedAgentIDs.formUnion(agents.keys)
    }

    /// Opens, updates, and closes the rows of `snapshots`, and returns the
    /// agents whose execution was interrupted or failed.
    ///
    /// The state of an execution only advances, so a snapshot older than one
    /// already applied changes nothing. `isComplete` tells that `snapshots` is
    /// the next element of the runtime's ordered stream: only then a missing
    /// agent is gone, besides `goneAgentIDs`, and an execution can be queued (one
    /// that is no longer queued, and did not start, never ran). `childSessionIDs` are the child
    /// sessions the client was told of, by agent, and `runningRevisions` the
    /// executions they show running: the row of one waits for its end there
    /// (``endRow(ofAgent:revision:outcome:)``), so both are over at once.
    mutating func apply(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        goneAgentIDs: Set<String> = [],
        taskTitles: [String: String] = [:],
        childSessionIDs: [String: String] = [:],
        runningRevisions: [String: UInt64] = [:],
        isComplete: Bool
    ) -> [String] {
        var interruptedAgentIDs: [String] = []
        for snapshot in snapshots.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
            if agents[snapshot.id]?.taskTitle == nil, let title = snapshot.taskID.flatMap({ taskTitles[$0] }) {
                agents[snapshot.id, default: Agent()].taskTitle = title
            }
            openRows(of: snapshot, childSessionID: childSessionIDs[snapshot.id], isComplete: isComplete)
            if updateRows(of: snapshot, runningRevision: runningRevisions[snapshot.id], isComplete: isComplete) {
                interruptedAgentIDs.append(snapshot.id)
            }
            if snapshot.status == .closed {
                releaseWaitingMessages(for: [snapshot.id])
            }
        }
        var goneAgentIDs = goneAgentIDs
        if isComplete {
            let agentIDs = Set(snapshots.map(\.id))
            goneAgentIDs.formUnion(observedAgentIDs.subtracting(agentIDs))
            observedAgentIDs = agentIDs
        }
        for index in rows.indices where goneAgentIDs.contains(rows[index].agentID) {
            if rows[index].close(as: .failed, outcome: nil) {
                interruptedAgentIDs.append(rows[index].agentID)
            }
        }
        releaseWaitingMessages(for: goneAgentIDs)
        return interruptedAgentIDs
    }

    /// The newest execution `snapshot` tells of: the one that runs or ran
    /// last, or the one after it while the agent is queued.
    private static func newestRevision(
        of snapshot: DirectSubAgentRuntime.AgentSnapshot,
        isComplete: Bool
    ) -> UInt64 {
        isComplete && snapshot.status == .queued ? snapshot.executionRevision + 1 : snapshot.executionRevision
    }

    private mutating func openRows(
        of snapshot: DirectSubAgentRuntime.AgentSnapshot,
        childSessionID: String?,
        isComplete: Bool
    ) {
        let latestRevision = agents[snapshot.id]?.latestRevision ?? 0
        let newestRevision = Self.newestRevision(of: snapshot, isComplete: isComplete)
        guard newestRevision > latestRevision else { return }
        agents[snapshot.id, default: Agent()].latestRevision = newestRevision
        guard snapshot.status.isPending || snapshot.updatedAt >= startedAt else { return }

        let title = [snapshot.name.nilIfBlank ?? snapshot.id, agents[snapshot.id]?.taskTitle?.nilIfBlank]
            .compactMap { $0 }
            .joined(separator: " — ")
        // The last completed execution too, when the agent already started
        // another one: its output is still known.
        let revisions = Set([snapshot.completedExecutionRevision, snapshot.executionRevision, newestRevision])
        for revision in revisions.sorted() where revision > latestRevision {
            var row = Row(
                id: "acp:work:\(snapshot.id):\(revision)",
                agentID: snapshot.id,
                revision: revision,
                title: title,
                childSessionID: childSessionID,
                status: revision > snapshot.executionRevision ? .pending : .inProgress
            )
            takeWaitingMessages(for: &row)
            rows.append(row)
        }
    }

    /// Gives the rows of `snapshot`'s agent the state their execution is in.
    /// `true` when one of them failed.
    private mutating func updateRows(
        of snapshot: DirectSubAgentRuntime.AgentSnapshot,
        runningRevision: UInt64?,
        isComplete: Bool
    ) -> Bool {
        let current = snapshot.executionRevision
        let completed = snapshot.completedExecutionRevision
        var didFail = false
        for index in rows.indices where rows[index].agentID == snapshot.id {
            let revision = rows[index].revision
            if revision <= completed {
                // The answer alone: `latestOutput` repeats every comment.
                let output = snapshot.latestContentPreview ?? snapshot.latestOutput
                _ = rows[index].close(as: .completed, outcome: revision == completed ? output : nil)
            } else if revision < current || revision == current && snapshot.status != .running {
                guard revision != runningRevision else { continue }
                let error = revision == current ? snapshot.latestError : nil
                didFail = rows[index].close(as: .failed, outcome: error) || didFail
            } else if revision == current {
                if rows[index].status == .pending {
                    rows[index].status = .inProgress
                    rows[index].hasChanges = true
                }
            } else if isComplete, rows[index].status == .pending, snapshot.status != .queued {
                didFail = rows[index].close(as: .failed, outcome: snapshot.latestError) || didFail
            }
        }
        return didFail
    }

    /// Ends the row of the execution `revision` of the agent, whose child session
    /// told `outcome`. The snapshots may have ended it, with the answer that only
    /// they have.
    mutating func endRow(
        ofAgent agentID: String,
        revision: UInt64,
        outcome: DirectSubAgentStreamEvent.Outcome
    ) {
        guard let index = rows.firstIndex(where: { $0.agentID == agentID && $0.revision == revision }) else { return }
        switch outcome {
        case .completed:
            _ = rows[index].close(as: .completed, outcome: nil)
        case let .failed(message):
            _ = rows[index].close(as: .failed, outcome: message.nilIfBlank)
        case .cancelled:
            _ = rows[index].close(as: .failed, outcome: DirectSubAgentRuntime.turnCancelledText)
        }
    }

    // MARK: - Tools

    /// Whether the call `callID` of the agent is in its activity.
    func hasTool(callID: String, agentID: String) -> Bool {
        rows.contains { $0.agentID == agentID && $0.activity.contains(callID: callID) }
    }

    /// Adds the call to the activity of the agent's execution, after the
    /// comment the agent wrote before it.
    mutating func startTool(callID: String, title: String, commentary: String?, agentID: String) {
        guard let index = openRowIndex(of: agentID) else { return }
        if rows[index].activity.startTool(callID: callID, title: title, commentary: commentary) {
            rows[index].hasChanges = true
        }
    }

    /// Completes the call in its own entry; `failure` is the reason of one
    /// that failed.
    mutating func completeTool(callID: String, title: String, failure: String?, agentID: String) {
        guard let index = rows.lastIndex(where: {
            $0.agentID == agentID && $0.activity.contains(callID: callID)
        }) ?? openRowIndex(of: agentID), !rows[index].isSealed else { return }
        if rows[index].activity.completeTool(callID: callID, title: title, failure: failure) {
            rows[index].hasChanges = true
        }
    }

    // MARK: - Shared chat

    /// Puts `message` where the client reads it. `update` is the message on its
    /// own: the only form of one a sub-agent sent, because a client may keep the
    /// content of a row closed. A message of the coordinator or of the operator
    /// goes into the rows of the agents that receive it (the next row of one
    /// that is not running), and is written on its own when the operator
    /// receives it or when no row shows it. One the client already shows, as the
    /// `user_message` it sent, has no `update`: it only goes into the rows.
    /// `agentIDs` are the agents that can still run, and `recipientIDs` the
    /// recipients to place it for: all of them, unless some read it elsewhere.
    mutating func place(
        _ message: AgentSharedChat.Message,
        text: String,
        update: JSONValue?,
        agentIDs: Set<String>,
        recipientIDs: [String]? = nil
    ) {
        guard message.sender.kind != .agent else {
            enqueue(update)
            return
        }
        let recipientIDs = recipientIDs ?? message.recipientIDs
        var isShown = update == nil
        if recipientIDs.contains(where: AgentSharedChat.isOperatorIdentifier) {
            enqueue(update)
            isShown = true
        }
        var waitingAgentIDs = Set<String>()
        for agentID in recipientIDs {
            if let index = openRowIndex(of: agentID), !rows[index].status.isFinal {
                rows[index].activity.addText(text)
                rows[index].hasChanges = true
                isShown = true
            } else if agentIDs.contains(agentID) {
                waitingAgentIDs.insert(agentID)
            }
        }
        if !waitingAgentIDs.isEmpty {
            waitingMessages.append(
                WaitingMessage(text: text, update: update, agentIDs: waitingAgentIDs, isShown: isShown)
            )
            waitingAgentIDs.forEach { dropUnreadMessages(for: $0) }
        } else if !isShown {
            enqueue(update)
        }
    }

    /// Whether a message waits for a row and is written on its own without one.
    var hasWaitingMessages: Bool { waitingMessages.contains { $0.update != nil } }

    /// Stops waiting for a row of every agent but `agentIDs`: a message no
    /// other row shows is written on its own. One the client already shows goes
    /// on waiting: it wakes the agent up, and only the row it opens is owed.
    mutating func releaseWaitingMessages(except agentIDs: Set<String>) {
        for index in waitingMessages.indices where waitingMessages[index].update != nil {
            waitingMessages[index].agentIDs.formIntersection(agentIDs)
        }
        writeMessagesWithoutRow()
    }

    private mutating func releaseWaitingMessages(for agentIDs: Set<String>) {
        guard !agentIDs.isEmpty, !waitingMessages.isEmpty else { return }
        for index in waitingMessages.indices {
            waitingMessages[index].agentIDs.subtract(agentIDs)
        }
        writeMessagesWithoutRow()
    }

    private mutating func writeMessagesWithoutRow() {
        for message in waitingMessages where message.agentIDs.isEmpty && !message.isShown {
            enqueue(message.update)
        }
        waitingMessages.removeAll { $0.agentIDs.isEmpty }
    }

    /// Of the messages that only wait for the next row of the agent, keeps as
    /// many as its mailbox does: it never reads the ones before them.
    private mutating func dropUnreadMessages(for agentID: String) {
        let indices = waitingMessages.indices.filter {
            waitingMessages[$0].update == nil && waitingMessages[$0].agentIDs.contains(agentID)
        }
        for index in indices.dropLast(AgentSharedChat.maximumMailboxMessages) {
            waitingMessages[index].agentIDs.remove(agentID)
        }
        waitingMessages.removeAll { $0.agentIDs.isEmpty }
    }

    private mutating func takeWaitingMessages(for row: inout Row) {
        for index in waitingMessages.indices where waitingMessages[index].agentIDs.remove(row.agentID) != nil {
            row.activity.addText(waitingMessages[index].text)
            waitingMessages[index].isShown = true
        }
        waitingMessages.removeAll { $0.agentIDs.isEmpty }
    }

    /// The newest row of the agent that still takes activity.
    private func openRowIndex(of agentID: String) -> Int? {
        rows.lastIndex { $0.agentID == agentID && !$0.isSealed }
    }

    // MARK: - Writing

    /// Adds an update that is no row's: a message, or a tool call of the
    /// delegated agent `agentID`. Without an update there is nothing to add.
    mutating func enqueue(_ update: JSONValue?, agentID: String? = nil) {
        guard let update else { return }
        ownUpdates.append(OwnUpdate(update: update, agentID: agentID))
    }

    var hasPendingUpdates: Bool {
        !repeatedIDs.isEmpty || !ownUpdates.isEmpty || rows.contains(where: \.hasChanges)
    }

    /// Takes the next update to write, built from the state as it is now: the
    /// rows first, so a row is there before the calls and the messages that go
    /// with it. The caller writes one update at a time and then calls
    /// ``didWrite(_:delivered:)``.
    mutating func takeUpdate() -> PendingUpdate? {
        if let update = takeRepeatedUpdate() {
            return update
        }
        if let index = rows.firstIndex(where: \.hasChanges) {
            return takeRowUpdate(at: index, describesRow: !rows[index].isAnnounced)
        }
        return ownUpdates.first.map { PendingUpdate(update: $0.update, source: .own(agentID: $0.agentID)) }
    }

    private mutating func takeRowUpdate(at index: Int, describesRow: Bool) -> PendingUpdate {
        rows[index].hasChanges = false
        rows[index].isSealed = rows[index].status.isFinal
        return PendingUpdate(
            update: rows[index].update(describesRow: describesRow),
            source: .row(rows[index].id)
        )
    }

    /// Records that `pending` reached the client, or that it is still owed.
    /// The row of a final state is over: its activity is released.
    mutating func didWrite(_ pending: PendingUpdate, delivered: Bool) {
        switch pending.source {
        case let .own(agentID):
            guard delivered else { return }
            ownUpdates.removeFirst()
            if let agentID {
                recordCall(of: agentID, writtenAs: pending.update)
            }
        case let .row(rowID):
            guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
            if !delivered {
                rows[index].hasChanges = true
            } else if rows[index].isSealed {
                rows.remove(at: index)
            } else {
                rows[index].isAnnounced = true
            }
        case .repeated:
            break
        }
    }

    // MARK: - What the client knows

    /// The rows and the calls the client received and whose final state it
    /// waits for.
    var detachedToolCalls: [ACPSessionActivity.DetachedToolCall] {
        rows.filter(\.isAnnounced).map { .init(id: $0.id, agentID: $0.agentID) }
            + openCalls.map { .init(id: $0.id, agentID: $0.agentID) }
    }

    /// Reports ``detachedToolCalls`` again, each as it is when its turn to be
    /// written comes and with everything that describes it: one that is final
    /// by then is left out.
    mutating func repeatDetachedToolCalls() {
        repeatedIDs = detachedToolCalls.map(\.id)
    }

    private mutating func takeRepeatedUpdate() -> PendingUpdate? {
        while !repeatedIDs.isEmpty {
            let id = repeatedIDs.removeFirst()
            if let index = rows.firstIndex(where: { $0.id == id && $0.isAnnounced }) {
                return takeRowUpdate(at: index, describesRow: true)
            }
            if let call = openCalls.first(where: { $0.id == id }) {
                return PendingUpdate(update: .object(call.fields), source: .repeated)
            }
        }
        return nil
    }

    private mutating func recordCall(of agentID: String, writtenAs update: JSONValue) {
        guard let fields = update.objectValue, let id = fields["toolCallId"]?.acpStringValue else { return }
        let index = openCalls.firstIndex { $0.id == id }
        switch fields["status"]?.acpStringValue {
        case "completed", "failed", "cancelled":
            if let index {
                openCalls.remove(at: index)
            }
        default:
            var call = index.map { openCalls[$0] } ?? OpenCall(id: id, agentID: agentID, fields: [:])
            call.fields.merge(fields) { $1 }
            call.fields["sessionUpdate"] = .string("tool_call_update")
            if let index {
                openCalls[index] = call
            } else {
                openCalls.append(call)
            }
        }
    }
}
