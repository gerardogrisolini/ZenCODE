//
//  AgentCloseVerdictTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  The binding verdicts `agent.close` records, and the surface that asks for
//  them only while usage statistics are collected.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

struct AgentCloseVerdictTests {
    @Test func closingAnAgentRecordsOneVerdictAmongTheUsageStatistics() async throws {
        try await Self.run { fixture in
            let agentID = try await fixture.create(["prompt": .string("Do the work.")])
            let report = try await fixture.close(agentID)
            #expect(report.contains("latest_output:"))
            let closed = try #require(await fixture.runtime.snapshots(for: [agentID]).first)

            // Without a task the complexity must come with the verdict.
            let incomplete = try await fixture.close(agentID, ["accepted": .bool(false)])
            #expect(incomplete.contains("Verdict not recorded"))
            #expect(try await fixture.verdicts().isEmpty)

            // Through `execute`, which normalizes the arguments of the tool call.
            _ = try await fixture.runtime.execute(
                toolCall: DirectAgentToolCall(
                    id: "close",
                    name: "agent.close",
                    argumentsObject: ["agent_id": agentID, "accepted": false, "complexity": 7],
                    argumentsJSON: "{}"
                ),
                workingDirectory: fixture.workspace,
                allowedToolNames: nil
            )
            #expect(await fixture.runtime.snapshots(for: [agentID]).first?.updatedAt == closed.updatedAt)
            let again = try await fixture.close(agentID, ["accepted": .bool(true), "complexity": .number(2)])
            #expect(again.contains("Verdict already recorded for this agent."))

            // An agent that completed no turn is not judged.
            let idle = try await fixture.create()
            _ = try await fixture.close(idle, ["accepted": .bool(true), "complexity": .number(2)])

            let verdicts = try await fixture.verdicts()
            let day = try #require(verdicts.first?.day)
            #expect(verdicts == [BindingVerdict(
                accepted: false, complexity: 7, day: day, model: "claude:haiku", profile: "Developer"
            )])

            // The usage deltas share the month file: neither reader sees the other's lines.
            let store = fixture.recorder.store()
            try store.append([
                UsageStatisticsKey(day: day, providerID: "provider", modelID: "claude:haiku"):
                    UsageStatisticsEntry(providerName: "Provider", totals: UsageStatisticsTotals(requests: 1))
            ])
            #expect(try store.loadEntries().values.map(\.totals.requests) == [1])
            #expect(try store.loadVerdicts() == verdicts)
        }
    }

    @Test func anAgentOnATaskIsJudgedAtTheComplexityOfItsTask() async throws {
        try await Self.run { fixture in
            let orchestrator = SessionTaskOrchestrator()
            _ = try await orchestrator.createTasks(sessionID: "default", tasks: [
                TaskDefinition(id: "a", title: "A", complexity: 6),
                TaskDefinition(id: "b", title: "B", complexity: 5)
            ])
            await fixture.runtime.installTaskOrchestrator(orchestrator)

            let first = try await fixture.create(["taskID": .string("a"), "prompt": .string("Do the work.")])
            let report = try await fixture.close(first, ["accepted": .bool(true), "complexity": .number(2)])
            // The agent was still open, and `agent.wait` has already delivered its output.
            #expect(report.hasPrefix("Closed delegated sub-agent."))
            #expect(!report.contains("latest_output"))
            let second = try await fixture.create(["taskID": .string("b"), "prompt": .string("Do the work.")])
            _ = try await fixture.close(second, ["accepted": .bool(false)])

            // Sorted: the two may be written by overlapping flushes.
            #expect(try await fixture.verdicts().map(\.complexity).sorted() == [5, 6])
        }
    }

    @Test func closingAnAgentWhoseGraphIsNoLongerCurrentCancelsItsAttempt() async throws {
        try await Self.run { fixture in
            let orchestrator = SessionTaskOrchestrator()
            let graph = try await orchestrator.createTasks(
                sessionID: "default",
                tasks: [TaskDefinition(id: "a", title: "A")]
            )
            await fixture.runtime.installTaskOrchestrator(orchestrator)
            let agentID = try await fixture.create(["taskID": .string("a")])
            // Another graph becomes current while the agent's attempt is active.
            _ = try await orchestrator.createGraph(
                sessionID: "default",
                id: "next",
                source: .manual,
                tasks: [TaskDefinition(id: "b", title: "B")],
                archivePreviousCurrent: false
            )

            _ = try await fixture.close(agentID)

            let task = try await orchestrator.task(sessionID: "default", taskID: "a", graphID: graph.id).task
            #expect(task.attempts.map(\.status) == [.cancelled])
        }
    }

    @Test func theVerdictIsAskedForOnlyWhileStatisticsAreCollected() {
        for isEnabled in [true, false] {
            let recorder = UsageStatisticsRecorder(
                directory: { FileManager.default.temporaryDirectory },
                isEnabled: isEnabled
            )
            UsageStatisticsRecorder.$current.withValue(recorder) {
                let prompt = SystemPromptBuilder.collaborationSection(allowedToolNames: nil)
                #expect(prompt?.contains(TaskRecord.bindingVerdictPolicy) == isEnabled)
                let close = DirectSubAgentRuntime.toolDescriptors.first { $0.name == "agent.close" }
                #expect(close?.inputSchema.contains(#""accepted""#) == isEnabled)
                #expect(close?.schemaObject != nil)
            }
        }
    }

    // MARK: - Support

    private static let developer = AgentProfile(
        id: "developer", name: "Developer", role: .developer, tools: ["sub-agents"],
        modelBindings: [AgentModelBinding(id: "low", modelID: "claude:haiku", capability: 3)]
    )

    /// A runtime whose agents run on the binding of ``developer``, and the recorder that takes
    /// their verdicts.
    private struct Fixture {
        let runtime: DirectSubAgentRuntime
        let probe: BatchBackendProbe
        let recorder: UsageStatisticsRecorder
        let workspace: URL

        /// Creates an agent and returns its ID once the turn of its prompt, if any, has ended.
        func create(_ fields: [String: JSONValue] = [:]) async throws -> String {
            let item = fields.merging([
                "name": .string("alpha"), "profile": .string("Developer"), "model": .string("binding:low")
            ]) { field, _ in field }
            _ = try await runtime.createAgents(
                arguments: ["agents": .array([.object(item)])],
                workingDirectory: workspace,
                parentAllowedToolNames: nil
            )
            let agentID = try #require(probe.backends.last?.agentID)
            await runtime.agents[agentID]?.runTask?.value
            return agentID
        }

        func close(_ agentID: String, _ verdict: [String: JSONValue] = [:]) async throws -> String {
            try await runtime.closeAgent(
                arguments: verdict.merging(["id": .string(agentID)]) { field, _ in field },
                rootSessionID: "default"
            )
        }

        func verdicts() async throws -> [BindingVerdict] {
            await recorder.flush()
            return try recorder.store().loadVerdicts()
        }
    }

    /// Runs `body` with a recorder that collects, in a support directory and workspace of its
    /// own, both removed afterwards.
    private static func run(_ body: (Fixture) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentCloseVerdictTests-\(UUID().uuidString)", isDirectory: true)
        let support = base.appendingPathComponent("Support", isDirectory: true)
        let workspace = base.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let recorder = UsageStatisticsRecorder(
            directory: { base.appendingPathComponent("Usage", isDirectory: true) },
            isEnabled: true
        )
        let probe = BatchBackendProbe()
        let model = AgentSettingsModelManifest(
            id: "claude:haiku", kind: .remoteAPI, modelID: "haiku",
            provider: AgentRemoteProvider(id: "claude", modelID: "haiku")
        )
        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await UsageStatisticsRecorder.$current.withValue(recorder) {
                let runtime = DirectSubAgentRuntime(
                    contextualBackendFactory: { try probe.makeBackend($0) },
                    profileResolver: { _ in developer },
                    modelCatalogProvider: { .available(models: [model]) },
                    coordinatesLiveManifestReads: false,
                    parentProfileID: developer.id
                )
                try await body(Fixture(runtime: runtime, probe: probe, recorder: recorder, workspace: workspace))
                await runtime.shutdown()
            }
        }
    }
}
