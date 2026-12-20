//
//  TerminalSubAgentDetailVoiceTests.swift
//  ZenCODECoreTests
//
//  `/voice` on a model without live voice while the `/subagent` detail shows
//  an agent: the answers that agent adds are read instead of the main chat's.
//  The transcripts, the snapshot stream and the reader are scripted: no
//  audio, no profile, no terminal.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

private struct SpokenBlock: Equatable {
    let agentID: String
    let text: String
}

/// The agents' histories and snapshot stream, and what the detail read aloud.
@ChatSessionActor
private final class DetailVoiceScript {
    var kinds: [String: [ChatTurnEntry.Kind]] = [:]
    var spoken: [SpokenBlock] = []
    var modes: [Bool] = []
    private(set) var subscriptions = 0
    private(set) var heldReads = 0
    private var revision: UInt64 = 1
    private var continuation: AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]>.Continuation?
    private var heldAgentID: String?
    private var held: CheckedContinuation<Void, Never>?

    static func snapshot(_ id: String, revision: UInt64 = 1) -> DirectSubAgentRuntime.AgentSnapshot {
        DirectSubAgentRuntime.AgentSnapshot(
            id: id,
            name: id,
            status: .running,
            pending: true,
            latestOutput: nil,
            executionRevision: revision,
            latestError: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    func stream() -> AsyncStream<[DirectSubAgentRuntime.AgentSnapshot]> {
        continuation?.finish()
        let (stream, continuation) = AsyncStream.makeStream(of: [DirectSubAgentRuntime.AgentSnapshot].self)
        self.continuation = continuation
        subscriptions += 1
        return stream
    }

    /// The history of `agentID`; the read held by ``append(_:to:holdingTheRead:)``
    /// answers only after ``releaseHeldRead()``, with the history of then.
    func transcript(_ agentID: String) async -> ChatSubAgentTranscript? {
        if heldAgentID == agentID {
            heldAgentID = nil
            heldReads += 1
            await withCheckedContinuation { held = $0 }
        }
        return ChatSubAgentTranscript(agentID: agentID, kinds: kinds[agentID] ?? [])
    }

    /// Adds `added` to the history of `agentID` and publishes a lifecycle
    /// change of every agent, which the detail reads at once.
    func append(_ added: [ChatTurnEntry.Kind], to agentID: String, holdingTheRead: Bool = false) {
        kinds[agentID, default: []] += added
        if holdingTheRead { heldAgentID = agentID }
        revision += 1
        continuation?.yield(kinds.keys.sorted().map { Self.snapshot($0, revision: revision) })
    }

    func releaseHeldRead() {
        held?.resume()
        held = nil
    }
}

@Suite
@ChatSessionActor
struct TerminalSubAgentDetailVoiceTests {
    private final class VoiceHost: VoiceModeSessionHost {
        var spoken: [String] = []

        func voiceModeUsesRealtimeModel() async -> Bool { false }
        func voiceModeModelIdentifier() async -> String? { "text" }
        func voiceModeAttachRealtimeVoice() async throws -> RealtimeVoiceLink? { nil }
        func voiceModeShowSystemMessage(_ text: String) async {}
        func voiceModeShowFailureMessage(_ text: String) async {}
        func voiceModeDidStart() async {}
        func voiceModeDidStop() async {}
        nonisolated func voiceModeDeliverSpeakingChanged(_ isSpeaking: Bool) async {}
    }

    private static let prompt = ChatTurnEntry.Kind.userPrompt(text: "Compito", attachments: [], origin: .unknown)
    private static let call = DirectAgentToolCall(
        id: "call_1",
        name: "local.read",
        argumentsObject: ["path": "README.md"],
        argumentsJSON: "{}"
    )

    /// Polls `condition` for at most 30 seconds.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    @Test("The detail reads aloud only the answers its agent adds, in order, and every selection starts over")
    func detailReadsOnlyNewAnswersOfTheAgentShown() async throws {
        let script = DetailVoiceScript()
        script.kinds = [
            "agent_a": [Self.prompt, .assistantText("A: storico")],
            "agent_b": [Self.prompt, .assistantText("B: storico")],
        ]
        let controller = TerminalSubAgentDetailController(environment: .init(
            snapshotEvents: { await script.stream() },
            transcript: { await script.transcript($0) },
            viewport: { (rows: 24, columns: 80) },
            present: { _ in },
            isCancelled: { false },
            onClosed: { _ in },
            modeDidChange: { script.modes.append($0) },
            readAloud: { script.spoken.append(SpokenBlock(agentID: $0, text: $1)) },
            standardErrorIsTerminal: false,
            updateInterval: .milliseconds(1),
            viewportPollInterval: .seconds(3600),
            subscribeResize: { _ in {} }
        ))
        defer {
            script.releaseHeldRead()
            controller.stop()
        }
        controller.open(choosing: [DetailVoiceScript.snapshot("agent_a"), DetailVoiceScript.snapshot("agent_b")])

        // The first read of the agent only sets where reading starts; the
        // intermediate and final answers come next, without reasoning or tools.
        await controller.handle(.confirm)
        try await waitUntil { controller.panel.availability == .available && script.subscriptions == 1 }
        script.append(
            [.thought("Penso"), .assistantText("A: intermedio"), .toolCallStarted(Self.call), .assistantText("A: finale")],
            to: "agent_a"
        )
        try await waitUntil { script.spoken.count == 2 }

        // A read still in flight when the agent is left, the list, and the
        // history of the next agent read nothing.
        script.append([.assistantText("A: dopo l'uscita")], to: "agent_a", holdingTheRead: true)
        try await waitUntil { script.heldReads == 1 }
        await controller.handle(.close)
        script.releaseHeldRead()
        await controller.handle(.focusNext)
        await controller.handle(.confirm)
        try await waitUntil { controller.panel.availability == .available && script.subscriptions == 2 }
        script.append([.assistantText("B: nuovo")], to: "agent_b")
        try await waitUntil { script.spoken.count == 3 }

        #expect(script.spoken == [
            SpokenBlock(agentID: "agent_a", text: "A: intermedio"),
            SpokenBlock(agentID: "agent_a", text: "A: finale"),
            SpokenBlock(agentID: "agent_b", text: "B: nuovo"),
        ])
        #expect(script.modes == [false, true, false])
    }

    @Test("While an agent's detail is read the main chat is not, and every move stops the reading of the source left")
    func readingFocusReplacesTheMainChat() async throws {
        let host = VoiceHost()
        let session = VoiceModeSession()
        let (blocked, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        session.makeTextToSpeechController = { callbacks in
            .ready(TextToSpeechController(callbacks: callbacks) { @ChatSessionActor text in
                if text == "Chat: lunga" { for await _ in blocked {} }
                try Task.checkCancellation()
                host.spoken.append(text)
                return true
            })
        }
        await session.setHost(host)
        await session.handleCommand("/voice on")
        let reader = try #require(session.controller as? TextToSpeechController)
        let focus = TerminalVoiceReadingFocus(session: session)
        func waitForSilence() async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while await reader.isSpeaking, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await !reader.isSpeaking)
        }

        await focus.readMainChatBlock("Chat: lunga")
        await focus.readMainChatBlock("Chat: in coda")
        await focus.focus(on: "agent_a")
        #expect(await !reader.isSpeaking)
        await focus.readMainChatBlock("Chat: durante il dettaglio")
        await focus.readSubAgentBlock("B: non in dettaglio", agentID: "agent_b")
        await focus.readSubAgentBlock("A: in dettaglio", agentID: "agent_a")
        try await waitForSilence()

        await session.handleCommand("/voice pause")
        await focus.readSubAgentBlock("A: in pausa", agentID: "agent_a")
        await session.handleCommand("/voice resume")
        await focus.focus(on: nil)
        await focus.readSubAgentBlock("A: dopo l'uscita", agentID: "agent_a")
        await focus.readMainChatBlock("Chat: ripresa")
        try await waitForSilence()

        #expect(host.spoken == ["A: in dettaglio", "Chat: ripresa"])
        #expect(focus.agentID == nil)
        await session.stop()
    }
}
