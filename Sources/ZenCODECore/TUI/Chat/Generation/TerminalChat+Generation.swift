//
//  TerminalChat+Generation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ZenCODERuntime

extension TerminalChat {
    func generateResponse(
        attempt: TerminalPromptAttempt
    ) async throws -> TerminalChatGenerationSuccess {
        if attempt.locksResponseLanguage {
            lockResponseLanguageIfNeeded()
        }
        let assistantOutput = TerminalAssistantResponseBuffer(presentation: .streamed)
        activeAssistantOutput = assistantOutput
        let request = ChatTurnRequest(
            prompt: attempt.prompt,
            attachments: attempt.attachments,
            purpose: attempt.purpose,
            sessionConfiguration: await turnSessionConfiguration(for: attempt.purpose),
            includesActivePlanProgress: true,
            spokenRequest: attempt.origin.spokenRequest
        )
        do {
            let result = try await chatSession.runTurn(request)
            let finalAnswer: TerminalAssistantResponseBuffer.FinalAnswer
            if case .plan = attempt.purpose {
                // The controller hides a plan turn's content: its answer is
                // the Planner's final text, written when the turn ends.
                finalAnswer = TerminalAssistantResponseBuffer.FinalAnswer(
                    text: result.response.text,
                    isPresented: false
                )
            } else {
                finalAnswer = await assistantOutput.finalAnswer(
                    fallback: result.response.text
                )
            }
            return TerminalChatGenerationSuccess(
                response: result.response,
                origin: attempt.origin,
                fileChangeSummary: result.fileChangeSummary,
                automaticallyCompletedPlan: result.automaticallyCompletedPlan,
                finalAssistantContent: finalAnswer.text,
                isFinalAssistantContentPresented: finalAnswer.isPresented
            )
        } catch let failure as ChatTurnFailure {
            // What streamed is on screen already: the block only closes.
            _ = await assistantOutput.closeBlock()
            throw TerminalChatGenerationRunError(
                underlying: failure.underlying,
                fileChangeSummary: failure.fileChangeSummary
            )
        }
    }

    /// The configuration of one turn: the session grant plus the purpose's
    /// coordinator tools, recomposed so the system prompt and the profile
    /// tool policy see the final grant (see
    /// ``ChatSessionController/turnSessionConfiguration(for:responseLanguageSection:)``).
    func turnSessionConfiguration(
        for purpose: ChatTurnPurpose
    ) async -> AgentCoreSessionConfiguration {
        await chatSession.turnSessionConfiguration(
            for: purpose,
            responseLanguageSection: responseLanguageSystemPromptSection()
        )
    }

    func finishPromptResult(_ result: TerminalChatGenerationResult) async {
        switch result {
        case let .success(success):
            let response = success.response
            // Seal the terminal transcript before the final response's stream
            // closes. Task/sub-agent observations still refresh, but no
            // automatic terminal overview may overtake the answer (or a
            // model question) below this point, not even one deferred while
            // the answer streamed.
            await renderCoordinator.beginAssistantTranscriptTail()
            await finishStreamingOutput()
            await printModelIfNeeded(response.modelID)
            if let plan = success.automaticallyCompletedPlan {
                await writeMarkdownMessage(Self.planStatusTable(for: plan))
            }
            // The answer streamed while it was generated, and is not written
            // again. It is written here when nothing streamed (a plan turn's
            // answer, a response that did not stream). The turn's closing text
            // follows it, or stands in place of an empty answer
            // (``DirectAgentResponse/closingText(hasAnswer:completedPlan:)``).
            let responseText = success.finalAssistantContent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !responseText.isEmpty, !success.isFinalAssistantContentPresented {
                await writeAssistantContent(responseText)
            }
            // An adopted turn's answer can be on screen with no text here: the
            // catch-up rendered it.
            let hasAnswer = !responseText.isEmpty
                || (success.isFinalAssistantContentPresented
                    && !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let closingText = response.closingText(
                hasAnswer: hasAnswer,
                completedPlan: success.automaticallyCompletedPlan != nil
            ) {
                if hasAnswer {
                    // A block of its own after the answer.
                    await finishStreamingOutput()
                    await writeChatOutput("\n")
                }
                await writeAssistantContent(closingText)
            }
            await finishStreamingOutput()
            await writeChatOutput("\n")
            // Not while a sub-agent's detail is read instead.
            await voiceReadingFocus.readMainChatBlock(responseText)
            // Quiesce the debounced task-graph observer and publish the
            // latest known section once at the turn boundary; then restart
            // the observer for the next turn, and snapshot once more so
            // mutations that landed during the handoff window are not lost
            // (no event replay).
            await quiesceTaskGraphObserverForTurnBoundary()
            await startTaskGraphObserver()
            await publishTaskGraphOverviewIfChanged(observedSessionID: sessionID)
            if let summary = success.fileChangeSummary {
                await writeFinalFileChangeSummary(summary)
            }
        case let .failure(failure):
            await renderCoordinator.beginAssistantTranscriptTail()
            await finishStreamingOutput()
            if failure.isCancellation {
                await writeChatError("\nStopped.\n")
            } else {
                await writeFailureMessage("ZenCODE: \(failure.message)\n")
            }
            await quiesceTaskGraphObserverForTurnBoundary()
            await startTaskGraphObserver()
            await publishTaskGraphOverviewIfChanged(observedSessionID: sessionID)
            if let summary = failure.fileChangeSummary {
                await writeFinalFileChangeSummary(summary)
            }
        }
    }
}
