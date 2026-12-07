//
//  ChatSessionRealtimeVoicePersistenceTests.swift
//  ZenCODECoreTests
//
//  Live voice turns enter the session like typed turns: the saved transcript
//  and its restore, the runtime history a recreated session starts from, the
//  file artifacts with their summary, and the plan progress.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ChatSessionRealtimeVoicePersistenceTests {
    // MARK: - Transcript

    /// Characterization: what a typed turn saves and restores, which a voice
    /// turn now follows.
    @Test
    func typedTurnTranscriptIsSavedAndRestored() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            let reducer = observingReducer(harness)
            try await runTypedTurn("Typed", answer: "Typed answer", harness: harness)

            #expect(controller.transcript.map(\.role) == [.user, .assistant])
            #expect(controller.transcript.map(\.content) == ["Typed", "Typed answer"])
            let saved = try await saveAndRead(controller, workspace: harness.workspace)
            #expect(saved.transcriptHistory == controller.transcript)

            _ = try await controller.loadSavedSession(saved)
            #expect(controller.transcript == saved.transcriptHistory)
            #expect(restoredPrompts(reducer) == ["Typed"])
        }
    }

    @Test
    func voiceTurnsAreSavedAndRestoredLikeTypedTurns() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            let reducer = observingReducer(harness)
            let link = try await attachVoice(harness)
            let read = DirectAgentToolCall(
                id: "voice-read", name: "local.read",
                argumentsObject: ["path": "note.txt"], argumentsJSON: #"{"path":"note.txt"}"#
            )
            link.yieldConversation(.userTranscript("Read my note"))
            link.yieldConversation(.assistantTranscript("I'll read it."))
            link.yieldConversation(.toolStarted(read))
            link.yieldConversation(.responseEnded(toolsPending: true))
            link.yieldConversation(.toolCompleted(read, DirectAgentToolResult(output: "contents", summary: "read note")))
            link.yieldConversation(.assistantTranscript("The note "))
            link.yieldConversation(.assistantTranscript("is ready."))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)
            try await runTypedTurn("Typed", answer: "Typed answer", harness: harness)

            // The voice turn is a turn of the transcript like the typed one:
            // the spoken prompt, the spoken answer split by the tool call,
            // and the call with its result.
            let transcript = controller.transcript
            try #require(transcript.count == 7)
            #expect(transcript.map(\.role) == [.user, .assistant, .assistant, .tool, .assistant, .user, .assistant])
            #expect(transcript.map(\.content) == [
                "Read my note", "I'll read it.", "", "contents", "The note is ready.", "Typed", "Typed answer",
            ])
            #expect(transcript[2].toolCalls.map(\.id) == ["voice-read"])
            #expect(transcript[2].toolCalls.map(\.name) == ["local.read"])
            #expect(transcript[3].toolCallID == "voice-read")
            #expect(transcript[3].toolName == "local.read")

            let saved = try await saveAndRead(controller, workspace: harness.workspace)
            #expect(saved.transcriptHistory == transcript)
            await link.close()

            // A reload shows it again, rebuilt like a typed turn.
            _ = try await controller.loadSavedSession(saved)
            #expect(controller.transcript == transcript)
            #expect(restoredPrompts(reducer) == ["Read my note", "Typed"])
            let restoredCalls = reducer.snapshot.activity.compactMap { entry -> String? in
                switch entry.kind {
                case let .toolCallStarted(call): "started \(call.id)"
                case let .toolCallCompleted(call, result): "completed \(call.id) \(result.output)"
                default: nil
                }
            }
            #expect(restoredCalls == ["started voice-read", "completed voice-read contents"])
        }
    }

    /// The reasoning of a voice turn is saved as the reasoning of a typed
    /// turn is, and the utterances of an interaction still in progress stay
    /// apart in the answer.
    @Test
    func voiceReasoningIsSavedLikeTheReasoningOfATypedTurn() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            let reducer = observingReducer(harness)
            let link = try await attachVoice(harness)
            // As the live client sends an interaction of a thinking model:
            // the second utterance comes separated.
            link.yieldConversation(.userTranscript("What is the weather?"))
            link.yieldConversation(.assistantThought("Checking the forecast."))
            link.yieldConversation(.assistantTranscript("Let me look."))
            link.yieldConversation(.responseEnded(toolsPending: true))
            link.yieldConversation(.assistantThought(" Found it."))
            link.yieldConversation(.assistantTranscript("\n\nIt is sunny."))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)
            await harness.runtime.append { call in
                await call.onEvent(.thought("Typed reasoning."))
                await call.onEvent(.content("Typed answer"))
                await call.onEvent(.turnEnded(.completed))
                return DirectAgentResponse(text: "Typed answer", stopReason: "stop", modelID: "scripted-model")
            }
            _ = try await controller.runTurn(ChatTurnRequest(
                prompt: "Typed",
                sessionConfiguration: await controller.currentSessionConfiguration(responseLanguageSection: nil)
            ))

            let transcript = controller.transcript
            try #require(transcript.count == 4)
            #expect(transcript.map(\.role) == [.user, .assistant, .user, .assistant])
            #expect(transcript.map(\.content) == [
                "What is the weather?", "Let me look.\n\nIt is sunny.", "Typed", "Typed answer",
            ])
            #expect(transcript.map(\.reasoningContent) == [nil, "Checking the forecast. Found it.", nil, "Typed reasoning."])

            let saved = try await saveAndRead(controller, workspace: harness.workspace)
            #expect(saved.transcriptHistory == transcript)
            await link.close()

            // A reload shows the reasoning of both turns again.
            _ = try await controller.loadSavedSession(saved)
            let restoredThoughts = reducer.snapshot.transcript.compactMap { entry -> String? in
                if case let .thought(text) = entry.kind { text } else { nil }
            }
            #expect(restoredThoughts == ["Checking the forecast. Found it.", "Typed reasoning."])
        }
    }

    @Test
    func assistantOnlyVoiceTurnIsSavedWithoutABlankPrompt() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let link = try await attachVoice(harness)
            link.yieldConversation(.assistantTranscript("Hello there"))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)

            #expect(harness.controller.transcript.map(\.role) == [.assistant])
            #expect(harness.controller.transcript.map(\.content) == ["Hello there"])
            await link.close()
        }
    }

    // MARK: - Runtime history

    /// A voice turn reaches the runtime history through the live client, not
    /// through a `.sessionSnapshot`: an agent or model switch recreates the
    /// session from the controller's history, which must hold it.
    @Test(arguments: [ChatVoiceRecreation.agentSwitch, .modelSwitch])
    func voiceOnlyTurnsSurviveASessionRecreation(_ recreation: ChatVoiceRecreation) async throws {
        try await withChatHarness { harness in
            let typed = ChatTestFixtures.conversation
            try await harness.startSession(conversation: typed)
            let controller = harness.controller
            let link = try await attachVoice(harness)
            let spoken = [
                AgentRuntimeMessage(role: .user, content: "Spoken"),
                AgentRuntimeMessage(role: .assistant, content: "Voice answer"),
            ]
            // The live client appends the server turn to the runtime history
            // before it reports the end of the response.
            await harness.runtime.setSessionHistory(typed + spoken, sessionID: controller.sessionID)
            link.yieldConversation(.userTranscript("Spoken"))
            link.yieldConversation(.assistantTranscript("Voice answer"))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)
            #expect(controller.history == typed + spoken)

            switch recreation {
            case .agentSwitch:
                _ = try await controller.selectAgent(ChatTestFixtures.reviewer)
            case .modelSwitch:
                _ = try await controller.selectModel(id: ChatTestFixtures.beta.id)
            }
            let recreated = try #require(await harness.runtime.configuration(for: controller.sessionID))
            #expect(recreated.history == typed + spoken)
            await link.close()
        }
    }

    // MARK: - File artifacts and plan progress

    /// A voice call that writes a file waits for the hook, as the live client
    /// does, so the baseline is taken before the write: the change is
    /// presented live, sealed once into the summary and `/artifacts`.
    @Test
    func voiceToolFileChangesArePresentedLiveAndSummarizedOnce() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            let link = try await attachVoice(harness)
            let hook = try #require(await harness.runtime.realtimeVoiceToolWillExecute)
            link.yieldConversation(.userTranscript("Create the notes"))
            try await runVoiceWrite(id: "voice-write", file: "notes.txt", text: "hello\n", link: link, hook: hook, harness: harness)
            link.yieldConversation(.assistantTranscript("Done."))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForEvents(on: harness.presenter) { $0.contains(.liveVoiceFileChangeSummary(fileCount: 1)) }

            #expect(await harness.presenter.events == [
                .turnWillStart(prompt: "Create the notes"),
                .toolStarted("voice-write"),
                .toolCompleted("voice-write"),
                .liveArtifacts(agentID: nil, paths: ["notes.txt"]),
                .toolSettled("voice-write"),
                .content("Done."),
                .turnEnded(.completed),
                .modelTurnDidReturn,
                .turnWillFinish,
                .fileChangeSummary(fileCount: 1),
                // The channel that writes a typed turn's summary from its
                // result writes a voice turn's here, once.
                .liveVoiceFileChangeSummary(fileCount: 1),
            ])
            let summary = try #require(controller.lastFileChangeSummary)
            #expect(summary.entries.map(\.path) == ["notes.txt"])
            #expect(summary.entries.first?.status == .added)
            let artifacts = await controller.fileArtifactSnapshot()
            #expect(artifacts.activeTurnNumber == nil)
            #expect(artifacts.turns.map { $0.artifacts.map(\.displayPath) } == [["notes.txt"]])
            await link.close()
        }
    }

    /// The hook of a call waits until its `.toolStarted` was processed, so the
    /// baseline lands in the voice turn the call belongs to even when the
    /// end of the previous turn is still queued.
    @Test
    func eachVoiceTurnSummarizesOnlyItsOwnFileChanges() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            let link = try await attachVoice(harness)
            let hook = try #require(await harness.runtime.realtimeVoiceToolWillExecute)
            link.yieldConversation(.userTranscript("First file"))
            try await runVoiceWrite(id: "write-a", file: "a.txt", text: "a\n", link: link, hook: hook, harness: harness)
            link.yieldConversation(.responseEnded(toolsPending: false))
            link.yieldConversation(.userTranscript("Second file"))
            try await runVoiceWrite(id: "write-b", file: "b.txt", text: "b\n", link: link, hook: hook, harness: harness)
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(2, on: harness.presenter)
            try await waitForEvents(on: harness.presenter) { events in
                events.count { $0 == .liveVoiceFileChangeSummary(fileCount: 1) } == 2
            }
            #expect((await harness.presenter.events).count { $0 == .fileChangeSummary(fileCount: 1) } == 2)

            let artifacts = await controller.fileArtifactSnapshot()
            #expect(artifacts.turns.map { $0.artifacts.map(\.displayPath) } == [["a.txt"], ["b.txt"]])
            #expect(controller.lastFileChangeSummary?.entries.map(\.path) == ["b.txt"])
            #expect(!(await harness.presenter.events).contains { event in
                if case .sealedArtifacts = event { true } else { false }
            })
            await link.close()
        }
    }

    @Test
    func voiceToolCallsRecordThePlanProgress() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            controller.stateStore.withLock { state in
                state.commandState.activePlan = TerminalSessionPlan(
                    id: "plan-voice",
                    originalGoal: "Finish the step",
                    consolidatedText: "Do the thing.",
                    isApproved: true,
                    points: [TerminalSessionPlanPoint(id: "plan-voice-1", text: "Do the thing", hasExplicitDependencies: true)]
                )
            }
            let link = try await attachVoice(harness)
            let progress = DirectAgentToolCall(
                id: "voice-todo",
                name: "todo.write",
                argumentsObject: [
                    "mode": "upsert",
                    "todos": [[
                        "id": "plan-voice-1", "content": "Do the thing",
                        "status": "completed", "dependsOn": [String](),
                    ]],
                ],
                argumentsJSON: "{}"
            )
            link.yieldConversation(.userTranscript("Mark it done"))
            link.yieldConversation(.toolStarted(progress))
            link.yieldConversation(.toolCompleted(progress, DirectAgentToolResult(output: "updated", summary: "updated")))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)

            #expect(controller.commandState.activePlan?.points.map(\.status) == [.completed])
            await link.close()
        }
    }

    /// A typed turn hands its completed plan and its summary to the channel in
    /// its result, a voice turn has none: the presenter gets them through the
    /// calls of the voice turn, the plan once, before the final response.
    @Test
    func voiceTurnPresentsThePlanItCompletedOnce() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            seedPlan(["plan-voice-1"], in: controller)
            let link = try await attachVoice(harness)
            link.yieldConversation(.userTranscript("Mark it done"))
            runVoicePlanProgress(["plan-voice-1"], id: "voice-todo", link: link)
            link.yieldConversation(.assistantTranscript("All done."))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)

            let events = await harness.presenter.events
            #expect(events.count { $0 == .liveVoiceCompletedPlan(planID: "plan-voice") } == 1)
            let returned = try #require(events.firstIndex(of: .modelTurnDidReturn))
            let completed = try #require(events.firstIndex(of: .liveVoiceCompletedPlan(planID: "plan-voice")))
            let finished = try #require(events.firstIndex(of: .turnWillFinish))
            #expect(returned < completed && completed < finished)
            #expect(!events.contains { if case .liveVoiceFileChangeSummary = $0 { true } else { false } })
            await link.close()
        }
    }

    @Test
    func voiceTurnLeavingThePlanUnfinishedPresentsNoPlan() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            seedPlan(["plan-voice-1", "plan-voice-2"], in: controller)
            let link = try await attachVoice(harness)
            link.yieldConversation(.userTranscript("Mark the first done"))
            runVoicePlanProgress(["plan-voice-1"], id: "voice-todo", link: link)
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(1, on: harness.presenter)

            #expect(controller.commandState.activePlan?.points.map(\.status) == [.completed, .pending])
            #expect(!(await harness.presenter.events).contains { event in
                if case .liveVoiceCompletedPlan = event { true } else { false }
            })
            await link.close()
        }
    }

    /// The plan completes once and in the turn that completed it: a later
    /// voice turn does not present it again.
    @Test
    func laterVoiceTurnDoesNotPresentTheCompletedPlanAgain() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            seedPlan(["plan-voice-1"], in: harness.controller)
            let link = try await attachVoice(harness)
            link.yieldConversation(.userTranscript("Mark it done"))
            runVoicePlanProgress(["plan-voice-1"], id: "voice-todo", link: link)
            link.yieldConversation(.responseEnded(toolsPending: false))
            link.yieldConversation(.userTranscript("Anything else?"))
            link.yieldConversation(.assistantTranscript("No."))
            link.yieldConversation(.responseEnded(toolsPending: false))
            try await waitForFinishedTurns(2, on: harness.presenter)

            let events = await harness.presenter.events
            #expect(events.count { $0 == .liveVoiceCompletedPlan(planID: "plan-voice") } == 1)
            await link.close()
        }
    }

    /// A typed turn presents none of the voice-only calls: the channel writes
    /// its summary and its table from the result, once.
    @Test
    func typedTurnKeepsItsPlanAndSummaryInTheResult() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let controller = harness.controller
            seedPlan(["plan-voice-1"], in: controller)
            let workspace = harness.workspace
            await harness.runtime.append { call in
                let write = DirectAgentToolCall(
                    id: "typed-write", name: "local.write",
                    argumentsObject: ["path": "typed.txt", "content": "typed\n"], argumentsJSON: "{}"
                )
                await call.onEvent(.toolCallStarted(write))
                await call.onToolWillExecute?(write)
                try Data("typed\n".utf8).write(to: workspace.appendingPathComponent("typed.txt"))
                await call.onEvent(.toolCallCompleted(write, DirectAgentToolResult(
                    output: "Wrote typed.txt", summary: "Wrote typed.txt",
                    fileChanges: [OperationFileChange(path: "typed.txt", oldText: nil, newText: "typed\n")]
                )))
                let progress = planProgressCall(["plan-voice-1"], id: "typed-todo")
                await call.onEvent(.toolCallStarted(progress))
                await call.onEvent(.toolCallCompleted(progress, DirectAgentToolResult(output: "updated", summary: "updated")))
                await call.onEvent(.content("Done."))
                await call.onEvent(.turnEnded(.completed))
                return DirectAgentResponse(text: "Done.", stopReason: "stop", modelID: "scripted-model")
            }

            let result = try await controller.runTurn(ChatTurnRequest(
                prompt: "Write it and finish the plan",
                sessionConfiguration: await controller.currentSessionConfiguration(responseLanguageSection: nil)
            ))

            #expect(result.automaticallyCompletedPlan?.id == "plan-voice")
            #expect(result.fileChangeSummary?.entries.map(\.path) == ["typed.txt"])
            let events = await harness.presenter.events
            #expect(events.count { $0 == .fileChangeSummary(fileCount: 1) } == 1)
            #expect(!events.contains { event in
                switch event {
                case .liveVoiceFileChangeSummary, .liveVoiceCompletedPlan: true
                default: false
                }
            })
        }
    }

    /// A call whose start never comes is let through once the link closes:
    /// no voice tool stays held.
    @Test
    func closingTheLinkReleasesAHeldVoiceToolCall() async throws {
        try await withChatHarness { harness in
            try await harness.startSession()
            let link = try await attachVoice(harness)
            let hook = try #require(await harness.runtime.realtimeVoiceToolWillExecute)
            let call = DirectAgentToolCall(id: "never-started", name: "local.read", argumentsObject: [:], argumentsJSON: "{}")
            let released = VoiceHookRelease()
            Task {
                await hook(call)
                await released.markReleased()
            }
            await link.close()
            let deadline = ContinuousClock.now + .seconds(30)
            while !(await released.isReleased) {
                try #require(ContinuousClock.now < deadline, "The held voice tool call was not released")
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }
}

private actor VoiceHookRelease {
    private(set) var isReleased = false

    func markReleased() {
        isReleased = true
    }
}

enum ChatVoiceRecreation: Sendable, CaseIterable {
    case agentSwitch
    case modelSwitch
}

// MARK: - Helpers

/// Makes the plan `plan-voice` the approved active plan, with a pending point
/// for each of `pointIDs`.
@ChatSessionActor
private func seedPlan(_ pointIDs: [String], in controller: ChatSessionController) {
    controller.stateStore.withLock { state in
        state.commandState.activePlan = TerminalSessionPlan(
            id: "plan-voice",
            originalGoal: "Finish the step",
            consolidatedText: "Do the thing.",
            isApproved: true,
            points: pointIDs.map {
                TerminalSessionPlanPoint(id: $0, text: "Do \($0)", hasExplicitDependencies: true)
            }
        )
    }
}

/// A `todo.write` call that completes the plan points `pointIDs`.
private func planProgressCall(_ pointIDs: [String], id: String) -> DirectAgentToolCall {
    DirectAgentToolCall(
        id: id,
        name: "todo.write",
        argumentsObject: [
            "mode": "upsert",
            "todos": pointIDs.map { pointID in
                ["id": pointID, "content": "Do \(pointID)", "status": "completed", "dependsOn": [String]()]
            },
        ],
        argumentsJSON: "{}"
    )
}

/// A voice call that completes the plan points `pointIDs`, from its start to
/// its completion.
private func runVoicePlanProgress(
    _ pointIDs: [String],
    id: String,
    link: RealtimeVoiceLink
) {
    let progress = planProgressCall(pointIDs, id: id)
    link.yieldConversation(.toolStarted(progress))
    link.yieldConversation(.toolCompleted(progress, DirectAgentToolResult(output: "updated", summary: "updated")))
}

@ChatSessionActor
private func observingReducer(_ harness: ChatManagementHarness) -> ChatSessionStateReducer {
    let reducer = ChatSessionStateReducer(
        sessionID: harness.controller.sessionID, workingDirectory: harness.workspace, defaultOrigin: .local
    )
    harness.controller.addObserver(reducer)
    return reducer
}

@ChatSessionActor
private func attachVoice(_ harness: ChatManagementHarness) async throws -> RealtimeVoiceLink {
    let link = RealtimeVoiceLink(
        providerDisplayName: "Fixture", modelDisplayName: "fixture-live",
        sendAudio: { _ in }, endAudioStream: {}
    )
    await harness.runtime.setNextRealtimeVoiceLink(link)
    let attachment = try await harness.controller.attachRealtimeVoice()
    #expect(attachment === link)
    return try #require(attachment)
}

@ChatSessionActor
private func runTypedTurn(_ prompt: String, answer: String, harness: ChatManagementHarness) async throws {
    await harness.runtime.append { call in
        await call.onEvent(.content(answer))
        await call.onEvent(.turnEnded(.completed))
        return DirectAgentResponse(text: answer, stopReason: "stop", modelID: "scripted-model")
    }
    let controller = harness.controller
    _ = try await controller.runTurn(ChatTurnRequest(
        prompt: prompt,
        sessionConfiguration: await controller.currentSessionConfiguration(responseLanguageSection: nil)
    ))
}

/// A voice write as the live client runs it: `.toolStarted`, the awaited
/// hook, the write on disk, then `.toolCompleted` with the file change.
private func runVoiceWrite(
    id: String,
    file: String,
    text: String,
    link: RealtimeVoiceLink,
    hook: @Sendable (DirectAgentToolCall) async -> Void,
    harness: ChatManagementHarness
) async throws {
    let write = DirectAgentToolCall(
        id: id, name: "local.write",
        argumentsObject: ["path": file, "content": text], argumentsJSON: "{}"
    )
    link.yieldConversation(.toolStarted(write))
    await hook(write)
    try Data(text.utf8).write(to: harness.workspace.appendingPathComponent(file))
    link.yieldConversation(.toolCompleted(write, DirectAgentToolResult(
        output: "Wrote \(file)",
        summary: "Wrote \(file)",
        fileChanges: [OperationFileChange(path: file, oldText: nil, newText: text)]
    )))
}

@ChatSessionActor
private func saveAndRead(_ controller: ChatSessionController, workspace: URL) async throws -> TerminalSavedSession {
    _ = await controller.saveSession(named: "voice", contextWindow: nil)
    return try TerminalSessionStore.load(name: "voice", workingDirectory: workspace)
}

@ChatSessionActor
private func restoredPrompts(_ reducer: ChatSessionStateReducer) -> [String] {
    reducer.snapshot.transcript.compactMap { entry in
        if case let .userPrompt(text, _, _) = entry.kind { text } else { nil }
    }
}

/// Polls `presenter` until `count` turns finished, with a generous deadline.
private func waitForFinishedTurns(_ count: Int, on presenter: RecordingChatPresenter) async throws {
    try await waitForEvents(on: presenter) { events in
        events.count { $0 == .turnWillFinish } >= count
    }
}

/// Polls `presenter` until its events satisfy `predicate`, with a generous deadline.
private func waitForEvents(
    on presenter: RecordingChatPresenter,
    _ predicate: @Sendable ([RecordingChatPresenter.Event]) -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while !predicate(await presenter.events) {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for the presented events")
        try await Task.sleep(for: .milliseconds(5))
    }
}
