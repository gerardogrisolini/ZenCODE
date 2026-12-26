//
//  ACPV2SessionReplayTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The history replay of an ACP v2 session/resume: of a session a new process
//  finds saved, and of one that is active and may be running a turn.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPV2SessionReplayTests {
    private static var replay: [String: Any] { ["replayFrom": ["type": "start"]] }
    private static let read = presentedToolCall(
        id: "call_read", name: "local.read", argumentsObject: ["path": "App.swift"],
        argumentsJSON: #"{"path":"App.swift"}"#
    )
    private static let ok = DirectAgentToolResult(output: "let a = 1", summary: "read")

    /// The messages a round that called ``read`` leaves in the conversation.
    private static func round(id: String = "call_read", text: String = "", result: String?) -> [AgentRuntimeMessage] {
        let call = AgentRuntimeToolCall(id: id, name: "local.read", argumentsJSON: #"{"path":"App.swift"}"#)
        return [AgentRuntimeMessage(role: .assistant, content: text, toolCalls: [call])] + (result.map { output in
            [AgentRuntimeMessage(role: .tool, content: output, toolCallID: id, toolName: "local.read")]
        } ?? [])
    }

    private static func messageIDs(_ updates: [[String: Any]]) -> [String?] {
        updates.map { $0["messageId"] as? String }
    }

    // MARK: - A session a new process finds saved

    /// The ids the prompts were answered with outlive the process, and so do
    /// their idempotency keys.
    @Test
    func aRestartKeepsTheIDsAndTheKeys() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            // Two equal prompts are two messages.
            let ids = [
                try await first.prompt("Hello", answer: "Hi", in: sessionID, key: "key-1"),
                try await first.prompt("Hello", answer: "Hi again", in: sessionID),
                try await first.prompt("Bye", answer: "See you", in: sessionID, key: "key-3")
            ]
            await first.bridge.shutdown()

            var agentIDs: [String?] = []
            for _ in 0..<2 {
                let next = try await ACPV2SetupConnection(workspace: workspace)
                let index = next.transport.messageCount
                let id = await next.request("session/resume", next.setup(sessionID, Self.replay))
                _ = try next.result(id)
                #expect(next.trace(from: index).prefix(10) == [
                    "user_message Hello", "agent_message Hi",
                    "user_message Hello", "agent_message Hi again",
                    "user_message Bye", "agent_message See you",
                    "replay_complete", "session_info_update", "state idle", "result"
                ])
                #expect(Self.messageIDs(next.updates("user_message")) == ids)
                let replayed = Self.messageIDs(next.updates("agent_message"))
                #expect(Set(replayed).count == 3)
                #expect(agentIDs.isEmpty || agentIDs == replayed)
                agentIDs = replayed

                // A retry of the first prompt does not insert it again.
                let beforeRetry = next.transport.messageCount
                let retry = await next.request("session/prompt", [
                    "sessionId": sessionID, "idempotencyKey": "key-1", "prompt": [["type": "text", "text": "Hello"]]
                ])
                #expect(try next.result(retry)["messageId"] as? String == ids[0])
                #expect(next.trace(from: beforeRetry) == ["result"])
                await next.bridge.shutdown()
            }
        }
    }

    /// The message of a cancelled turn is kept with its id, as the client was
    /// answered: the turn is saved although nothing followed it.
    @Test
    func aCancelledTurnKeepsItsMessage() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            let (_, messageID, handler) = try await first.startPrompt("Hello", in: sessionID, key: "key")
            await first.request("session/cancel", ["sessionId": sessionID])
            await handler.value
            #expect(first.updates("state_update").last?["stopReason"] as? String == "cancelled")
            await first.bridge.shutdown()

            let next = try await ACPV2SetupConnection(workspace: workspace)
            _ = try next.result(await next.request("session/resume", next.setup(sessionID, Self.replay)))
            #expect(Self.messageIDs(next.updates("user_message")) == [messageID])
            #expect(await next.bridge.messageIDForTesting(idempotencyKey: "key", sessionID: sessionID) == messageID)
            await next.bridge.shutdown()
        }
    }

    /// A v1 client that goes on with the conversation keeps the ids of the
    /// messages it does not know.
    @Test
    func aV1ConnectionCarriesTheIDsOver() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            let messageID = try await first.prompt("Hello", answer: "Hi", in: sessionID, key: "key")
            await first.bridge.shutdown()

            let v1 = try await ACPV2SetupConnection(workspace: workspace, version: .v1)
            _ = try v1.result(await v1.request("session/load", v1.setup(sessionID)))
            // v1 replays the ids it always did.
            #expect(Self.messageIDs(v1.updates("user_message_chunk")) == ["\(sessionID)#replay-0"])
            let (id, handler) = v1.start("session/prompt", [
                "sessionId": sessionID, "prompt": [["type": "text", "text": "Hello"]]
            ])
            try await v1.backend.nextTurn().finish("Hi")
            await handler.value
            _ = try v1.result(id)
            await v1.bridge.shutdown()

            let last = try await ACPV2SetupConnection(workspace: workspace)
            _ = try last.result(await last.request("session/resume", last.setup(sessionID, Self.replay)))
            let replayed = Self.messageIDs(last.updates("user_message"))
            #expect(replayed.count == 2 && replayed.first == messageID && replayed.last != messageID)
            #expect(await last.bridge.messageIDForTesting(idempotencyKey: "key", sessionID: sessionID) == messageID)
            await last.bridge.shutdown()
        }
    }

    /// The history on disk, with everything a replay has to tell apart: a
    /// message that is not replayed still counts among the user messages, one
    /// with an image is one message, a call and its result are one update, and
    /// a call that never ended is cancelled.
    @Test
    func theSavedHistoryIsReplayedAsWholeEntities() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let sessionID = "saved-session"
            let image = AgentRuntimeAttachment(
                kind: .image, data: Data([0x89, 0x50]), contentType: "image/png", originalFilename: "a.png"
            )
            let history = [
                AgentRuntimeMessage(role: .user, content: "  "),
                AgentRuntimeMessage(role: .assistant, content: "", reasoningContent: "Why"),
                AgentRuntimeMessage(role: .user, content: "Look", attachments: [image]),
            ] + Self.round(text: "Reading", result: "let a = 1") + [
                AgentRuntimeMessage(role: .user, content: "Again"),
            ] + Self.round(id: "call_lost", result: nil)
            let now = Date()
            _ = try TerminalSessionStore.save(TerminalSavedSession(
                name: "Saved", sessionID: sessionID, cacheKey: nil, workingDirectoryPath: workspace.path,
                createdAt: now, savedAt: now, modelID: "plain", agentID: nil, agentName: nil,
                selectedTools: [], selectedSkillNames: [], thinkingSelection: nil, contextWindow: nil,
                systemPrompt: nil, dynamicContext: nil, history: history, transcriptHistory: nil,
                activePlan: nil, queuedPlans: nil, taskGraph: nil,
                checkpointTree: SessionCheckpointTree.fromLinearHistory(history, sessionID: sessionID),
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel,
                userMessages: [
                    TerminalSavedUserMessage(position: 2, messageID: "look"),
                    TerminalSavedUserMessage(position: 5, messageID: "again")
                ]
            ))
            let client = try await ACPV2SetupConnection(workspace: workspace)
            let index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index).prefix(8) == [
                "agent_thought Why",
                "user_message Look|<image>", "agent_message Reading", "call_read completed",
                "user_message Again", "call_lost cancelled",
                "replay_complete", "session_info_update"
            ])
            #expect(Self.messageIDs(client.updates("user_message")) == ["look", "again"])
            // The call as a live client keeps it, in one update.
            let call = try #require(client.updates("tool_call_update").first)
            #expect(call["title"] as? String == "local.read App.swift")
            #expect(call["kind"] as? String == "read")
            #expect("\(call["content"] ?? "")".contains("let a = 1"))
            let locations = call["locations"] as? [[String: Any]]
            #expect(locations?.first?["path"] as? String == workspace.appendingPathComponent("App.swift").path)
            await client.bridge.shutdown()
        }
    }

    /// An empty history still ends with the marker.
    @Test
    func anEmptyReplayIsTheMarkerAlone() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index) == ["replay_complete", "state idle", "result"])
        }
    }

    /// The task graph is the conversation's plan: it is replayed with it, and
    /// not sent again after the answer.
    @Test
    func thePlanIsPartOfTheReplay() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            _ = try await client.bridge.sessionRunner.taskOrchestrator.createTasks(
                sessionID: sessionID, tasks: [TaskDefinition(id: "a", title: "Fix it")]
            )
            await client.transport.wait { client.trace().contains("plan_update") }
            let index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index) == ["plan_update", "replay_complete", "state idle", "result"])
            let plan = client.updates("plan_update", from: index).first?["plan"] as? [String: Any]
            let entries = plan?["entries"] as? [[String: Any]]
            #expect(entries?.first?["content"] as? String == "Fix it")
        }
    }

    // MARK: - A session that runs a turn

    /// A message that is still streaming is replayed as far as it went, under
    /// the id its next chunks have; the turns before it come from the history.
    @Test
    func aStreamingMessageGoesOnAfterTheReplay() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let firstID = try await client.prompt("Hello", answer: "Hi", in: sessionID)
            // The same prompt again: only the ids tell the two apart.
            let (turn, messageID, handler) = try await client.startPrompt("Hello", in: sessionID)
            await turn.emit(.thought("Let me see"))
            await turn.emit(.contextCompacted(DirectAgentContextCompaction(
                trigger: .automatic, originalEstimatedTokenCount: 900, estimatedTokenCount: 100,
                contextWindowTokens: 1_000, summarizedMessageCount: 8, keptRecentMessageCount: 2
            )))
            await turn.emit(.content("A"))
            await turn.emit(.content("B"))
            let compactionID = try #require(client.updates("compaction_update").first?["compactionId"] as? String)

            var index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index) == [
                "user_message Hello", "agent_message Hi",
                "user_message Hello", "agent_thought Let me see", "compaction_update", "agent_message AB",
                "replay_complete", "session_info_update", "state running", "result"
            ])
            #expect(Self.messageIDs(client.updates("user_message", from: index)) == [firstID, messageID])
            #expect(client.updates("compaction_update", from: index).map { $0["compactionId"] as? String }
                == [compactionID])
            let replayedID = client.updates("agent_message", from: index).last?["messageId"] as? String

            index = client.transport.messageCount
            await turn.emit(.content("C"))
            #expect(client.trace(from: index) == ["agent_message_chunk C"])
            #expect(client.updates("agent_message_chunk", from: index).first?["messageId"] as? String == replayedID)
            turn.finish("ABC")
            await handler.value

            // Once the turn has ended, the history tells it once.
            index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index).prefix(5) == [
                "user_message Hello", "agent_message Hi", "user_message Hello", "agent_message ABC", "replay_complete"
            ])
            #expect(Self.messageIDs(client.updates("user_message", from: index)) == [firstID, messageID])
        }
    }

    /// A call that still runs is not cancelled, whether or not the history
    /// already holds it, and the calls that ended before it are not repeated.
    @Test
    func aRunningToolCallKeepsItsState() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Read twice", in: sessionID)
            let second = presentedToolCall(
                id: "call_2", name: "local.read", argumentsObject: ["path": "B.swift"], argumentsJSON: ""
            )
            await turn.emit(.toolCallStarted(Self.read))
            await turn.emit(.toolCallCompleted(Self.read, Self.ok))
            await client.backend.record(Self.round(result: "let a = 1"), sessionID: sessionID)
            await turn.emit(.toolCallStarted(second))
            await client.backend.record(Self.round(id: "call_2", result: nil), sessionID: sessionID)

            var index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            let trace = client.trace(from: index)
            #expect(trace == [
                "user_message Read twice", "call_read completed", "call_2 pending",
                "replay_complete", "session_info_update", "state running", "result"
            ])
            let calls = client.updates("tool_call_update", from: index)
            #expect(calls.map { $0["title"] as? String } == ["local.read App.swift", "local.read B.swift"])

            index = client.transport.messageCount
            await turn.emit(.toolCallCompleted(second, Self.ok))
            #expect(client.trace(from: index) == ["call_2 completed"])
            turn.finish("")
            await handler.value
        }
    }

    /// A sub-agent that works in the background has its row in the replay, and
    /// again before the state that lists it, whole both times. Its session is
    /// announced again before anything that names it.
    @Test
    func aBackgroundRowComesBeforeTheStateThatListsIt() async throws {
        try await ACPSubAgentTestSession.run(version: .v2) { session in
            let (root, request) = try await session.startPrompt()
            let worker = try await session.startAgent("Worker")
            await worker.emit(.toolCallStarted(Self.read))
            root.finish("")
            await request.value
            let rowID = session.rowID(of: worker)
            let childID = ACPChildSessionID.make(rootSessionID: session.sessionID, agentID: worker.agentID ?? "")

            for replays in [true, false] {
                let index = session.transport.messageCount
                // A line, as the client sends it: a dictionary could not cross
                // to the bridge.
                var params: [String: Any] = ["sessionId": session.sessionID, "cwd": session.workspace.path]
                if replays {
                    params["replayFrom"] = ["type": "start"]
                }
                let request = try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0", "id": 500 + index, "method": "session/resume", "params": params
                ] as [String: Any])
                session.willSend("session/resume", id: 500 + index, replays: replays)
                await session.bridge.handleLine(String(decoding: request, as: UTF8.self))
                #expect(session.transport.response(id: 500 + index)?["result"] != nil)
                let updates = session.transport.sessionUpdates(from: index, of: session.sessionID)
                let kinds = updates.map { $0["sessionUpdate"] as? String }
                let marker = kinds.firstIndex(of: "replay_complete")
                #expect((marker != nil) == replays)
                let rows = updates.indices.filter { updates[$0]["toolCallId"] as? String == rowID }
                #expect(rows.count == (replays ? 2 : 1))
                for index in rows {
                    #expect(updates[index]["title"] as? String == "Worker")
                    #expect(updates[index]["status"] as? String == "in_progress")
                    let content = updates[index]["content"] as? [[String: Any]]
                    #expect(content?.map { $0["sessionId"] as? String } == [childID])
                }
                let announcement = try #require(kinds.firstIndex(of: "subagent_update"))
                #expect(updates[announcement]["title"] as? String == "Worker")
                #expect(announcement < rows[0])
                let childKinds = session.transport.sessionUpdates(from: index, of: childID)
                    .map { $0["sessionUpdate"] as? String }
                #expect(childKinds == (replays ? ["session_message", "tool_call_update", "replay_complete"] : [])
                    + ["state_update"])
                let state = try #require(updates.last)
                #expect(state["state"] as? String == "idle")
                let background = state["background"] as? [[String: Any]]
                #expect(background?.compactMap { $0["toolCallId"] as? String } == [rowID])
                #expect(background?.compactMap { $0["sessionId"] as? String } == [childID])
                #expect(try #require(rows.last) > marker ?? -1)
            }
            worker.finish("Done.")
            await session.transport.wait {
                session.transport.sessionUpdates().last { $0["toolCallId"] as? String == rowID }?["status"] as? String
                    == "completed"
            }
        }
    }

    /// A turn of another channel is on no wire, so only the history tells of
    /// it: a call of it without a result still runs, one of an older turn does
    /// not. Once it ended, the session takes the history it left.
    @Test
    func aTurnOfAnotherChannelIsToldByTheHistory() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Hello", answer: "Hi", in: sessionID)
            let turn = [AgentRuntimeMessage(role: .user, content: "One")] + Self.round(id: "lost", result: nil)
                + [AgentRuntimeMessage(role: .user, content: "Two")] + Self.round(id: "running", result: nil)
            await client.backend.record(turn, sessionID: sessionID)
            let work = UUID()
            await client.bridge.changeActivityForTesting(sessionID) { $0.begin(work) }

            let index = client.transport.messageCount
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            #expect(client.trace(from: index).filter { $0.hasPrefix("lost") || $0.hasPrefix("running") } == [
                "lost cancelled", "running in_progress"
            ])
            #expect(client.updates("state_update", from: index).map { $0["state"] as? String } == ["running"])

            let controller = try #require(await client.bridge.chatSessionControllerForTesting(sessionID: sessionID))
            await client.bridge.saveSessionHistoryAfterTurn(of: controller)
            #expect(await client.bridge.configurationForTesting(sessionID: sessionID)?.history.count == 6)
            #expect(await client.bridge.savedACPSession(id: sessionID, workingDirectory: client.workspace)?
                .history.count == 6)
        }
    }

    /// The turn ends, and another starts, after the replay began: what they
    /// wrote follows the marker, and the history that already holds them does
    /// not tell it a second time.
    @Test
    func aTurnThatEndsDuringTheReplayIsToldOnce() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Hello", answer: "Hi", in: sessionID)
            let (turn, _, handler) = try await client.startPrompt("Go on", in: sessionID)
            await turn.emit(.content("A"))

            let index = client.transport.messageCount
            #expect(await client.bridge.writer.beginReplay(sessionID: sessionID))
            await turn.emit(.content("B"))
            turn.finish("AB")
            await handler.value
            let next = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [["type": "text", "text": "And now"]]
            ])
            let nextTurn = try await client.backend.nextTurn()
            #expect(await client.backend.history(sessionID).map(\.content) == ["Hello", "Hi", "Go on", "AB", "And now"])
            #expect(client.updates("user_message", from: index).isEmpty)

            try await client.bridge.replayForTesting(sessionID)
            await client.bridge.writer.endReplay(sessionID: sessionID)
            let updates = client.trace(from: index).filter { $0 != "result" }
            #expect(updates == [
                "user_message Hello", "agent_message Hi", "user_message Go on", "agent_message A", "replay_complete",
                "agent_message_chunk B", "state idle", "user_message And now", "state running"
            ])
            nextTurn.finish("")
            await next.handler.value
        }
    }

    // MARK: - Two requests, and a failure

    /// A second replay is refused and does not disturb the first; a resume
    /// without one waits, because its state cannot overtake the marker.
    @Test
    func requestsThatOverlapAReplay() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            try await client.prompt("Hello", answer: "Hi", in: sessionID)
            #expect(await client.bridge.writer.beginReplay(sessionID: sessionID))
            let index = client.transport.messageCount

            let second = await client.request("session/resume", client.setup(sessionID, Self.replay))
            #expect(client.transport.errorCode(id: second) == -32600)
            #expect(client.trace(from: index) == ["error -32600"])

            let waiting = client.start("session/resume", client.setup(sessionID))
            // A request of another session overtakes nothing here.
            _ = try client.result(await client.request("session/new", client.setup()))
            #expect(client.transport.response(id: waiting.id) == nil)
            await client.bridge.writer.endReplay(sessionID: sessionID)
            await waiting.handler.value
            let sessionTrace = client.transport.decodedMessages.dropFirst(index).filter { message in
                (message["params"] as? [String: Any])?["sessionId"] as? String == sessionID
                    || message["id"] as? Int == waiting.id
            }
            #expect(sessionTrace.count == 3)
            #expect(sessionTrace.last?["result"] != nil)
        }
    }

    /// A resume that fails once the replay began: the error comes first, then
    /// what was held back, and no marker. The session stays active, and tells
    /// what the request had changed.
    @Test
    func aFailedReplayOfAnActiveSessionReleasesTheUpdatesAfterTheError() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let (turn, _, handler) = try await client.startPrompt("Hello", in: sessionID)
            let index = client.transport.messageCount
            await client.bridge.resumeAndFenceForTesting(client.setup(sessionID, Self.replay.merging([
                "configOptions": [["configId": "model", "type": "id", "value": "thinker"]]
            ]) { $1 }), sessionID: sessionID)
            #expect(client.trace(from: index) == ["error -32602", "session_info_update", "config_option_update"])

            await turn.emit(.content("A"))
            #expect(client.trace(from: index).last == "agent_message_chunk A")
            _ = try client.result(await client.request("session/resume", client.setup(sessionID, Self.replay)))
            turn.finish("A")
            await handler.value
        }
    }

    /// A close that lands anywhere in the resume of a session that was not
    /// active: after an error the client hears nothing more of it, and the
    /// marker is written at most once.
    @Test
    func aCloseDuringTheResumeLeavesNothingBehind() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let first = try await ACPV2SetupConnection(workspace: workspace)
            let sessionID = try await first.newSession()
            for number in 0..<5 {
                try await first.prompt("Prompt \(number)", answer: "Answer \(number)", in: sessionID)
            }
            await first.bridge.shutdown()

            for round in 0..<12 {
                let client = try await ACPV2SetupConnection(workspace: workspace)
                let index = client.transport.messageCount
                let resume = client.start("session/resume", client.setup(sessionID, Self.replay))
                await client.transport.wait { client.transport.messageCount >= index + round }
                let close = await client.request("session/close", ["sessionId": sessionID])
                _ = try client.result(close)
                await resume.handler.value

                let messages = client.transport.decodedMessages.dropFirst(index)
                let answer = try #require(messages.firstIndex { $0["id"] as? Int == resume.id })
                let closeAnswer = try #require(messages.firstIndex { $0["id"] as? Int == close })
                #expect(client.updates("replay_complete").count <= 1)
                let sessionIDs = await client.bridge.sessionIDsForTesting
                if messages[answer]["error"] != nil {
                    #expect(messages[(answer + 1)...].allSatisfy { $0["method"] == nil })
                    #expect(sessionIDs.isEmpty)
                } else {
                    #expect(client.updates("replay_complete").count == 1)
                    // A close served before the resume began closed nothing.
                    #expect(sessionIDs.isEmpty == (answer < closeAnswer))
                }
                #expect(await client.bridge.sessionRestores.isEmpty)
                // It is still there to resume.
                _ = try client.result(await client.request("session/resume", client.setup(sessionID)))
                await client.bridge.shutdown()
            }
        }
    }

    /// The part of the history a replay takes when a turn runs.
    @Test
    func theRunningTurnIsCutOutOfTheHistory() {
        let user = AgentRuntimeMessage(role: .user, content: "x")
        let agent = AgentRuntimeMessage(role: .assistant, content: "y")
        func count(_ history: [AgentRuntimeMessage], _ ids: [Int: String], running: String?, later: Set<String> = []) -> Int {
            ZenCODEACPBridge.endedTurns(
                of: history, messageIDs: ids, runningMessageID: running, laterMessageIDs: later
            ).count
        }
        let history = [user, agent, user, agent, user]
        #expect(count(history, [0: "a", 1: "b", 2: "c"], running: nil) == 5)
        #expect(count(history, [0: "a", 1: "b", 2: "c"], running: "b", later: ["c"]) == 2)
        #expect(count(history, [0: "a", 1: "b", 2: "c"], running: nil, later: ["c"]) == 4)
        // Its message is not recorded yet: the history is all of the past.
        #expect(count([user, agent], [0: "a"], running: "b") == 2)
        // A compaction left only the end of the running turn.
        #expect(count([agent, agent], [:], running: "b") == 0)
        #expect(count([agent, agent], [:], running: nil) == 2)
    }
}

private extension ZenCODEACPBridge {
    func changeActivityForTesting(_ sessionID: String, _ change: (inout ACPSessionActivity) -> Bool) {
        _ = sessions[sessionID].map { session in
            var activity = session.activity
            _ = change(&activity)
            sessions[sessionID]?.activity = activity
        }
    }

    /// The history part of a resume whose replay already began.
    func replayForTesting(_ sessionID: String) async throws {
        let session = try #require(sessions[sessionID])
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }
        try await replayHistoryV2(sessionID: sessionID, epoch: session.epoch, operation: operation)
    }

    /// Starts a resume, which runs up to the hop that begins its replay, fences
    /// it, and has the session write an update meanwhile.
    func resumeAndFenceForTesting(_ params: [String: Any], sessionID: String) async {
        guard let epoch = sessions[sessionID]?.epoch else { return }
        let line = JSONValue(jsonObject: [
            "jsonrpc": "2.0", "id": 900, "method": "session/resume", "params": params
        ] as [String: Any]).compactString()
        let resume = Task.immediate { await self.handleLine(line) }
        let live = Task.immediate {
            await self.writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("session_info_update"), "title": .string("Live")
            ]))
        }
        invalidateLifecycleOperations(sessionID: sessionID, epoch: epoch)
        await ACPV2SetupHandler(task: live).value
        await ACPV2SetupHandler(task: resume).value
    }
}
