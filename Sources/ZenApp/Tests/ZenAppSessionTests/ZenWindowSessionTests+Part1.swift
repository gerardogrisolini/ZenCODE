//
//  ZenWindowSessionTests+Part1.swift
//  ZenAppSessionTests
//
//  Part 1 of the window session tests over a scripted backend: running lines,
//  streaming, hidden and typed prompts, attachments, stopping a turn, and
//  menus.
//  Tests of this serialized suite run in file-name order: keep the name.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

extension ZenWindowSessionTests {
    @Test("A window runs a command and a prompt, queues while busy, refuses commands, and closes on /exit")
    func aWindowRunsLines() async throws {
        try await withRuntime { runtime, backend, workspace in
            #expect(runtime.launchWorkspace == workspace)
            let window = try await runtime.openWindow(workspace: workspace)
            #expect(runtime.windows.count == 1)
            #expect(window.status.workspace == workspace)
            #expect(await eventually { window.snapshot != nil && window.epoch == window.current.epoch })
            #expect(window.commandDescriptors.map(\.command).contains("/exit"))
            #expect(window.sessionTitle == nil)

            // A shared command: the echo, then its notice.
            window.draft = "/help"
            window.submitDraft()
            #expect(window.draft.isEmpty)
            #expect(await window.waitUntilIdle())
            #expect(await eventually { window.transcript.contains { Self.isHelpNotice($0.content) } })
            let echo = try #require(window.transcript.firstIndex { $0.content == .commandLine("/help") })
            let help = try #require(window.transcript.firstIndex { Self.isHelpNotice($0.content) })
            #expect(echo < help)
            #expect(window.transcript[echo].id.hasPrefix("local-"))

            // A prompt: the prompt and the response, the model in the status bar.
            window.draft = "Hello"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(await eventually {
                window.transcript.contains { $0.content == .assistantText("Scripted answer to Hello", isStreaming: false) }
            })
            let prompt = try #require(window.transcript.first {
                $0.content == .userPrompt(text: "Hello", attachments: [], origin: .app)
            })
            #expect(prompt.startsTurn)
            #expect(prompt.id.hasPrefix("\(window.current.epoch)-log-"))
            #expect(window.liveAssistantText.isEmpty)
            #expect(window.liveBlockID == nil)
            #expect(window.liveItems.isEmpty)
            #expect(window.status.modelID == "local/zen-app-model")
            #expect(window.status.agentName != nil)
            #expect(window.sessionTitle == "Hello")
            #expect(!window.isBusy)
            #expect(window.history.entries == ["/help", "Hello"])

            // While a turn runs: a prompt waits, a command is refused and keeps the draft.
            await backend.hold()
            window.draft = "First"
            window.submitDraft()
            #expect(window.isBusy)
            await backend.waitUntilHeld()
            #expect(await eventually { window.isGenerating })
            #expect(window.status.turnStartedAt != nil)
            window.draft = "Second"
            window.submitDraft()
            #expect(window.queuedLines.map(\.text) == ["Second"])
            window.draft = "Third"
            window.submitDraft()
            let third = try #require(window.queuedLines.last)
            window.removeQueuedLine(third.id)
            #expect(window.queuedLines.map(\.text) == ["Second"])
            window.draft = "/models"
            window.submitDraft()
            #expect(window.draft == "/models")
            #expect(window.transcript.last?.content == .local(
                text: "ZenCODE: command '/models' is unavailable while a prompt is running.",
                isFailure: true
            ))
            // /exit waits for the prompt to end, as in the terminal.
            window.draft = "/exit"
            window.submitDraft()
            #expect(window.draft == "/exit")
            #expect(!window.closeRequested)
            #expect(window.transcript.last?.content == .local(
                text: "ZenCODE: command '/exit' is unavailable while a prompt is running.",
                isFailure: true
            ))
            window.draft = ""
            window.startNewSession()
            #expect(window.transcript.last?.content == .local(
                text: "ZenCODE: command '/sessions' is unavailable while a prompt is running.",
                isFailure: true
            ))
            await backend.release()
            #expect(await window.waitUntilIdle())
            #expect(window.queuedLines.isEmpty)
            let prompts = await backend.prompts
            #expect(prompts.count == 3)
            #expect(prompts.last?.contains("Second") == true)
            #expect(await eventually {
                window.transcript.contains { $0.content == .assistantText("Scripted answer to Second", isStreaming: false) }
            })

            // History navigation into the draft.
            #expect(window.recallPreviousPrompt())
            #expect(window.draft == "/exit")
            #expect(window.recallPreviousPrompt())
            #expect(window.draft == "/models")
            #expect(window.recallNextPrompt())
            #expect(window.draft == "/exit")
            #expect(window.recallNextPrompt())
            #expect(window.draft == "")
            #expect(!window.recallNextPrompt())

            // /exit asks the window to close.
            window.draft = "/exit"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(window.closeRequested)

            await window.close()
            #expect(window.isClosed)
            #expect(runtime.windows.isEmpty)
            await runtime.shutdown()
            #expect(runtime.isShutDown)
            #expect(await runtime.sessionHost.isShutDown)
        }
    }








    @Test("A stop between the reservation and the turn leaves the turn unstarted")
    func stopBeforeTheTurnStarts() async throws {
        try await withRuntime { runtime, backend, workspace in
            let window = try await runtime.openWindow(workspace: workspace)
            let gate = ZenGate()
            window.turnDidReserve = { await gate.pass() }
            window.draft = "Gated"
            window.submitDraft()
            await waitUntil("the turn reserved its prompt") { await gate.reached }
            #expect(await runtime.sessionHost.incarnation(in: window.slotID)?.activePromptID != nil)
            window.stop()
            await waitUntil("the stop dropped the reservation") {
                await runtime.sessionHost.incarnation(in: window.slotID)?.activePromptID == nil
            }
            await gate.open()
            #expect(await window.waitUntilIdle())
            #expect(window.transcript.last?.content == .local(text: "Turn cancelled.", isFailure: false))
            #expect(await backend.prompts.isEmpty)
            #expect(!window.transcript.contains {
                $0.content == .userPrompt(text: "Gated", attachments: [], origin: .app)
            })

            // The next prompt reserves and runs normally.
            window.turnDidReserve = nil
            window.draft = "Next"
            window.submitDraft()
            #expect(await window.waitUntilIdle())
            #expect(await eventually {
                window.transcript.contains { $0.content == .assistantText("Scripted answer to Next", isStreaming: false) }
            })
            #expect(await backend.prompts == ["Next"])
            await runtime.shutdown()
        }
    }




    private static func isHelpNotice(_ content: ZenTranscriptItem.Content) -> Bool {
        if case let .notice(notice) = content, case .help = notice {
            return true
        }
        return false
    }
}
