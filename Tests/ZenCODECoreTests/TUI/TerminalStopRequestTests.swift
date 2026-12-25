//
//  TerminalStopRequestTests.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// `Esc` during a turn, in the panel loop and in the line-by-line loop: what
/// stops for each answer, and what never does.
@Suite(.timeLimit(.minutes(1)))
@ChatSessionActor
struct TerminalStopRequestTests {
    private static func consentRequest() -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "another-session", toolCallID: "call", toolName: "sample.push", title: "Push",
            kind: "execute", command: "sample.push", workingDirectory: "/tmp"
        )
    }

    // MARK: - The panel

    @Test
    func withoutASubAgentAtWorkEscapeStopsAtOnce() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.backend.setSubAgents([
                StopRequestSession.snapshot("idle", rootSessionID: session.chat.sessionID, status: .idle),
                StopRequestSession.snapshot("other", rootSessionID: "another-session", status: .running)
            ])
            await session.pressEscape()
            await session.finishTurnEvents()
            #expect(session.stopCard.cardCount == 0)
            #expect(session.log.entries() == ["turn-cancelled"])
            #expect(!session.loop.isGenerating)
        }
    }

    @Test
    func theCoordinatorAloneStopsAndItsSubAgentsGoOn() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents(2)
            async let escape: Void = session.pressEscape()
            #expect(await session.stopCard.nextCard()?.contains("2 sub-agents are working") == true)
            // Nothing stops while the card is open.
            #expect(session.log.entries().isEmpty)
            session.stopCard.type("o")
            await escape
            await session.finishTurnEvents()
            #expect(session.log.entries() == ["turn-cancelled"])
            #expect(await session.backend.subAgentSnapshots().count == 2)
        }
    }

    /// The background processes of the coordinator go on, and the turn is
    /// closed only once the interruption returned.
    @Test
    func theSubAgentsStopWithTheTurn() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents()
            let loop = session.loop
            await session.backend.setWhileInterrupting {
                #expect(await loop.isGenerating)
            }
            async let escape: Void = session.pressEscape()
            _ = await session.stopCard.nextCard()
            session.stopCard.type("s")
            await escape
            #expect(session.loop.isGenerating)
            #expect(session.entries(of: "sub-agents-interrupted") == 1)
            await session.finishTurnEvents()
            #expect(session.log.entries().sorted() == ["sub-agents-interrupted", "turn-cancelled"])
            #expect(!session.loop.isGenerating)
        }
    }

    @Test
    func continuingStopsNothing() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents()
            for keys in [["c"], [TerminalStopConfirmation.escapeAnswer], [nil], ["x", "c"]] as [[String?]] {
                async let escape: Void = session.pressEscape()
                for key in keys {
                    _ = await session.stopCard.nextCard()
                    session.stopCard.type(key)
                }
                await escape
            }
            #expect(session.stopCard.cardCount == 5)
            #expect(session.log.entries().isEmpty)
            #expect(!session.ownership.isConsentActive)

            await session.backend.finishPrompt()
            await session.finishTurnEvents()
            #expect(session.log.entries() == ["turn-completed"])
        }
    }

    /// Esc typed twice before the card took the keys asks once.
    @Test
    func theEscapesTypedBeforeTheCardAskOnce() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents()
            async let escape: Void = session.pressEscape()
            _ = await session.stopCard.nextCard()
            session.queue.send(.input(.cancelRequested))
            session.queue.send(.input(.submitted("next")))
            session.stopCard.type("c")
            await escape
            // The line typed with them is not lost.
            for await event in session.queue.events {
                guard case let .input(input) = event else { continue }
                guard case .submitted("next") = input else {
                    Issue.record("The second Esc is still waiting")
                    return
                }
                break
            }
        }
    }

    /// The answer belongs to the turn it was asked for: the queued prompt that
    /// starts next is never cancelled, while the sub-agents stop all the same.
    @Test(arguments: ["o", "s"])
    func aTurnThatEndsBehindTheCardLeavesTheQueuedPromptAlone(key: String) async throws {
        try await StopRequestSession.run { session in
            await session.startTurn("first")
            await session.startSubAgents()
            _ = await session.loop.handleSubmittedInputLine("second")
            #expect(session.loop.queuedPrompts.count == 1)

            async let escape: Void = session.pressEscape()
            _ = await session.stopCard.nextCard()
            await session.backend.finishPrompt()
            await session.loop.generationTask?.value
            session.stopCard.type(key)
            await escape

            let interrupted = key == "s" ? ["sub-agents-interrupted"] : []
            #expect(session.log.entries() == ["turn-completed"] + interrupted)
            await session.finishTurnEvents()
            for await event in session.queue.events {
                _ = await session.loop.handle(event)
                if case .startNextQueuedPrompt = event { break }
            }
            await session.turnStarted()
            #expect(session.loop.isGenerating)
            await session.backend.finishPrompt()
            await session.finishTurnEvents()
            #expect(session.log.entries() == ["turn-completed"] + interrupted + ["turn-completed"])
        }
    }

    // MARK: - A turn from Telegram

    /// Starts a turn as the linked chat does, without a link, and takes the
    /// slot back while it runs.
    private func adoptTelegramTurn(in session: StopRequestSession) async throws -> Task<Void, Never> {
        let host = session.chat.sessionHost
        let slotID = session.chat.terminalSlotID
        let channel = try #require(host.telegramChannelCreatingIfNeeded(in: slotID))
        #expect(host.setActiveChannelForTesting(.telegram, in: slotID))
        let turn = Task { _ = try? await host.runTelegramTurn(in: slotID, prompt: "from the chat") }
        channel.activeTurnTask = turn
        await session.turnStarted()
        await session.chat.stopTelegramControl()
        await session.loop.adoptRunningTurnIfNeeded()
        #expect(session.loop.isGenerating)
        #expect(session.loop.generationTask == nil)
        return turn
    }

    @Test(arguments: [nil, "o", "s"])
    func aTurnFromTelegramStopsThroughItsChannel(key: String?) async throws {
        try await StopRequestSession.run { session in
            let turn = try await adoptTelegramTurn(in: session)
            if let key {
                await session.startSubAgents()
                async let escape: Void = session.pressEscape()
                _ = await session.stopCard.nextCard()
                #expect(session.log.entries().isEmpty)
                session.stopCard.type(key)
                await escape
            } else {
                await session.pressEscape()
            }
            await turn.value
            await session.finishTurnEvents()

            #expect(session.entries(of: "turn-cancelled") == 1)
            // Without a question the whole session stops, as before.
            let stopsEverything = key != "o"
            #expect(session.log.contains("jobs-interrupted") == stopsEverything)
            #expect(session.log.contains("sub-agents-interrupted") == stopsEverything)
            #expect(!session.loop.isGenerating)
        }
    }

    @Test
    func aTurnFromTelegramThatEndsBehindTheCardStillStopsItsSubAgents() async throws {
        try await StopRequestSession.run { session in
            let turn = try await adoptTelegramTurn(in: session)
            await session.startSubAgents()
            async let escape: Void = session.pressEscape()
            _ = await session.stopCard.nextCard()
            await session.backend.finishPrompt()
            await turn.value
            session.stopCard.type("s")
            await escape
            #expect(session.log.entries() == ["turn-completed", "sub-agents-interrupted"])
        }
    }

    // MARK: - Consent and the card

    @Test
    func aConsentRequestWaitsForTheCard() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents()
            async let escape: Void = session.pressEscape()
            _ = await session.stopCard.nextCard()
            async let isAllowed = session.chat.permissionAuthorizer.authorize(Self.consentRequest())
            await yieldUntil { session.ownership.waitingConsentCount == 1 }
            #expect(session.consentCard.cardCount == 0)

            session.stopCard.type("c")
            await escape
            #expect(await session.consentCard.nextCard()?.contains("sample.push") == true)
            session.consentCard.type("r")
            #expect(await isAllowed)
            #expect(session.stopCard.cardCount == 1)
        }
    }

    @Test
    func theCardWaitsForAnOpenConsentRequest() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents()
            async let isAllowed = session.chat.permissionAuthorizer.authorize(Self.consentRequest())
            _ = await session.consentCard.nextCard()
            async let escape: Void = session.pressEscape()
            await yieldUntil { session.ownership.waitingConsentCount == 1 }
            #expect(session.stopCard.cardCount == 0)

            // A choice of the consent card, and not one of the other.
            session.consentCard.type("r")
            #expect(await isAllowed)
            _ = await session.stopCard.nextCard()
            session.stopCard.type("o")
            await escape
            await session.finishTurnEvents()
            #expect(session.log.entries() == ["turn-cancelled"])
        }
    }

    /// The request of a sub-agent that the answer stops is never drawn, and the
    /// interruption does not wait for it.
    @Test
    func aConsentRequestTheAnswerStopsIsNeverAsked() async throws {
        try await StopRequestSession.run { session in
            await session.startTurn()
            await session.startSubAgents()
            async let escape: Void = session.pressEscape()
            _ = await session.stopCard.nextCard()
            let authorizer = session.chat.permissionAuthorizer
            let request = Task { await authorizer.authorize(Self.consentRequest()) }
            await yieldUntil { session.ownership.waitingConsentCount == 1 }
            await session.backend.setWhileInterrupting {
                request.cancel()
                _ = await request.value
            }
            session.stopCard.type("s")
            await escape
            #expect(await !request.value)
            #expect(session.consentCard.cardCount == 0)
            #expect(!session.ownership.isConsentActive)
        }
    }

    // MARK: - The line-by-line loop

    private func runLineLoopTurn(
        in session: StopRequestSession,
        escapes: ScriptedEscapes
    ) async -> Task<Void, Never> {
        let chat = session.chat
        let turn = Task {
            await chat.runPromptBlocking(chat.promptAttempt(prompt: "work"), escapes: escapes.source)
            session.log.append("turn-closed")
        }
        await session.turnStarted()
        return turn
    }

    @Test
    func theLineLoopListensAgainAfterContinuing() async throws {
        try await StopRequestSession.run { session in
            let escapes = ScriptedEscapes()
            let turn = await runLineLoopTurn(in: session, escapes: escapes)
            await session.startSubAgents()
            for listens in 1...2 {
                escapes.press()
                _ = await session.stopCard.nextCard()
                // The terminal belongs to the card: nobody listens for Esc.
                #expect(escapes.waits == listens)
                session.stopCard.type("c")
                await yieldUntil { escapes.waits == listens + 1 }
            }
            #expect(session.log.entries().isEmpty)

            escapes.press()
            _ = await session.stopCard.nextCard()
            session.stopCard.type("o")
            await turn.value
            #expect(session.log.entries() == ["turn-cancelled", "turn-closed"])
            #expect(await session.backend.subAgentSnapshots().count == 1)
        }
    }

    /// As it always did without a sub-agent, and on request with them: the
    /// background processes stop too, before the turn is closed.
    @Test(arguments: [false, true])
    func theLineLoopStopsTheWholeSession(hasSubAgents: Bool) async throws {
        try await StopRequestSession.run { session in
            let escapes = ScriptedEscapes()
            let turn = await runLineLoopTurn(in: session, escapes: escapes)
            if hasSubAgents { await session.startSubAgents() }
            escapes.press()
            if hasSubAgents {
                _ = await session.stopCard.nextCard()
                session.stopCard.type("s")
            }
            await turn.value
            #expect(session.stopCard.cardCount == (hasSubAgents ? 1 : 0))
            #expect(session.log.entries().last == "turn-closed")
            #expect(session.log.entries().sorted() == [
                "jobs-interrupted", "sub-agents-interrupted", "turn-cancelled", "turn-closed"
            ])
        }
    }

    /// The response ends behind the card: the turn is closed only after the
    /// answer, which stops the sub-agents and not the turn that follows.
    @Test
    func theLineLoopWaitsForTheAnswerOfAFinishedTurn() async throws {
        try await StopRequestSession.run { session in
            let escapes = ScriptedEscapes()
            let turn = await runLineLoopTurn(in: session, escapes: escapes)
            await session.startSubAgents()
            escapes.press()
            _ = await session.stopCard.nextCard()
            await session.backend.finishPrompt()
            await yieldUntil { session.log.contains("turn-completed") }
            session.stopCard.type("s")
            await turn.value
            #expect(session.log.entries() == [
                "turn-completed", "jobs-interrupted", "sub-agents-interrupted", "turn-closed"
            ])

            let next = await runLineLoopTurn(in: session, escapes: escapes)
            await session.backend.finishPrompt()
            await next.value
            #expect(session.log.entries().suffix(2) == ["turn-completed", "turn-closed"])
        }
    }

    /// A turn abandoned from outside does not wait for an answer.
    @Test
    func aCancelledLineLoopTurnWithdrawsItsCard() async throws {
        try await StopRequestSession.run { session in
            let escapes = ScriptedEscapes()
            let turn = await runLineLoopTurn(in: session, escapes: escapes)
            await session.startSubAgents()
            escapes.press()
            _ = await session.stopCard.nextCard()
            turn.cancel()
            await turn.value
            #expect(session.log.entries() == ["turn-cancelled", "turn-closed"])
            #expect(!session.ownership.isConsentActive)
        }
    }
}
