//
//  ZenLiveVoiceWindowTests.swift
//  ZenAppSessionTests
//
//  A live voice turn in a window: the controller presents it through the
//  slot's observer (the reducer) and then its presenter, as a text turn is
//  presented, so the window shows it as a turn of the chat, and nothing of the
//  window's lines, queue or voice mode follows from it.
//

import Foundation
import Synchronization
import Testing
import ToolCore
import ZenCODECore

@testable import ZenAppSession

/// The requests the app's voice context heard, in order.
private final class ZenLiveVoiceRequestRecorder: Sendable {
    private let storage = Mutex<[ZenVoiceRequest]>([])

    func record(_ request: ZenVoiceRequest) {
        storage.withLock { $0.append(request) }
    }

    var commentaries: [String] {
        storage.withLock { requests in
            requests.compactMap { request in
                guard case let .commentary(text, _) = request else { return nil }
                return text
            }
        }
    }

    var turnStarts: Int {
        storage.withLock { requests in
            requests.filter { if case .turnStarted = $0 { true } else { false } }.count
        }
    }

    /// The answers the turns that ended asked voice mode to read.
    var finalAnswers: [String?] {
        storage.withLock { requests in
            requests.compactMap { request in
                guard case let .turnEnded(finalAnswer, _) = request else { return nil }
                return .some(finalAnswer)
            }
        }
    }
}

@MainActor
@Suite
struct ZenLiveVoiceWindowTests {
    /// What the controller presents for a live voice turn.
    private enum Step: Sendable {
        case start(prompt: String)
        case assistant(String)
        case toolStarted(DirectAgentToolCall)
        case toolCompleted(DirectAgentToolCall, DirectAgentToolResult)
        case finish(answer: String)
    }

    @Test("A live voice turn is a turn of the chat: its rows come from the reducer, and nothing is read or held")
    func liveVoiceTurnIsAChatTurn() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            let recorder = ZenLiveVoiceRequestRecorder()
            await runtime.voice.setRequestWillHandle { recorder.record($0) }
            let call = DirectAgentToolCall(
                id: "call-1", name: "local.read", argumentsObject: [:], argumentsJSON: "{}"
            )
            let result = DirectAgentToolResult(output: "contents", summary: "read 1 file")

            // The provider speaks first and calls a tool: a turn without a
            // user transcript, so without a prompt row.
            await present(.start(prompt: ""), in: runtime, window: window, workspace: workspace)
            await present(.assistant("Opening it."), in: runtime, window: window, workspace: workspace)
            await waitUntil("the window shows the live block") { window.liveAssistantText == "Opening it." }
            #expect(window.isGenerating)
            #expect(window.status.isGenerating)
            // No line of the window runs: the turn is the slot's, not a line's.
            #expect(!window.isBusy)
            #expect(!window.isLineRunning)
            #expect(window.queuedLines.isEmpty)

            await present(.toolStarted(call), in: runtime, window: window, workspace: workspace)
            await present(.toolCompleted(call, result), in: runtime, window: window, workspace: workspace)
            await present(.assistant("Done."), in: runtime, window: window, workspace: workspace)
            await present(.finish(answer: "Done."), in: runtime, window: window, workspace: workspace)
            await waitUntil("the window ends the turn") { !window.isGenerating && !window.status.isGenerating }

            // The rows of a normal turn, but for the prompt, all from the log.
            #expect(window.transcript.map(\.content) == [
                .assistantText("Opening it.", isStreaming: false),
                .toolCall(call: call, result: result.metadataOnly(for: call)),
                .assistantText("Done.", isStreaming: false),
            ])
            #expect(window.liveAssistantText.isEmpty)
            #expect(window.sessionTitle == nil)

            // The same turn, with the words of the user, left open while the
            // user types.
            await present(.start(prompt: "Open the file"), in: runtime, window: window, workspace: workspace)
            await present(.assistant("On it."), in: runtime, window: window, workspace: workspace)
            await waitUntil("the window shows the second turn") { window.liveAssistantText == "On it." }
            #expect(window.transcript.contains {
                $0.content == .userPrompt(text: "Open the file", attachments: [], origin: .app)
            })
            #expect(window.sessionTitle == "Open the file")
            #expect(window.isGenerating)
            #expect(!window.isBusy)

            // A prompt typed meanwhile runs at once: it is not queued behind
            // the voice turn.
            await backend.script(prompt: "Hello", events: [])
            window.draft = "Hello"
            window.submitDraft()
            #expect(window.queuedLines.isEmpty)
            #expect(await window.waitUntilIdle())
            #expect(await backend.prompts == ["Hello"])
            await waitUntil("the typed turn ends") { !window.isGenerating }
            #expect(window.transcript.contains {
                $0.content == .userPrompt(text: "Hello", attachments: [], origin: .app)
            })

            // Nothing of the voice turns reached voice mode: no comment, no
            // turn, no answer to read. The typed turn did, so the recorder
            // listens.
            await runtime.waitForVoice()
            #expect(recorder.commentaries.isEmpty)
            #expect(recorder.turnStarts == 1)
            #expect(recorder.finalAnswers.count == 1)
            // No row of the window's own stands for a transcript or a tool.
            #expect(!window.transcript.contains {
                if case .local = $0.content { true } else { false }
            })
            await runtime.shutdown()
        }
    }

    // MARK: - Helpers

    /// Presents `step` as the controller does: the reducer, which observes the
    /// slot, first, then the window's presenter.
    private func present(
        _ step: Step,
        in runtime: ZenAppRuntime,
        window: ZenWindowSession,
        workspace: URL
    ) async {
        await Self.present(
            step,
            in: runtime.sessionHost,
            slotID: window.slotID,
            presenter: window.presenter,
            workspace: workspace
        )
    }

    @ChatSessionActor
    private static func present(
        _ step: Step,
        in sessionHost: ChatSessionHost,
        slotID: ChatSlotID,
        presenter: ZenWindowPresenter,
        workspace: URL
    ) async {
        guard let reducer = sessionHost.reducer(in: slotID) else { return }
        switch step {
        case let .start(prompt):
            let request = ChatTurnRequest(
                prompt: prompt,
                sessionConfiguration: AgentCoreSessionConfiguration(
                    sessionID: "s",
                    modelID: "m",
                    workingDirectory: workspace,
                    systemPrompt: nil,
                    cacheKey: nil,
                    history: []
                ),
                isLiveVoice: true
            )
            await reducer.turnWillStart(request)
            await presenter.turnWillStart(request)
        case let .assistant(text):
            await reducer.presentAssistantContent(text)
            await presenter.presentAssistantContent(text)
        case let .toolStarted(call):
            await reducer.presentToolCallStarted(call)
            await presenter.presentToolCallStarted(call)
        case let .toolCompleted(call, result):
            await reducer.presentToolCallCompleted(call, result: result)
            await presenter.presentToolCallCompleted(call, result: result)
            await reducer.presentToolCallSettled(call, result: result)
            await presenter.presentToolCallSettled(call, result: result)
        case let .finish(answer):
            let response = DirectAgentResponse(text: answer, stopReason: "stop", modelID: "m")
            await reducer.presentTurnEnded(.completed)
            await presenter.presentTurnEnded(.completed)
            await reducer.modelTurnDidReturn()
            await presenter.modelTurnDidReturn()
            await reducer.presentFinalResponse(response)
            await presenter.presentFinalResponse(response)
            await reducer.turnWillFinish()
            await presenter.turnWillFinish()
        }
    }

    /// A runtime over the scripted backend, a hosted configuration, and a
    /// temporary support directory and workspace: never the real
    /// `~/.zencode`.
    private func withRuntime(
        _ body: @escaping @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-app-live-voice-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await AppStorageDirectory.withSupportDirectoryURL(support) { @Sendable in
            try await Self.compose(workspace: workspace, body: body)
        }
    }

    private static func compose(
        workspace: URL,
        body: @MainActor @Sendable (ZenAppRuntime, ZenScriptedBackend, URL) async throws -> Void
    ) async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: "zen-app-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [
                AgentSettingsModelManifest(
                    id: "zen-app-model",
                    kind: .remoteAPI,
                    modelID: "local/zen-app-model"
                ),
            ],
            workingDirectory: workspace,
            appMode: true
        )
        let backend = ZenScriptedBackend()
        let runtime = await ZenAppRuntime(
            configuration: configuration,
            featureRuntime: nil,
            userHomeDirectoryURL: nil,
            backendFactory: { _, _ in backend },
            openExternal: { _ in }
        )
        do {
            try await body(runtime, backend, workspace)
        } catch {
            await runtime.shutdown()
            throw error
        }
        await runtime.shutdown()
    }
}
