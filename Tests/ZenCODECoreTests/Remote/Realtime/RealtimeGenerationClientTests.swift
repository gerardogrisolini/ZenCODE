//
//  RealtimeGenerationClientTests.swift
//  ZenCODECoreTests
//
//  Live generation over scripted sockets with the production dialects.
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODERuntime

@Suite
struct RealtimeGenerationClientTests {
    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func configurationAndTextHistory(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            let original = AgentRuntimeMessage(role: .user, content: "Old question", turnAddition: "Do not replay this")
            let answer = AgentRuntimeMessage(role: .assistant, content: "Old answer")
            await fixture.session(history: AgentRuntimeDynamicContext.inserting("Dynamic context", into: [
                original, AgentRuntimeMessage(role: .tool, content: "Private tool result"), answer
            ]))
            let preload = LiveEventLog()
            let first = try await fixture.client.preloadModel(onEvent: preload.append)
            let second = try await fixture.client.preloadModel(onEvent: preload.append)
            #expect(first == second)
            #expect(first == fixture.client.modelID)
            #expect(preload.loadedModels == [first])
            #expect(await fixture.server.socketCount == 0)

            let events = LiveEventLog()
            let task = MemoryTurnContext.$currentTurnMemoryBlock.withValue("Recall") {
                AgentTurnInstructionContext.$currentTurnInstruction.withValue("Answer in Italian") {
                    fixture.prompt("New question", events: events)
                }
            }
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForText("New question\n\nRecall\n\nAnswer in Italian")
            let setup = try await socket.configuration()
            let instructions = try #require(setup.instructions)
            let paragraphs = instructions.components(separatedBy: "\n\n")
            #expect(paragraphs.count == 4)
            #expect(paragraphs.first == "Speak naturally.")
            #expect(paragraphs.dropFirst().first == "Dynamic context")
            #expect(paragraphs.dropFirst(2).first?.contains("Do not use Markdown") == true)
            #expect(paragraphs.last == "Conversation so far, oldest first:\nUser: Old question\nAssistant: Old answer")
            #expect(setup.toolNames == [fixtureToolWireName])

            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.delta("Buon"))
            await socket.emit(try dialect.delta("giorno"))
            await socket.emit(dialect.turnComplete)
            let response = try await task.value
            #expect(response.text == "Buongiorno")
            #expect(response.stopReason == "stop")
            #expect(response.modelID == fixture.client.modelID)
            #expect(events.content == ["Buon", "giorno"])
            let snapshot = try #require(await fixture.client.snapshotSession(id: liveSessionID))
            #expect(snapshot.dynamicContext == "Dynamic context")
            #expect(snapshot.cacheKey == "fixture-cache")
            #expect(snapshot.allowedToolNames == [fixtureToolName])
            #expect(Array(snapshot.history.suffix(2)) == [
                AgentRuntimeMessage(role: .user, content: "New question", turnAddition: "Recall\n\nAnswer in Italian"),
                AgentRuntimeMessage(role: .assistant, content: "Buongiorno")
            ])
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func toolResultsPreserveTaskLocalsAndWaitForRoundEnd(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            await fixture.session()
            let events = LiveEventLog()
            let turnID = UUID()
            let task = AgentToolAuthorizationContext.$turnID.withValue(turnID) {
                fixture.prompt("Use a tool", events: events)
            }
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Use a tool")
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.tools(["one"]))
            try await socket.waitForResult("one", output: "fixture output one")
            if dialect == .openAI {
                #expect(await socket.responseRequestCount == 1)
                await socket.emit(dialect.turnComplete) // parser emits toolRoundComplete
                try await waitForLiveFixture { await socket.responseRequestCount == 2 }
                await socket.emit(dialect.responseStarted)
                fixture.toolProbe.hold(true)
                await socket.emit(try dialect.tools(["two"]))
                try await waitForLiveFixture { fixture.toolProbe.callIDs == ["one", "two"] }
                await socket.emit(dialect.turnComplete)
                fixture.toolProbe.hold(false)
                try await socket.waitForResult("two", output: "fixture output two")
                try await waitForLiveFixture { await socket.responseRequestCount == 3 }
                let ordering = await socket.toolAndResponseOrder
                #expect(ordering == ["response", "one", "response", "two", "response"])
                await socket.emit(dialect.responseStarted)
            }
            await socket.emit(try dialect.delta("Done"))
            await socket.emit(dialect.turnComplete)
            #expect(try await task.value.text == "Done")
            let expectedIDs = dialect == .openAI ? ["one", "two"] : ["one"]
            #expect(fixture.toolProbe.callIDs == expectedIDs)
            #expect(fixture.toolProbe.turnIDs == expectedIDs.map { _ in turnID })
            #expect(events.startedTools == expectedIDs.map { _ in fixtureToolName })
            #expect(events.completedToolStatuses == expectedIDs.map { _ in .completed })
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func changedInstructionsOpenFreshSocket(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            await fixture.session()
            let first = fixture.prompt("First question")
            defer { first.cancel() }
            let old = try await fixture.socket()
            try await old.waitForPrompt("First question")
            if dialect == .gemini { await old.emit(Self.handle) }
            await old.emit(dialect.responseStarted)
            await old.emit(try dialect.delta("First answer"))
            await old.emit(dialect.turnComplete)
            _ = try await first.value

            await fixture.client.updateSessionOptions(
                id: liveSessionID, systemPrompt: "A different system prompt.", allowedToolNames: [fixtureToolName],
                thinkingSelection: nil, preserveThinking: true
            )
            let second = fixture.prompt("Second question")
            defer { second.cancel() }
            let fresh = try await fixture.socket(index: 1)
            try await fresh.waitForPrompt("Second question")
            let setup = try await fresh.configuration()
            #expect(setup.resumptionHandle == nil)
            #expect(setup.instructions?.hasPrefix("A different system prompt.\n\n") == true)
            #expect(setup.instructions?.hasSuffix("User: First question\nAssistant: First answer") == true)
            #expect(await old.isClosed)
            await fresh.emit(dialect.turnComplete)
            _ = try await second.value
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func cancellationDrainsServerTurn(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            await fixture.session()
            let events = LiveEventLog()
            let task = fixture.prompt("Cancel me", events: events)
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Cancel me")
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.delta("Partial"))
            try await waitForLiveFixture { events.content == ["Partial"] }
            task.cancel()
            do {
                _ = try await task.value
                Issue.record("Expected CancellationError")
            } catch is CancellationError {}
            if dialect == .openAI {
                try await waitForLiveFixture { await socket.sentType("response.cancel") }
            }
            await socket.emit(try dialect.delta("Discard me"))
            await socket.emit(try dialect.tools(["late"]))
            await socket.emit(dialect.providerFailure)
            try await socket.waitForResult("late", output: "Tool execution cancelled before dispatch.")
            let next = fixture.prompt("Follow-up")
            defer { next.cancel() }
            await socket.emit(dialect.interrupted)
            try await socket.waitForPrompt("Follow-up", requestCount: 2)
            await socket.emit(dialect.responseStarted)
            await socket.emit(try dialect.delta("Fresh"))
            await socket.emit(dialect.turnComplete)
            #expect(try await next.value.text == "Fresh")
            #expect(events.content == ["Partial"])
            #expect(fixture.toolProbe.callIDs.isEmpty)
            if dialect == .openAI { #expect(await socket.responseRequestCount == 2) }
            let snapshot = try #require(await fixture.client.snapshotSession(id: liveSessionID))
            #expect(snapshot.history.map(\.content) == ["Cancel me", "Partial", "Follow-up", "Fresh"])
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func rejectsAttachmentsBeforeOpening(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            do {
                _ = try await fixture.client.sendPrompt(
                    sessionID: liveSessionID, prompt: "An image",
                    attachments: [AgentRuntimeAttachment(kind: .image, originalFilename: "test.png")],
                    onEvent: { _ in }
                )
                Issue.record("Expected attachments to be rejected")
            } catch let error as RealtimeGenerationClientError {
                #expect(error.localizedDescription == "Live models do not accept attachments.")
            }
            #expect(await fixture.server.socketCount == 0)
        }
    }

    @Test
    func geminiGoAwayResumesAfterActiveResponse() async throws {
        try await withLiveFixture(.gemini) { fixture in
            await fixture.session()
            let events = LiveEventLog()
            let task = fixture.prompt("Please continue", events: events)
            defer { task.cancel() }
            let old = try await fixture.socket()
            try await old.waitForPrompt("Please continue")
            await old.emit(try fixture.dialect.delta("Before migration"))
            await old.emit(Self.handle)
            await old.emit(Self.goAway)
            await old.emit(try fixture.dialect.delta(" and after notice"))
            try await waitForLiveFixture { events.content.count == 2 }
            #expect(await fixture.server.socketCount == 1)
            await old.emit(fixture.dialect.turnComplete)
            #expect(try await task.value.text == "Before migration and after notice")
            let resumed = try await fixture.socket(index: 1)
            let setup = try await resumed.configuration()
            #expect(setup.resumptionHandle == "resume-fixture")
            #expect(setup.instructions?.contains("Conversation so far") == false)
            #expect(await old.isClosed)
        }
    }

    @Test
    func openAIDropReopensWithPartialHistoryWithoutReplayingPrompt() async throws {
        try await withLiveFixture(.openAI) { fixture in
            await fixture.session()
            let events = LiveEventLog()
            let task = fixture.prompt("Do not replay me", events: events)
            defer { task.cancel() }
            let old = try await fixture.socket()
            try await old.waitForPrompt("Do not replay me")
            await old.emit(fixture.dialect.responseStarted)
            await old.emit(try fixture.dialect.delta("Partial answer"))
            try await waitForLiveFixture { events.content == ["Partial answer"] }
            await old.drop(.network)
            do {
                _ = try await task.value
                Issue.record("Expected a network failure")
            } catch let failure as RealtimeFailure {
                #expect(failure.cause == .network)
                #expect(failure.providerName == fixture.client.providerDisplayName)
            }
            let replacement = try await fixture.socket(index: 1)
            let setup = try await replacement.configuration()
            #expect(setup.instructions?.hasSuffix("User: Do not replay me\nAssistant: Partial answer") == true)
            let next = fixture.prompt("Only this new prompt")
            defer { next.cancel() }
            try await replacement.waitForPrompt("Only this new prompt")
            #expect(await replacement.promptTexts == ["Only this new prompt"])
            await replacement.emit(fixture.dialect.turnComplete)
            _ = try await next.value
        }
    }

    @Test
    func geminiExpiredHandleFallsBackToHistory() async throws {
        try await withLiveFixture(.gemini, rejecting: [1]) { fixture in
            await fixture.session()
            let task = fixture.prompt("Remember this")
            defer { task.cancel() }
            let old = try await fixture.socket()
            try await old.waitForPrompt("Remember this")
            await old.emit(try fixture.dialect.delta("The answer"))
            await old.emit(Self.handle)
            await old.emit(Self.goAway)
            await old.emit(fixture.dialect.turnComplete)
            _ = try await task.value
            let rejected = try await fixture.socket(index: 1)
            let attempted = try await rejected.configuration()
            #expect(attempted.resumptionHandle == "resume-fixture")
            let fresh = try await fixture.socket(index: 2)
            let setup = try await fresh.configuration()
            #expect(setup.resumptionHandle == nil)
            #expect(setup.instructions?.hasSuffix("User: Remember this\nAssistant: The answer") == true)
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func outOfTurnToolGetsNoActiveTurn(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            await fixture.session()
            let task = fixture.prompt("Say hello")
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Say hello")
            await socket.emit(dialect.turnComplete)
            _ = try await task.value
            await socket.emit(try dialect.tools(["out-of-turn"]))
            try await socket.waitForResult("out-of-turn", output: "No active turn.")
            #expect(fixture.toolProbe.callIDs.isEmpty)
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func inactivityClosesSocket(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect, idleTimeout: .milliseconds(500)) { fixture in
            await fixture.session()
            let task = fixture.prompt("Wait for silence")
            defer { task.cancel() }
            let socket = try await fixture.socket()
            do {
                _ = try await task.value
                Issue.record("Expected a turn timeout")
            } catch let failure as RealtimeFailure {
                #expect(failure.cause == .timeout)
                #expect(failure.providerName == fixture.client.providerDisplayName)
            }
            try await waitForLiveFixture { await socket.isClosed }
            #expect(await fixture.server.socketCount == 1)
        }
    }

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func providerErrorOmitsCredentialsAndProviderText(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            await fixture.session()
            let task = fixture.prompt("Report failure")
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Report failure")
            await socket.emit(dialect.providerFailure)
            do {
                _ = try await task.value
                Issue.record("Expected a provider failure")
            } catch let failure as RealtimeFailure {
                #expect(failure.providerName == fixture.client.providerDisplayName)
                #expect(!failure.localizedDescription.contains(fixtureSecret))
                #expect(!failure.localizedDescription.contains(fixtureEndpoint.absoluteString))
                #expect(!failure.localizedDescription.contains("untrusted provider text"))
                #expect(!String(reflecting: failure).contains(fixtureSecret))
            }
            try await waitForLiveFixture { await socket.isClosed }
        }
    }

    @Test
    func geminiCancelsPendingToolButNotTheOneAlreadyRunning() async throws {
        try await withLiveFixture(.gemini) { fixture in
            await fixture.session()
            fixture.toolProbe.hold(true)
            let task = fixture.prompt("Use both tools")
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Use both tools")
            await socket.emit(try fixture.dialect.tools(["running"]))
            try await waitForLiveFixture { fixture.toolProbe.callIDs == ["running"] }
            await socket.emit(#"{"toolCallCancellation":{"ids":["running","pending"]}}"#)
            // The pump sees the cancellation before either queued call.
            await socket.emit(try fixture.dialect.tools(["pending", "barrier"]))
            fixture.toolProbe.hold(false)
            try await socket.waitForResult("running", output: "fixture output running")
            try await socket.waitForResult("barrier", output: "fixture output barrier")
            await socket.emit(fixture.dialect.turnComplete)
            _ = try await task.value
            #expect(fixture.toolProbe.callIDs == ["running", "barrier"])
            #expect(await socket.result(for: "pending") == nil)
        }
    }

    @Test
    func invalidToolArgumentsReturnFailedResult() async throws {
        try await withLiveFixture(.openAI) { fixture in
            await fixture.session()
            let events = LiveEventLog()
            let task = fixture.prompt("Try invalid arguments", events: events)
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Try invalid arguments")
            await socket.emit(fixture.dialect.responseStarted)
            await socket.emit(try fixture.dialect.tools(["invalid"], arguments: "[]"))
            try await socket.waitForResult("invalid", output: "Tool arguments must be a JSON object.")
            await socket.emit(fixture.dialect.turnComplete)
            try await waitForLiveFixture { await socket.responseRequestCount == 2 }
            await socket.emit(fixture.dialect.responseStarted)
            await socket.emit(fixture.dialect.turnComplete)
            _ = try await task.value
            #expect(fixture.toolProbe.callIDs.isEmpty)
            #expect(events.completedToolStatuses == [.failed])
        }
    }

    private static let handle = #"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"resume-fixture"}}"#
    private static let goAway = #"{"goAway":{"timeLeft":"20s"}}"#
    private static let utteranceComplete = #"{"serverContent":{"turnComplete":true,"interactionStatus":"IN_PROGRESS"}}"#
    private static let interactionComplete = #"{"serverContent":{"turnComplete":true,"interactionStatus":"IDLE"}}"#

    private static func thought(_ text: String) throws -> String {
        try RealtimeWireJSON.encode(["serverContent": ["modelTurn": ["parts": [["text": text, "thought": true]]]]])
    }

    // MARK: - Thinking

    @Test(arguments: LiveFixtureDialect.allCases)
    fileprivate func thinkingSelectionConfiguresTheSession(dialect: LiveFixtureDialect) async throws {
        try await withLiveFixture(dialect) { fixture in
            await fixture.session(thinkingSelection: .high)
            let task = fixture.prompt("Think hard")
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Think hard")
            let setup = try await socket.configuration()
            if dialect == .gemini {
                #expect(setup.thinkingLevel == "HIGH")
                #expect(setup.includesThoughts == true)
                #expect(setup.toolBehaviors == ["NON_BLOCKING"])
            } else {
                // OpenAI-style sessions have no thinking level.
                #expect(setup.thinkingLevel == nil)
                #expect(setup.includesThoughts == nil)
                #expect(setup.toolBehaviors == [nil])
            }
            await socket.emit(dialect.turnComplete)
            _ = try await task.value
        }
    }

    @Test
    func geminiThinkingTextTurnSpansItsUtterancesAndTools() async throws {
        try await withLiveFixture(.gemini) { fixture in
            await fixture.session(thinkingSelection: .low)
            let events = LiveEventLog()
            let task = fixture.prompt("Check the file", events: events)
            defer { task.cancel() }
            let socket = try await fixture.socket()
            try await socket.waitForPrompt("Check the file")
            await socket.emit(try Self.thought("Looking for the file."))
            await socket.emit(try fixture.dialect.delta("Let me check."))
            // The first utterance ends, the interaction goes on in the background.
            await socket.emit(Self.utteranceComplete)
            await socket.emit(try fixture.dialect.tools(["one"]))
            try await socket.waitForResult("one", output: "fixture output one")
            await socket.emit(try Self.thought("Found it."))
            await socket.emit(try fixture.dialect.delta("It is there."))
            await socket.emit(Self.interactionComplete)

            let response = try await task.value
            #expect(response.text == "Let me check.\n\nIt is there.")
            #expect(response.stopReason == "stop")
            #expect(events.content == ["Let me check.", "\n\nIt is there."])
            #expect(events.thoughts == ["Looking for the file.", "Found it."])
            #expect(fixture.toolProbe.callIDs == ["one"])
            #expect(events.startedTools == [fixtureToolName])
            #expect(events.completedToolStatuses == [.completed])
            // The reasoning joins neither the answer nor the history.
            let snapshot = try #require(await fixture.client.snapshotSession(id: liveSessionID))
            #expect(Array(snapshot.history.suffix(2)) == [
                AgentRuntimeMessage(role: .user, content: "Check the file"),
                AgentRuntimeMessage(role: .assistant, content: "Let me check.\n\nIt is there.")
            ])
        }
    }

    @Test
    func geminiGoAwayWaitsForTheInteractionInProgress() async throws {
        try await withLiveFixture(.gemini) { fixture in
            await fixture.session(thinkingSelection: .low)
            let events = LiveEventLog()
            let task = fixture.prompt("Think it over", events: events)
            defer { task.cancel() }
            let old = try await fixture.socket()
            try await old.waitForPrompt("Think it over")
            await old.emit(try fixture.dialect.delta("Let me think."))
            await old.emit(Self.handle)
            await old.emit(Self.utteranceComplete)
            await old.emit(Self.goAway)
            await old.emit(try Self.thought("Still reasoning."))
            // The turn and its socket outlive the notice while the model
            // reasons in the background.
            try await waitForLiveFixture { events.thoughts == ["Still reasoning."] }
            #expect(await fixture.server.socketCount == 1)
            #expect(!(await old.isClosed))

            await old.emit(try fixture.dialect.delta("Done."))
            await old.emit(Self.interactionComplete)
            #expect(try await task.value.text == "Let me think.\n\nDone.")
            // Then the connection moves, resuming the session.
            let resumed = try await fixture.socket(index: 1)
            let setup = try await resumed.configuration()
            #expect(setup.resumptionHandle == "resume-fixture")
            #expect(setup.thinkingLevel == "LOW")
            #expect(await old.isClosed)
        }
    }

    @Test
    func geminiThinkingChangeOpensAFreshSocketAtTheNextPrompt() async throws {
        try await withLiveFixture(.gemini) { fixture in
            await fixture.session()
            let first = fixture.prompt("First question")
            defer { first.cancel() }
            let old = try await fixture.socket()
            try await old.waitForPrompt("First question")
            #expect(try await old.configuration().thinkingLevel == nil)
            await old.emit(Self.handle)
            await old.emit(try fixture.dialect.delta("First answer"))
            await old.emit(fixture.dialect.turnComplete)
            _ = try await first.value

            // A selection sent as no level keeps the session.
            await fixture.client.updateSessionOptions(
                id: liveSessionID, systemPrompt: "Speak naturally.", allowedToolNames: [fixtureToolName],
                thinkingSelection: .minimal, preserveThinking: false
            )
            let second = fixture.prompt("Second question")
            defer { second.cancel() }
            try await old.waitForPrompt("Second question")
            await old.emit(fixture.dialect.turnComplete)
            _ = try await second.value
            #expect(await fixture.server.socketCount == 1)

            await fixture.client.updateSessionOptions(
                id: liveSessionID, systemPrompt: "Speak naturally.", allowedToolNames: [fixtureToolName],
                thinkingSelection: .medium, preserveThinking: false
            )
            let third = fixture.prompt("Third question")
            defer { third.cancel() }
            let fresh = try await fixture.socket(index: 1)
            try await fresh.waitForPrompt("Third question")
            let setup = try await fresh.configuration()
            #expect(setup.thinkingLevel == "MEDIUM")
            #expect(setup.includesThoughts == true)
            #expect(setup.toolBehaviors == ["NON_BLOCKING"])
            // The new session does not resume the old one: it gets the
            // conversation as a summary.
            #expect(setup.resumptionHandle == nil)
            #expect(setup.instructions?.contains("User: First question\nAssistant: First answer") == true)
            #expect(await old.isClosed)
            await fresh.emit(fixture.dialect.turnComplete)
            _ = try await third.value
        }
    }
}

private let liveSessionID = "live-fixture-session"
private let fixtureToolName = "fixture.echo"
private let fixtureToolWireName = "tool_fixture_echo"
private let fixtureSecret = "do-not-leak-live-fixture-key"
private let fixtureEndpoint = URL(string: "wss://live.invalid/realtime?private=do-not-log-query")!

fileprivate enum LiveFixtureDialect: CaseIterable, Sendable {
    case gemini, openAI

    var entry: RealtimeProviderEntry {
        switch self {
        case .gemini: RealtimeModelRegistry.entries[0]
        case .openAI: RealtimeModelRegistry.entries[1]
        }
    }

    var greeting: String? { self == .openAI ? #"{"type":"session.created"}"# : nil }
    var ready: String { self == .gemini ? #"{"setupComplete":{}}"# : #"{"type":"session.updated"}"# }
    var responseStarted: String? { self == .openAI ? #"{"type":"response.created"}"# : nil }
    var turnComplete: String {
        self == .gemini ? #"{"serverContent":{"turnComplete":true}}"# : #"{"type":"response.done"}"#
    }
    var interrupted: String {
        self == .gemini
            ? #"{"serverContent":{"interrupted":true}}"#
            : #"{"type":"response.done","response":{"status":"cancelled"}}"#
    }
    var providerFailure: String {
        let error = "untrusted provider text \(fixtureSecret) \(fixtureEndpoint.absoluteString)"
        switch self {
        case .gemini: return #"{"error":{"code":400,"message":"\#(error)"}}"#
        case .openAI: return #"{"type":"error","error":{"message":"\#(error)"}}"#
        }
    }

    func delta(_ text: String) throws -> String {
        switch self {
        case .gemini:
            try RealtimeWireJSON.encode(["serverContent": ["outputTranscription": ["text": text]]])
        case .openAI:
            try RealtimeWireJSON.encode(["type": "response.output_audio_transcript.delta", "delta": text])
        }
    }

    func tools(_ ids: [String], arguments: String = "{}") throws -> String {
        switch self {
        case .gemini:
            return try RealtimeWireJSON.encode(["toolCall": ["functionCalls": ids.map { id in
                ["name": fixtureToolWireName, "id": id, "args": [String: String]()]
            }]])
        case .openAI:
            let id = try #require(ids.first)
            return try RealtimeWireJSON.encode([
                "type": "response.function_call_arguments.done", "call_id": id,
                "name": fixtureToolWireName, "arguments": arguments
            ])
        }
    }
}

private func waitForLiveFixture(
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !(await condition()) {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for the scripted live session")
        try await Task.sleep(for: .milliseconds(5))
    }
}

private final class LiveEventLog: Sendable {
    private let events = Mutex<[DirectAgentEvent]>([])

    func append(_ event: DirectAgentEvent) { events.withLock { $0.append(event) } }

    var content: [String] {
        events.withLock { $0.compactMap { if case let .content(text) = $0 { text } else { nil } } }
    }
    var thoughts: [String] {
        events.withLock { $0.compactMap { if case let .thought(text) = $0 { text } else { nil } } }
    }
    var loadedModels: [String] {
        events.withLock { $0.compactMap { if case let .modelLoaded(model) = $0 { model } else { nil } } }
    }
    var startedTools: [String] {
        events.withLock { $0.compactMap { if case let .toolCallStarted(call) = $0 { call.name } else { nil } } }
    }
    var completedToolStatuses: [DirectAgentToolResult.Status] {
        events.withLock { $0.compactMap { if case let .toolCallCompleted(_, result) = $0 { result.status } else { nil } } }
    }
}

private final class LiveToolProbe: Sendable {
    private let state = Mutex((held: false, calls: [(String, UUID?)]()))
    var callIDs: [String] { state.withLock { $0.calls.map(\.0) } }
    var turnIDs: [UUID?] { state.withLock { $0.calls.map(\.1) } }
    func hold(_ held: Bool) { state.withLock { $0.held = held } }

    func execute(_ call: AgentToolCall) async throws -> String {
        state.withLock { $0.calls.append((call.id, AgentToolAuthorizationContext.turnID)) }
        try await waitForLiveFixture { self.state.withLock { !$0.held } }
        return "fixture output \(call.id)"
    }
}

private struct LiveFixture: Sendable {
    let dialect: LiveFixtureDialect
    let workspace: URL
    let server: LiveScriptServer
    let client: RealtimeGenerationClient
    let toolProbe: LiveToolProbe

    func session(history: [AgentRuntimeMessage] = [], thinkingSelection: AgentThinkingSelection? = nil) async {
        await client.createSession(
            id: liveSessionID, cwd: workspace.path, systemPrompt: "Speak naturally.", history: history,
            cacheKey: "fixture-cache", allowedToolNames: [fixtureToolName], thinkingSelection: thinkingSelection
        )
    }

    func prompt(_ text: String, events: LiveEventLog = LiveEventLog()) -> Task<DirectAgentResponse, any Error> {
        Task {
            try await client.sendPrompt(sessionID: liveSessionID, prompt: text, attachments: [], onEvent: events.append)
        }
    }

    func socket(index: Int = 0) async throws -> LiveScriptSocket {
        try await waitForLiveFixture { await server.socketCount > index }
        return try #require(await server.socket(at: index))
    }
}

private func withLiveFixture(
    _ dialect: LiveFixtureDialect,
    idleTimeout: Duration = RealtimeClientTiming.production.turnIdleTimeout,
    rejecting: Set<Int> = [],
    _ body: (LiveFixture) async throws -> Void
) async throws {
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: workspace) }
    let server = LiveScriptServer(dialect: dialect, rejecting: rejecting)
    let toolProbe = LiveToolProbe()
    let client = RealtimeGenerationClient(
        configuration: AgentRuntimeConfiguration(
            modelID: "fixture-live", workingDirectory: workspace, maxToolRounds: 8, toolAuthorizationHandler: nil
        ),
        match: RealtimeModelMatch(
            entry: dialect.entry,
            modelID: "fixture-live",
            endpoint: fixtureEndpoint,
            headers: [RemoteHTTPHeader(name: "Authorization", value: "Bearer \(fixtureSecret)")],
            providerDisplayName: dialect.entry.displayName
        ),
        swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
        socketFactory: { await server.connect() },
        // The production deadlines, except the idle one a test shortens to
        // see it expire: they only bound a failure.
        timing: RealtimeClientTiming(turnIdleTimeout: idleTimeout)
    )
    await client.updateToolProviders([
        AgentToolProvider(
            tools: [fixtureToolName, "fixture.hidden"].map { name in
                ToolDescriptor(name: name, description: "Fixture tool", inputSchema: #"{"type":"object"}"#)
            },
            executor: toolProbe.execute
        )
    ], sessionID: liveSessionID)
    let fixture = LiveFixture(dialect: dialect, workspace: workspace, server: server, client: client, toolProbe: toolProbe)
    do {
        try await body(fixture)
    } catch {
        await client.shutdown()
        throw error
    }
    await client.shutdown()
}

private actor LiveScriptServer {
    let dialect: LiveFixtureDialect
    let rejecting: Set<Int>
    var sockets: [LiveScriptSocket] = []

    init(dialect: LiveFixtureDialect, rejecting: Set<Int>) {
        self.dialect = dialect
        self.rejecting = rejecting
    }

    var socketCount: Int { sockets.count }
    func socket(at index: Int) -> LiveScriptSocket? { sockets.indices.contains(index) ? sockets[index] : nil }

    func connect() -> LiveScriptSocket {
        let socket = LiveScriptSocket(dialect: dialect, reject: rejecting.contains(sockets.count))
        sockets.append(socket)
        return socket
    }
}

private actor LiveScriptSocket: RealtimeSocket {
    struct Configuration: Sendable {
        let instructions: String?
        let toolNames: [String]
        let resumptionHandle: String?
        /// `thinkingConfig.thinkingLevel` and `thinkingConfig.includeThoughts`.
        var thinkingLevel: String?
        var includesThoughts: Bool?
        /// The `behavior` of each tool declaration, in order.
        var toolBehaviors: [String?] = []
    }

    private let dialect: LiveFixtureDialect
    private let reject: Bool
    private var sent: [String] = []
    private var incoming: [String]
    private var reader: CheckedContinuation<String?, any Error>?
    private var dropped: RealtimeFailure?
    private(set) var isClosed = false

    init(dialect: LiveFixtureDialect, reject: Bool) {
        self.dialect = dialect
        self.reject = reject
        incoming = dialect.greeting.map { [$0] } ?? []
    }

    func send(_ text: String) throws {
        sent.append(text)
        let message = try RealtimeWireJSON.decodeObject(text)
        if message["setup"] != nil || message["type"] as? String == "session.update" {
            emit(reject ? dialect.providerFailure : dialect.ready)
        }
    }

    func receive() async throws -> String? {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if let dropped { throw dropped }
        if isClosed { return nil }
        return try await withCheckedThrowingContinuation { reader = $0 }
    }

    func close() {
        isClosed = true
        incoming.removeAll()
        reader?.resume(returning: nil)
        reader = nil
    }

    func emit(_ text: String?) {
        guard let text, !isClosed, dropped == nil else { return }
        if let reader {
            self.reader = nil
            reader.resume(returning: text)
        } else {
            incoming.append(text)
        }
    }

    func drop(_ cause: RealtimeFailure.Cause) {
        let failure = RealtimeFailure(cause)
        dropped = failure
        reader?.resume(throwing: failure)
        reader = nil
    }

    private var messages: [[String: Any]] { sent.compactMap { try? RealtimeWireJSON.decodeObject($0) } }
    var responseRequestCount: Int { messages.filter { $0["type"] as? String == "response.create" }.count }
    func sentType(_ type: String) -> Bool { messages.contains { $0["type"] as? String == type } }

    var promptTexts: [String] {
        messages.compactMap { message in
            if dialect == .gemini { return (message["realtimeInput"] as? [String: Any])?["text"] as? String }
            let item = message["item"] as? [String: Any]
            return (item?["content"] as? [[String: Any]])?.first?["text"] as? String
        }
    }

    var toolAndResponseOrder: [String] {
        messages.compactMap { message in
            if message["type"] as? String == "response.create" { return "response" }
            return (message["item"] as? [String: Any])?["call_id"] as? String
        }
    }

    func result(for id: String) -> String? {
        for message in messages {
            if dialect == .gemini {
                let response = message["toolResponse"] as? [String: Any]
                let calls = response?["functionResponses"] as? [[String: Any]]
                let call = calls?.first { $0["id"] as? String == id }
                if let output = (call?["response"] as? [String: Any])?["result"] as? String { return output }
            } else if let item = message["item"] as? [String: Any], item["call_id"] as? String == id {
                return item["output"] as? String
            }
        }
        return nil
    }

    func waitForText(_ text: String) async throws {
        try await waitForLiveFixture { self.promptTexts.contains(text) }
    }

    func waitForPrompt(_ text: String, requestCount: Int = 1) async throws {
        try await waitForLiveFixture {
            self.promptTexts.contains(text) && (self.dialect == .gemini || self.responseRequestCount >= requestCount)
        }
    }

    func waitForResult(_ id: String, output: String) async throws {
        try await waitForLiveFixture { self.result(for: id) != nil }
        #expect(result(for: id) == output)
    }

    func configuration() async throws -> Configuration {
        try await waitForLiveFixture { !self.sent.isEmpty }
        let message = try #require(messages.first)
        if dialect == .gemini {
            let setup = try #require(message["setup"] as? [String: Any])
            let system = setup["systemInstruction"] as? [String: Any]
            let instructions = (system?["parts"] as? [[String: Any]])?.first?["text"] as? String
            let tools = (setup["tools"] as? [[String: Any]])?.first?["functionDeclarations"] as? [[String: Any]]
            let handle = (setup["sessionResumption"] as? [String: Any])?["handle"] as? String
            let thinking = (setup["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
            return Configuration(
                instructions: instructions, toolNames: tools?.compactMap { $0["name"] as? String } ?? [],
                resumptionHandle: handle, thinkingLevel: thinking?["thinkingLevel"] as? String,
                includesThoughts: thinking?["includeThoughts"] as? Bool,
                toolBehaviors: tools?.map { $0["behavior"] as? String } ?? []
            )
        }
        let session = try #require(message["session"] as? [String: Any])
        let tools = session["tools"] as? [[String: Any]]
        return Configuration(
            instructions: session["instructions"] as? String,
            toolNames: tools?.compactMap { $0["name"] as? String } ?? [],
            resumptionHandle: nil,
            toolBehaviors: tools?.map { $0["behavior"] as? String } ?? []
        )
    }
}
