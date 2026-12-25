//
//  ACPSubAgentRowPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  One row per execution of a sub-agent: a `tool_call` updated in place until
//  its final state, with the agent's activity (tools, comments, shared-chat
//  messages) and its result as content.
//
//  ACP has no sub-agent contract, so a sub-agent's work is a standard tool
//  call of the session that owns the agent, the same for every client. Its id
//  is `acp:work:<agent>:<execution revision>`: an agent woken up by a message
//  runs another execution, which is another row. The runtime's snapshots
//  (`DirectSubAgentRuntime.AgentSnapshot`) say which executions exist and in
//  which state they are, the tool events and the shared chat fill them.
//
//  The projection only decides what the client is owed. The bridge writes it,
//  one update at a time (see `ACPSubAgentObserver.swift`).
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The sub-agent rows of one session incarnation, with the updates that go
/// with them: the delegated agents' own tool calls and the messages that find
/// no row. Presentation state only: nothing of it is persisted.
struct ACPSubAgentRowPresentation: Sendable {
    enum Status: String, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed
        case failed

        var isFinal: Bool { self == .completed || self == .failed }
    }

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

    private struct Row: Sendable {
        let id: String
        let agentID: String
        let revision: UInt64
        let title: String
        var status: Status
        var activity = ACPSubAgentActivity()
        /// The final output or the error, once the execution is over.
        var outcome: String?
        /// Whether the client received the row's `tool_call`.
        var isAnnounced = false
        /// Whether the client is owed an update.
        var hasChanges = true
        /// Whether the final state was taken to be written: nothing is added
        /// to the row any more.
        var isSealed = false

        /// The row's update: the whole content, because ACP replaces it, and
        /// what never changes of the row when `describesRow`.
        func update(describesRow: Bool) -> JSONValue {
            var fields: [String: JSONValue] = [
                "sessionUpdate": .string(isAnnounced ? "tool_call_update" : "tool_call"),
                "toolCallId": .string(id),
                "status": .string(status.rawValue),
                "content": .array([activity.text, outcome].compactMap { $0?.nilIfBlank }.map { text in
                    .object([
                        "type": .string("content"),
                        "content": .object(["type": .string("text"), "text": .string(text)])
                    ])
                })
            ]
            if describesRow {
                fields["title"] = .string(title)
                fields["kind"] = .string(ACPToolKind.other.rawValue)
            }
            return .object(fields)
        }

        /// Gives the row its final state. `false` when it already had one.
        mutating func close(as status: Status, outcome: String?) -> Bool {
            guard !self.status.isFinal else { return false }
            self.status = status
            self.outcome = outcome ?? (status == .failed ? "Interrupted." : nil)
            hasChanges = true
            return true
        }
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
        /// The message on its own, for when no row opens.
        let update: JSONValue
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
    /// agent is gone, and an execution can be queued (one that is no longer
    /// queued, and did not start, never ran).
    mutating func apply(
        _ snapshots: [DirectSubAgentRuntime.AgentSnapshot],
        taskTitles: [String: String] = [:],
        isComplete: Bool
    ) -> [String] {
        var interruptedAgentIDs: [String] = []
        for snapshot in snapshots.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
            if agents[snapshot.id]?.taskTitle == nil, let title = snapshot.taskID.flatMap({ taskTitles[$0] }) {
                agents[snapshot.id, default: Agent()].taskTitle = title
            }
            openRows(of: snapshot, isComplete: isComplete)
            if updateRows(of: snapshot, isComplete: isComplete) {
                interruptedAgentIDs.append(snapshot.id)
            }
            if snapshot.status == .closed {
                releaseWaitingMessages(for: [snapshot.id])
            }
        }
        if isComplete {
            let agentIDs = Set(snapshots.map(\.id))
            let goneAgentIDs = observedAgentIDs.subtracting(agentIDs)
            observedAgentIDs = agentIDs
            for index in rows.indices where goneAgentIDs.contains(rows[index].agentID) {
                if rows[index].close(as: .failed, outcome: nil) {
                    interruptedAgentIDs.append(rows[index].agentID)
                }
            }
            releaseWaitingMessages(for: goneAgentIDs)
        }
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

    private mutating func openRows(of snapshot: DirectSubAgentRuntime.AgentSnapshot, isComplete: Bool) {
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

    /// Puts `message` where the client reads it: in the row of the agent that
    /// sent it, otherwise in the rows of the agents that receive it (the next
    /// row of one that is not running). `update` is the message on its own,
    /// written when the operator receives it or when no row shows it.
    /// `agentIDs` are the agents that can still run.
    mutating func place(
        _ message: AgentSharedChat.Message,
        text: String,
        update: JSONValue,
        agentIDs: Set<String>
    ) {
        var isShown = message.recipientIDs.contains(where: AgentSharedChat.isOperatorIdentifier)
        if isShown {
            enqueue(update)
        }
        var waitingAgentIDs = Set<String>()
        if message.sender.kind == .agent {
            if let index = openRowIndex(of: message.sender.id) {
                add(text, toRowAt: index)
                isShown = true
            }
        } else {
            for agentID in message.recipientIDs {
                if let index = openRowIndex(of: agentID), !rows[index].status.isFinal {
                    add(text, toRowAt: index)
                    isShown = true
                } else if agentIDs.contains(agentID) {
                    waitingAgentIDs.insert(agentID)
                }
            }
        }
        if !waitingAgentIDs.isEmpty {
            waitingMessages.append(
                WaitingMessage(text: text, update: update, agentIDs: waitingAgentIDs, isShown: isShown)
            )
        } else if !isShown {
            enqueue(update)
        }
    }

    var hasWaitingMessages: Bool { !waitingMessages.isEmpty }

    /// Stops waiting for a row of every agent but `agentIDs`: a message no
    /// other row shows is written on its own.
    mutating func releaseWaitingMessages(except agentIDs: Set<String>) {
        let waitingAgentIDs = waitingMessages.reduce(into: Set<String>()) { $0.formUnion($1.agentIDs) }
        releaseWaitingMessages(for: waitingAgentIDs.subtracting(agentIDs))
    }

    private mutating func releaseWaitingMessages(for agentIDs: Set<String>) {
        guard !agentIDs.isEmpty, !waitingMessages.isEmpty else { return }
        for index in waitingMessages.indices {
            waitingMessages[index].agentIDs.subtract(agentIDs)
        }
        for message in waitingMessages where message.agentIDs.isEmpty && !message.isShown {
            enqueue(message.update)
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

    private mutating func add(_ text: String, toRowAt index: Int) {
        rows[index].activity.addText(text)
        rows[index].hasChanges = true
    }

    /// The newest row of the agent that still takes activity.
    private func openRowIndex(of agentID: String) -> Int? {
        rows.lastIndex { $0.agentID == agentID && !$0.isSealed }
    }

    // MARK: - Writing

    /// Adds an update that is no row's: a message, or a tool call of the
    /// delegated agent `agentID`.
    mutating func enqueue(_ update: JSONValue, agentID: String? = nil) {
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
