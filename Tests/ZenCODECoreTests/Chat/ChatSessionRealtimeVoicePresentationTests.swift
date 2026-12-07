//
//  ChatSessionRealtimeVoicePresentationTests.swift
//  ZenCODECoreTests
//

import Foundation
import Testing
import ToolCore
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
            // The voice turn is in the transcript like a typed turn.
            #expect(voice.controller.transcript.map(\.role) == [.user, .assistant, .assistant, .tool, .assistant])
            #expect(voice.controller.transcript.map(\.content) == [
                "Read my note", "I'll read it.", "", "contents", "The note is ready.",
            ])
            await link.close()
        }
    }

    @Test
    func completedPlanAndSummaryFrameTheFinalResponseOfTheVoiceTurn() async throws {
        try await withHarness { harness in
            let voice = LiveVoicePresentationHarness(harness)
            voice.controller.stateStore.withLock { state in
                state.commandState.activePlan = TerminalSessionPlan(
                    id: "plan-voice", originalGoal: "Write the notes", consolidatedText: "Write the notes.",
                    isApproved: true,
                    points: [TerminalSessionPlanPoint(id: "plan-voice-1", text: "Write the notes", hasExplicitDependencies: true)]
                )
            }
            let link = try await voice.attach()
            let hook = try #require(await voice.runtime.realtimeVoiceToolWillExecute)
            let write = DirectAgentToolCall(
                id: "voice-write", name: "local.write",
                argumentsObject: ["path": "notes.txt", "content": "hi\n"], argumentsJSON: "{}"
            )
            let writeResult = DirectAgentToolResult(
                output: "Wrote notes.txt", summary: "Wrote notes.txt",
                fileChanges: [OperationFileChange(path: "notes.txt", oldText: nil, newText: "hi\n")]
            )
            let progress = DirectAgentToolCall(
                id: "voice-todo", name: "todo.write",
                argumentsObject: [
                    "mode": "upsert",
                    "todos": [[
                        "id": "plan-voice-1", "content": "Write the notes",
                        "status": "completed", "dependsOn": [String](),
                    ]],
                ],
                argumentsJSON: "{}"
            )
            let progressResult = DirectAgentToolResult(output: "updated", summary: "updated")
            link.yieldConversation(.userTranscript("Write the notes"))
            link.yieldConversation(.toolStarted(write))
            await hook(write)
            try Data("hi\n".utf8).write(to: harness.workspace.appendingPathComponent("notes.txt"))
            link.yieldConversation(.toolCompleted(write, writeResult))
            link.yieldConversation(.toolStarted(progress))
            link.yieldConversation(.toolCompleted(progress, progressResult))
            link.yieldConversation(.assistantTranscript("Written."))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await voice.presenter.waitForEvents(15)

            // The plan before the final response, as a typed turn writes its
            // table before its answer; the summary after the end of the turn,
            // by the call of the voice turn, once.
            #expect(voice.presenter.events == [
                .start("Write the notes", liveVoice: true),
                .toolStarted(write), .toolCompleted(write, writeResult), .toolSettled(write, writeResult),
                .toolStarted(progress), .toolCompleted(progress, progressResult), .toolSettled(progress, progressResult),
                .content("Written."),
                .outcome(.completed), .modelReturned, .plan("plan-voice"), .final("Written."), .finish,
                .summary(fileCount: 1), .voiceSummary(fileCount: 1),
            ])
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
            #expect(voice.controller.transcript.map(\.content) == ["Spoken", "Voice answer", "Typed", "Typed answer"])
            await link.close()
        }
    }

    @Test
    func reasoningIsThinkingAndTheTurnStaysOpenWhileTheInteractionGoesOn() async throws {
        try await withHarness { harness in
            let voice = LiveVoicePresentationHarness(harness)
            let link = try await voice.attach()
            // An utterance of an interaction still in progress, as the live
            // client sends it, then the end of the interaction.
            link.yieldConversation(.userTranscript("What is the weather?"))
            link.yieldConversation(.assistantThought("Checking the forecast."))
            link.yieldConversation(.assistantTranscript("Let me look."))
            link.yieldConversation(.responseEnded(toolsPending: true))
            link.yieldConversation(.assistantThought(" Found it."))
            link.yieldConversation(.assistantTranscript("\n\nIt is sunny."))

            let streaming: [LiveVoicePresenter.Event] = [
                .start("What is the weather?", liveVoice: true), .thought("Checking the forecast."),
                .content("Let me look."), .thought(" Found it."), .content("\n\nIt is sunny.")
            ]
            try await voice.presenter.waitForEvents(streaming.count)
            #expect(voice.presenter.events == streaming)
            #expect(voice.reducer.snapshot.turn.isGenerating)
            #expect(voice.reducer.snapshot.turn.liveThought == "Checking the forecast. Found it.")
            #expect(voice.reducer.snapshot.turn.liveAssistantText == "Let me look.\n\nIt is sunny.")

            link.yieldConversation(.responseEnded(toolsPending: false))
            try await voice.presenter.waitForEvents(streaming.count + 4)
            // The final answer holds both utterances, apart; not the reasoning.
            #expect(voice.presenter.events == streaming + [
                .outcome(.completed), .modelReturned, .final("Let me look.\n\nIt is sunny."), .finish
            ])
            #expect(!voice.reducer.snapshot.turn.isGenerating)
            #expect(voice.controller.transcript.map(\.role) == [.user, .assistant])
            #expect(voice.controller.transcript.map(\.content) == ["What is the weather?", "Let me look.\n\nIt is sunny."])
            #expect(voice.controller.transcript.last?.reasoningContent == "Checking the forecast. Found it.")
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
        case thought(String)
        case content(String)
        case toolStarted(DirectAgentToolCall)
        case toolCompleted(DirectAgentToolCall, DirectAgentToolResult)
        case toolSettled(DirectAgentToolCall, DirectAgentToolResult)
        case outcome(DirectAgentTurnOutcome)
        case modelReturned
        case final(String)
        case finish
        case plan(String)
        case summary(fileCount: Int)
        case voiceSummary(fileCount: Int)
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

    func presentThought(_ thought: String) async { events.append(.thought(thought)) }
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
    func presentLiveVoiceCompletedPlan(_ plan: TerminalSessionPlan) async { events.append(.plan(plan.id)) }

    func presentFileChangeSummary(_ summary: TurnFileChangeSummary) async {
        events.append(.summary(fileCount: summary.fileCount))
    }

    func presentLiveVoiceFileChangeSummary(_ summary: TurnFileChangeSummary) async {
        events.append(.voiceSummary(fileCount: summary.fileCount))
    }
}
