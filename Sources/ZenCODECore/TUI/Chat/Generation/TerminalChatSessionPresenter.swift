//
//  TerminalChatSessionPresenter.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Renders the shared chat-turn pipeline in the terminal chat.
///
/// The presenter holds the chat weakly: the chat owns the session controller,
/// which owns this presenter, so a strong reference would form a cycle. It is
/// the terminal's channel presenter in its slot (``ChatSlotChannelPresenter``):
/// a turn that moves onto the terminal from Telegram is rendered from the
/// point it moved, and the ending of a turn the terminal did not run reaches
/// the input loop as a generation completion.
///
/// A live voice turn (``ChatTurnRequest/isLiveVoice``) is rendered like a chat
/// turn without being one of the terminal: see
/// `TerminalChatSessionPresenter+LiveVoice.swift`.
@ChatSessionActor
final class TerminalChatSessionPresenter: ChatSlotChannelPresenter {
    weak var chat: TerminalChat?
    /// The live voice turn the terminal renders now, from its
    /// ``turnWillStart(_:)`` to its ``turnWillFinish()``; `nil` outside it.
    /// Transient: it is dropped when the session changes or another turn
    /// starts.
    var liveVoiceTurn: TerminalLiveVoiceTurn?

    init() {}

    func turnWillStart(_ request: ChatTurnRequest) async {
        guard request.isLiveVoice else {
            // Any other turn is a turn of the terminal or one adopted from
            // Telegram: a voice turn left open when the slot changed channel
            // cannot take its content.
            liveVoiceTurn = nil
            return
        }
        await beginLiveVoiceTurn(prompt: request.prompt)
    }

    func turnDidMoveToChannel(_ turn: ChatMovedTurn) async {
        guard let chat else { return }
        guard !turn.request.isLiveVoice else {
            await adoptLiveVoiceTurn()
            return
        }
        liveVoiceTurn = nil
        // The terminal renders the rest of the turn as if it had started it:
        // the transcript turn opens now and the response buffer goes on. The
        // buffer stays the one the turn writes to (the terminal's own turn
        // reads its final answer from it), without the block the catch-up
        // rendered with what streamed before the move: what streams from now
        // on is written live, as a new block.
        await chat.renderCoordinator.beginTranscriptTurn()
        if let buffer = chat.activeAssistantOutput {
            await buffer.discardPresentedContent()
        } else {
            let buffer = TerminalAssistantResponseBuffer(presentation: .streamed)
            await buffer.discardPresentedContent()
            chat.activeAssistantOutput = buffer
        }
        // Not redundant with the input loop's adoption: a turn of the
        // terminal that comes back keeps its request open here, and the loop
        // adopts a turn of Telegram whose prompt is reserved before it opens
        // or after it finished, which never moves.
        await chat.statusBar.beginRequest()
        await chat.statusBar.setProcessing(true)
    }

    func presentTurnEnding(_ ending: ChatTurnEnding) async {
        await chat?.presentAdoptedTurnEnding(ending)
    }

    func presentThought(_ thought: String) async {
        await chat?.writeThought(thought)
    }

    /// The answer shows while it is generated, as the thinking does: each
    /// delta is written at once, refined by the block's buffer (see
    /// ``TerminalAssistantResponseBuffer``). A live voice turn holds its
    /// block, and writes nothing here.
    func presentAssistantContent(_ content: String) async {
        guard let output = currentAssistantOutput else { return }
        let text = await output.append(content)
        guard !text.isEmpty else { return }
        await chat?.writeAssistantContent(text)
    }

    func presentModelLoaded(_ modelID: String) async {
        await chat?.printModelIfNeeded(modelID)
    }

    func presentMetrics(_ metrics: DirectAgentGenerationMetrics) async {
        await chat?.writeMetricsStatus(metrics)
    }

    func presentContextWindow(_ status: DirectAgentContextWindowStatus) async {
        await chat?.writeContextWindowStatus(status)
    }

    func presentSubscriptionUsage(_ status: DirectAgentSubscriptionUsageStatus) async {
        await chat?.writeSubscriptionUsageStatus(status)
    }

    func presentToolCallPreview(_ preview: DirectAgentToolCallPreview) async {
        guard let chat else { return }
        // The header of a drawn call is where its commentary ends: the block
        // closes first and is offered to voice mode now, as
        // ``presentToolCallStarted(_:)`` does, which then finds it closed.
        if case let .toolStarted(name) = preview,
           TerminalToolCallPreviewFormatter.drawsTool(named: name) {
            let generation = chat.voiceCommentaryGeneration
            let offersCommentary = liveVoiceTurn == nil
            let commentary = await closeAssistantBlock(of: chat)
            // The provider of a live voice turn speaks by itself.
            if offersCommentary {
                chat.offerVoiceCommentary(commentary, generation: generation)
            }
        }
        await chat.writeToolCallPreview(preview)
    }

    func presentToolCallStarted(_ toolCall: DirectAgentToolCall) async {
        guard let chat else { return }
        // The text written before a tool call is a comment on what is about
        // to happen: besides showing it, offer it to voice mode, which reads
        // it aloud when it can.
        let generation = chat.voiceCommentaryGeneration
        let offersCommentary = liveVoiceTurn == nil
        let commentary = await closeAssistantBlock(of: chat)
        // The provider of a live voice turn speaks by itself: its comment is
        // shown, never read aloud a second time.
        if offersCommentary {
            chat.offerVoiceCommentary(commentary, generation: generation)
        }
        await chat.writeToolCallStarted(toolCall)
        await chat.publishSubAgentOverviewIfChanged(relatedToolName: toolCall.name)
        if DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) {
            chat.startSubAgentOverviewRefreshIfNeeded()
        }
    }

    func presentToolCallCompleted(
        _ toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) async {
        await chat?.writeToolCallCompleted(toolCall, result: result)
    }

    func presentToolCallSettled(
        _ toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult
    ) async {
        guard let chat else { return }
        if ToolMutationClassifier.isFileMutationTool(toolCall.name) {
            await chat.refreshStatusBarGitStatusSummaryForFileMutation()
        }
        if await chat.shouldPublishDeferredTaskGraphOverview() {
            await chat.publishTaskGraphOverviewIfChanged(observedSessionID: chat.sessionID)
        }
        await chat.publishSubAgentOverviewIfChanged(relatedToolName: toolCall.name)
        if DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) {
            await chat.stopSubAgentOverviewRefresh()
        }
    }

    /// The terminal writes no live artifact in the transcript: they are seen
    /// in the `/artifacts` panel, which reads them again when it is open, and
    /// in the `Artifacts N` badge of the composer, which counts their paths
    /// while the turn in progress has no exact history yet.
    func presentLiveFileArtifacts(
        _ turns: [SessionFileArtifactHistory.Turn],
        agentID: String?
    ) async {
        guard let chat else { return }
        chat.recordLiveFileArtifacts(turns)
        chat.fileArtifactsDidChange()
    }

    /// The delegated tool row in the sub-agent section, and the status-bar
    /// git summary after a delegated file mutation; the controller captures
    /// the baseline, records the artifacts, and publishes the overview.
    func presentSubAgentToolEvent(_ event: DirectSubAgentToolEvent) async {
        guard let chat else { return }
        chat.offerSubAgentVoiceCommentary(event)
        await chat.renderCoordinator.recordSubAgentToolEvent(event)
        if TerminalChat.shouldRefreshGitStatus(for: event) {
            await chat.refreshStatusBarGitStatusSummaryForFileMutation()
        }
    }

    /// Like the live artifacts, the sealed ones are seen only in the
    /// `/artifacts` panel. The turn they seal also ends the accumulation the
    /// composer's badge counted it from, since the history now holds it
    /// exactly.
    func presentSealedFileArtifacts(_ turn: SessionFileArtifactHistory.Turn) async {
        guard let chat else { return }
        chat.finishArtifactsTurn()
        chat.fileArtifactsDidChange()
    }

    func turnWillContinueAutomatically() async {
        guard let chat else { return }
        // The same turn continues: its live artifacts stay accumulated for the
        // composer's badge, which follows the next turn's report or the end.
        _ = await closeAssistantBlock(of: chat)
        await chat.finishStreamingOutput()
    }

    /// Closes the assistant block at a tool boundary and returns its whole
    /// text, which voice mode reads. A streamed block is on screen already;
    /// a held one (a live voice turn's) is written now.
    private func closeAssistantBlock(of chat: TerminalChat) async -> String {
        guard let block = await currentAssistantOutput?.closeBlock() else { return "" }
        await chat.writeAssistantContent(block.unwrittenText)
        return block.text
    }

    /// The final answer of a live voice turn: the text after its last tool
    /// goes out and the stream closes (see ``finishLiveVoiceOutput(of:fallback:)``).
    /// The answer of any other turn streamed while it was generated; the
    /// input loop ends it when the turn ends, and writes it only when nothing
    /// streamed (``TerminalChat/finishPromptResult(_:)``).
    func presentFinalResponse(_ response: DirectAgentResponse) async {
        guard let turn = liveVoiceTurn else { return }
        await finishLiveVoiceOutput(of: turn, fallback: response.text)
    }

    /// The turn's file-change summary is collected: its files move from the
    /// turn in progress to the finished turns of an open `/artifacts` panel,
    /// and out of the accumulation of the composer's badge, which counts the
    /// finished turns from here on. A live voice turn collects none: it
    /// closes its output and releases its state only.
    func turnWillFinish() async {
        if let turn = liveVoiceTurn {
            await endLiveVoiceTurn(turn)
            return
        }
        guard let chat else { return }
        await chat.stopSubAgentOverviewRefresh()
        chat.finishArtifactsTurn()
        chat.fileArtifactsDidChange()
    }

    func presentWorkflowNotice(_ notice: ChatWorkflowNotice) async {
        guard let chat else { return }
        switch notice {
        case let .openWithoutQuestion(graphID, pendingTaskCount):
            // Truthful notice: the graph survives, but nothing is waiting for
            // a reply, so the next message is an ordinary chat message.
            await chat.writeSystemMessage(
                TerminalChat.workflowOpenWithoutQuestionMessage(
                    graphID: graphID,
                    pendingTaskCount: pendingTaskCount
                )
            )
        case let .blocked(graphID, message):
            await chat.writeSystemMessage(
                "Workflow \"\(graphID)\" is blocked: \(message)\n"
                    + "Your next message resumes this same workflow; use /tasks clear to stop it.\n"
            )
        case let .awaitingReply(graphID, pendingTaskCount):
            await chat.writeSystemMessage(
                TerminalChat.workflowStillOpenMessage(
                    graphID: graphID,
                    pendingTaskCount: pendingTaskCount
                )
            )
        case let .recoverableFailure(graphID, pendingTaskCount):
            await chat.writeSystemMessage(
                TerminalChat.workflowRecoverableFailureMessage(
                    graphID: graphID,
                    pendingTaskCount: pendingTaskCount
                )
            )
        }
    }

    func presentSessionNotice(_ notice: ChatSessionNotice) async {
        await chat?.writeSessionNotice(notice)
    }

    /// What was presented before belongs to the previous session: a live voice
    /// turn left open goes with it, without writing what it still held.
    func sessionDidChange(sessionID: String) async {
        liveVoiceTurn = nil
    }

    func presentSubmittedCommand(_ line: String) async {
        await chat?.writeSubmittedPrompt(line)
    }

    func reserveTaskGraphOverviewPublication() async -> ChatOverviewPublication? {
        await chat?.reserveTaskGraphOverviewPublication()
    }

    func presentTaskGraphOverview(
        _ overview: ChatTaskGraphOverview?,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async {
        await chat?.renderTaskGraphOverview(overview, origin: origin, publication: publication)
    }

    func reserveSubAgentOverviewPublication() async -> ChatOverviewPublication? {
        await chat?.reserveSubAgentOverviewPublication()
    }

    func presentSubAgentOverview(
        _ overview: ChatSubAgentOverview,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async {
        await chat?.renderSubAgentOverview(overview, origin: origin, publication: publication)
    }
}

extension TerminalChat {
    /// Writes `notice` with ``ChatSessionNoticeText`` on the channel the
    /// notice names, as the terminal wrote it before it presented notices.
    /// The file-change summary and the file artifacts are drawn with the
    /// terminal's own renderers instead (`/changes` with its patches,
    /// `/artifacts` with its diffs), exactly as the commands drew them. The
    /// active tools of a new agent's session precede the agent switch, as
    /// `/agents` printed them.
    func writeSessionNotice(_ notice: ChatSessionNotice) async {
        switch notice {
        case let .fileChangeSummary(summary, includesDiff):
            await writeFileChangeSummary(summary, includeDiff: includesDiff)
            return
        case let .fileArtifacts(turns):
            await writeFileArtifacts(turns, includeHistoryHeadings: true)
            return
        case .agentSwitched:
            await printActiveToolsIfNeeded()
        default:
            break
        }
        let text = ChatSessionNoticeText.text(for: notice)
        switch notice.channel {
        case .system:
            await writeSystemMessage(text)
        case .failure:
            await writeFailureMessage(text)
        case .markdown:
            await writeMarkdownMessage(text)
        }
    }

    /// Writes `notices` in order.
    func writeSessionNotices(_ notices: [ChatSessionNotice]) async {
        for notice in notices {
            await writeSessionNotice(notice)
        }
    }

    /// Writes the closing notices of a shared command and returns what the
    /// terminal does next, as the command's former handler returned it: the
    /// one adapter from ``ChatCommandOutcome`` to
    /// ``TerminalSubmittedLineAction``.
    ///
    /// A turn with a prompt the command built is a hidden prompt, which
    /// neither echoes it nor takes the staged attachments; a prompt the
    /// operator typed runs as one. A channel-only command is run by
    /// `submittedLineAction` before it gets here.
    func terminalAction(presenting outcome: ChatCommandOutcome) async -> TerminalSubmittedLineAction {
        await writeSessionNotices(outcome.notices)
        switch outcome.action {
        case .none, .channelCommand:
            return .continueChat
        case let .startTurn(prompt, purpose, locksResponseLanguage):
            return locksResponseLanguage
                ? .runPrompt(prompt)
                : .runHiddenPrompt(prompt, purpose: purpose)
        }
    }
}
