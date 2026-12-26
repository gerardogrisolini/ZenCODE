//
//  ACPV2WireRules.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The rules the whole wire of a connection keeps for the child sessions of a
//  session, whatever the agents, the client, and the runtime did meanwhile.
//  It reads the wire as a client does, one message after the other. What it knows
//  of one session is in `ACPV2SessionView.swift`. ACP v1 keeps the same rules, but
//  for what is in `ACPV2WireRules+V1.swift`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore

/// A message the client sent, and how many it had received by then.
struct ACPV2ClientMessage: Sendable {
    let index: Int
    let method: String?
    /// The id of a request, or of the request of the agent it answers.
    let id: Int?
    let replays: Bool
    /// The child session it is about.
    var childID: String?
    /// The child sessions the turn of the session was waiting for when the agent
    /// read it, a `session/cancel` of the session.
    var awaitedIDs: Set<String> = []
}

struct ACPV2WireRules {
    let rootID: String
    private let version: ACPProtocolVersion
    var sessions: [String: ACPV2SessionView] = [:]
    /// The parent of each child, which never changes.
    private(set) var parents: [String: String] = [:]
    /// The children the client was told of since it last forgot them.
    private var known = Set<String>()
    /// The ones it knew when it asked to resume, until something says that the
    /// agent has read the request: a message can still be on its way.
    var forgotten = Set<String>()
    /// Of those, the ones a resume before the last had it forget already, and
    /// that nothing named since: they are announced again on the way of the last
    /// one too.
    private var forgottenTwice = Set<String>()
    /// The permission requests nobody has answered or withdrawn, by id.
    private var openRequests: [Int: String] = [:]
    /// The sessions that had their marker in the replay in progress.
    private var marked: Set<String>?
    /// The children the replay announced, each owed a marker.
    private var announcedInReplay = Set<String>()
    /// Whether something said that the agent has read the last resume: what came
    /// before can have been on its way.
    var isResumeRead = true
    /// What an ACP v1 client asked last, a `session/load` or a `session/resume`,
    /// until it is answered. `followsAnother` when the client had not heard yet of
    /// every child since the answer before.
    var restore: (id: Int?, isLoad: Bool, followsAnother: Bool)?
    private var isEnded = false
    /// The agents that work, and that the turn the client cancelled was waiting
    /// for: they stop before it ends.
    var stoppingIDs = Set<String>()
    /// The prompts of ACP v1 one of which is that turn, until they are answered.
    var cancelledPromptIDs = Set<Int>()

    private init(rootID: String, version: ACPProtocolVersion) {
        self.rootID = rootID
        self.version = version
    }

    /// Checks `wire`, what the client received, against what it sent. An
    /// `isWhole` wire has its end: nobody waits for an answer any more.
    static func check(
        _ wire: [Data],
        sent: [ACPV2ClientMessage],
        rootID: String,
        version: ACPProtocolVersion = .v2,
        isWhole: Bool
    ) throws {
        var rules = ACPV2WireRules(rootID: rootID, version: version)
        // What is sent for a child is a cancellation, or refused.
        let sent = sent.filter { $0.childID == nil || $0.method == "session/cancel" }
        let answered = Set(sent.filter { $0.method == nil }.compactMap(\.id))
        let resumes = sent.filter { $0.method == "session/resume" || $0.method == "session/load" }
        let closes = Set(sent.filter { $0.method == "session/close" || $0.method == "session/delete" }.compactMap(\.id))
        for (index, data) in wire.enumerated() {
            for message in sent where message.index == index {
                switch message.method {
                case "session/resume", "session/load": rules.resumeWasSent(message)
                case "session/cancel":
                    if let childID = message.childID {
                        rules.cancelWasSent(to: childID)
                    } else {
                        rules.cancelWasSent(whileWaitingFor: message.awaitedIDs)
                    }
                case "session/prompt" where version == .v1:
                    message.id.map { rules.promptWasSent($0) }
                case "session/close", "session/delete":
                    // It ends every agent, after the turn.
                    rules.stoppingIDs = []
                default: break
                }
            }
            let message = try #require(JSONDecoder().decode(JSONValue.self, from: data).objectValue)
            if message["method"] == nil {
                let id = message["id"]?.numberValue.map(Int.init)
                rules.restoreWasAnswered(id)
                if version == .v1 { rules.promptWasAnswered(id) }
                if version == .v2, let resume = resumes.first(where: { $0.id == id }) {
                    message["result"] == nil ? rules.resumeFailed() : rules.resumeWasAnswered(resume)
                }
                if let id, closes.contains(id) {
                    rules.sessionEnded(answered: answered)
                }
                continue
            }
            rules.read(message, answered: answered)
        }
        if isWhole { rules.end(answered: answered) }
    }

    private func end(answered: Set<Int>) {
        guard version == .v2 else {
            if !isEnded { endV1() }
            return
        }
        for (id, sessionID) in openRequests where !answered.contains(id) {
            Issue.record("the request \(id) of \(sessionID) is neither answered nor withdrawn")
        }
        guard !isEnded else { return }
        for (id, session) in sessions where id != rootID {
            #expect(session.mirror == session.state, "the parent of \(id) mirrors its last state")
            #expect(!session.owesClose, "\(id) was cancelled by nobody, and is still open")
        }
    }

    // MARK: - Messages

    private mutating func read(_ message: [String: JSONValue], answered: Set<Int>) {
        let params = message["params"]?.objectValue ?? [:]
        let sessionID = params["sessionId"]?.stringValue
        if version == .v1 { requireV1(message) }
        if message["method"]?.stringValue == "$/cancel_request" {
            _ = params["requestId"]?.numberValue.map { openRequests.removeValue(forKey: Int($0)) }
            return
        }
        guard let sessionID, isOfTree(sessionID) else { return }
        #expect(!isEnded, "nothing follows the end of the session: \(message)")
        requireKnown(sessionID, for: message["method"]?.stringValue ?? "?")
        if message["method"]?.stringValue == "session/request_permission" {
            read(request: message, params, of: sessionID)
        } else if let update = params["update"]?.objectValue {
            read(update, of: sessionID, answered: answered)
        }
    }

    private mutating func read(request message: [String: JSONValue], _ params: [String: JSONValue], of sessionID: String) {
        guard let id = message["id"]?.numberValue.map(Int.init) else { return }
        openRequests[id] = sessionID
        #expect(!isReplaying(sessionID), "nothing is asked while the history of \(sessionID) is on its way")
        let subject = params["subject"]?.objectValue
        let toolCall = subject?["toolCall"] ?? params["toolCall"]
        let call = subject?["toolCallId"] ?? toolCall?.objectValue?["toolCallId"]
        // The tool of an agent that was closed before its turn began can still ask,
        // until its own cancellation reaches it.
        guard let session = sessions[sessionID], sessionID != rootID, session.isActive,
              let call = call?.stringValue else { return }
        #expect(session.openToolCalls.contains(call), "\(call) is shown, and not final, when it asks")
    }

    private mutating func read(_ update: [String: JSONValue], of sessionID: String, answered: Set<Int>) {
        let kind = update["sessionUpdate"]?.stringValue ?? "?"
        let isChild = sessionID != rootID
        if isChild, isReplaying(sessionID) {
            #expect(ACPV2SessionView.historyKinds.contains(kind), "\(kind) of \(sessionID) is no history")
        }
        switch kind {
        case "subagent_update":
            read(announcement: update, of: sessionID, answered: answered)
        case "session_message":
            let sender = update["senderSessionId"]?.stringValue
            let recipient = update["recipientSessionId"]?.stringValue
            [sender, recipient].compactMap(\.self).forEach { requireKnown($0, for: kind) }
            #expect(sender == nil || sender != recipient)
            #expect(sender == sessionID || recipient == sessionID, "a message is of one of its sessions")
            let id = update["messageId"]?.stringValue ?? ""
            #expect(sessions[sessionID, default: .init()].messageIDs.insert(id).inserted || marked != nil)
        case "agent_message_chunk", "agent_thought_chunk", "usage_update":
            guard isChild else { return }
            requireTurn(of: sessionID, for: kind)
            if kind != "usage_update", isConfirmed(sessionID), let last = sessions[sessionID]?.lastStreamedID, last.hasPrefix(kind.dropLast("_chunk".count)) {
                #expect(last.hasSuffix(" \(update["messageId"]?.stringValue ?? "")"), "the text of \(sessionID) is one message until something else comes")
            }
        case "user_message_chunk":
            // Only the history has one on ACP v1.
            isResumeRead = true
        case "agent_message", "agent_thought":
            #expect(marked?.contains(sessionID) == false, "a whole message is of a replay")
        case "tool_call", "tool_call_update":
            read(toolCall: update, of: sessionID)
        case "terminal_update", "terminal_output_chunk":
            read(terminal: update, of: sessionID)
        case "compaction_update" where isChild:
            requireTurn(of: sessionID, for: kind)
        case "state_update":
            read(state: update, of: sessionID, answered: answered)
        case "replay_complete":
            read(markerOf: sessionID)
        case "notice" where isChild:
            #expect(sessions[sessionID]?.owesNotice == true, "\(sessionID) has nothing to say of its history")
            sessions[sessionID]?.owesNotice = false
        default:
            break
        }
        if isChild {
            sessions[sessionID, default: .init()].record(update, isReplayed: isReplaying(sessionID))
        }
    }

    private mutating func read(announcement update: [String: JSONValue], of parentID: String, answered: Set<Int>) {
        guard let id = update["sessionId"]?.stringValue else { return }
        #expect(id != parentID)
        #expect(parents[id] == nil || parents[id] == parentID, "\(id) keeps its parent")
        #expect(ACPChildSessionID.rootSessionID(of: id) == rootID)
        if !known.contains(id), !(forgotten.contains(id) && update["title"] == nil) {
            #expect(update["title"]?.stringValue?.isEmpty == false, "\(id) is announced whole: \(update)")
            if sessions[id]?.isClosed != true, !isLoading {
                #expect(update["cwd"] == .null || update["cwd"]?.stringValue?.hasPrefix("/") == true)
                #expect(update["additionalDirectories"] == .array([]))
            }
            if parents[id] == nil {
                if isLoading {
                    // As for the children it knew when it asked: what a new one
                    // does is told only after the answer.
                    sessions[id, default: .init()].isConfirmed = false
                } else {
                    #expect(ACPV2SessionView.canCancel(update["capabilities"]) == true, "\(id) can be cancelled from the start")
                }
            }
            if version == .v1 {
                if showsThatLoadWasRead(update, of: id) { isResumeRead = true }
            } else if forgottenTwice.remove(id) == nil, forgotten.contains(id) {
                isResumeRead = true
                forgotten.removeAll()
            }
            known.insert(id)
            if marked != nil, isResumeRead { announcedInReplay.insert(id) }
        }
        parents[id] = parentID
        if isReplaying(parentID) {
            #expect(update["capabilities"] == nil, "what \(id) can do is no history")
            #expect(update["state"] == nil, "what \(id) does is no history")
        }
        guard version == .v2 else {
            readV1(announcement: update, of: id, answered: answered)
            return
        }
        read(capabilities: update["capabilities"], of: id)
        guard let state = update["state"]?.objectValue else { return }
        #expect(sessions[id]?.state == state, "the mirror of \(id) follows the state it repeats")
        sessions[id, default: .init()].mirror = state
        requireListed(state, of: id)
    }

    mutating func read(capabilities: JSONValue?, of id: String) {
        guard let capabilities else { return }
        let canCancel = ACPV2SessionView.canCancel(capabilities)
        #expect(!canCancel || sessions[id]?.isClosed != true, "\(id) is over for good")
        sessions[id, default: .init()].canCancel = canCancel
        if !canCancel { sessions[id]?.close() }
    }

    private mutating func read(toolCall update: [String: JSONValue], of sessionID: String) {
        let id = update["toolCallId"]?.stringValue ?? ""
        for case let .object(item) in update["content"]?.arrayValue ?? [] where item["type"] == .string("session") {
            let childID = item["sessionId"]?.stringValue ?? ""
            // The history of the root can name a child that is not kept.
            if !isReplaying(sessionID) { requireKnown(childID, for: id) }
            sessions[childID, default: .init()].rowIDs.insert(id)
        }
        if version == .v1 {
            requireV1(toolCall: update, id: id, of: sessionID)
        } else if marked == nil || marked?.contains(sessionID) == true {
            #expect(!ACPV2SessionView.isFinal(sessions[sessionID]?.toolStatuses[id]), "\(id) of \(sessionID) does not change once final")
        }
        if sessionID != rootID {
            requireTurn(of: sessionID, for: id)
        }
        if let status = update["status"]?.stringValue {
            sessions[sessionID, default: .init()].toolStatuses[id] = status
        }
    }

    private mutating func read(terminal update: [String: JSONValue], of sessionID: String) {
        let id = update["terminalId"]?.stringValue ?? ""
        for (otherID, other) in sessions where otherID != sessionID {
            #expect(!other.liveTerminals.contains(id) && !other.endedTerminals.contains(id), "\(id) stays in its session")
        }
        var session = sessions[sessionID, default: .init()]
        #expect(!session.endedTerminals.contains(id), "\(id) ended")
        if update["exitStatus"] != nil {
            session.liveTerminals.removeAll { $0 == id }
            session.endedTerminals.insert(id)
        } else if !session.liveTerminals.contains(id) {
            session.liveTerminals.append(id)
        }
        sessions[sessionID] = session
    }

    // MARK: - States

    private mutating func read(state update: [String: JSONValue], of sessionID: String, answered: Set<Int>) {
        var state = update
        state["sessionUpdate"] = nil
        #expect(["running", "requires_action", "idle"].contains(state["state"]?.stringValue))
        #expect(state["background"]?.arrayValue != nil, "every state reports the background")
        let previous = sessions[sessionID, default: .init()]
        requireListed(state, of: sessionID)
        guard sessionID != rootID else {
            sessions[rootID, default: .init()].state = state
            requireRowsAndChildrenEndTogether()
            if state["state"] == .string("idle") { requireStopped() }
            return
        }
        #expect(previous.mirror == previous.state, "\(sessionID) is mirrored before its next state")
        changeState(of: sessionID, to: state, answered: answered)
    }

    /// Reads the new state of a child: what its turn owes comes before its end.
    mutating func changeState(of sessionID: String, to state: [String: JSONValue], answered: Set<Int>) {
        let previous = sessions[sessionID, default: .init()]
        #expect(!previous.owesClose, "\(sessionID) was cancelled by nobody, and goes on")
        sessions[sessionID, default: .init()].state = state
        guard state["state"] == .string("idle") else {
            #expect(!previous.isClosed, "\(sessionID) is over for good")
            return
        }
        stoppingIDs.remove(sessionID)
        #expect(previous.openToolCalls.isEmpty, "the turn of \(sessionID) ends its calls")
        // Nothing withdraws a request on ACP v1: the client answers it by itself.
        for (id, asking) in openRequests where asking == sessionID && !answered.contains(id) && version == .v2 {
            Issue.record("the request \(id) outlives the turn of \(sessionID)")
        }
        guard previous.isActive else { return }
        // Its row ends with it, before the next state of the root.
        let endingRowID = openRowIDs(of: previous).first
        sessions[sessionID]?.endingRowID = endingRowID
        // Somebody stopped it: the client, or else the end of the agent, which
        // the parent tells next.
        guard state["stopReason"] == .string("cancelled") else { return }
        sessions[sessionID]?.owesClose = previous.cancelRequests == 0
        sessions[sessionID]?.cancelRequests = max(0, previous.cancelRequests - 1)
    }

    /// Whether what the client was told last of the child is what it does.
    private func isConfirmed(_ sessionID: String) -> Bool {
        sessions[sessionID]?.isConfirmed ?? true
    }

    private func requireTurn(of sessionID: String, for user: String) {
        #expect(
            sessions[sessionID]?.isActive == true || !isConfirmed(sessionID),
            "\(user) of \(sessionID) comes while its turn runs"
        )
    }

    /// The rows of a child that are not final, the oldest first.
    func openRowIDs(of child: ACPV2SessionView) -> [String] {
        child.rowIDs
            .filter { !ACPV2SessionView.isFinal(sessions[rootID]?.toolStatuses[$0]) }
            .sorted { ACPV2SessionView.execution(ofRow: $0) < ACPV2SessionView.execution(ofRow: $1) }
    }

    /// At every state of the root, a child that works has a row that is not
    /// final, and one whose turn ended has none for it.
    private mutating func requireRowsAndChildrenEndTogether() {
        for (id, child) in sessions where id != rootID {
            if child.isActive, !child.rowIDs.isEmpty {
                #expect(!openRowIDs(of: child).isEmpty, "\(id) works, and its row is over")
            }
            if let rowID = child.endingRowID {
                #expect(ACPV2SessionView.isFinal(sessions[rootID]?.toolStatuses[rowID]), "\(id) rests, and \(rowID) goes on")
                sessions[id]?.endingRowID = nil
            }
        }
    }

    /// The background of `state` names only what is known, runs, and belongs to
    /// `sessionID`, each once.
    private func requireListed(_ state: [String: JSONValue], of sessionID: String) {
        var names: [String] = []
        for case let .object(item) in state["background"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "subagent":
                let id = item["sessionId"]?.stringValue ?? ""
                requireKnown(id, for: "the background of \(sessionID)")
                #expect(parents[id] == sessionID, "\(id) is a child of \(sessionID)")
                #expect(sessions[id]?.isQuiet == false, "\(id) is not quiet while it is listed")
                names.append(id)
            case "terminal":
                let id = item["terminalId"]?.stringValue ?? ""
                #expect(sessions[sessionID]?.liveTerminals.contains(id) == true, "\(id) runs in \(sessionID)")
                names.append(id)
            case "tool_call":
                let id = item["toolCallId"]?.stringValue ?? ""
                #expect(sessions[sessionID]?.openToolCalls.contains(id) == true, "\(id) is known and not final")
                names.append(id)
            default:
                Issue.record("an unknown item is in the background: \(item)")
            }
        }
        #expect(Set(names).count == names.count)
    }

    // MARK: - Resume

    private func isOfTree(_ sessionID: String) -> Bool {
        ACPChildSessionID.rootSessionID(of: sessionID) == rootID
    }

    private func requireKnown(_ sessionID: String, for user: String) {
        guard sessionID != rootID, isOfTree(sessionID) else { return }
        #expect(known.contains(sessionID) || forgotten.contains(sessionID), "\(sessionID) is announced before \(user)")
    }

    /// Whether what comes of the session now is history: a replay began, and its
    /// marker did not come.
    private func isReplaying(_ sessionID: String) -> Bool {
        isResumeRead && marked?.contains(sessionID) == false
    }

    private mutating func read(markerOf sessionID: String) {
        #expect(marked != nil, "a marker belongs to a replay")
        #expect(marked?.contains(sessionID) == false, "\(sessionID) has one marker")
        if sessionID != rootID {
            // What was replayed is what the client was told of the turn: the text
            // to the letter, under the ids that go on after it. Until something says
            // that the replay began, it cannot be told from what was on its way.
            // Messages that no turn answers can be left out, and then it says so.
            let session = sessions[sessionID, default: .init()]
            let leavesOut = session.replayed.isEmpty && session.isUnanswered
            #expect(
                !isResumeRead || leavesOut || session.replayed == session.turn, "\(sessionID) is replayed as it was told"
            )
            sessions[sessionID, default: .init()].replayed = []
            sessions[sessionID]?.owesNotice = session.hasGap || leavesOut
            announcedInReplay.insert(sessionID)
        }
        marked?.insert(sessionID)
        isResumeRead = true
    }

    private mutating func resumeWasSent(_ resume: ACPV2ClientMessage) {
        if isEnded, version == .v1 {
            // The id is in use again, and nothing is left of the children.
            self = ACPV2WireRules(rootID: rootID, version: version)
        }
        restore = version == .v2 ? nil : (
            resume.id, resume.method == "session/load",
            sessions.contains { $0.key != rootID && !$0.value.isClosed && $0.value.canCancel == nil }
        )
        forgottenTwice = forgotten
        forgotten.formUnion(known)
        known.removeAll()
        isResumeRead = false
        for id in sessions.keys {
            sessions[id]?.canCancel = nil
            sessions[id]?.replayed = []
            sessions[id]?.isConfirmed = version == .v2
        }
        if resume.replays {
            marked = []
            announcedInReplay = []
        }
    }

    private mutating func resumeWasAnswered(_ resume: ACPV2ClientMessage) {
        for (id, session) in sessions where id != rootID && parents[id] != nil {
            #expect(session.isClosed || session.canCancel == true, "the client knows again that it can cancel \(id)")
            #expect(!session.owesNotice, "\(id) says that its history is not whole")
        }
        guard resume.replays else { return }
        #expect(marked == announcedInReplay.union([rootID]), "every session of the replay has its marker")
        marked = nil
    }

    /// No marker belongs to a resume that failed.
    private mutating func resumeFailed() {
        marked = nil
        announcedInReplay = []
    }

    // MARK: - What the client sends

    /// The client can cancel only a child that says so: anything else is ignored.
    private mutating func cancelWasSent(to childID: String) {
        guard sessions[childID]?.canCancel == true else { return }
        sessions[childID]?.cancelRequests += 1
    }

    /// The turn of the session is cancelled, and the agents it waits for with it:
    /// the ones the client knows at work have to end their turn first.
    private mutating func cancelWasSent(whileWaitingFor awaitedIDs: Set<String>) {
        for id in awaitedIDs where sessions[id] != nil {
            sessions[id]?.cancelRequests += 1
            if sessions[id]?.isActive == true { stoppingIDs.insert(id) }
        }
    }

    /// The turn ended.
    mutating func requireStopped() {
        #expect(stoppingIDs.isEmpty, "the turn that waited for \(stoppingIDs.sorted()) was cancelled, and they go on")
        stoppingIDs = []
    }

    private mutating func sessionEnded(answered: Set<Int>) {
        for (id, sessionID) in openRequests where !answered.contains(id) && version == .v2 {
            Issue.record("the request \(id) of \(sessionID) outlives the session")
        }
        openRequests.removeAll()
        isEnded = true
    }
}
