//
//  TerminalChat+PromptSubmission.swift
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
import Synchronization
import ZenCODERuntime

private struct TerminalPromptExecutionTasks {
    var promptTask: Task<TerminalChatGenerationSuccess, Error>?
    var stopMonitor: TerminalEscapeStopMonitor.TurnWatch?

    mutating func cancel() {
        promptTask?.cancel()
        stopMonitor?.cancel()
    }
}

extension TerminalChat {
    func commandSuggestionsForCurrentAgent() -> [TerminalCommandSuggestion] {
        visibleCommandDescriptorsForCurrentAgent().map { descriptor in
            TerminalCommandSuggestion(
                command: descriptor.command,
                summary: descriptor.summary,
                requiresArgument: descriptor.requiresArgument
            )
        }
    }

    func submittedLineAction(
        _ promptInput: String,
        origin: TerminalPromptOrigin = .local
    ) async -> TerminalSubmittedLineAction {
        // What was said is never read as a command, nor for the mentions in it:
        // it answers the question that waits for the user, or is a prompt.
        if origin.spokenRequest != nil {
            guard let outcome = await chatSession.pendingReplyAction(for: promptInput) else {
                return .runPrompt(promptInput)
            }
            // Nobody typed the answer: the chat shows what was taken as one.
            await writeSubmittedPrompt(promptInput, from: origin)
            return await terminalAction(presenting: outcome)
        }

        let prompt = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            if !pendingAttachments.isEmpty {
                return .runPrompt("")
            }
            return .continueChat
        }

        switch await sessionRunner.parseSharedChatMention(prompt, rootSessionID: sessionID) {
        case let .route(sharedChatRoute):
            if origin == .link {
                sessionLink?.news?.lineDidMention(failure: await deliverSharedChatMentionFromLink(sharedChatRoute))
            } else {
                await sendSharedChatMention(sharedChatRoute)
            }
            return .continueChat
        case .missingText:
            await writeFailureMessage(SharedChatMentionParser.missingTextMessage + "\n")
            sessionLink?.news?.lineDidMention(failure: SharedChatMentionParser.missingTextMessage)
            return .continueChat
        case .none:
            break
        }

        // A question that the user's own work asked is theirs to answer: a
        // plain prompt of another session does not run then.
        if origin == .link, Self.commandToken(from: prompt) == nil,
           sessionLink?.news?.isTurnOfController != true,
           await chatSession.awaitsReply() {
            await writeFailureMessage(SessionToolReply.waitsForUserReplyText + "\n")
            sessionLink?.news?.lineDidNotRun(SessionToolReply.waitsForUserReplyText)
            return .continueChat
        }

        // A plain message answers the conversation that explicitly waits for
        // the operator (the Goal of `/plan approve`, a Planner question, a
        // `/goal` workflow question). It sits after live mention routing and
        // before slash processing, so neither is ever absorbed as a reply.
        if Self.commandToken(from: prompt) == nil,
           let outcome = await chatSession.pendingReplyAction(for: prompt) {
            return await terminalAction(presenting: outcome)
        }

        guard case .slashCommand = Self.submittedLineRole(for: prompt) else {
            return .runPrompt(prompt)
        }
        let outcome = await chatSession.handleCommandLine(
            prompt,
            context: currentCommandContext()
        )
        if Self.commandToken(from: prompt) == "/undo" {
            // Also after a refusal or an undo that stopped partway, which
            // keeps the files it restored.
            refreshStatusBarGitStatusSummary()
        }
        guard case .channelCommand = outcome.action else {
            return await terminalAction(presenting: outcome)
        }
        return await channelCommandAction(prompt)
    }

    /// The commands only the terminal runs (`/exit`, `/feature`,
    /// `/tools logs`, `/artifacts`, `/memory`, `/subagent`, `/telegram`, `/cron`,
    /// `/voice`, `/live`), once the shared dispatcher resolved them as visible
    /// channel commands.
    private func channelCommandAction(_ command: String) async -> TerminalSubmittedLineAction {
        switch command {
        case "/exit":
            return .exitChat
        case let command where command == "/tools" || command.hasPrefix("/tools "):
            await handleToolsCommand(command)
            return .continueChat
        case let command where command == "/feature" || command.hasPrefix("/feature "):
            switch await handleFeatureCommand(command) {
            case .none:
                return .continueChat
            case let .runPrompt(prompt):
                return .runPrompt(prompt)
            case let .prefillPrompt(prompt):
                return .prefillPrompt(prompt)
            }
        case let command where command == "/artifacts" || command.hasPrefix("/artifacts "):
            await handleArtifactsCommand(command)
            return .continueChat
        case let command where Self.commandToken(from: command) == "/memory":
            // The exact token, whatever whitespace separates it from its
            // arguments: `/memory\tcontext` is `/memory context`.
            await handleMemoryCommand(command)
            return .continueChat
        case let command where command == "/subagent" || command.hasPrefix("/subagent "):
            await handleSubAgentCommand(command)
            return .continueChat
        case let command where command == "/telegram" || command.hasPrefix("/telegram "):
            await handleTelegramCommand(command)
            return .continueChat
        case let command where command == "/cron" || command.hasPrefix("/cron "):
            await handleCronCommand(command)
            return .continueChat
        case let command where VoiceModeCommand(line: command) != nil:
            // `/voice` and `/live`.
            await handleVoiceCommand(command)
            return .continueChat
        default:
            await writeFailureMessage(Self.unknownCommandMessage(for: command))
            return .continueChat
        }
    }

    func promptAttempt(
        prompt: String,
        origin: TerminalPromptOrigin = .local,
        isUserVisible: Bool = true,
        purpose: ChatTurnPurpose = .normal
    ) -> TerminalPromptAttempt {
        TerminalPromptAttempt(
            prompt: prompt,
            // The staged attachments wait for a prompt of the user, typed or said.
            attachments: isUserVisible && (origin == .local || origin.spokenRequest != nil)
                ? consumePendingAttachmentsForPrompt()
                : [],
            origin: origin,
            locksResponseLanguage: isUserVisible,
            purpose: purpose
        )
    }

    /// Runs one turn of the line-by-line loop. `Esc` asks before stopping it
    /// (``resolveStopRequest(sessionID:stop:)``), and a stop takes its
    /// sub-agents and background processes too unless the operator keeps them.
    /// The turn is not closed before an open card is answered and what it stops
    /// has stopped, even when the response ends first.
    ///
    /// - Parameter escapes: Where the `Esc` presses come from; the terminal's by
    ///   default, none when stdin is not one.
    func runPromptBlocking(
        _ attempt: TerminalPromptAttempt,
        escapes: TerminalEscapeStopMonitor.EscapeSource? = nil
    ) async {
        let escapes = escapes ?? (stdinIsTerminal ? TerminalEscapeStopMonitor.terminalEscapes : nil)
        do {
            // The blocking loop also accepts hidden shared-chat and planner
            // turns, which bypass `writeSubmittedPrompt`. Reopen the terminal
            // overview gate at every generation entry, matching the interactive
            // loop without replaying the preceding turn's withheld summaries.
            await renderCoordinator.beginTranscriptTurn()
            await statusBar.beginRequest()
            await statusBar.setProcessing(true)
            let tasks = Mutex(TerminalPromptExecutionTasks())
            let success = try await withTaskCancellationHandler(
                operation: {
                    let promptTask = Task(name: "ZenCODE.TUI.prompt-generation") {
                        try await self.generateResponse(attempt: attempt)
                    }
                    tasks.withLock { tasks in
                        tasks.promptTask = promptTask
                    }

                    let turnSessionID = self.sessionID
                    let stopMonitor = escapes.map { escapes in
                        TerminalEscapeStopMonitor.watchTurn(escapes: escapes) {
                            await self.stopBlockingTurn(promptTask, sessionID: turnSessionID)
                        }
                    }
                    tasks.withLock { tasks in
                        tasks.stopMonitor = stopMonitor
                    }
                    // Cancellation may have raced with task creation, before
                    // `onCancel` could observe both children. Re-check after
                    // publishing them so neither child outlives this attempt.
                    if Task.isCancelled {
                        tasks.withLock { tasks in
                            tasks.cancel()
                        }
                    }

                    let result = await promptTask.result
                    if let stopMonitor = tasks.withLock({ $0.stopMonitor }) {
                        // Kept in `tasks` meanwhile: a cancelled attempt still
                        // withdraws a card nobody has answered.
                        await stopMonitor.finish()
                    }
                    return try result.get()
                },
                onCancel: {
                    tasks.withLock { tasks in
                        tasks.cancel()
                    }
                }
            )
            await finishPromptResult(.success(success))
        } catch {
            let failure = TerminalChatGenerationFailure(
                error: error,
                origin: attempt.origin
            )
            await finishPromptResult(.failure(failure))
        }
        refreshStatusBarGitStatusSummary()
        await statusBar.setProcessing(false)
    }

    /// One `Esc` during the turn `promptTask` runs, and whether the next one is
    /// still worth listening for.
    private func stopBlockingTurn(
        _ promptTask: Task<TerminalChatGenerationSuccess, Error>,
        sessionID: String
    ) async -> TerminalEscapeStopMonitor.EscapeOutcome {
        var outcome = TerminalEscapeStopMonitor.EscapeOutcome.keepWatching
        await resolveStopRequest(sessionID: sessionID) { decision in
            guard decision != .continueTurn else { return }
            outcome = .stopWatching
            promptTask.cancel()
            if decision != .coordinatorOnly {
                await sessionRunner.cancelPrompt(sessionID: sessionID)
            }
        }
        return outcome
    }
}
