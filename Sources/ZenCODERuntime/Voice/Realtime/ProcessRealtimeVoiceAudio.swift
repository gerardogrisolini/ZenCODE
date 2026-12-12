//
//  ProcessRealtimeVoiceAudio.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Live voice audio on Linux/WSL over external audio programs: the capture
//  program whose output is the microphone, one playback program per answer
//  whose input receives it, and the message shown when either of them dies.
//

import Foundation
import Synchronization

/// Why live voice audio could not start: its capture program did not launch.
/// The text is ready to show and ends with a newline.
package struct ProcessRealtimeVoiceAudioError: LocalizedError, Equatable {
    package let message: String

    package init(_ message: String) {
        self.message = message
    }

    package var errorDescription: String? {
        message
    }
}

/// Live voice audio on Linux/WSL, on top of ``RealtimeAudioPrograms``.
///
/// Capture runs one program for the whole session: its output reaches
/// `onCapture` as whole 16-bit samples while capture is enabled, and is
/// dropped while it is disabled, without stopping the program. Playback runs
/// one program per turn: the first ``enqueuePlayback(_:)`` of a turn starts
/// it, the audio is written to its standard input, and ``endPlaybackTurn()``
/// closes that input so the program drains and exits by itself.
/// ``interruptPlayback()`` terminates it instead.
///
/// The programs never cancel the echo of the playback from the microphone, so
/// ``start(onCapture:onEvent:)`` reports no echo cancellation. When a program
/// dies on its own the audio reports `.failed` and then, for playback,
/// `.playbackDrained`: the reading is over. Audio never touches the disk.
package final class ProcessRealtimeVoiceAudio: RealtimeVoiceAudio {
    /// Launches one audio program, already running. Tests replace it to see
    /// what is started and with which arguments.
    package typealias ProcessFactory = @Sendable (
        RealtimeAudioPrograms.Program,
        VoiceAudioStreamProcess.Mode
    ) throws -> VoiceAudioStreamProcess

    /// The programs of ``RealtimeAudioPrograms``, run as they are.
    package static let systemProcessFactory: ProcessFactory = { program, mode in
        try VoiceAudioStreamProcess(
            executable: URL(fileURLWithPath: program.executable),
            arguments: program.arguments,
            mode: mode
        )
    }

    /// One playback program and the audio it still has to play.
    private struct Turn: Sendable {
        let process: VoiceAudioStreamProcess
        /// `finishInput()` was called: the audio of the turn is complete.
        var isEnded = false
    }

    private struct State: Sendable {
        var onCapture: (@Sendable (Data) -> Void)?
        var onEvent: (@Sendable (RealtimeVoiceAudioEvent) -> Void)?
        /// `start` ran and `stop` has not run since.
        var isRunning = false
        /// Advances at every start and stop: what an earlier launch reports
        /// is ignored.
        var lifecycle: UInt64 = 0
        var isCaptureEnabled = true
        var capture: VoiceAudioStreamProcess?
        /// The playback turn accepting audio, if any.
        var currentTurn: UInt64?
        /// The playback turns whose exit has not been reported yet.
        var turns: [UInt64: Turn] = [:]
        var nextTurn: UInt64 = 0
        /// The last playback turn already reported `.playbackDrained`:
        /// `endPlaybackTurn()` reports nothing more for it.
        var isTurnDrained = false
    }

    private let programs: RealtimeAudioPrograms
    private let processFactory: ProcessFactory
    private let state = Mutex(State())

    package init(
        programs: RealtimeAudioPrograms,
        processFactory: @escaping ProcessFactory = ProcessRealtimeVoiceAudio.systemProcessFactory
    ) {
        self.programs = programs
        self.processFactory = processFactory
    }

    package var description: String {
        programs.description
    }

    // MARK: - Capture

    package func start(
        onCapture: @escaping @Sendable (Data) -> Void,
        onEvent: @escaping @Sendable (RealtimeVoiceAudioEvent) -> Void
    ) async throws -> Bool {
        let lifecycle = state.withLock { state -> UInt64? in
            // Already started: the running programs and their callbacks stay.
            guard !state.isRunning else {
                return nil
            }
            state.lifecycle &+= 1
            state.isRunning = true
            state.isCaptureEnabled = true
            state.onCapture = onCapture
            state.onEvent = onEvent
            state.capture = nil
            state.turns.removeAll()
            state.currentTurn = nil
            state.isTurnDrained = false
            return state.lifecycle
        }
        guard let lifecycle else {
            return false
        }

        let capture: VoiceAudioStreamProcess
        do {
            capture = try processFactory(programs.capture, .capture)
        } catch {
            state.withLock { state in
                guard state.lifecycle == lifecycle else {
                    return
                }
                state.isRunning = false
                state.onCapture = nil
                state.onEvent = nil
            }
            throw ProcessRealtimeVoiceAudioError(Self.startFailureMessage(
                program: programs.capture, error: error
            ))
        }

        let isCurrent = state.withLock { state -> Bool in
            guard state.lifecycle == lifecycle, state.isRunning else {
                return false
            }
            state.capture = capture
            return true
        }
        guard isCurrent else {
            // `stop()` ran while the program was starting.
            await capture.terminateAndWait()
            throw CancellationError()
        }
        // The reader ends with the program; `stop` always terminates it.
        readCaptureEvents(capture, lifecycle: lifecycle)
        // The external programs never cancel the echo of the playback.
        return false
    }

    package func setCaptureEnabled(_ enabled: Bool) {
        state.withLock { $0.isCaptureEnabled = enabled }
    }

    /// Delivers a captured block while capture is enabled.
    private func captured(_ data: Data, lifecycle: UInt64, process: VoiceAudioStreamProcess) {
        let handler = state.withLock { state -> (@Sendable (Data) -> Void)? in
            guard state.lifecycle == lifecycle, state.isRunning,
                  state.isCaptureEnabled, state.capture === process else {
                return nil
            }
            return state.onCapture
        }
        handler?(data)
    }

    /// The capture program ended: it is only expected to after `stop()`, which
    /// clears it first. Reports the failure once and lets a `start` retry.
    private func captureExited(
        status: Int32,
        signaled: Bool,
        lifecycle: UInt64,
        process: VoiceAudioStreamProcess
    ) {
        let message = Self.stoppedMessage(
            "microphone capture",
            program: programs.capture,
            status: status,
            signaled: signaled,
            stderrLine: process.lastStderrLine
        )
        let handler = state.withLock { state -> (@Sendable (RealtimeVoiceAudioEvent) -> Void)? in
            guard state.lifecycle == lifecycle, state.capture === process else {
                return nil
            }
            state.capture = nil
            state.isRunning = false
            state.onCapture = nil
            return state.onEvent
        }
        handler?(.failed(message))
    }

    private func readCaptureEvents(
        _ process: VoiceAudioStreamProcess,
        lifecycle: UInt64
    ) {
        Task(name: "ZenCODE.realtime-capture-events") { [weak self] in
            for await event in process.events {
                guard let self else {
                    return
                }
                switch event {
                case let .data(data):
                    self.captured(data, lifecycle: lifecycle, process: process)
                case let .exited(status, signaled):
                    self.captureExited(
                        status: status,
                        signaled: signaled,
                        lifecycle: lifecycle,
                        process: process
                    )
                }
            }
        }
    }

    // MARK: - Playback

    package func enqueuePlayback(_ pcm16: Data) {
        guard !pcm16.isEmpty else {
            return
        }
        var launch: (process: VoiceAudioStreamProcess, turn: UInt64)?
        var failure: String?
        // The program is launched while the state is locked, so two enqueues
        // never start two playback programs for one turn.
        state.withLock { state in
            guard state.onEvent != nil else {
                return
            }
            if let id = state.currentTurn, let turn = state.turns[id],
               !turn.isEnded, turn.process.isAcceptingInput {
                turn.process.write(pcm16)
                state.isTurnDrained = false
                return
            }
            let program = programs.playback
            do {
                let process = try processFactory(program, .playback)
                let id = state.nextTurn
                state.nextTurn &+= 1
                state.turns[id] = Turn(process: process)
                state.currentTurn = id
                state.isTurnDrained = false
                process.write(pcm16)
                launch = (process, id)
            } catch {
                state.currentTurn = nil
                state.isTurnDrained = true
                failure = "ZenCODE: audio playback could not start (\(Self.programName(program)): \(Self.reason(error))). Run /voice on to retry.\n"
            }
        }
        if let launch {
            readPlaybackEvents(launch.process, turn: launch.turn)
        }
        if let failure {
            let handler = state.withLock { $0.onEvent }
            handler?(.failed(failure))
            handler?(.playbackDrained)
        }
    }

    package func endPlaybackTurn() {
        let handler = state.withLock { state -> (@Sendable (RealtimeVoiceAudioEvent) -> Void)? in
            guard let id = state.currentTurn, var turn = state.turns[id] else {
                // No audio was queued in this turn: nothing is left to play,
                // unless its drained was already reported.
                return state.isTurnDrained ? nil : state.onEvent
            }
            guard !turn.isEnded else {
                // The exit of the program reports the end of this turn.
                return nil
            }
            turn.isEnded = true
            state.turns[id] = turn
            state.isTurnDrained = false
            turn.process.finishInput()
            return nil
        }
        handler?(.playbackDrained)
    }

    package func interruptPlayback() {
        let (processes, handler) = state.withLock { state -> ([VoiceAudioStreamProcess], (@Sendable (RealtimeVoiceAudioEvent) -> Void)?) in
            let processes = state.turns.values.map(\.process)
            state.turns.removeAll()
            state.currentTurn = nil
            state.isTurnDrained = true
            return (processes, state.onEvent)
        }
        for process in processes {
            process.terminate()
        }
        // Once for the dropped audio: the exits of the terminated programs
        // report nothing.
        handler?(.playbackDrained)
    }

    /// The playback program of a turn ended: reports the failure, if any, and
    /// then that the reading is over. The exit of an interrupted turn reports
    /// nothing, because the interruption already did.
    private func playbackExited(
        status: Int32,
        signaled: Bool,
        turn id: UInt64,
        process: VoiceAudioStreamProcess
    ) {
        let (handler, events) = state.withLock { state -> ((@Sendable (RealtimeVoiceAudioEvent) -> Void)?, [RealtimeVoiceAudioEvent]) in
            guard state.turns.removeValue(forKey: id) != nil else {
                return (nil, [])
            }
            if state.currentTurn == id {
                state.currentTurn = nil
            }
            state.isTurnDrained = true
            guard let handler = state.onEvent else {
                return (nil, [])
            }
            var events: [RealtimeVoiceAudioEvent] = []
            if status != 0 {
                events.append(.failed(Self.stoppedMessage(
                    "audio playback",
                    program: programs.playback,
                    status: status,
                    signaled: signaled,
                    stderrLine: process.lastStderrLine
                )))
            }
            events.append(.playbackDrained)
            return (handler, events)
        }
        guard let handler else {
            return
        }
        for event in events {
            handler(event)
        }
    }

    private func readPlaybackEvents(
        _ process: VoiceAudioStreamProcess,
        turn: UInt64
    ) {
        Task(name: "ZenCODE.realtime-playback-events") { [weak self] in
            for await event in process.events {
                guard let self else {
                    return
                }
                switch event {
                case .data:
                    // A playback program writes no audio.
                    break
                case let .exited(status, signaled):
                    self.playbackExited(
                        status: status,
                        signaled: signaled,
                        turn: turn,
                        process: process
                    )
                }
            }
        }
    }

    // MARK: - Stop

    package func stop() async {
        let (capture, playback) = state.withLock { state -> (VoiceAudioStreamProcess?, [VoiceAudioStreamProcess]) in
            state.lifecycle &+= 1
            state.isRunning = false
            state.onCapture = nil
            state.onEvent = nil
            state.isCaptureEnabled = true
            let capture = state.capture
            state.capture = nil
            let playback = state.turns.values.map(\.process)
            state.turns.removeAll()
            state.currentTurn = nil
            state.isTurnDrained = false
            return (capture, playback)
        }
        // Every exit still to come is already ignored: no event follows. The
        // microphone is closed first, because a playback program may still be
        // writing.
        await capture?.terminateAndWait()
        for process in playback {
            await process.terminateAndWait()
        }
    }

    // MARK: - Messages

    /// "ZenCODE: microphone capture stopped (parec exited with status 1: No
    /// such device). Run /voice on to retry." with a trailing newline.
    private static func stoppedMessage(
        _ what: String,
        program: RealtimeAudioPrograms.Program,
        status: Int32,
        signaled: Bool,
        stderrLine: String?
    ) -> String {
        var ending = programName(program)
        ending += signaled
            ? " was terminated by signal \(status)"
            : " exited with status \(status)"
        if let stderrLine, !stderrLine.isEmpty {
            ending += ": \(stderrLine)"
        }
        return "ZenCODE: \(what) stopped (\(ending)). Run /voice on to retry.\n"
    }

    /// "ZenCODE: live voice could not start the microphone capture program
    /// (parec: No such file or directory). Run /voice on to retry." with a
    /// trailing newline.
    private static func startFailureMessage(
        program: RealtimeAudioPrograms.Program,
        error: any Error
    ) -> String {
        "ZenCODE: live voice could not start the microphone capture program (\(programName(program)): \(reason(error))). Run /voice on to retry.\n"
    }

    /// The program as the user knows it: "parec", not its full path.
    private static func programName(_ program: RealtimeAudioPrograms.Program) -> String {
        URL(fileURLWithPath: program.executable).lastPathComponent
    }

    /// The error text without its final period, so that it reads inside a
    /// sentence.
    private static func reason(_ error: any Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = text.hasSuffix(".") ? String(text.dropLast()) : text
        return trimmed.isEmpty ? "unknown error" : trimmed
    }
}
