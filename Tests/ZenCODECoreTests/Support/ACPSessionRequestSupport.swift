//
//  ACPSessionRequestSupport.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// The `params` of a `session/new`, `session/load`, or `session/resume`, with
/// the `extra` keys as they are. A new value on every call, so a handler takes
/// it as the client's request.
func acpSessionRequest(
    workspace: URL,
    sessionID: String?,
    withHistory: Bool,
    extra: [String: Any]
) -> [String: Any] {
    var params: [String: Any] = [
        "cwd": workspace.path,
        "mcpServers": [] as [Any]
    ]
    if let sessionID {
        params["sessionId"] = sessionID
    }
    if withHistory {
        params["history"] = [
            ["role": "user", "content": "Hello"],
            ["role": "assistant", "content": "Hi"]
        ] as [[String: Any]]
    }
    return params.merging(extra) { $1 }
}

/// The error a handler answers with, `nil` when it succeeds.
func acpError(_ body: () async throws -> Void) async -> ACPError? {
    do {
        try await body()
        return nil
    } catch let error as ACPError {
        return error
    } catch {
        Issue.record("Unexpected error: \(error)")
        return nil
    }
}

/// The snapshot the runner saves at the end of the first turn of `session`: the configuration the model
/// ran with and the two messages of the turn.
func endOfTurnSnapshot(of session: AgentCoreSessionConfiguration) -> AgentRuntimeSessionSnapshot {
    AgentRuntimeSessionSnapshot(
        sessionID: session.sessionID,
        modelID: session.modelID,
        workingDirectoryPath: session.workingDirectoryPath,
        systemPrompt: session.systemPrompt,
        dynamicContext: session.dynamicContext,
        cacheKey: nil,
        history: [
            AgentRuntimeMessage(role: .user, content: "Hello"),
            AgentRuntimeMessage(role: .assistant, content: "Hi")
        ],
        allowedToolNames: session.allowedToolNames,
        thinkingSelection: nil,
        preserveThinking: false
    )
}

extension ZenCODEACPBridge {
    func configurationForTesting(sessionID: String) -> AgentCoreSessionConfiguration? {
        sessions[sessionID]?.configuration
    }

    func clientSystemPromptForTesting(sessionID: String) -> String? {
        sessions[sessionID]?.clientSystemPrompt
    }

    func additionalDirectoriesForTesting(sessionID: String) -> [URL]? {
        sessions[sessionID]?.additionalDirectories
    }

    func slotIDForTesting(sessionID: String) -> ChatSlotID? {
        sessions[sessionID]?.slotID
    }

    /// Routes the live session to `agent`, as a mention does, and returns what
    /// the session holds afterwards.
    func mentionForTesting(
        _ agent: AgentProfile,
        sessionID: String
    ) -> (configuration: AgentCoreSessionConfiguration, clientSystemPrompt: String?, additionalDirectories: [URL])? {
        guard let epoch = sessions[sessionID]?.epoch,
              let session = applyACPAgentMention(agent, sessionID: sessionID, epoch: epoch) else {
            return nil
        }
        return (session.configuration, session.clientSystemPrompt, session.additionalDirectories)
    }

    /// The configuration a reconfiguration of the MCP servers writes: the prompt
    /// sections composed again for the grant the session has.
    func recomposedConfigurationForTesting(sessionID: String) -> AgentCoreSessionConfiguration? {
        guard let session = sessions[sessionID] else {
            return nil
        }
        return reconfiguredLiveSessionConfiguration(
            of: session,
            allowedToolNames: session.configuration.allowedToolNames,
            history: session.configuration.history
        )
    }
}
