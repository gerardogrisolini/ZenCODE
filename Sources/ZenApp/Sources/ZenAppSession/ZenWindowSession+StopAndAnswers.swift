//
//  ZenWindowSession+StopAndAnswers.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Stop and answers

    /// Stop (Esc, ⌘., the Stop button, the Session menu), as the terminal's
    /// Esc: during a turn, when sub-agents of the session work, it asks what
    /// to stop (``stopQuestion``, answered by ``answerStop(_:with:)``) and the
    /// turn goes on meanwhile; a stop asked while one is already being decided
    /// does nothing. The sub-agents are counted on the slot's runner now, not
    /// on the card of the window, which may lag. The question waits for the
    /// requests open at the gesture, so it never shows over them.
    ///
    /// Otherwise the turn stops at once: the host fences it and drops its
    /// reservation, the line's task is cancelled, and the open requests are
    /// refused, so a command waiting for an answer unwinds. The queue is kept.
    /// A turn adopted from Telegram is stopped by the slot's Telegram channel;
    /// while Telegram drives the slot nothing is stopped, as the terminal's
    /// Esc does not stop a turn the chat runs.
    public func stop() {
        guard !isClosed, stopRequest == nil else { return }
        let target: ZenStopRequest.Target
        if isDrivenFromTelegram {
            return stopWithoutTurn()
        } else if let promptID = adoptedTelegramPromptID {
            target = .adoptedTelegramTurn(promptID)
        } else if let lineStop, let turn = lineStop.turn {
            target = .line(lineStop, lineTask, turn: turn)
        } else {
            return stopWithoutTurn()
        }
        let request = ZenStopRequest(
            target: target,
            epoch: current.epoch,
            sessionID: current.sessionID,
            requestsAhead: openRequestIDs
        )
        stopRequest = request
        stopTask = Task { [weak self] in
            await self?.decideStop(request)
        }
    }

    /// The stop while no turn runs. The line's stop is set at once, before
    /// anything suspends, so a turn the line has not started yet never starts.
    private func stopWithoutTurn() {
        lineStop?.request()
        let sessionHost = sessionHost
        let slotID = slotID
        let line = lineTask
        stopTask = Task {
            if await ZenWindowSteps.stop(in: sessionHost, slotID: slotID) {
                line?.cancel()
            }
        }
    }

    /// Answers ``stopQuestion``; nothing happens when `id` is not the question
    /// on screen. The choice is about the turn the question was asked about:
    /// a turn that ended meanwhile is left alone, and so is the one after it,
    /// while ``ZenStopChoice/includingSubAgents`` still stops the sub-agents of
    /// the session.
    public func answerStop(_ id: UUID, with choice: ZenStopChoice) {
        guard !isClosed, stopQuestion?.id == id, let request = stopRequest, request.id == id else { return }
        dismissStopQuestion()
        guard choice != .continueTurn else { return }
        stopTask = Task { [weak self] in
            await self?.applyStop(choice, to: request)
        }
    }

    /// The request the window presents now: ``pendingRequest``, held back
    /// while ``stopQuestion`` is on screen, so the two never show together.
    public var presentedRequest: ChatPendingRequest? {
        stopQuestion == nil ? pendingRequest : nil
    }

    /// Drops the stop being decided, with its question, without stopping
    /// anything: it was answered, the window shows another session, closes, or
    /// passed to Telegram.
    func dismissStopQuestion() {
        stopRequest = nil
        if stopQuestion != nil {
            stopQuestion = nil
        }
    }

    /// Goes on with a question that waited for the requests open at its
    /// gesture, once they are all answered.
    func resumeStopRequestIfNeeded() {
        guard let request = stopRequest, request.isWaiting,
              request.requestsAhead.isDisjoint(with: openRequestIDs) else { return }
        stopRequest?.isWaiting = false
        stopTask = Task { [weak self] in
            await self?.decideStop(request)
        }
    }

    /// Closes a question that has nothing left to stop: its turn ended and no
    /// sub-agent of the session works.
    func reviewStopQuestion() {
        guard let request = stopRequest, stopQuestion != nil || request.isWaiting,
              !isRunning(request.target) else { return }
        stopTask = Task { [weak self] in
            guard await self?.workingSubAgentCount(of: request.sessionID) == 0,
                  self?.stopRequest?.id == request.id else { return }
            self?.dismissStopQuestion()
        }
    }

    /// Counts the sub-agents of the turn's session and asks, or stops the turn
    /// at once when none works.
    private func decideStop(_ request: ZenStopRequest) async {
        let count = await workingSubAgentCount(of: request.sessionID)
        guard count > 0 else {
            if stopRequest?.id == request.id {
                stopRequest = nil
            }
            await applyStop(nil, to: request)
            return
        }
        // Dropped meanwhile: nothing to ask.
        guard stopRequest?.id == request.id else { return }
        guard request.requestsAhead.isDisjoint(with: openRequestIDs) else {
            stopRequest?.isWaiting = true
            return
        }
        stopQuestion = ZenStopQuestion(id: request.id, workingSubAgentCount: count)
    }

    /// Stops what `choice` says of the turn of `request`; `nil` is the stop
    /// with no sub-agent at work. Nothing when the window runs another session,
    /// is closed, or passed to Telegram.
    private func applyStop(_ choice: ZenStopChoice?, to request: ZenStopRequest) async {
        guard !isClosed, !isDrivenFromTelegram, current.epoch == request.epoch else { return }
        var line: Task<Void, Never>?
        var promptID: UUID?
        switch request.target {
        case let .line(lineStop, task, turn):
            if lineStop.turn == turn {
                lineStop.request()
                line = task
                promptID = lineStop.promptID(of: turn)
            } else if choice != .includingSubAgents {
                return
            }
        case let .adoptedTelegramTurn(adoptedPromptID):
            promptID = adoptedPromptID
        }
        if await ZenWindowSteps.stopTurn(promptID, choice: choice, in: sessionHost, slotID: slotID) {
            line?.cancel()
        }
        if choice == .includingSubAgents {
            _ = await runner.interruptSubAgents(rootSessionID: request.sessionID)
        }
    }

    /// Whether the turn of `target` still runs in the window.
    private func isRunning(_ target: ZenStopRequest.Target) -> Bool {
        switch target {
        case let .line(lineStop, _, turn): lineStop.turn == turn
        case let .adoptedTelegramTurn(promptID): adoptedTelegramPromptID == promptID
        }
    }

    private var openRequestIDs: Set<UUID> {
        Set(snapshot?.pendingRequests.map(\.id) ?? [])
    }

    /// The sub-agents of `sessionID` at work on the slot's runner now.
    private func workingSubAgentCount(of sessionID: String) async -> Int {
        await runner.subAgentSnapshots().count {
            $0.rootSessionID == sessionID && $0.status.isPending
        }
    }

    /// Answers the pending request `requestID` of the session the slot runs
    /// now; `nil` refuses it.
    public func answer(_ requestID: UUID, with answer: ChatPendingRequest.Answer?) {
        guard !isClosed else { return }
        let sessionHost = sessionHost
        let slotID = slotID
        Task {
            await ZenWindowSteps.answer(requestID, with: answer, in: sessionHost, slotID: slotID)
        }
    }

    // MARK: - History

    /// Puts the previous prompt of the history in the draft (↑ of the
    /// terminal); `false` when there is nothing older.
    @discardableResult
    public func recallPreviousPrompt() -> Bool {
        guard let text = history.recallPrevious(currentDraft: draft) else { return false }
        draft = text
        return true
    }

    /// Puts the next prompt of the history in the draft, or the draft from
    /// before the recall past the newest one (↓ of the terminal); `false`
    /// when no recall is in progress.
    @discardableResult
    public func recallNextPrompt() -> Bool {
        guard let text = history.recallNext(currentDraft: draft) else { return false }
        draft = text
        return true
    }

    // MARK: - Attachments

    /// Stages `urls` for the next prompt, one `/attach` command per file, as
    /// one line of the executor. Refused while a line runs, and, with one
    /// row, while Telegram drives the slot.
    public func attach(_ urls: [URL]) {
        guard !isClosed, !urls.isEmpty else { return }
        guard !refusedWhileDormant() else { return }
        let lines = urls.map(Self.attachCommandLine(for:))
        guard !isBusy else {
            refuseWhileBusy(command: "/attach")
            return
        }
        startExclusive { [weak self] stop in
            for line in lines {
                await self?.execute(line, stop: stop)
            }
        }
    }

    /// `/attach "<path>"`, with the quotes and backslashes of the path
    /// escaped for the `/attach` argument splitter.
    static func attachCommandLine(for url: URL) -> String {
        let path = url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "/attach \"\(escaped)\""
    }
}
