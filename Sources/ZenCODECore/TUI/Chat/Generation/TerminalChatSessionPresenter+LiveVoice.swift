//
//  TerminalChatSessionPresenter+LiveVoice.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The terminal's rendering of a live voice turn: what the user said and what
//  the provider answered and ran, written like the turn of a typed prompt, and
//  what a typed turn's result carries to the end of the turn: the plan it
//  completed and its file-change summary.
//

import Foundation
import ZenCODERuntime

/// A live voice turn (``ChatTurnRequest/isLiveVoice``) as the terminal renders
/// it, from its ``TerminalChatSessionPresenter/turnWillStart(_:)`` to its
/// ``TerminalChatSessionPresenter/turnWillFinish()``.
///
/// The controller presents it on the same presenter as a typed prompt, but it
/// is not a turn of the terminal: nothing generates here, so the input loop,
/// the requests, and the status bar's processing state stay as they are, and
/// the operator keeps typing. It holds the assistant block of its own, apart
/// from ``TerminalChat/activeAssistantOutput``, which belongs to the turn the
/// terminal runs.
@ChatSessionActor
final class TerminalLiveVoiceTurn {
    /// Holds the assistant block until a tool boundary or the end of the turn
    /// says whether it is commentary or the answer, and writes it then: the
    /// buffer of a turn of the terminal streams it instead.
    let output = TerminalAssistantResponseBuffer(presentation: .held)
    /// The output was closed (the final answer written, the stream finished);
    /// what comes later is not written.
    fileprivate(set) var isOutputClosed = false
}

extension TerminalChatSessionPresenter {
    /// The block the assistant content goes to: the live voice turn's own, else
    /// the one of the turn the terminal runs or adopted.
    var currentAssistantOutput: TerminalAssistantResponseBuffer? {
        liveVoiceTurn?.output ?? chat?.activeAssistantOutput
    }

    /// Opens the turn: the transcript turn begins and the user's words, when
    /// the provider transcribed any, are shown as a typed prompt is. A blank
    /// transcript writes no prompt (the model spoke first, or nothing was
    /// understood). Replaces a turn left open when the slot changed channel.
    func beginLiveVoiceTurn(prompt: String) async {
        guard let chat else { return }
        liveVoiceTurn = TerminalLiveVoiceTurn()
        let transcript = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if transcript.isEmpty {
            await chat.renderCoordinator.beginTranscriptTurn()
        } else {
            await chat.writeSubmittedPrompt(transcript)
        }
    }

    /// A live voice turn moved onto the terminal from Telegram: the catch-up
    /// renders what it streamed there, so the block held here is dropped and
    /// the turn shows only what streams from now on. Its prompt was written
    /// where it began.
    func adoptLiveVoiceTurn() async {
        guard let chat else { return }
        let turn = TerminalLiveVoiceTurn()
        liveVoiceTurn = turn
        await chat.renderCoordinator.beginTranscriptTurn()
        await turn.output.discardPresentedContent()
    }

    /// Writes what the turn still holds and closes its stream, as the end of a
    /// turn of the terminal does on success
    /// (``TerminalChat/finishPromptResult(_:)``), but only for what a voice
    /// turn has: no closing text for an empty answer, no model line (the provider
    /// is not a model the terminal loaded), and no task-graph restart. The
    /// plan the turn completed and its file-change summary are written apart
    /// (``presentLiveVoiceCompletedPlan(_:)``, ``presentLiveVoiceFileChangeSummary(_:)``).
    /// `fallback` is the answer when nothing streamed.
    func finishLiveVoiceOutput(of turn: TerminalLiveVoiceTurn, fallback: String) async {
        guard let chat, !turn.isOutputClosed else { return }
        turn.isOutputClosed = true
        let answer = await turn.output.finalAnswer(fallback: fallback).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        await chat.renderCoordinator.beginAssistantTranscriptTail()
        await chat.finishStreamingOutput()
        guard !answer.isEmpty else { return }
        await chat.writeAssistantContent(answer)
        await chat.finishStreamingOutput()
        await chat.writeChatOutput("\n")
    }

    /// The table of the plan a live voice turn completed, written before the
    /// answer, which the turn still holds. A typed turn writes it at the end
    /// of the turn too (``TerminalChat/finishPromptResult(_:)``), below an
    /// answer that streamed. Presented right before
    /// ``TerminalChatSessionPresenter/presentFinalResponse(_:)``.
    func presentLiveVoiceCompletedPlan(_ plan: TerminalSessionPlan) async {
        guard let chat else { return }
        await chat.renderCoordinator.beginAssistantTranscriptTail()
        await chat.finishStreamingOutput()
        await chat.writeMarkdownMessage(TerminalChat.planStatusTable(for: plan))
    }

    /// The summary of the file changes of a live voice turn, written as a typed
    /// turn's (``TerminalChat/writeFinalFileChangeSummary(_:)``) once the turn
    /// is over. A typed turn's summary is written from its result
    /// (``TerminalChat/finishPromptResult(_:)``), so the call every turn
    /// receives, `presentFileChangeSummary(_:)`, writes nothing here: it would
    /// show a typed turn's summary twice.
    func presentLiveVoiceFileChangeSummary(_ summary: TurnFileChangeSummary) async {
        await chat?.writeFinalFileChangeSummary(summary)
    }

    /// The turn is over: its output is closed when the final response did not
    /// close it, a refresh of the sub-agent section that a cancelled call left
    /// running stops, and the buffer is released. A turn that a session change
    /// already dropped leaves the state as it is.
    func endLiveVoiceTurn(_ turn: TerminalLiveVoiceTurn) async {
        await finishLiveVoiceOutput(of: turn, fallback: "")
        if liveVoiceTurn === turn {
            liveVoiceTurn = nil
        }
        await chat?.stopSubAgentOverviewRefresh()
    }
}
