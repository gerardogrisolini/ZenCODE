//
//  ACPChildSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The child session that shows one delegated agent: what the client was told
/// of it, and what it is doing. ``ACPChildSessions`` keeps the ones of a root
/// session and decides what is written, and where.
struct ACPChildSession: Sendable {
    /// What a snapshot says the agent is, besides what it does.
    private struct Identity: Equatable {
        let name: String
        let profileName: String?
        let isDelegatedCoordinator: Bool
        let taskTitle: String?
        let workingDirectory: URL
        let modelID: String?
        let thinkingSelection: AgentThinkingSelection?
    }

    let id: String
    let agentID: String
    /// The delegated coordinator that created the agent; `nil` when the root
    /// session did.
    let parentAgentID: String?
    /// Whether the agent ends with its turn, because its task attempt or its role
    /// does: cancelling what it does means closing it.
    let endsWithItsTurn: Bool
    /// The directory the agent works in: its tools resolve paths against it.
    private(set) var workingDirectory: URL
    /// The model the agent is configured with, or the one its backend reports.
    private(set) var modelID: String?
    /// Its display name.
    private var modelName: String?
    /// The execution that runs, or the last one that did.
    private(set) var turnRevision: UInt64 = 0
    /// Whether the agent is gone for good.
    private(set) var isClosed = false
    /// Whether no turn answers the messages the agent received since its last
    /// one: it failed for good, or was refused the turn they asked for.
    private(set) var leavesMessagesUnanswered = false
    var activity = ACPSessionActivity()
    var toolCalls = ACPChildToolCalls()
    /// The state an ACP v1 client was told last; `nil` before the first one.
    private(set) var foregroundState: [String: JSONValue]?

    /// What the parent says of the child, as a `subagent_update` that announces
    /// it writes it.
    private(set) var announcement: [String: JSONValue] = [:]
    /// The `config_option_update` with the configuration of the agent.
    private(set) var configuration: JSONValue?
    private var taskTitle: String?
    private var identity: Identity?
    /// The instant of the newest snapshot read.
    private var snapshotDate = Date.distantPast

    init(id: String, snapshot: DirectSubAgentRuntime.AgentSnapshot, workingDirectory: URL) {
        self.id = id
        agentID = snapshot.id
        parentAgentID = snapshot.parentAgentID
        endsWithItsTurn = snapshot.taskID != nil || snapshot.isDelegatedCoordinator
        self.workingDirectory = workingDirectory
    }

    var isRunning: Bool { activity.foregroundWork != nil }

    /// Starts the execution `revision` of the agent. `false` when one runs
    /// already.
    mutating func beginTurn(_ revision: UInt64) -> Bool {
        turnRevision = revision
        toolCalls.beginTurn()
        return activity.begin(UUID())
    }

    /// Ends the execution that runs. `false` when none does.
    mutating func endTurn(_ stop: ACPSessionActivity.Stop) -> Bool {
        guard let work = activity.foregroundWork else { return false }
        return activity.end(work, stop)
    }

    /// Records that an ACP v1 client is told the state as it is now, and returns it:
    /// the one of the foreground, because ACP v1 has no background.
    mutating func tellForegroundState() -> [String: JSONValue] {
        let state = activity.snapshot.filter { $0.key != "background" }
        foregroundState = state
        return state
    }

    // MARK: - What the parent says of it

    /// Reads what `snapshot` says the agent is. Returns the fields that changed
    /// since the last call, all of them the first time, and whether its
    /// configuration did; `nil` when nothing did, and for a snapshot older than
    /// one already read. A working agent makes a snapshot for every step.
    mutating func describe(
        by snapshot: DirectSubAgentRuntime.AgentSnapshot,
        taskTitle: String?,
        modelNames: [String: String]
    ) -> (announcement: [String: JSONValue], configurationDidChange: Bool)? {
        guard snapshot.updatedAt >= snapshotDate else { return nil }
        snapshotDate = snapshot.updatedAt
        // An execution is told to start before it runs: one that is over and never
        // was did not.
        leavesMessagesUnanswered = !snapshot.status.isPending
            && (snapshot.status == .failed && endsWithItsTurn || snapshot.executionRevision > turnRevision)
        workingDirectory = Self.workingDirectory(of: snapshot) ?? workingDirectory
        if let modelID = Self.modelID(of: snapshot), modelID != self.modelID {
            self.modelID = modelID
            modelName = modelNames[modelID]
        }
        self.taskTitle = self.taskTitle ?? taskTitle?.nilIfBlank
        let identity = Identity(
            name: snapshot.name,
            profileName: snapshot.profileName,
            isDelegatedCoordinator: snapshot.isDelegatedCoordinator,
            taskTitle: self.taskTitle,
            workingDirectory: workingDirectory,
            modelID: modelID,
            thinkingSelection: snapshot.thinkingSelection
        )
        // The client was told that the directory was gone, and it may be back.
        let wasMissing = announcement["cwd"] == .null
        let isMissing = wasMissing && !directoryExists
        guard identity != self.identity || wasMissing && !isMissing else { return nil }
        self.identity = identity

        let description = [
            snapshot.profileName?.nilIfBlank,
            snapshot.isDelegatedCoordinator ? "delegated coordinator" : nil,
            self.taskTitle,
        ].compactMap { $0 }.joined(separator: " — ")
        var fields: [String: JSONValue] = [
            "title": .string(snapshot.name.nilIfBlank ?? agentID),
            "cwd": isMissing ? .null : .string(workingDirectory.path),
            // An agent works in one directory: the ones the client added to the
            // root session are not its own.
            "additionalDirectories": .array([]),
            "capabilities": Self.capabilities(isClosed: isClosed),
        ]
        fields["description"] = description.nilIfBlank.map(JSONValue.string)
        let changes = fields.filter { announcement[$0.key] != $0.value }
        announcement = fields

        let configuration = configuration(thinkingSelection: snapshot.thinkingSelection)
        defer { self.configuration = configuration ?? self.configuration }
        return (changes, configuration != nil && configuration != self.configuration)
    }

    /// Records that the agent is gone for good, and returns the fields that
    /// change with it: the client can cancel nothing more.
    mutating func close() -> [String: JSONValue] {
        isClosed = true
        let changes = ["capabilities": Self.capabilities(isClosed: true)]
        announcement.merge(changes) { $1 }
        return changes
    }

    /// What the client can send for the child: a `session/cancel` as long as its
    /// agent is there, whether or not it is working.
    private static func capabilities(isClosed: Bool) -> JSONValue {
        .object(isClosed ? [:] : ["cancel": .object([:])])
    }

    /// Records that a client that resumes the root is told the announcement as it
    /// is now, and returns it: a directory that is gone is not where the agent
    /// works any more, and `null` says so.
    mutating func tellCurrentAnnouncement() -> [String: JSONValue] {
        announcement["cwd"] = directoryExists ? .string(workingDirectory.path) : .null
        return announcement
    }

    private var directoryExists: Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: workingDirectory.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    /// The directory the child reports; `nil` for one that is not known, or not
    /// absolute, as the client needs it.
    static func workingDirectory(of snapshot: DirectSubAgentRuntime.AgentSnapshot) -> URL? {
        snapshot.workingDirectory.flatMap { $0.path.hasPrefix("/") ? $0 : nil }
    }

    static func modelID(of snapshot: DirectSubAgentRuntime.AgentSnapshot) -> String? {
        snapshot.configuredModelID?.nilIfBlank ?? snapshot.modelID?.nilIfBlank
    }

    /// The configuration of an agent, whose options the client cannot change:
    /// each has its current value alone. In the v1 shape, as every other update
    /// (``ACPV2SessionUpdateEncoder``).
    private func configuration(thinkingSelection: AgentThinkingSelection?) -> JSONValue? {
        func option(_ id: String, name: String, category: String, value: String, title: String) -> JSONValue {
            .object([
                "id": .string(id),
                "name": .string(name),
                "category": .string(category),
                "type": .string("select"),
                "currentValue": .string(value),
                "options": .array([.object(["value": .string(value), "name": .string(title)])]),
            ])
        }
        var options: [JSONValue] = []
        if let modelID {
            options.append(option(
                "model", name: "Model", category: "model", value: modelID, title: modelName ?? modelID
            ))
        }
        if let thinkingSelection {
            options.append(option(
                "thinking", name: "Thinking", category: "thought_level",
                value: thinkingSelection.rawValue, title: thinkingSelection.displayTitle
            ))
        }
        guard !options.isEmpty else { return nil }
        return .object(["sessionUpdate": .string("config_option_update"), "configOptions": .array(options)])
    }

    // MARK: - Wire

    /// The `subagent_update` that gives the child `id` the fields `fields`.
    static func update(of id: String, _ fields: [String: JSONValue]) -> JSONValue {
        .object(fields.merging([
            "sessionUpdate": .string("subagent_update"),
            "sessionId": .string(id),
        ]) { $1 })
    }

    /// A `session_message`: `nil` leaves out a participant nobody can name.
    static func message(id: String, from senderID: String?, to recipientID: String?, text: String) -> JSONValue {
        var fields: [String: JSONValue] = [
            "sessionUpdate": .string("session_message"),
            "messageId": .string(id),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
        ]
        fields["senderSessionId"] = senderID.map(JSONValue.string)
        fields["recipientSessionId"] = recipientID.map(JSONValue.string)
        return .object(fields)
    }

    static func toolCallUpdate(_ id: String, status: String) -> JSONValue {
        .object([
            "sessionUpdate": .string("tool_call_update"),
            "toolCallId": .string(id),
            "status": .string(status),
        ])
    }
}
