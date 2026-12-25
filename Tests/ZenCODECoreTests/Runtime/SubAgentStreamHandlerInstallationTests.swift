//
//  SubAgentStreamHandlerInstallationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The way of the stream event handler, and of what stops the turn of an agent,
//  from the session runner to the sub-agent runtime of the backend it runs.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct SubAgentStreamHandlerInstallationTests {
    /// A root backend over the direct tools, as the providers' clients are.
    private actor RootBackend: InertAgentBackend, DirectToolRuntimeBackend {
        nonisolated let toolExecutor: DirectToolExecutor

        init(turns: StreamTestTurns) {
            toolExecutor = DirectToolExecutor(
                subAgentContextualBackendFactory: { context in
                    StreamTestBackend(agentID: context.sharedChatSenderID ?? "", turns: turns)
                },
                subAgentProfileResolver: { _ in StreamTestAgents.developer }
            )
        }

        func activeToolDescriptors() async -> [DirectToolDescriptor] { [] }

        func shutdown() async { await toolExecutor.shutdown() }

        func sendPrompt(
            sessionID _: String,
            prompt _: String,
            attachments _: [AgentRuntimeAttachment],
            onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
        ) async throws -> DirectAgentResponse {
            DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
        }
    }

    @Test func theHandlerOutlivesItsBackend() async throws {
        let workspace = try MemoryTestWorkspace()
        defer { workspace.remove() }
        try await workspace.withIsolatedSupport {
            let turns = StreamTestTurns()
            let log = StreamTestLog()
            let backends = Mutex<[RootBackend]>([])
            let runner = AgentCoreSessionRunner(
                backendFactory: { _, _ in
                    let backend = RootBackend(turns: turns)
                    backends.withLock { $0.append(backend) }
                    return backend
                },
                taskGraphStore: nil,
                sessionTurnLease: AgentSessionTurnLease(),
                memoryGraphStoreRegistry: MemoryGraphStoreRegistry()
            )
            func agentTurn(modelID: String) async throws -> StreamTestTurn {
                _ = try await runner.sendPrompt(
                    configuration: AgentCoreSessionConfiguration(
                        sessionID: StreamTestAgents.root,
                        modelID: modelID,
                        workingDirectory: workspace.workspaceURL,
                        systemPrompt: nil,
                        cacheKey: nil,
                        history: [],
                        allowedToolNames: nil
                    ),
                    prompt: "Hello.",
                    attachments: [],
                    onEvent: { _ in }
                )
                let backend = try #require(backends.withLock { $0.last })
                _ = try await StreamTestAgents.create(
                    ["prompt": .string("Do the work.")],
                    on: await backend.toolExecutor.subAgentRuntime,
                    workspace: workspace.workspaceURL
                )
                return try await turns.next()
            }
            let started = StreamTestLog.Entry.turn(1, .turnStarted(.assignment("Do the work.")))
            let root = StreamTestAgents.root

            // Installed before there is a backend.
            await runner.updateSubAgentStreamEventHandler(log.streamHandler)
            #expect(await runner.cancelSubAgentTurn(id: "agent", rootSessionID: root) == nil)
            #expect(await runner.closeSubAgentIfWorking(id: "agent", rootSessionID: root) == false)
            try await agentTurn(modelID: "first").finish()
            #expect(try await log.untilTurnEnd() == [started, .turn(1, .turnEnded(.completed))])

            // Another model replaces the backend.
            let turn = try await agentTurn(modelID: "second")
            #expect(backends.withLock { $0.count } == 2)
            #expect(await runner.cancelSubAgentTurn(id: turn.agentID, rootSessionID: "other") == nil)
            #expect(await runner.cancelSubAgentTurn(id: turn.agentID, rootSessionID: root) == 1)
            #expect(try await log.untilTurnEnd() == [started, .turn(1, .turnEnded(.cancelled))])

            // An agent that ends with its turn.
            let last = try await agentTurn(modelID: "second")
            #expect(await runner.closeSubAgentIfWorking(id: last.agentID, rootSessionID: "other") == false)
            #expect(await runner.closeSubAgentIfWorking(id: last.agentID, rootSessionID: root))
            #expect(last.cancelled.isSet)

            // Removed from the backend that runs, too.
            await runner.updateSubAgentStreamEventHandler(nil)
            let backend = try #require(backends.withLock { $0.last })
            #expect(await backend.toolExecutor.subAgentRuntime.subAgentStreamEventHandler == nil)
            await runner.shutdown()
        }
    }
}
