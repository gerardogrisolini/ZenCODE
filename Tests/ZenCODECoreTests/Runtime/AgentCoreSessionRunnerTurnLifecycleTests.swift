//
//  AgentCoreSessionRunnerTurnLifecycleTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The memory work around a prompt turn of `AgentCoreSessionRunner`: the
//  recall that starts with the turn, the automatic consolidation that runs
//  after the response has returned, and the recall-maintenance flush of the
//  headless runs. Every test uses its own support directory (task-local
//  override), its own memory registry and a scripted backend with gates, so
//  the suites run in parallel with everything else.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - Early recall

@Suite
struct SessionRunnerEarlyRecallTests {
    @Test("The recall starts with the turn, while the backend and the session are still being prepared")
    func recallStartsBeforeThePreparationFinishes() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedder = RecordingEmbedder(log: fixture.log, gate: nil)
        try await fixture.run(embedder: embedder) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            // A warm store: the recall is bounded by its semantic deadline,
            // not by a cold open.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            // Resolves the runtime backend, so the next turn's preparation
            // reaches the scripted backend (and its gate).
            _ = try await runner.preloadModel(configuration: configuration, onEvent: { _ in })
            await fixture.backend.holdToolProviderUpdates()

            let turn = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: "Explain the flush durability boundary of the recall maintenance",
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            // The preparation is held before `ensureSession`, and the recall
            // has already asked for its embedding.
            try await eventually("the preparation to be held and the recall to start") {
                fixture.log.contains("tool-providers-held") && fixture.log.contains("embed")
            }
            #expect(!fixture.log.contains("main-prompt-1"))

            await fixture.backend.toolProvidersGate.open()
            let response = try await turn.value
            #expect(response.text == "Done.")
            // The block reached the request as it always did.
            let block = try #require(await fixture.backend.memoryBlocks().first ?? nil)
            #expect(block.contains("flush durability boundary"))
            await runner.shutdown()
        }
    }

    @Test("A turn that fails before it uses the recall cancels it, and no maintenance is recorded")
    func aTurnFailingBeforeTheRecallCancelsIt() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedderGate = TestGate()
        let embedder = RecordingEmbedder(log: fixture.log, gate: embedderGate)
        try await fixture.run(embedder: embedder) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            // A warm store with an embedder: the recall waits for the held
            // embedding up to its semantic bound, seconds away.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            _ = try await runner.preloadModel(configuration: configuration, onEvent: { _ in })
            await fixture.backend.holdToolProviderUpdates()

            let turn = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: "Explain the flush durability boundary of the recall maintenance",
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            try await eventually("the preparation to be held while the recall waits for its embedding") {
                fixture.log.contains("tool-providers-held") && fixture.log.contains("embed")
            }
            // A backend reset fences the turn: it fails at its next
            // generation check, before it awaits the recall.
            await runner.shutdownBackendKeepingExternalTools()
            await fixture.backend.toolProvidersGate.open()
            await #expect(throws: (any Error).self) {
                _ = try await turn.value
            }

            // The failed turn cancelled the recall: opening the gate now
            // cannot complete it. A recall left running would get its
            // embedding, finish, and record its maintenance.
            await embedderGate.open()
            try await eventually("the recall to settle") {
                fixture.log.contains("embed-cancelled") || fixture.log.contains("embed-returned")
            }
            #expect(fixture.log.contains("embed-cancelled"))
            #expect(!fixture.log.contains("embed-returned"))
            try await fixture.expectNoRecordedMaintenance()
            #expect(!fixture.log.contains("main-prompt-1"))
            await runner.shutdown()
        }
    }

    @Test("A turn cancelled during the recall returns without waiting for it, sends no block, and records no maintenance")
    func aTurnCancelledDuringTheRecallDoesNotWaitForIt() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedderGate = TestGate()
        let embedder = RecordingEmbedder(log: fixture.log, gate: embedderGate)
        // The semantic bound at its maximum, the longest a recall can wait. A
        // turn that does not cancel its recall gets, at that bound, the
        // lexical block the recall prepared beside the held embedding; a
        // cancelled recall resolves to no block at once. The difference is
        // read from what the model request received, not from a clock.
        let environment = [
            MemoryAutomationSettings.environmentSemanticRecallTimeoutKey:
                String(MemoryAutomationSettings.maximumSemanticRecallTimeoutMilliseconds)
        ]
        try await fixture.run(embedder: embedder, environment: environment) {
            try await fixture.seedGraph(content: "The flush durability boundary keeps recall maintenance in memory")
            // A warm store with an embedder: the recall keeps waiting for the
            // embedding up to its semantic bound, seconds away.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)

            let log = fixture.log
            let turn = Task {
                do {
                    _ = try await runner.sendPrompt(
                        configuration: configuration,
                        prompt: "Explain the flush durability boundary of the recall maintenance",
                        attachments: [],
                        onEvent: { _ in }
                    )
                    log.append("turn-returned")
                } catch is CancellationError {
                    log.append("turn-cancelled")
                } catch {
                    log.append("turn-failed")
                }
            }
            try await eventually("the recall to wait for its embedding") {
                log.contains("embed")
            }
            turn.cancel()
            try await eventually("the cancelled turn to return") {
                log.contains("turn-returned") || log.contains("turn-cancelled") || log.contains("turn-failed")
            }
            #expect(log.contains("turn-cancelled"))
            // The recall was cancelled while its embedding was still held.
            await embedderGate.open()
            try await eventually("the recall to settle") {
                log.contains("embed-cancelled") || log.contains("embed-returned")
            }
            #expect(log.contains("embed-cancelled"))
            #expect(!log.contains("embed-returned"))
            #expect(await fixture.backend.memoryBlocks().allSatisfy { $0 == nil })
            try await fixture.expectNoRecordedMaintenance()
            await runner.shutdown()
        }
    }
}

// MARK: - Background consolidation

@Suite
struct SessionRunnerBackgroundConsolidationTests {
    /// A decision cue plus an observed project file: the ledger offers
    /// evidence, so the turn starts a consolidation (see `MemoryLearningLedger`).
    static let decisionPrompt = "We made a decision: the parser stays in Sources/Parser.swift for this release."

    /// A proposal the consolidation of `decisionPrompt` accepts: it cites the
    /// decision of the prompt and the file the scripted backend reads.
    static let decisionProposal = """
    {"kind":"decision","content":"The parser stays in Sources/Parser.swift for this release","references":["user-decision","read-1"],"causeReferences":[],"prevention":null,"existingID":null}
    """

    /// Runs `body` on a session whose first turn left its consolidation held at the proposal.
    private static func withHeldConsolidation(
        _ body: @Sendable (TurnLifecycleFixture, AgentCoreSessionRunner, AgentCoreSessionConfiguration) async throws -> Void
    ) async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: nil) {
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdProposals()
            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                onEvent: { _ in }
            )
            try await eventually("the consolidation to send its proposal") {
                fixture.log.contains("proposal-start")
            }
            try await body(fixture, runner, configuration)
        }
    }

    @Test("The response returns, and the turn ends, before the consolidation has finished")
    func theResponseDoesNotWaitForTheConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        try await fixture.run(embedder: nil) {
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            await fixture.backend.holdProposals()

            let response = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                onEvent: fixture.recordTurnEnd
            )
            #expect(response.text == "Done.")
            try await eventually("the consolidation to send its proposal") {
                fixture.log.contains("proposal-start")
            }
            // Still held: the turn did not wait for it.
            #expect(!fixture.log.contains("proposal-end"))
            #expect(!fixture.log.contains("proposal-cancelled"))
            let entries = fixture.log.entries()
            let turnEnded = try #require(entries.firstIndex(of: "turn-ended"))
            let proposalStarted = try #require(entries.firstIndex(of: "proposal-start"))
            #expect(turnEnded < proposalStarted)

            await fixture.backend.proposalGate.open()
            await runner.waitForMemoryConsolidation(sessionID: configuration.sessionID)
            #expect(fixture.log.contains("proposal-end"))
            #expect(await runner.backgroundMemoryWork.consolidations.isEmpty)
            await runner.shutdown()
        }
    }

    @Test("The next turn of the same session waits for the pending consolidation")
    func theNextTurnWaitsForThePendingConsolidation() async throws {
        try await Self.withHeldConsolidation { fixture, runner, configuration in
            let next = Task {
                try await runner.sendPrompt(
                    configuration: configuration,
                    prompt: "Thanks, that is all.",
                    attachments: [],
                    onEvent: { _ in }
                )
            }
            // Room for a turn that did not wait to reach the model.
            try await Task.sleep(for: .milliseconds(150))
            #expect(!fixture.log.contains("main-prompt-2"))
            await fixture.backend.proposalGate.open()
            _ = try await next.value

            let entries = fixture.log.entries()
            let proposalEnded = try #require(entries.firstIndex(of: "proposal-end"))
            let secondPrompt = try #require(entries.firstIndex(of: "main-prompt-2"))
            #expect(proposalEnded < secondPrompt)
            await runner.shutdown()
        }
    }

    @Test("Cancelling the next turn while it waits for the pending consolidation returns at once, cancels the consolidation, and starts no recall")
    func cancellingTheNextTurnDuringTheWaitCancelsTheConsolidation() async throws {
        let fixture = try TurnLifecycleFixture()
        defer { fixture.remove() }
        let embedder = RecordingEmbedder(log: fixture.log, gate: nil)
        try await fixture.run(embedder: embedder) {
            try await fixture.seedGraph(content: "The parser stays in Sources/Parser.swift for this release")
            // A warm store with an embedder: a recall that started would ask
            // for its embedding at once.
            _ = try await fixture.registry.store(graphURL: fixture.graphURL)
            let runner = fixture.makeRunner()
            let configuration = fixture.configuration()
            try await runner.createSession(configuration: configuration)
            // A valid proposal, so the consolidation reaches the authorization
            // of its write. A custom interactive authorizer holds it there: the
            // authorization has no deadline of its own (the proposal request
            // has one of 8 s), so only the cancellation can end the wait.
            await fixture.backend.answerProposals(with: Self.decisionProposal)
            let log = fixture.log
            let authorizerGate = TestGate()
            let authorize: AgentToolAuthorizationHandler = { request in
                log.append("authorize:\(request.toolName)")
                do {
                    try await authorizerGate.wait()
                } catch {
                    log.append("authorize-cancelled")
                    return false
                }
                log.append("authorize-answered")
                return true
            }

            _ = try await runner.sendPrompt(
                configuration: configuration,
                prompt: Self.decisionPrompt,
                attachments: [],
                authorizeTool: authorize,
                onEvent: { _ in }
            )
            try await eventually("the consolidation to ask for its authorization") {
                log.contains("authorize:memory.write")
            }
            let embeddingsBefore = log.entries().filter { $0 == "embed" }.count

            let next = Task {
                do {
                    _ = try await runner.sendPrompt(
                        configuration: configuration,
                        prompt: "Thanks, that is all.",
                        attachments: [],
                        onEvent: { _ in }
                    )
                    log.append("next-returned")
                } catch is CancellationError {
                    log.append("next-cancelled")
                } catch {
                    log.append("next-failed")
                }
            }
            // Room for a turn that did not reach the wait for the consolidation.
            try await Task.sleep(for: .milliseconds(150))
            #expect(!log.contains("next-returned"))
            #expect(!log.contains("main-prompt-2"))

            // The authorizer stays held: the turn can only return because the
            // cancellation reached the consolidation it waits for. Without
            // that it would wait for an answer nobody gives, and the polling
            // times out.
            next.cancel()
            do {
                try await eventually("the cancelled turn to return while the consolidation is held") {
                    log.contains("next-returned") || log.contains("next-cancelled") || log.contains("next-failed")
                }
            } catch {
                await authorizerGate.open()
                throw error
            }
            #expect(log.contains("next-cancelled"))
            // The consolidation was cancelled in its authorization, wrote
            // nothing, and left the registry.
            try await eventually("the consolidation to be cancelled") {
                log.contains("authorize-cancelled")
            }
            #expect(!log.contains("authorize-answered"))
            try await eventually("the consolidation to leave the registry") {
                await runner.backgroundMemoryWork.consolidations.isEmpty
            }
            let store = try await fixture.registry.store(graphURL: fixture.graphURL)
            #expect(try await store.entries(includeArchived: true, offset: 0, limit: 10, filter: .none).count == 1)
            // The cancelled turn started no recall and never reached the model.
            // The settle time only gives a recall that did start the chance to
            // show: a correct run never depends on it.
            try await Task.sleep(for: .milliseconds(100))
            #expect(log.entries().filter { $0 == "embed" }.count == embeddingsBefore)
            #expect(!log.contains("main-prompt-2"))
            #expect(await fixture.backend.memoryBlocks().count == 1)

            // The session is not left blocked: the following turn runs.
            let response = try await runner.sendPrompt(
                configuration: configuration,
                prompt: "Thanks, that is all.",
                attachments: [],
                onEvent: { _ in }
            )
            #expect(response.text == "Done.")
            #expect(log.contains("main-prompt-2"))
            await runner.shutdown()
        }
    }

    @Test("Closing the session cancels the pending consolidation, and nothing is written")
    func closingTheSessionCancelsTheConsolidation() async throws {
        try await Self.withHeldConsolidation { fixture, runner, configuration in
            await runner.closeSession(id: configuration.sessionID)
            #expect(await runner.backgroundMemoryWork.consolidations.isEmpty)
            // The proposal stops while its gate is still closed.
            try await eventually("the proposal to be cancelled") {
                fixture.log.contains("proposal-cancelled")
            }
            #expect(!fixture.log.contains("proposal-end"))
            let store = try await fixture.registry.store(graphURL: fixture.graphURL)
            #expect(try await store.entries(includeArchived: true, offset: 0, limit: 10, filter: .none).isEmpty)
            await fixture.backend.proposalGate.open()
            await runner.shutdown()
        }
    }

    @Test("The runner shutdown waits for the pending consolidation before it stops the backend")
    func theShutdownWaitsForTheConsolidation() async throws {
        try await Self.withHeldConsolidation { fixture, runner, configuration in
            let shutdown = Task { await runner.shutdown() }
            // Room for a shutdown that did not wait to stop the backend.
            try await Task.sleep(for: .milliseconds(150))
            #expect(!fixture.log.contains("backend-shutdown"))
            await fixture.backend.proposalGate.open()
            await shutdown.value

            let entries = fixture.log.entries()
            let proposalEnded = try #require(entries.firstIndex(of: "proposal-end"))
            let backendShutdown = try #require(entries.firstIndex(of: "backend-shutdown"))
            #expect(proposalEnded < backendShutdown)
            #expect(!fixture.log.contains("proposal-cancelled"))
        }
    }
}
