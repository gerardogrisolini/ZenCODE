//
//  DirectSubAgentRootIsolationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/12/26.
//
//  What a tool call can reach of the runtime the root sessions share: a root
//  session its own agents only, a sub-agent none of the root-only tools, and
//  `tasks.cancel` the agent of the graph it cancels on only.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

struct DirectSubAgentRootIsolationTests {
    private static let root = StreamTestAgents.root
    private static let otherRoot = "other"

    @Test func aRootSessionReachesOnlyItsOwnAgents() async throws {
        try await StreamTestAgents.run { agents in
            let runtime = agents.runtime
            // The agent of the other root session is the older one, so a lookup
            // by name across the sessions would find it first.
            let theirs = try await StreamTestAgents.create(
                ["prompt": .string("Do the work.")],
                on: runtime,
                rootSessionID: Self.otherRoot,
                workspace: agents.workspace
            )
            let theirTurn = try await agents.turns.next()
            let mine = try await agents.create()
            func call(
                _ name: String,
                _ arguments: [String: Any] = [:],
                from rootSessionID: String = Self.root
            ) async throws -> String {
                try await runtime.execute(
                    rootSessionID: rootSessionID,
                    toolCall: DirectAgentToolCall(
                        id: name, name: name, argumentsObject: arguments, argumentsJSON: "{}"
                    ),
                    workingDirectory: agents.workspace,
                    allowedToolNames: nil
                )
            }

            #expect(Self.agentIDs(in: try await call("agent.list")) == [mine])
            #expect(Self.agentIDs(in: try await call("agent.list", from: Self.otherRoot)) == [theirs])

            #expect(Self.agentIDs(in: try await call("agent.get")) == [mine])
            #expect(Self.agentIDs(in: try await call("agent.get", ["name": "worker"])) == [mine])
            #expect(try await call("agent.get", ["id": theirs]) == "No delegated sub-agents.")
            for name in ["agent.list", "agent.get"] {
                let borrowed = try await runtime.executeBorrowedSubAgentTool(
                    senderID: mine,
                    rootSessionID: Self.root,
                    toolCall: AgentBorrowedToolCall(id: name, name: name, argumentsJSON: "{}")
                )
                #expect(Self.agentIDs(in: borrowed) == [mine])
            }

            // The other session's agent is working: waiting for it would time out.
            for arguments: [String: Any] in [["timeoutSeconds": 1], ["timeoutSeconds": 1, "name": "worker"]] {
                let waited = try await call("agent.wait", arguments)
                #expect(waited.hasPrefix("Sub-agents:"))
                #expect(Self.agentIDs(in: waited) == [mine])
            }
            #expect(try await call("agent.wait", ["id": theirs]) == "No active delegated sub-agents.")

            await #expect(throws: AgentSharedChat.Error.self) {
                _ = try await call("agent.message", ["id": theirs, "message": "Hello."])
            }
            // Without a recipient it goes to the only agent of the session.
            let delivered = try await call("agent.message", ["message": "Hello."], from: Self.otherRoot)
            #expect(delivered.contains(theirs))
            #expect(!delivered.contains(mine))

            await #expect(throws: DirectSubAgentRuntimeError.self) {
                _ = try await call("agent.close", ["id": theirs])
            }
            #expect(Self.agentIDs(in: try await call("agent.close", ["name": "worker"])) == [mine])
            #expect(try await agents.snapshot(mine).status == .closed)
            #expect(try await agents.snapshot(theirs).status == .running)
            #expect(!theirTurn.cancelled.isSet)
        }
    }

    @Test func aSubAgentNeitherSeesNorRunsTheRootOnlyTools() async throws {
        try await StreamTestAgents.run { agents in
            let delegationTools = ["agent.create", "agent.wait", "agent.close"]
            let rootOnlyTools = delegationTools + ["tasks.create", "tasks.retry", "tasks.cancel"]
            let executor = DirectToolExecutor(
                toolExecutionContext: ToolExecutionContext(isSubAgent: true),
                subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
            )
            let offered = Set(
                await executor.descriptors(allowedToolNames: nil, discoversFeatureTools: false).map(\.name)
            )
            #expect(offered.contains("agent.message"))
            #expect(offered.isDisjoint(with: rootOnlyTools))
            for name in rootOnlyTools {
                let result = await executor.execute(
                    sessionID: "child",
                    toolCall: DirectAgentToolCall(id: name, name: name, argumentsObject: [:], argumentsJSON: "{}"),
                    workingDirectory: agents.workspace,
                    allowedToolNames: nil
                )
                #expect(result.isFailure)
                #expect(result.output.contains("The tool '\(name)' is not enabled for this agent session."))
            }

            let agentID = try await agents.create()
            for name in delegationTools {
                let error = await #expect(throws: DirectSubAgentRuntimeError.self) {
                    _ = try await agents.runtime.executeBorrowedSubAgentTool(
                        senderID: agentID,
                        rootSessionID: Self.root,
                        toolCall: AgentBorrowedToolCall(
                            id: name, name: name, argumentsJSON: #"{"id":"\#(agentID)"}"#
                        )
                    )
                }
                #expect(error?.localizedDescription == "Unknown sub-agent tool: \(name)")
            }
            #expect(try await agents.snapshot(agentID).status == .idle)
        }
    }

    /// Two graphs of one session may use the same task ID: cancelling the task
    /// of the other one must not close the agent working on the current one.
    @Test func cancellingATaskClosesOnlyTheAgentOfItsGraph() async throws {
        try await StreamTestAgents.run { agents in
            let turns = agents.turns
            let executor = DirectToolExecutor(
                subAgentContextualBackendFactory: {
                    StreamTestBackend(agentID: $0.sharedChatSenderID ?? "", turns: turns)
                },
                subAgentProfileResolver: { _ in StreamTestAgents.developer }
            )
            await executor.installTaskOrchestrator(agents.orchestrator)
            let tasks = [TaskDefinition(id: "shared", title: "Shared")]
            _ = try await agents.orchestrator.createTasks(sessionID: Self.root, graphID: "current", tasks: tasks)
            _ = try await agents.orchestrator.createGraph(
                sessionID: Self.root, id: "other", source: .manual, state: .active,
                tasks: tasks, makeCurrent: false
            )
            func call(_ name: String, _ arguments: String) async throws {
                let object = try JSONSerialization.jsonObject(with: Data(arguments.utf8))
                let result = await executor.execute(
                    sessionID: Self.root,
                    toolCall: DirectAgentToolCall(
                        id: name, name: name,
                        argumentsObject: try #require(object as? [String: Any]), argumentsJSON: arguments
                    ),
                    workingDirectory: agents.workspace,
                    allowedToolNames: nil
                )
                #expect(!result.isFailure, "\(result.output)")
            }

            try await call(
                "agent.create",
                #"{"agents":[{"profile":"Developer","taskID":"shared","prompt":"Do the work."}]}"#
            )
            let turn = try await turns.next()
            func status() async -> DirectSubAgentRuntime.Status? {
                await executor.subAgentRuntime.snapshots(for: [turn.agentID]).first?.status
            }

            try await call("tasks.cancel", #"{"id":"shared","graphID":"other"}"#)
            #expect(await status() == .running)
            #expect(!turn.cancelled.isSet)

            // Without a graph it cancels on the current one, the agent's.
            try await call("tasks.cancel", #"{"id":"shared"}"#)
            #expect(await status() == .closed)
            #expect(turn.cancelled.isSet)
            await executor.subAgentRuntime.shutdown()
        }
    }

    /// The IDs of the agents an `agent.*` output lists, in order.
    private static func agentIDs(in output: String) -> [String] {
        output.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("agent_") }.map(String.init)
    }
}
