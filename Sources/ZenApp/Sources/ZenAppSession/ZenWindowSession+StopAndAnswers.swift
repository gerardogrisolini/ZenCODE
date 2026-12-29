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
    /// Esc: during a turn it asks first (``stopQuestion``, answered by
    /// ``answerStop(_:with:)``) whether to stop and, while sub-agents of the
    /// session work, what to stop; the turn goes on meanwhile, and a stop asked
    /// while one is already being decided does nothing. The sub-agents are
    /// counted on the slot's runner now, not on the card of the window, which
    /// may lag. The question waits for the requests open at the gesture, so it
    /// never shows over them.
    ///
    /// Stopping the turn, the host fences it and drops its reservation, the
    /// line's task is cancelled, and the open requests are refused, so a
    /// command waiting for an answer unwinds (those of the sub-agents stay open
    /// with ``ZenStopChoice/coordinatorOnly``). The queue is kept. A turn
    /// adopted from Telegram is stopped by the slot's Telegram channel; while
    /// Telegram drives the slot nothing is stopped, as the terminal's Esc does
    /// not stop a turn the chat runs. Without a turn nothing is asked.
    public func stop() {
        guard !isClosed, stopRequest == nil else { return }
        guard let target = stopTarget else { return stopWithoutTurn() }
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

    /// The stop of Live: ends the turn at once with
    /// ``ZenStopChoice/includingSubAgents``, without ``stopQuestion``, which goes
    /// if it is on screen, and returns once it did. The queue is kept. Without a
    /// turn it ends the line that runs, if any, and leaves the sub-agents and
    /// their requests alone.
    func stopWithoutAsking() async -> SessionToolStop {
        guard !isClosed else { return .nothing }
        lines.exclusive?.isStoppedByLive = true
        guard let target = stopTarget else { return await stopLineAlone() }
        dismissStopQuestion()
        let request = ZenStopRequest(
            target: target,
            epoch: current.epoch,
            sessionID: current.sessionID,
            requestsAhead: []
        )
        let task = Task { [weak self] () -> Void in
            await self?.applyStop(.includingSubAgents, to: request, byUser: false)
        }
        stopTask = task
        await task.value
        return .turn
    }

    /// Ends the line that runs no turn: it starts none, and while it waits for
    /// an answer it is cancelled, which refuses its own requests alone. A
    /// command at work is not cut short.
    private func stopLineAlone() async -> SessionToolStop {
        guard let lineStop, let line = lines.exclusive else { return .nothing }
        lineStop.request()
        let requestIDs = lines.exclusiveRequestIDs
        guard !requestIDs.isEmpty else { return .line(line.text, wasWaiting: false) }
        lineTask?.cancel()
        for id in requestIDs {
            await ZenWindowSteps.answer(id, with: nil, in: sessionHost, slotID: slotID)
        }
        return .line(line.text, wasWaiting: true)
    }

    /// The turn a stop is about; `nil` when none runs, and while Telegram
    /// drives the slot.
    private var stopTarget: ZenStopRequest.Target? {
        if isDrivenFromTelegram {
            nil
        } else if let promptID = adoptedTelegramPromptID {
            .adoptedTelegramTurn(promptID)
        } else if let lineStop, let turn = lineStop.turn {
            .line(lineStop, lineTask, turn: turn)
        } else {
            nil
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
    /// the session. ``ZenStopChoice/turn`` says nothing about sub-agents: when
    /// the turn still runs and some work by now, it asks again instead.
    public func answerStop(_ id: UUID, with choice: ZenStopChoice) {
        guard !isClosed, stopQuestion?.id == id, let request = stopRequest, request.id == id else { return }
        dismissStopQuestion()
        guard choice != .continueTurn else { return }
        guard choice == .turn else {
            stopTask = Task { [weak self] in
                await self?.applyStop(choice, to: request)
            }
            return
        }
        // The next question, kept while the sub-agents are counted: another
        // stop waits for it, and what drops a question drops it.
        let again = ZenStopRequest(
            target: request.target,
            epoch: request.epoch,
            sessionID: request.sessionID,
            requestsAhead: openRequestIDs
        )
        stopRequest = again
        stopTask = Task { [weak self] in
            await self?.stopTurnAlone(request, unlessAsking: again)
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

    /// Counts the sub-agents of the turn's session and asks. A turn that ended
    /// with none at work leaves nothing to ask: the stop is dropped.
    private func decideStop(_ request: ZenStopRequest) async {
        let count = await workingSubAgentCount(of: request.sessionID)
        // Dropped meanwhile: nothing to ask.
        guard stopRequest?.id == request.id else { return }
        guard count > 0 || isRunning(request.target) else {
            stopRequest = nil
            return
        }
        guard request.requestsAhead.isDisjoint(with: openRequestIDs) else {
            stopRequest?.isWaiting = true
            return
        }
        stopQuestion = ZenStopQuestion(id: request.id, workingSubAgentCount: count)
    }

    /// ``ZenStopChoice/turn`` for `request`, unless the turn still runs and
    /// sub-agents work by now: then `again` asks what to stop.
    private func stopTurnAlone(_ request: ZenStopRequest, unlessAsking again: ZenStopRequest) async {
        if await workingSubAgentCount(of: request.sessionID) > 0, isRunning(request.target) {
            return await decideStop(again)
        }
        if stopRequest?.id == again.id {
            stopRequest = nil
        }
        await applyStop(.turn, to: request)
    }

    /// Stops what `choice` says of the turn of `request`. Nothing when the
    /// window runs another session, is closed, or passed to Telegram.
    private func applyStop(_ choice: ZenStopChoice, to request: ZenStopRequest, byUser: Bool = true) async {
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
        if byUser, promptID != nil {
            runtime?.live.notices.userStopsTurn(of: self)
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
