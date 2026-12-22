//
//  HeadlessRecallMaintenanceFlushTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - Headless recall-maintenance flush

@Suite
struct HeadlessRecallMaintenanceFlushTests {
    static let prompt = "Explain the flush durability boundary of the recall maintenance"

    @Test("A headless run writes the recall maintenance while the model is awaited; close and shutdown rewrite nothing and the JSONL order is unchanged")
    func headlessRunFlushesTheRecallMaintenanceDuringTheTurn() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: DeterministicHashEmbeddingProvider()) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            await fixture.backend.holdModel()
            let records = TestLog()
            let log = fixture.log
            let agentConfiguration = try AgentConfiguration(
                hostedModelID: "turn-lifecycle-model",
                availableModels: [
                    AgentSettingsModelManifest(
                        id: "turn-lifecycle-model",
                        kind: .remoteAPI,
                        modelID: "local/turn-lifecycle-model"
                    ),
                ],
                jsonl: true,
                workingDirectory: fixture.workspace.workspaceURL
            )
            let run = Task {
                try await ZenCODEHeadlessRunner.runTurn(
                    configuration: agentConfiguration,
                    prompt: Self.prompt,
                    sessionRunner: runner,
                    sessionConfiguration: fixture.configuration(),
                    jsonlSink: { data in
                        let type = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["type"] as? String
                        records.append(type ?? "?")
                        log.append("jsonl:\(type ?? "?")")
                    }
                )
            }
            // The model is still held, and the maintenance of the recall is
            // already on disk: the background flush wrote it.
            try await eventually("the recall maintenance to be written during the turn") {
                try await fixture.persistedRetrievalCount() > 0
            }
            #expect(fixture.log.contains("model-held"))
            #expect(!fixture.log.contains("model-released"))
            let written = try fixture.graphFileIdentity()

            await fixture.backend.modelGate.open()
            try await run.value

            // Close and shutdown found nothing left to rewrite.
            #expect(try fixture.graphFileIdentity() == written)
            #expect(records.entries() == ["run.started", "message.completed", "run.completed"])
            // The teardown still precedes the success records.
            let entries = fixture.log.entries()
            let backendShutdown = try #require(entries.firstIndex(of: "backend-shutdown"))
            let completed = try #require(entries.firstIndex(of: "jsonl:message.completed"))
            #expect(backendShutdown < completed)
        }
    }

    @Test("Outside headless runs the recall maintenance is still written at close, not during the turn")
    func otherSurfacesKeepTheCloseFlush() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: DeterministicHashEmbeddingProvider()) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdModel()

            let turn = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: Self.prompt,
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            // The recall has completed: the turn reached the model.
            try await eventually("the turn to reach the model") {
                fixture.log.contains("model-held")
            }
            #expect(!(await runner.flushesRecallMaintenanceAfterRecall))
            #expect(await runner.backgroundMemoryWork.recallFlushes.isEmpty)
            #expect(try await fixture.persistedRetrievalCount() == 0)

            await fixture.backend.modelGate.open()
            _ = try await turn.value
            #expect(try await fixture.persistedRetrievalCount() == 0)
            try await runner.closeSessionThrowing(id: configuration.sessionID)
            #expect(try await fixture.persistedRetrievalCount() > 0)
            await runner.shutdown()
        }
    }
}
