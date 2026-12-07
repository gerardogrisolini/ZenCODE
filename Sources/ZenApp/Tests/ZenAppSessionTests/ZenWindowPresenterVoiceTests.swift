//
//  ZenWindowPresenterVoiceTests.swift
//  ZenAppSessionTests
//
//  What the window's presenter does with a live voice turn
//  (`ChatTurnRequest.isLiveVoice`): the provider speaks it, so voice mode reads
//  neither the comment before a tool call nor the final answer, and the turn
//  leaves nothing behind for the turns that follow.
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODECore

@testable import ZenAppSession

/// The comments the presenter handed to voice mode, in order.
private final class ZenCommentaryRecorder: Sendable {
    private let storage = Mutex<[String]>([])

    var comments: [String] {
        storage.withLock { $0 }
    }

    func record(_ comment: String) {
        storage.withLock { $0.append(comment) }
    }
}

@Suite("Window presenter and live voice turns")
struct ZenWindowPresenterVoiceTests {
    private let workspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("zen-app-presenter-voice-\(UUID().uuidString)", isDirectory: true)

    @Test("A live voice turn reads neither its comment before a tool call nor its final answer")
    @ChatSessionActor
    func liveVoiceTurnIsNotRead() async {
        let recorder = ZenCommentaryRecorder()
        let presenter = ZenWindowPresenter()
        presenter.voiceCommentaryHandler = { recorder.record($0) }
        let call = toolCall("call-1", "local.read")
        let result = DirectAgentToolResult(output: "contents", summary: "read 1 file")

        // Voice that starts without a transcript: the same calls the controller
        // makes for a turn, in the same order.
        await presenter.turnWillStart(request(prompt: "", isLiveVoice: true))
        await presenter.presentAssistantContent("Let me read the file.")
        await presenter.presentToolCallStarted(call)
        await presenter.presentToolCallCompleted(call, result: result)
        await presenter.presentToolCallSettled(call, result: result)
        await presenter.presentAssistantContent("Here it is.")
        await presenter.presentTurnEnded(.completed)
        await presenter.modelTurnDidReturn()
        await presenter.presentFinalResponse(DirectAgentResponse(text: "Here it is.", stopReason: "stop", modelID: "m"))
        await presenter.turnWillFinish()

        #expect(recorder.comments.isEmpty)
        #expect(presenter.takeAdoptedFinalAnswer() == nil)
    }

    @Test("A text turn after a live voice turn is read as any turn is")
    @ChatSessionActor
    func textTurnAfterLiveVoiceIsRead() async {
        let recorder = ZenCommentaryRecorder()
        let presenter = ZenWindowPresenter()
        presenter.voiceCommentaryHandler = { recorder.record($0) }
        let call = toolCall("call-1", "local.read")

        await presenter.turnWillStart(request(prompt: "Hello", isLiveVoice: true))
        await presenter.presentAssistantContent("Spoken by the provider.")
        await presenter.presentToolCallStarted(call)
        await presenter.presentFinalResponse(DirectAgentResponse(text: "Done.", stopReason: "stop", modelID: "m"))
        await presenter.turnWillFinish()

        await presenter.turnWillStart(request(prompt: "Read it", isLiveVoice: false))
        await presenter.presentAssistantContent("Reading the file.")
        await presenter.presentToolCallStarted(call)
        await presenter.presentAssistantContent("Done.")
        await presenter.presentFinalResponse(DirectAgentResponse(text: "Done.", stopReason: "stop", modelID: "m"))
        await presenter.turnWillFinish()

        #expect(recorder.comments == ["Reading the file."])
        #expect(presenter.takeAdoptedFinalAnswer() == "Done.")
    }

    @Test("A live voice turn abandoned by a session change does not silence the turns that follow")
    @ChatSessionActor
    func abandonedLiveVoiceTurnLeavesNothing() async {
        let recorder = ZenCommentaryRecorder()
        let presenter = ZenWindowPresenter()
        presenter.voiceCommentaryHandler = { recorder.record($0) }

        // The session is replaced before the voice turn finishes: the
        // controller drops it without a `turnWillFinish()`.
        await presenter.turnWillStart(request(prompt: "", isLiveVoice: true))
        await presenter.presentAssistantContent("Half a sentence")
        await presenter.sessionDidChange(sessionID: "other")

        // A turn the window adopts from Telegram starts without `turnWillStart`.
        presenter.beginAdoptedTurn()
        await presenter.presentAssistantContent("Checking.")
        await presenter.presentToolCallStarted(toolCall("call-1", "local.read"))
        await presenter.presentAssistantContent("All good.")
        await presenter.presentFinalResponse(DirectAgentResponse(text: "All good.", stopReason: "stop", modelID: "m"))

        #expect(recorder.comments == ["Checking."])
        #expect(presenter.takeAdoptedFinalAnswer() == "All good.")
    }

    // MARK: - Helpers

    private func request(prompt: String, isLiveVoice: Bool) -> ChatTurnRequest {
        ChatTurnRequest(
            prompt: prompt,
            sessionConfiguration: AgentCoreSessionConfiguration(
                sessionID: "s",
                modelID: "m",
                workingDirectory: workspace,
                systemPrompt: nil,
                cacheKey: nil,
                history: []
            ),
            isLiveVoice: isLiveVoice
        )
    }

    private func toolCall(_ id: String, _ name: String) -> DirectAgentToolCall {
        DirectAgentToolCall(id: id, name: name, argumentsObject: [:], argumentsJSON: "{}")
    }
}
