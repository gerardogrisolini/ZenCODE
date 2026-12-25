//
//  ACPChildSessionsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The child sessions as values: their ids, where an agent is shown, what a
//  snapshot changes, and the ids of the tool calls. The sequences on the wire are
//  in `ACPV2ChildSessionTests.swift`.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

private let firstID = "agent_00000000-0000-0000-0000-00000000000a"
private let secondID = "agent_00000000-0000-0000-0000-00000000000b"

@Suite
struct ACPChildSessionIDTests {
    @Test(arguments: ["s", "", "a#b", "sess_1#agent_x", "s#\(firstID)"])
    func anIDNamesItsRootAndItsAgent(root: String) throws {
        let id = ACPChildSessionID.make(rootSessionID: root, agentID: firstID)
        guard !root.isEmpty else {
            #expect(ACPChildSessionID.parse(id) == nil, "no session has an empty id")
            return
        }
        let parts = try #require(ACPChildSessionID.parse(id))
        #expect(parts.rootSessionID == root)
        #expect(parts.agentID == firstID)
        #expect(ACPChildSessionID.rootSessionID(of: id) == root)
    }

    @Test(arguments: [
        "", "s", firstID, "s#agent_", "s#\(firstID)x", "s#\(firstID.dropLast())", "s#\(firstID.uppercased())",
        "s#agent_00000000-0000-0000-0000-0000000000g0", "s#agent_00000000_0000-0000-0000-000000000000",
        "s_\(firstID)", "sé#agent_0000000-0000-0000-0000-00000000000é",
    ])
    func anyOtherIDIsARoot(id: String) {
        #expect(ACPChildSessionID.parse(id) == nil)
        #expect(ACPChildSessionID.rootSessionID(of: id) == id)
    }

    @Test
    func anUpdateNamesEveryChildItNeeds() throws {
        let (first, second) = ("s#\(firstID)", "s#\(secondID)")
        func names(_ json: String, of sessionID: String = "s") throws -> [String] {
            let update = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
            return ACPChildSessionID.childSessionIDs(namedBy: update, of: sessionID)
        }
        #expect(try names(#"{"sessionUpdate":"plan_update"}"#).isEmpty)
        #expect(try names(#"{"sessionUpdate":"agent_message_chunk"}"#, of: first) == [first])
        #expect(try names(
            #"{"sessionUpdate":"session_message","senderSessionId":"\#(first)","recipientSessionId":"s"}"#
        ) == [first])
        #expect(try names(
            #"{"sessionUpdate":"tool_call_update","content":[{"type":"session","sessionId":"\#(first)"},{"type":"diff"}]}"#
        ) == [first])
        #expect(try names(
            #"{"sessionUpdate":"state_update","background":[{"type":"subagent","sessionId":"\#(second)"}]}"#, of: first
        ) == [first, second])
        // The child an announcement is about is not one it needs.
        #expect(try names(
            #"{"sessionUpdate":"subagent_update","sessionId":"\#(first)","state":{"background":[{"type":"subagent","sessionId":"\#(second)"}]}}"#
        ) == [second])
    }
}

@Suite
struct ACPChildToolCallsTests {
    @Test
    func anIDIsNeverGivenToTwoCalls() {
        var calls = ACPChildToolCalls()
        #expect(calls.start("a") == "a")
        #expect(calls.start("a") == nil, "it runs already")
        #expect(calls.finish("a")?.id == "a")
        #expect(calls.start("a") == "a#2")
        #expect(calls.openID(of: "a") == "a#2")
        // The provider can also give the id the second use has.
        #expect(calls.start("a#2") == "a#2#2")
        #expect(calls.finish("a")?.id == "a#2")
        #expect(calls.start("a") == "a#3")
        #expect(calls.start("") == "call")
        #expect(calls.openID(of: "") == "call")
        #expect(calls.openIDs == ["a#2#2", "a#3", "call"])
        #expect(calls.finishAll() == ["a#2#2", "a#3", "call"])
        #expect(calls.openIDs.isEmpty)
    }

    @Test
    func whatIsToldOfAFinishedCallIsNotAnotherOne() {
        var calls = ACPChildToolCalls()
        _ = calls.start("a")
        _ = calls.finishAll()
        #expect(calls.finish("a") == nil)
        // One that never started ends all the same, once.
        #expect(calls.finish("b")?.isNew == true)
        #expect(calls.finish("b") == nil)
        calls.beginTurn()
        let later = calls.finish("a")
        #expect(later?.isNew == true)
        #expect(later?.id == "a#2")
    }
}

@Suite
struct ACPChildSessionsTests {
    private static let workspace = URL(fileURLWithPath: "/work/project")

    private static func snapshot(
        _ id: String = firstID,
        name: String = "Worker",
        status: DirectSubAgentRuntime.Status = .running,
        parent: String? = nil,
        isCoordinator: Bool = false,
        execution: UInt64 = 1,
        completed: UInt64 = 0,
        taskID: String? = nil,
        error: String? = nil,
        modelID: String? = nil,
        thinking: AgentThinkingSelection? = nil,
        directory: URL? = workspace,
        at instant: TimeInterval = 0
    ) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: id, rootSessionID: "s", taskID: taskID, name: name, profileName: "Developer", parentAgentID: parent,
            isDelegatedCoordinator: isCoordinator, status: status, pending: status.isPending,
            configuredModelID: modelID, thinkingSelection: thinking, latestOutput: nil,
            executionRevision: execution, completedExecutionRevision: completed, latestError: error,
            createdAt: Date(timeIntervalSince1970: id == firstID ? 1 : 2),
            updatedAt: Date(timeIntervalSince1970: 10 + instant), workingDirectory: directory
        )
    }

    /// Takes every message, as `<session> <kind> <what>`.
    private static func drain(_ children: inout ACPChildSessions) -> [String] {
        func name(_ id: String) -> String {
            id == "s" ? "s" : id.hasSuffix(firstID) ? "1" : "2"
        }
        func state(_ fields: [String: JSONValue]) -> String {
            let background = (fields["background"]?.arrayValue ?? []).compactMap {
                ($0.objectValue?["sessionId"]?.stringValue).map(name) ?? $0.objectValue?["terminalId"]?.stringValue
            }
            return ([fields["state"], fields["stopReason"]].compactMap { $0?.stringValue }
                + (background.isEmpty ? [] : ["[\(background.joined(separator: " "))]"])).joined(separator: " ")
        }
        return children.takeMessages().map { message in
            switch message {
            case let .endText(sessionID):
                return "\(name(sessionID)) end"
            case let .withdrawRequests(sessionID, forGood):
                return "\(name(sessionID)) \(forGood ? "silence" : "withdraw")"
            case let .forget(sessionID):
                return "\(name(sessionID)) forget"
            case let .update(update, sessionID):
                let fields = update.objectValue ?? [:]
                let what: String = switch fields["sessionUpdate"]?.stringValue {
                case "subagent_update" where fields["title"] == nil && fields["capabilities"] == .object([:]):
                    "close \(name(fields["sessionId"]?.stringValue ?? ""))"
                case "subagent_update":
                    fields["state"]?.objectValue.map { "mirror \(name(fields["sessionId"]?.stringValue ?? "")) \(state($0))" }
                        ?? "announce \(name(fields["sessionId"]?.stringValue ?? ""))"
                case "state_update":
                    state(fields)
                case "session_message":
                    "message from \(fields["senderSessionId"]?.stringValue.map(name) ?? "?")"
                case "tool_call", "tool_call_update":
                    "tool \(fields["toolCallId"]?.stringValue ?? "") \(fields["status"]?.stringValue ?? "")"
                case let kind:
                    kind ?? "?"
                }
                return "\(name(sessionID)) \(what)"
            }
        }
    }

    private static func call(_ id: String) -> JSONValue {
        ACPChildSession.toolCallUpdate(id, status: "pending")
    }

    // MARK: - Where an agent is shown

    @Test
    func aGrandchildIsAnnouncedUnderItsParentAndAfterIt() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([
            Self.snapshot(secondID, name: "Helper", parent: firstID),
            Self.snapshot(name: "Lead", isCoordinator: true),
        ], isComplete: false)
        #expect(Self.drain(&children) == ["s announce 1", "1 announce 2"])

        // The state of the grandchild makes the child list it, and the child is
        // mirrored in its turn.
        children.beginTurn(of: secondID, revision: 1, prompt: .assignment("Go"), messageID: "m")
        #expect(Self.drain(&children) == [
            "2 message from 1", "2 running", "1 mirror 2 running", "1 idle [2]", "s mirror 1 idle [2]",
        ])
        #expect(children.backgroundSessions.map(\.agentID) == [firstID], "an idle child with work behind it runs")
        children.endTurn(of: secondID, .completed)
        #expect(Self.drain(&children) == [
            "2 withdraw", "2 end", "2 idle end_turn", "1 mirror 2 idle end_turn", "1 idle", "s mirror 1 idle",
        ])
        #expect(children.backgroundSessions.isEmpty)
    }

    /// Nothing is guessed, and nothing changes later: what the client was told
    /// of the agent stays where it is.
    @Test
    func anAgentThatCannotBePlacedStaysInTheRowsForGood() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot(secondID, parent: firstID)], isComplete: false)
        children.apply([Self.snapshot(), Self.snapshot(secondID, parent: firstID)], isComplete: true)
        #expect(children.sessionID(ofAgent: secondID) == nil)
        #expect(children.knows(secondID))
        #expect(Self.drain(&children) == ["s announce 1"])

        children.beginTurn(of: secondID, revision: 1, prompt: .sharedChat, messageID: "m")
        children.receive("Hi", id: "m", from: nil, agentID: secondID)
        #expect(!children.hasMessages)
    }

    @Test
    func anAgentWithoutADirectoryOrAlreadyOverIsNotAnnounced() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot(directory: nil), Self.snapshot(secondID, status: .closed)], isComplete: true)
        children.apply([Self.snapshot(), Self.snapshot(secondID)], isComplete: true)
        #expect(!children.hasMessages)
        #expect(children.sessionIDs.isEmpty)
    }

    // MARK: - What the parent says

    @Test
    func theAnnouncementIsWholeAndThenOnlyWhatChanged() throws {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply(
            [Self.snapshot(isCoordinator: true, taskID: "a", modelID: "m", thinking: .high)],
            taskTitles: ["a": "Fix the lexer"], modelNames: ["m": "Model M"], isComplete: false
        )
        let messages = children.takeMessages()
        guard case let .update(announcement, root) = messages.first,
              case let .update(configuration, child) = messages.last else {
            Issue.record("two updates")
            return
        }
        #expect(messages.count == 2)
        #expect(root == "s")
        #expect(child == "s#\(firstID)")
        #expect(announcement == .object([
            "sessionUpdate": .string("subagent_update"), "sessionId": .string("s#\(firstID)"),
            "title": .string("Worker"),
            "description": .string("Developer — delegated coordinator — Fix the lexer"),
            "cwd": .string("/work/project"), "additionalDirectories": .array([]),
            "capabilities": .object(["cancel": .object([:])]),
        ]))
        let options = try #require(
            ACPV2SessionUpdateEncoder.encode(configuration)?.objectValue?["configOptions"]?.arrayValue
        ).compactMap(\.objectValue)
        #expect(options.map { $0["configId"]?.stringValue } == ["model", "thinking"])
        #expect(options.map { $0["currentValue"]?.stringValue } == ["m", "high"])
        #expect(options.map { $0["options"]?.arrayValue?.count } == [1, 1], "the client cannot choose another")
        #expect(options[0]["options"]?.arrayValue?.first?.objectValue?["name"]?.stringValue == "Model M")

        // The same again says nothing; an older one neither.
        children.apply([Self.snapshot(isCoordinator: true, taskID: "a", modelID: "m", thinking: .high)], isComplete: true)
        #expect(!children.hasMessages)
        let moved = URL(fileURLWithPath: "/work/other")
        children.apply(
            [Self.snapshot(isCoordinator: true, taskID: "a", modelID: "m", thinking: .high, directory: moved, at: 1)],
            isComplete: true
        )
        #expect(children.takeMessages() == [.update(.object([
            "sessionUpdate": .string("subagent_update"), "sessionId": .string("s#\(firstID)"),
            "cwd": .string("/work/other"),
        ]), sessionID: "s")])
        children.apply(
            [Self.snapshot(isCoordinator: true, taskID: "a", modelID: "n", thinking: .high)], isComplete: true
        )
        #expect(!children.hasMessages)
        #expect(children.workingDirectory(ofAgent: firstID) == moved)
    }

    // MARK: - Turns

    /// What the snapshots prove ends the turn, once, before the runtime tells
    /// it; what they do not prove waits for that.
    @Test
    func aSnapshotEndsOnlyATurnItProvesOver() {
        func ends(_ snapshot: DirectSubAgentRuntime.AgentSnapshot) -> [String] {
            var children = ACPChildSessions(rootSessionID: "s")
            children.apply([Self.snapshot()], isComplete: true)
            children.beginTurn(of: firstID, revision: 1, prompt: .sharedChat, messageID: "m")
            _ = children.takeMessages()
            children.apply([snapshot], isComplete: true)
            let messages = Self.drain(&children).filter { $0.hasPrefix("1 idle") || $0 == "1 silence" }
            children.endTurn(of: firstID, .cancelled)
            #expect(children.takeMessages().isEmpty == !messages.isEmpty)
            return messages
        }
        #expect(ends(Self.snapshot(status: .running)).isEmpty)
        #expect(ends(Self.snapshot(status: .idle)).isEmpty, "it may have been cancelled, or have failed and been sent more work")
        #expect(ends(Self.snapshot(status: .queued)).isEmpty)
        #expect(ends(Self.snapshot(status: .queued, completed: 1)) == ["1 idle end_turn"])
        #expect(ends(Self.snapshot(status: .running, execution: 2, completed: 1)) == ["1 idle end_turn"])
        #expect(ends(Self.snapshot(status: .failed, error: "No")) == ["1 idle error"])
        let cancelled = DirectSubAgentRuntime.turnCancelledText
        #expect(ends(Self.snapshot(status: .idle, error: cancelled)) == ["1 idle cancelled"])
        #expect(ends(Self.snapshot(status: .running, error: cancelled)).isEmpty, "it is still settling")
        #expect(ends(Self.snapshot(status: .running, execution: 2)) == ["1 idle error"], "another turn began")
        #expect(ends(Self.snapshot(status: .closed)) == ["1 silence", "1 idle cancelled"])
        #expect(ends(Self.snapshot(status: .closed, completed: 1)) == ["1 idle end_turn", "1 silence"])
    }

    @Test
    func aTurnEndsItsCallsAndItsTextBeforeItself() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot()], isComplete: true)
        children.beginTurn(of: firstID, revision: 1, prompt: .direct("Go"), messageID: "m")
        #expect(Self.drain(&children) == ["s announce 1", "1 message from ?", "1 running", "s mirror 1 running"])
        for id in ["a", "b"] {
            children.startToolCall(id, agentID: firstID, creation: Self.call)
        }
        children.completeToolCall("a", agentID: firstID, creation: Self.call) {
            ACPChildSession.toolCallUpdate($0, status: "completed")
        }
        children.endTurn(of: firstID, .failed("No"))
        #expect(Self.drain(&children) == [
            "1 tool a pending", "1 tool b pending", "1 tool a completed", "1 withdraw", "1 end", "1 tool b failed",
            "1 idle error", "s mirror 1 idle error",
        ])
        // Nothing of a turn that is over is told.
        children.present(.object([:]), ofTurnOf: firstID)
        children.startToolCall("c", agentID: firstID, creation: Self.call)
        children.completeToolCall("b", agentID: firstID, creation: Self.call, completion: Self.call)
        children.willAskPermission(for: "b", agentID: firstID, creation: Self.call)
        children.didAskPermission(for: "b", agentID: firstID, isAllowed: true)
        #expect(!children.hasMessages)
    }

    @Test
    func aPermissionBlocksTheTurnOnlyWhenNothingElseCanGoOn() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot()], isComplete: true)
        children.beginTurn(of: firstID, revision: 1, prompt: .sharedChat, messageID: "m")
        children.startToolCall("a", agentID: firstID, creation: Self.call)
        _ = children.takeMessages()
        // The call is not known yet: it is described first.
        children.willAskPermission(for: "b", agentID: firstID, creation: Self.call)
        #expect(Self.drain(&children) == ["1 tool b pending"])
        #expect(children.openToolCallID(of: "b", agentID: firstID) == "b")
        children.completeToolCall("a", agentID: firstID, creation: Self.call) {
            ACPChildSession.toolCallUpdate($0, status: "completed")
        }
        #expect(Self.drain(&children) == ["1 tool a completed", "1 requires_action", "s mirror 1 requires_action"])
        children.didAskPermission(for: "b", agentID: firstID, isAllowed: true)
        #expect(Self.drain(&children) == ["1 tool b in_progress", "1 running", "s mirror 1 running"])
    }

    /// A delegated coordinator waits for its agents: they are not behind its
    /// work meanwhile.
    @Test
    func theAgentsACoordinatorWaitsForAreNotInItsBackground() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply(
            [Self.snapshot(isCoordinator: true), Self.snapshot(secondID, parent: firstID)], isComplete: true
        )
        for id in [firstID, secondID] {
            children.beginTurn(of: id, revision: 1, prompt: .sharedChat, messageID: id)
        }
        _ = children.takeMessages()
        children.startToolCall("wait", agentID: firstID, awaiting: [secondID], creation: Self.call)
        #expect(Self.drain(&children) == ["1 tool wait pending", "1 running", "s mirror 1 running"])
        children.completeToolCall("wait", agentID: firstID, creation: Self.call) {
            ACPChildSession.toolCallUpdate($0, status: "completed")
        }
        #expect(Self.drain(&children) == ["1 tool wait completed", "1 running [2]", "s mirror 1 running [2]"])
    }

    // MARK: - The end

    /// An agent that is not in the next complete snapshot is gone, and nobody
    /// closed it; one that was never in a complete snapshot is only not there
    /// yet, unless the snapshots come from another backend.
    @Test(arguments: [false, true])
    func anAgentThatIsMissingWasInterrupted(changesSource: Bool) {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot()], isComplete: false)
        children.beginTurn(of: firstID, revision: 1, prompt: .sharedChat, messageID: "m")
        _ = children.takeMessages()
        children.apply([], isComplete: true)
        #expect(!children.hasMessages)
        if changesSource {
            children.sourceDidChange()
        } else {
            children.apply([Self.snapshot()], isComplete: true)
        }
        children.apply([], isComplete: true)
        #expect(children.isClosed(agentID: firstID))
        #expect(Self.drain(&children) == [
            "1 silence", "1 withdraw", "1 end", "1 idle error", "s mirror 1 idle error", "s close 1",
        ])
    }

    /// One that was closed was cancelled, and its record can go after that.
    @Test
    func anAgentThatWasClosedWasCancelled() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot()], isComplete: true)
        children.beginTurn(of: firstID, revision: 1, prompt: .sharedChat, messageID: "m")
        _ = children.takeMessages()
        children.apply([Self.snapshot(status: .closed)], isComplete: true)
        #expect(Self.drain(&children) == [
            "1 silence", "1 withdraw", "1 end", "1 idle cancelled", "s mirror 1 idle cancelled", "s close 1",
        ])
        children.apply([], isComplete: true)
        children.sourceDidChange()
        children.apply([], isComplete: true)
        #expect(!children.hasMessages)
    }

    /// Nothing can be cancelled of an agent that is gone, or that has no child.
    @Test
    func theClientCanCancelAChildUntilItsAgentIsGone() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot(), Self.snapshot(secondID, taskID: "a")], isComplete: true)
        #expect(children.endsWithItsTurn(agentID: firstID) == false)
        #expect(children.endsWithItsTurn(agentID: secondID) == true)
        #expect(children.endsWithItsTurn(agentID: "other") == nil)
        _ = children.takeMessages()
        children.apply([Self.snapshot(status: .closed), Self.snapshot(secondID, status: .closed)], isComplete: true)
        #expect(Self.drain(&children) == ["1 silence", "s close 1", "2 silence", "s close 2"])
        #expect(children.endsWithItsTurn(agentID: firstID) == nil)
        var coordinator = ACPChildSessions(rootSessionID: "s")
        coordinator.apply([Self.snapshot(isCoordinator: true)], isComplete: true)
        #expect(coordinator.endsWithItsTurn(agentID: firstID) == true)
    }

    /// The last ones that went are kept, and the ones that still have something
    /// behind them.
    @Test
    func theOldestAgentsThatAreGoneAreForgotten() {
        func id(_ number: Int) -> String {
            "agent_00000000-0000-0000-0000-" + String(repeating: "0", count: 12 - "\(number)".count) + "\(number)"
        }
        let count = ACPChildSessions.maximumClosedSessions + 3
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply((0..<count).map { Self.snapshot(id($0)) }, isComplete: true)
        children.setBackgroundTerminalIDs(["t"], agentID: id(0))
        _ = children.takeMessages()
        for number in 0..<count {
            children.apply([Self.snapshot(id(number), status: .closed)], isComplete: false)
        }
        children.apply((0..<count).map { Self.snapshot(id($0), status: .closed) }, isComplete: true)
        let forgotten = children.takeMessages().compactMap { message in
            if case let .forget(sessionID) = message { sessionID } else { nil }
        }
        #expect(forgotten == [1, 2, 3].map { "s#\(id($0))" })
        #expect(children.sessionIDs.count == count - 3)
        // It is gone all the same, and does not come back.
        #expect(children.isClosed(agentID: id(1)))
        #expect(children.knows(id(1)))
        children.apply([Self.snapshot(id(1), status: .closed)], isComplete: false)
        #expect(!children.hasMessages)
        #expect(children.sessionID(ofAgent: id(0)) != nil)
    }

    @Test
    func aTerminalKeepsAClosedChildInTheBackground() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply([Self.snapshot()], isComplete: true)
        children.setBackgroundTerminalIDs(["t"], agentID: firstID)
        children.apply([Self.snapshot(status: .closed)], isComplete: true)
        #expect(children.backgroundSessions.map(\.agentID) == [firstID])
        _ = children.takeMessages()
        children.repeatAnnouncements()
        children.repeatStates()
        #expect(Self.drain(&children) == ["s announce 1", "1 idle [t]", "s mirror 1 idle [t]"])
        children.setBackgroundTerminalIDs([], agentID: firstID)
        #expect(Self.drain(&children) == ["1 idle", "s mirror 1 idle"])
        children.repeatAnnouncements()
        children.repeatStates()
        #expect(!children.hasMessages, "a child that is over is not told of again")
    }

    /// A resume hears of a parent before its children, and of the state of a
    /// child before the parent that lists it.
    @Test
    func aResumeHearsOfTheWholeTree() {
        var children = ACPChildSessions(rootSessionID: "s")
        children.apply(
            [Self.snapshot(isCoordinator: true), Self.snapshot(secondID, parent: firstID, modelID: "m")],
            isComplete: true
        )
        children.beginTurn(of: secondID, revision: 1, prompt: .sharedChat, messageID: "m")
        _ = children.takeMessages()
        children.repeatAnnouncements()
        #expect(Self.drain(&children) == ["s announce 1", "1 announce 2", "2 config_option_update"])
        children.repeatStates()
        #expect(Self.drain(&children) == ["2 running", "1 mirror 2 running", "1 idle [2]", "s mirror 1 idle [2]"])
    }
}
