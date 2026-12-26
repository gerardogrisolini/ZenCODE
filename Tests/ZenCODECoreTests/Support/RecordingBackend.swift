//
//  RecordingBackend.swift
//  ZenCODECoreTests
//

import Foundation
@testable import ZenCODERuntime

/// Answers every prompt, records the turn instruction it was bound with, and fails when told to.
actor RecordingBackend: InertAgentBackend {
    struct Failure: Error {}

    private var requests: [(session: String, instruction: String?)] = []
    private var failuresLeft = 0

    func instructions(in sessionID: String) -> [String?] { requests.filter { $0.session == sessionID }.map(\.instruction) }
    func failNextPrompt() { failuresLeft += 1 }

    func sendPrompt(
        sessionID: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        requests.append((sessionID, AgentTurnInstructionContext.currentTurnInstruction))
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw Failure()
        }
        return DirectAgentResponse(text: "Done.", stopReason: "end_turn", modelID: "test-model")
    }
}
