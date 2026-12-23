//
//  VerifyRecordingBackend.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 20/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Answers every prompt, reports a fixed history as the session snapshot, and records each call, so a
/// test sees whether a command reached the model's side at all.
actor VerifyRecordingBackend: AgentRuntimeBackend {
    private let history: [AgentRuntimeMessage]
    private var workingDirectory = ""
    private(set) var calls: [String] = []

    init(history: [AgentRuntimeMessage]) {
        self.history = history
    }

    func createSession(
        id _: String, cwd: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {
        workingDirectory = cwd
        calls.append("createSession")
    }
    func createSessionIfNeeded(
        id _: String, cwd: String, systemPrompt _: String?, history _: [AgentRuntimeMessage],
        cacheKey _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {
        workingDirectory = cwd
        calls.append("createSessionIfNeeded")
    }
    func updateSessionOptions(
        id _: String, systemPrompt _: String?, allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
    ) {
        calls.append("updateSessionOptions")
    }
    func closeSession(id _: String) { calls.append("closeSession") }
    func shutdown() async { calls.append("shutdown") }
    func preloadModel(onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void) async throws -> String {
        calls.append("preloadModel")
        return "test-model"
    }
    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        calls.append("activeToolDescriptors")
        return []
    }

    func sendPrompt(
        sessionID _: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        calls.append("sendPrompt")
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }

    func snapshotSession(id: String) -> AgentRuntimeSessionSnapshot? {
        calls.append("snapshotSession")
        return AgentRuntimeSessionSnapshot(
            sessionID: id,
            modelID: "test-model",
            workingDirectoryPath: workingDirectory,
            systemPrompt: nil,
            cacheKey: nil,
            history: history,
            allowedToolNames: nil,
            thinkingSelection: nil,
            preserveThinking: false
        )
    }
}
