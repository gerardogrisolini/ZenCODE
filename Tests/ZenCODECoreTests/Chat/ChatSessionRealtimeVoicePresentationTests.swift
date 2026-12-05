//
//  ChatSessionRealtimeVoicePresentationTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct ChatSessionRealtimeVoicePresentationTests {
    @Test
    func conversationUsesTheChatPresenterAndKeepsTheTurnOpenAcrossTools() async throws {
        try await withHarness { harness in
            let voice = LiveVoicePresentationHarness(harness)
            let link = try await voice.attach()
            let call = DirectAgentToolCall(
                id: "voice-read", name: "local.read", argumentsObject: ["path": "note.txt"], argumentsJSON: "{}"
            )
            let result = DirectAgentToolResult(output: "contents", summary: "read note")
            link.yieldConversation(.userTranscript("Read my note"))
            link.yieldConversation(.assistantTranscript("I'll read it."))
            link.yieldConversation(.toolStarted(call))
            link.yieldConversation(.responseEnded(toolsPending: true))
            link.yieldConversation(.toolCompleted(call, result))
            link.yieldConversation(.assistantTranscript("The note "))
            link.yieldConversation(.assistantTranscript("is ready."))

            let streaming: [LiveVoicePresenter.Event] = [
                .start("Read my note", liveVoice: true), .content("I'll read it."), .toolStarted(call),
                .toolCompleted(call, result), .toolSettled(call, result), .content("The note "), .content("is ready.")
            ]
            try await voice.presenter.waitForEvents(streaming.count)
            #expect(voice.presenter.events == streaming)
            #expect(voice.reducer.snapshot.turn.isGenerating)
            #expect(voice.reducer.snapshot.turn.liveAssistantText == "The note is ready.")

            link.yieldConversation(.responseEnded(toolsPending: false))
            try await voice.presenter.waitForEvents(streaming.count + 4)
            #expect(voice.presenter.events == streaming + [
                .outcome(.completed), .modelReturned, .final("The note is ready."), .finish
            ])
            #expect(!voice.reducer.snapshot.turn.isGenerating)
            #expect(voice.controller.transcript.isEmpty)
            await link.close()
        }
    }

    @Test
    func typedTurnStartsOnlyAfterTheOpenVoiceTurnFinishes() async throws {
        try await withHarness { harness in
            let voice = LiveVoicePresentationHarness(harness)
            let link = try await voice.attach()
            link.yieldConversation(.userTranscript("Spoken"))
            link.yieldConversation(.assistantTranscript("Voice answer"))
            try await voice.presenter.waitForEvents(2)
            await harness.runtime.append { call in
                await call.onEvent(.content("Typed answer"))
                await call.onEvent(.turnEnded(.completed))
                return DirectAgentResponse(text: "Typed answer", stopReason: "stop", modelID: "scripted-model")
            }

            _ = try await voice.controller.runTurn(harness.request("Typed"))
            #expect(voice.presenter.events == [
                .start("Spoken", liveVoice: true), .content("Voice answer"),
                .outcome(.completed), .modelReturned, .final("Voice answer"), .finish,
                .start("Typed", liveVoice: false), .content("Typed answer"),
                .outcome(.completed), .modelReturned, .final("Typed answer"), .finish
            ])
            #expect(voice.controller.transcript.map(\.content) == ["Typed", "Typed answer"])
            await link.close()
        }
    }

    @Test
    func linkClosureFinishesAssistantOnlyTurnWithoutAddingABlankPrompt() async throws {
        try await withHarness { harness in
            let voice = LiveVoicePresentationHarness(harness)
            let link = try await voice.attach()
            link.yieldConversation(.assistantTranscript("Hello there"))
            try await voice.presenter.waitForEvents(2)
            await link.close()
            try await voice.presenter.waitForEvents(6)
            #expect(voice.presenter.events == [
                .start("", liveVoice: true), .content("Hello there"),
                .outcome(.completed), .modelReturned, .final("Hello there"), .finish
            ])
            #expect(!voice.reducer.snapshot.log.contains {
                if case .userPrompt = $0.kind { true } else { false }
            })
            #expect(!voice.reducer.snapshot.turn.isGenerating)
        }
    }

    @Test
    func replacingLinkFinishesOldTurnAndRejectsLateEvents() async throws {
        try await withHarness { harness in
            let voice = LiveVoicePresentationHarness(harness)
            let first = try await voice.attach()
            first.yieldConversation(.userTranscript("First"))
            try await voice.presenter.waitForEvents(1)

            let second = try await voice.attach()
            first.yieldConversation(.assistantTranscript("Stale"))
            second.yieldConversation(.userTranscript("Second"))
            second.yieldConversation(.responseEnded(toolsPending: false))
            try await voice.presenter.waitForEvents(10)
            #expect(!first.isOpen)
            #expect(voice.presenter.events == [
                .start("First", liveVoice: true), .outcome(.completed), .modelReturned, .final(""), .finish,
                .start("Second", liveVoice: true), .outcome(.completed), .modelReturned, .final(""), .finish
            ])
            await second.close()
        }
    }
}

@ChatSessionActor
private struct LiveVoicePresentationHarness {
    let controller: ChatSessionController
    let reducer: ChatSessionStateReducer
    let presenter = LiveVoicePresenter()
    let runtime: ScriptedChatRuntime

    init(_ harness: ChatControllerHarness) {
        runtime = harness.runtime
        reducer = ChatSessionStateReducer(
            sessionID: harness.sessionID, workingDirectory: harness.workspace, defaultOrigin: .local
        )
        controller = ChatSessionController(
            sessionID: harness.sessionID,
            managementRuntime: runtime,
            environment: harness.controller.environment,
            workingDirectory: harness.workspace,
            presenter: presenter,
            host: harness.host,
            authorizer: harness.authorizer
        )
        controller.addObserver(reducer)
    }

    func attach() async throws -> RealtimeVoiceLink {
        let link = RealtimeVoiceLink(
            providerDisplayName: "Fixture", modelDisplayName: "fixture-live",
            sendAudio: { _ in }, endAudioStream: {}
        )
        await runtime.setNextRealtimeVoiceLink(link)
        let attachment = try await controller.attachRealtimeVoice()
        #expect(attachment === link)
        return try #require(attachment)
    }
}

@ChatSessionActor
private final class LiveVoicePresenter: ChatSessionPresenter {
    enum Event: Equatable {
        case start(String, liveVoice: Bool)
        case content(String)
        case toolStarted(DirectAgentToolCall)
        case toolCompleted(DirectAgentToolCall, DirectAgentToolResult)
        case toolSettled(DirectAgentToolCall, DirectAgentToolResult)
        case outcome(DirectAgentTurnOutcome)
        case modelReturned
        case final(String)
        case finish
    }

    private(set) var events: [Event] = []

    func waitForEvents(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while events.count < count {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for \(count) presentation callbacks")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func turnWillStart(_ request: ChatTurnRequest) async {
        events.append(.start(request.prompt, liveVoice: request.isLiveVoice))
    }

    func presentAssistantContent(_ content: String) async { events.append(.content(content)) }
    func presentToolCallStarted(_ call: DirectAgentToolCall) async { events.append(.toolStarted(call)) }

    func presentToolCallCompleted(_ call: DirectAgentToolCall, result: DirectAgentToolResult) async {
        events.append(.toolCompleted(call, result))
    }

    func presentToolCallSettled(_ call: DirectAgentToolCall, result: DirectAgentToolResult) async {
        events.append(.toolSettled(call, result))
    }

    func presentTurnEnded(_ outcome: DirectAgentTurnOutcome) async { events.append(.outcome(outcome)) }
    func modelTurnDidReturn() async { events.append(.modelReturned) }
    func presentFinalResponse(_ response: DirectAgentResponse) async { events.append(.final(response.text)) }
    func turnWillFinish() async { events.append(.finish) }
}
