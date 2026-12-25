//
//  TerminalEscapeStopMonitor.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

enum TerminalEscapeStopMonitor {
    /// Waits for the next bare ESC until the token is cancelled; `false` when
    /// none came (cancellation, or a terminal that cannot be read).
    typealias EscapeSource = @Sendable (TerminalBlockingReadToken) async -> Bool

    /// What a watch does once an ESC was handled.
    enum EscapeOutcome: Equatable, Sendable {
        /// The turn stops: nothing else to listen for.
        case stopWatching
        /// The turn goes on: the next ESC is listened for.
        case keepWatching
    }

    /// The ESC watch of one turn.
    struct TurnWatch: Sendable {
        fileprivate let task: Task<Void, Never>
        /// Ends the listening only: an ESC already being handled is finished.
        fileprivate let listening: TerminalBlockingReadToken

        /// The turn ended: stops listening and waits for the ESC being handled,
        /// if any, so a question on screen is answered and what it stops has
        /// stopped before the turn is considered closed.
        func finish() async {
            listening.cancel()
            await task.value
        }

        /// The turn is abandoned: stops listening and withdraws a question on
        /// screen.
        func cancel() {
            task.cancel()
        }
    }

    /// Poll granularity of the ESC watch. Short enough to observe cancellation
    /// promptly, long enough not to spin on an idle terminal.
    static let pollTimeoutMilliseconds: Int32 = 100

    /// Idle interval used while a consent prompt owns the terminal.
    static let consentBackoffSeconds: TimeInterval = 0.02

    /// Watches the terminal for one bare ESC, which stops the work for good (a
    /// turn, which may go on after it, uses ``watchTurn(escapes:onEscape:)``).
    ///
    /// The watch loop blocks on a POSIX `poll`/`read`. `Task.detached` would
    /// still schedule it on the Swift concurrency cooperative pool, so it is
    /// bridged through ``TerminalBlockingRead``: the blocking loop occupies a
    /// dedicated thread while the returned task only awaits it. Cancelling the
    /// task cancels the token, so the loop unwinds at its next poll boundary and
    /// restores the terminal instead of holding raw mode.
    static func startIfNeeded(
        isEnabled: Bool,
        onStop: @escaping @Sendable () async -> Void
    ) -> Task<Void, Never>? {
        let rawInput = TerminalRawInput()
        guard isEnabled else {
            return nil
        }

        return Task(name: "ZenCODE.TUI.escape-stop-monitor") {
            let didStop = await TerminalBlockingRead.run { token in
                watchForEscape(
                    token: token,
                    rawInput: rawInput,
                    onStop: {}
                )
            }
            // Keep propagation inside the monitor task: its owner awaits it
            // during teardown, so what the ESC stops has stopped before the
            // work is allowed to finish.
            if didStop == true {
                await onStop()
            }
        }
    }

    /// Watches for a bare ESC as long as a turn generates, again after every ESC
    /// `onEscape` answers with ``EscapeOutcome/keepWatching``.
    ///
    /// The terminal is not read while `onEscape` runs: the question it asks owns
    /// it.
    static func watchTurn(
        escapes: @escaping EscapeSource,
        onEscape: @escaping @Sendable () async -> EscapeOutcome
    ) -> TurnWatch {
        let listening = TerminalBlockingReadToken()
        let task = Task(name: "ZenCODE.TUI.escape-stop-monitor") {
            // As in `startIfNeeded`, the propagation stays inside this task,
            // which the end of the turn awaits.
            while !Task.isCancelled, await escapes(listening) {
                guard await onEscape() == .keepWatching else { return }
            }
        }
        return TurnWatch(task: task, listening: listening)
    }

    /// The ESC typed on the controlling terminal, read off the cooperative pool.
    static let terminalEscapes: EscapeSource = { token in
        await TerminalBlockingRead.run(token: token) { token in
            watchForEscape(token: token, onStop: {})
        } == true
    }

    /// Blocking ESC watch. Returns when ESC is observed, on end of input, or on
    /// cancellation, always restoring the terminal it put into raw mode.
    static func watchForEscape(
        token: TerminalBlockingReadToken,
        rawInput: TerminalRawInput = TerminalRawInput(),
        onStop: @Sendable () -> Void
    ) -> Bool? {
        guard rawInput.beginRawMode() else {
            return nil
        }

        defer { rawInput.restoreRawMode() }

        while !token.isCancelled() {
            // Stand down while a consent prompt owns the terminal: this
            // monitor discards every byte that is not ESC, so reading here
            // would swallow the operator's `r`/`a`/`c` answer.
            guard let byte = TerminalConsentInputOwnership.withBackgroundRead({
                rawInput.readByte(timeoutMilliseconds: pollTimeoutMilliseconds)
            }) else {
                // Consent owns the terminal and no read happened, so nothing
                // throttled this iteration: idle on this dedicated thread
                // instead of spinning on the arbiter.
                Thread.sleep(forTimeInterval: consentBackoffSeconds)
                continue
            }
            guard byte == 0x1B else {
                continue
            }
            if rawInput.readByte(timeoutMilliseconds: 25) == nil {
                onStop()
                return true
            }
            drainPendingEscapeSequence(rawInput: rawInput)
        }
        return false
    }

    static func drainPendingEscapeSequence(rawInput: TerminalRawInput) {
        while rawInput.readByte(timeoutMilliseconds: 5) != nil {}
    }
}
