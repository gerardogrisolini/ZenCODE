//
//  ZenSharedChatWindowTests+CoordinatorTurns.swift
//  ZenAppSessionTests
//
//  Tests of the shared chat of a window over a scripted backend and a real
//  room bus: the reader, the hidden coordinator turn, a trigger declined
//  while busy, and the claims acquired while a line starts or not granted.
//  Tests of this serialized suite run in file-name order: keep the name.
//

import Foundation
import Testing
import ToolCore
import ZenCODECore
@testable import ZenAppSession

extension ZenSharedChatWindowTests {

    @Test("A message for the coordinator runs a hidden coordinator turn: its prompt reaches the model, not the transcript")
    func coordinatorMessageRunsAHiddenTurn() async throws {
        try await withRoom { _, backend, window, room, chat in
            await backend.script(prompt: "Need a decision", events: [])
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .coordinator, text: "Need a decision")
            await waitUntil("the coordinator turn reaches the model") { await backend.prompts.count == 2 }
            #expect(await window.waitUntilIdle())
            let prompt = try #require(await backend.prompts.last)
            #expect(prompt.contains("[Live chat messages]"))
            #expect(prompt.contains("Need a decision"))
            await waitUntil("the turn's answer shows") {
                window.transcript.contains {
                    $0.content == .assistantText("Scripted answer to Need a decision", isStreaming: false)
                }
            }
            #expect(!window.transcript.contains { item in
                if case let .userPrompt(text, _, _) = item.content { return text.contains("Need a decision") }
                return false
            })
            #expect(window.sharedChat.messages.map(\.text) == ["Need a decision"])
            #expect(window.sharedChat.unreadCount == 1)
            #expect(window.history.entries == ["Hello"])
            #expect(window.queuedLines.isEmpty)
        }
    }


    @Test("A coordinator turn stopped before it starts gives its claim back: the messages run again once idle")
    func stoppedCoordinatorTurnGivesItsClaimBack() async throws {
        try await withRoom { _, backend, window, room, chat in
            let gate = ZenGate()
            window.turnDidReserve = { await gate.pass() }
            await backend.script(prompt: "Ping", events: [])
            try await chat.send(roomID: room, senderID: Self.agentID, destination: .coordinator, text: "Ping")
            await waitUntil("the coordinator turn reserved its prompt") { await gate.reached }
            #expect(window.isBusy)

            window.stop()
            await gate.open()
            await waitUntil("the stopped turn shows") {
                window.transcript.contains { $0.content == .local(text: ZenWindowSession.turnCancelledText, isFailure: false) }
            }
            // Given back, the batch is offered again and runs once.
            await waitUntil("the coordinator turn runs again") { await backend.prompts.count == 2 }
            #expect(await window.waitUntilIdle())
            #expect(await backend.prompts.last?.contains("Ping") == true)
            await waitUntil("the turn's answer shows") {
                window.transcript.contains {
                    $0.content == .assistantText("Scripted answer to Ping", isStreaming: false)
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            #expect(await backend.prompts.count == 2)
        }
    }


}
