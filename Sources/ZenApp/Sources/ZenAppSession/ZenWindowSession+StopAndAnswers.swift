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

    /// Esc of the terminal: cancels the turn that runs (the host fences it
    /// and drops its reservation, then the line's task is cancelled) and
    /// refuses the open requests, so a command waiting for an answer unwinds.
    /// The line's stop is set at once, before anything suspends, so a turn
    /// the line has not started yet never starts, reserved or not. The queue
    /// is kept. A turn adopted from Telegram is stopped by the slot's
    /// Telegram channel; while Telegram drives the slot nothing is stopped,
    /// as the terminal's Esc does not stop a turn the chat runs.
    public func stop() {
        guard !isClosed else { return }
        lineStop?.request()
        let sessionHost = sessionHost
        let slotID = slotID
        let line = lineTask
        Task {
            if await ZenWindowSteps.stop(in: sessionHost, slotID: slotID) {
                line?.cancel()
            }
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
