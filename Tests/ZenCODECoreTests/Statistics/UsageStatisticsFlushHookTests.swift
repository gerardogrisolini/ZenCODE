//
//  UsageStatisticsFlushHookTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Where the runtime hands the recorded statistics to the store: the end of a main turn, the end of a sub-agent
/// turn (the work loop of `DirectSubAgentRuntime`, which does not go through `AgentCoreBackend`) and the shutdown
/// of the session runner. Each test scopes its own recorder with the task-local.
@Suite
struct UsageStatisticsFlushHookTests {
    enum Outcome: CaseIterable, Sendable {
        case succeed, fail, cancel
    }

    private struct TurnFailure: Error {}

    /// A UUID-named directory that is both the support directory and the parent of the recorder's.
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-usage-flush-\(UUID().uuidString)", isDirectory: true)
        let recorder: UsageStatisticsRecorder

        init() throws {
            let root = self.root
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            recorder = UsageStatisticsRecorder(directory: { root.appendingPathComponent("usage") }, isEnabled: true)
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }

        /// One finished request (1 request, 12 input and 5 output tokens), pending in `recorder`.
        static func record(in recorder: UsageStatisticsRecorder) {
            let now = Date()
            let usage = RemoteGenerationUsage(promptTokens: 12, completionTokens: 5, totalTokens: 17)
            recorder.record(
                providerID: "unit", providerName: "Unit Test", modelID: "unit-model",
                stats: RemoteGenerationStats(
                    usage: usage, requestStartedAt: now.addingTimeInterval(-1), firstDeltaAt: now.addingTimeInterval(-0.5),
                    finishedAt: now, generatedCharacterCount: 4
                )
            )
        }

        /// `[requests, input, output]` of every key the store holds.
        func stored() throws -> [[Int]] {
            try UsageStatisticsStore(directory: root.appendingPathComponent("usage")).load().values
                .map { [$0.requests, $0.inputTokens, $0.outputTokens] }
        }

        func shutdown(_ runner: AgentCoreSessionRunner, keepingExternalTools: Bool = false) async {
            await UsageStatisticsRecorder.$current.withValue(recorder) {
                await runner.shutdown(keepingExternalTools: keepingExternalTools)
            }
        }
    }

    private static func makeRunner(_ backend: any AgentRuntimeBackend) -> AgentCoreSessionRunner {
        AgentCoreSessionRunner(
            swiftFeatureRuntime: SwiftFeatureRuntime(), backendFactory: { _, _ in backend }, taskGraphStore: nil,
            sessionTurnLease: AgentSessionTurnLease(), memoryGraphStoreRegistry: MemoryGraphStoreRegistry()
        )
    }

    /// A timed wait only bounds a failure: poll with a generous deadline.
    private static func waitUntil(_ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline, !(await condition()) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test(arguments: Outcome.allCases)
    func theEndOfAMainTurnHandsThePendingStatisticsToTheWriter(outcome: Outcome) async throws {
        let fx = try Fixture(); defer { fx.remove() }
        let backend = RecordingBackend(outcome)

        try await AppStorageDirectory.withSupportDirectoryURL(fx.root) {
            let runner = Self.makeRunner(backend)
            let configuration = AgentCoreSessionConfiguration(
                sessionID: "session-\(UUID().uuidString)", modelID: "unit-model", workingDirectory: fx.root.resolvingSymlinksInPath(),
                systemPrompt: nil, cacheKey: nil, history: [], allowedToolNames: []
            )
            let turn = Task {
                try await UsageStatisticsRecorder.$current.withValue(fx.recorder) {
                    try await runner.sendPrompt(configuration: configuration, prompt: "hello", attachments: [], onEvent: { _ in })
                }
            }
            #expect(await Self.waitUntil { await backend.hasStarted() })
            if outcome == .cancel {
                turn.cancel()
            }
            var thrown: (any Error)?
            do { _ = try await turn.value } catch { thrown = error }

            switch outcome {
            case .succeed: #expect(thrown == nil)
            case .fail: #expect(thrown is TurnFailure)
            case .cancel: #expect(thrown is CancellationError)
            }
            // The turn moved the deltas into a detached write: nothing is pending, whether or not the write ended.
            #expect(fx.recorder.pendingSnapshot().isEmpty)
            await fx.recorder.flush()
            let stored = try fx.stored()
            #expect(stored == [[1, 12, 5]])
            await fx.shutdown(runner)
        }
    }

    @Test(arguments: Outcome.allCases)
    func theEndOfASubAgentTurnHandsThePendingStatisticsToTheWriter(outcome: Outcome) async throws {
        let fx = try Fixture(); defer { fx.remove() }
        let backend = RecordingBackend(outcome)
        let runtime = makeDirectSubAgentRuntime(backend: backend)

        try await withDelegatedSurfaceSupportDirectory { workingDirectory in
            // The work loop is an unstructured task: it inherits the scoped recorder, as the real loop inherits the session's.
            let agentID = try await UsageStatisticsRecorder.$current.withValue(fx.recorder) {
                _ = try await runtime.createAgents(
                    arguments: ["name": .string("worker"), "profile": .string("Developer"), "prompt": .string("Do the work")],
                    workingDirectory: workingDirectory, parentAllowedToolNames: nil
                )
                return try #require(await runtime.snapshots().first?.id)
            }
            #expect(await Self.waitUntil { await backend.hasStarted() })
            if outcome == .cancel {
                #expect(fx.recorder.pendingSnapshot().count == 1)
                #expect(await runtime.closeAgent(id: agentID))
            }

            // Only the end of the turn can empty the pending set.
            #expect(await Self.waitUntil { fx.recorder.pendingSnapshot().isEmpty })
            await fx.recorder.flush()
            #expect(try fx.stored() == [[1, 12, 5]])
            if outcome == .fail {
                #expect(await runtime.snapshots().first { $0.id == agentID }?.status == .failed)
            }
            await runtime.shutdown()
        }
    }

    @Test(arguments: [false, true])
    func shutdownWritesTheStatisticsNoTurnEndHandedOff(keepingExternalTools: Bool) async throws {
        let fx = try Fixture(); defer { fx.remove() }

        try await AppStorageDirectory.withSupportDirectoryURL(fx.root) {
            let runner = Self.makeRunner(RecordingBackend(.succeed))
            // A request recorded after the last turn ended, such as the round of a sub-agent that finished meanwhile.
            Fixture.record(in: fx.recorder)
            #expect(fx.recorder.pendingSnapshot().count == 1)

            await fx.shutdown(runner, keepingExternalTools: keepingExternalTools)

            // Written when `shutdown` returned: no flush of the test in between.
            #expect(fx.recorder.pendingSnapshot().isEmpty)
            let stored = try fx.stored()
            #expect(stored == [[1, 12, 5]])
            if keepingExternalTools {
                await fx.shutdown(runner)
            }
        }
    }

    /// A backend whose turn records one request in the recorder that is `current` for the task running it,
    /// as a generation client does, and then ends the way `outcome` says.
    actor RecordingBackend: AgentRuntimeBackend {
        private let outcome: Outcome
        private var started = false

        init(_ outcome: Outcome) {
            self.outcome = outcome
        }

        func hasStarted() -> Bool {
            started
        }

        func createSession(
            id _: String, cwd _: String, systemPrompt _: String?, history _: [AgentRuntimeMessage], cacheKey _: String?,
            allowedToolNames _: Set<String>?, thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
        ) {}

        func createSessionIfNeeded(
            id _: String, cwd _: String, systemPrompt _: String?, history _: [AgentRuntimeMessage], cacheKey _: String?,
            allowedToolNames _: Set<String>?, thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
        ) {}

        func updateSessionOptions(
            id _: String, systemPrompt _: String?, allowedToolNames _: Set<String>?,
            thinkingSelection _: AgentThinkingSelection?, preserveThinking _: Bool
        ) {}

        func closeSession(id _: String) {}
        func shutdown() async {}
        func preloadModel(onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void) async throws -> String { "unit-model" }
        func activeToolDescriptors() async -> [DirectToolDescriptor] { [] }

        func sendPrompt(
            sessionID _: String, prompt _: String, attachments _: [AgentRuntimeAttachment],
            onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
        ) async throws -> DirectAgentResponse {
            Fixture.record(in: UsageStatisticsRecorder.current)
            started = true
            switch outcome {
            case .succeed:
                return DirectAgentResponse(text: "done", stopReason: "stop", modelID: "unit-model")
            case .fail:
                throw TurnFailure()
            case .cancel:
                // `Task.sleep` throws `CancellationError` as soon as the task is cancelled.
                try await Task.sleep(for: .seconds(3_600))
                return DirectAgentResponse(text: "done", stopReason: "stop", modelID: "unit-model")
            }
        }
    }
}
