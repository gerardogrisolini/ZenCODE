//
//  ACPSessionPersistenceTests+Management.swift
//  ZenCODE
//
//  Tests of the other ways a saved ACP session is reached: restoring nothing,
//  turns from Telegram, the `/sessions` controller, and `session/delete`.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

extension ACPSessionPersistenceTests {

    /// ACP v1 puts `sessionId` in the response to `session/new`, but not in
    /// the responses to `session/load` or `session/resume`. The selected agent
    /// remains available as informational `_meta` without adding non-schema
    /// fields to those responses.
    @Test
    func sessionLifecycleResponseShapesFollowV1AndKeepAgentMetadata() async throws {
        try await Self.withSupportDirectory { _, workspace in
            let wire = ACPPersistenceWire()
            let bridge = try Self.makeBridge(
                wire: wire,
                backend: ACPPersistenceBackend(),
                workspace: workspace
            )

            await bridge.handleMessage(Self.newSessionRequest(
                id: 1,
                workspace: workspace,
                extraParams: ["agentId": Self.customAgent.id]
            ))
            let newResult = try #require(wire.result(id: 1))
            #expect(Set(newResult.keys) == Set(["sessionId", "modes", "configOptions", "_meta"]))
            let sessionID = try #require(wire.sessionID(ofResponse: 1))
            let newMeta = try #require(newResult["_meta"]?.objectValue)
            #expect(newMeta["models"] != nil)
            #expect(newMeta["agentId"] == .string(Self.customAgent.id))
            #expect(newMeta["agentName"] == .string(Self.customAgent.name))

            await bridge.handleMessage(Self.restoreRequest(
                "session/load",
                id: 2,
                sessionID: sessionID,
                workspace: workspace
            ))
            let loadResult = try #require(wire.result(id: 2))
            #expect(Set(loadResult.keys) == Set(["modes", "configOptions", "_meta"]))
            #expect(loadResult["sessionId"] == nil)
            let loadMeta = try #require(loadResult["_meta"]?.objectValue)
            #expect(loadMeta["models"] != nil)
            #expect(loadMeta["agentId"] == .string(Self.customAgent.id))
            #expect(loadMeta["agentName"] == .string(Self.customAgent.name))

            await bridge.handleMessage(Self.restoreRequest(
                "session/resume",
                id: 3,
                sessionID: sessionID,
                workspace: workspace
            ))
            let resumeResult = try #require(wire.result(id: 3))
            #expect(Set(resumeResult.keys) == Set(["modes", "configOptions", "_meta"]))
            #expect(resumeResult["sessionId"] == nil)
            let resumeMeta = try #require(resumeResult["_meta"]?.objectValue)
            #expect(resumeMeta["models"] != nil)
            #expect(resumeMeta["agentId"] == .string(Self.customAgent.id))
            #expect(resumeMeta["agentName"] == .string(Self.customAgent.name))

            #expect(await bridge.selectedAgentIDForTesting(sessionID: sessionID) == Self.customAgent.id)
            await bridge.shutdown()
        }
    }

    /// A prompt still running when `session/delete` arrives is drained by the
    /// close, and the turn it ends saves nothing: once the reply is written,
    /// no file is left and none comes back.
    @Test(.timeLimit(.minutes(1)))
    func deletingASessionWhileAPromptRunsLeavesNoSavedSession() async throws {
        try await Self.withSupportDirectory { _, workspace in
            let wire = ACPPersistenceWire()
            let gate = ACPPersistenceGate()
            let backend = ACPPersistenceBackend(gate: gate, gatedPrompt: "Slow question")
            let bridge = try Self.makeBridge(wire: wire, backend: backend, workspace: workspace)
            await bridge.handleMessage(Self.newSessionRequest(id: 1, workspace: workspace))
            let sessionID = try #require(wire.sessionID(ofResponse: 1))
            await bridge.handleMessage(Self.promptRequest(id: 2, sessionID: sessionID, text: "First question"))
            #expect(try TerminalSessionStore.savedSessions(for: workspace).count == 1)

            let prompt = Task {
                await bridge.handleMessage(Self.promptRequest(id: 3, sessionID: sessionID, text: "Slow question"))
            }
            await gate.waitUntilReached()
            let deletion = Task {
                await bridge.handleMessage(Self.deleteRequest(id: 4, sessionID: sessionID))
            }
            // The delete dropped the session before it waits for the prompt.
            #expect(await ACPTelegramTestSupport.waitUntil {
                await bridge.telegramTestConfiguration(sessionID: sessionID) == nil
            })
            gate.open()
            await prompt.value
            await deletion.value

            #expect(wire.result(id: 4) == [:])
            #expect(try TerminalSessionStore.savedSessions(for: workspace).isEmpty)
            await bridge.shutdown()
            #expect(try TerminalSessionStore.savedSessions(for: workspace).isEmpty)
        }
    }
}
