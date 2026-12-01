//
//  ACPPermissionToolCallKnowledgeTests.swift
//  ZenCODE
//
//  Whether the bridge knows that the client already shows the tool call of a
//  permission request (`clientKnowsPermissionToolCall(_:)`), which decides the
//  form of the request's `toolCall`: the consent alone for a known call, the
//  call described by the request itself otherwise.
//
//  A call of the root session is known through the registry of the prompt
//  presenting it (`SessionState.promptPresentedToolCalls`), which its presenter
//  fills before the tool runs; a call of a delegated agent through the ledger
//  of its root session's incarnation (`SessionState.delegatedToolCalls`), which
//  the tool event that announced the call opened.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

@Suite("ACP permission tool call knowledge")
struct ACPPermissionToolCallKnowledgeTests {
    /// A shell request of the session's own agent.
    private static func rootRequest(
        toolCallID: String = "call_exec",
        sessionID: String
    ) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: toolCallID,
            toolName: "local.exec",
            title: "Run git",
            kind: "execute",
            command: "git diff --check HEAD",
            workingDirectory: "/tmp/project"
        )
    }

    /// A shell request of the delegated agent `Worker`, whose root session is
    /// `rootSessionID`.
    private static func delegatedRequest(
        toolCallID: String = "call_exec",
        rootSessionID: String
    ) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: toolCallID,
            toolName: "local.exec",
            title: "Run swift",
            kind: "execute",
            command: "swift build",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: rootSessionID)
        ).namingDelegatedAgent("Worker")
    }

    /// A call of the root session is known while the registry of the prompt
    /// presenting the session has it, which is how its presenter recorded it
    /// before the tool ran.
    @Test
    func rootCallIsKnownOnlyWhileThePromptRegistryHasIt() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let request = Self.rootRequest(sessionID: harness.sessionID)
            #expect(await harness.bridge.clientKnowsPermissionToolCall(request) == false)

            await harness.bridge.markPromptPresentedToolCallForTesting(
                request.toolCallID,
                sessionID: harness.sessionID
            )

            #expect(await harness.bridge.clientKnowsPermissionToolCall(request))
            let presentation = await harness.bridge.permissionPresentation()
            #expect(await presentation.knowsToolCall(request))
            // Another call of the same prompt was never shown.
            #expect(
                await harness.bridge.clientKnowsPermissionToolCall(
                    Self.rootRequest(toolCallID: "call_other", sessionID: harness.sessionID)
                ) == false
            )
        }
    }

    /// Without a prompt presenting the session, no root call is known: the
    /// request (issued while another channel drove the slot) describes the call
    /// itself.
    @Test
    func rootCallIsNotKnownWithoutAPromptPresentingTheSession() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let request = Self.rootRequest(sessionID: harness.sessionID)

            #expect(await harness.bridge.clientKnowsPermissionToolCall(request) == false)
            let presentation = await harness.bridge.permissionPresentation()
            #expect(await presentation.knowsToolCall(request) == false)
        }
    }

    /// A request of a session that is not live has no registry to read.
    @Test
    func rootCallIsNotKnownForASessionThatIsNotLive() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            #expect(
                await harness.bridge.clientKnowsPermissionToolCall(
                    Self.rootRequest(sessionID: "acp-not-live")
                ) == false
            )
        }
    }

    /// A delegated call is known while the ledger of its root session has it
    /// open: the announcement of the tool event wrote its `tool_call`.
    @Test
    func delegatedCallIsKnownOnlyWhileItsRootSessionLedgerHasItOpen() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let request = Self.delegatedRequest(rootSessionID: harness.sessionID)
            #expect(await harness.bridge.clientKnowsPermissionToolCall(request) == false)

            await harness.bridge.openDelegatedToolCallForTesting(
                ZenCODEACPBridge.delegatedToolCallID(
                    agentID: "agent-1",
                    toolCallID: request.toolCallID
                ),
                sessionID: harness.sessionID
            )

            #expect(await harness.bridge.clientKnowsPermissionToolCall(request))
            let presentation = await harness.bridge.permissionPresentation()
            #expect(await presentation.knowsToolCall(request))
            // Another call of the same agent is not announced.
            #expect(
                await harness.bridge.clientKnowsPermissionToolCall(
                    Self.delegatedRequest(toolCallID: "call_other", rootSessionID: harness.sessionID)
                ) == false
            )
        }
    }

    /// A delegated call whose root session is not live was announced nothing,
    /// so the client does not know it.
    @Test
    func delegatedCallIsNotKnownWhenItsRootSessionIsNotLive() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let request = Self.delegatedRequest(rootSessionID: "acp-not-live")

            #expect(await harness.bridge.clientKnowsPermissionToolCall(request) == false)
        }
    }

    /// The registry of the prompt is the one the consent host reads: a call the
    /// presenter showed during the turn is known while the turn runs, and the
    /// turn gives the registry back when it ends, so a request that arrives
    /// later describes the call itself.
    @Test
    func thePromptRegistryIsTheOneTheConsentHostReadsAndEndsWithTheTurn() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let bridge = harness.bridge
            let sessionID = harness.sessionID
            let call = presentedToolCall(
                id: "call_pwd",
                name: "local.pwd",
                argumentsObject: [:],
                argumentsJSON: "{}"
            )
            let result = DirectAgentToolResult(output: "/workspace", summary: "/workspace")
            let knownDuringPrompt = ACPPresentationBox(false)
            let unknownDuringPrompt = ACPPresentationBox(true)
            await harness.backend.setScript { turn in
                await turn.onEvent(.toolCallStarted(call))
                knownDuringPrompt.set(await bridge.clientKnowsPermissionToolCall(
                    Self.rootRequest(toolCallID: call.id, sessionID: sessionID)
                ))
                unknownDuringPrompt.set(await bridge.clientKnowsPermissionToolCall(
                    Self.rootRequest(toolCallID: "call_never_presented", sessionID: sessionID)
                ))
                await turn.onEvent(.toolCallCompleted(call, result))
            }
            try await harness.prompt()

            #expect(knownDuringPrompt.get())
            #expect(unknownDuringPrompt.get() == false)
            // No prompt presents the session now: the call it showed is no
            // longer known.
            #expect(
                await bridge.clientKnowsPermissionToolCall(
                    Self.rootRequest(toolCallID: call.id, sessionID: sessionID)
                ) == false
            )
        }
    }
}

extension ZenCODEACPBridge {
    /// Records `id` in the registry of the prompt presenting `sessionID`, as
    /// its presenter does before the tool runs.
    func markPromptPresentedToolCallForTesting(_ id: String, sessionID: String) {
        let registry = sessions[sessionID]?.promptPresentedToolCalls ?? ACPPresentedToolCalls()
        _ = registry.markPresented(id)
        sessions[sessionID]?.promptPresentedToolCalls = registry
    }

    /// Opens `id` in the ledger of the delegated calls of `sessionID`, as the
    /// tool event that announced the call does.
    func openDelegatedToolCallForTesting(_ id: String, sessionID: String) {
        _ = sessions[sessionID]?.delegatedToolCalls.open(id)
    }
}
