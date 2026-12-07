//
//  ProcessRealtimeVoiceAudioTests.swift
//  ZenCODECoreTests
//
//  Live voice audio on Linux/WSL over external programs: the captured blocks,
//  the audio left to the playback program of a turn, the interruption of a
//  reading, the failure messages of both programs, and the stop that ends
//  them. Every program is a `/bin/sh -c` script: no executable is ever
//  written, and no test needs audio hardware.
//

import Foundation
import Synchronization
import Testing
import ZenCODERuntime
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite("ProcessRealtimeVoiceAudio")
struct ProcessRealtimeVoiceAudioTests {
    @Test("Captured blocks reach the microphone callback")
    func capturedBlocksReachTheCallback() async throws {
        try await Self.withAudio(programs: Self.programs(
            capture: Self.program("printf 'abcdefgh'; exec sleep 30"),
            playback: Self.program("exec sleep 30")
        )) { audio in
            let captured = Self.Captured()
            let isEchoCancelling = try await audio.start(
                onCapture: { captured.append($0) }, onEvent: { _ in }
            )

            // The external programs never cancel the echo of the playback.
            #expect(!isEchoCancelling)
            #expect(await Self.waitUntil { captured.data.count >= 8 })
            #expect(captured.data.prefix(8) == Data("abcdefgh".utf8))
        }
    }

    @Test("Disabling capture drops its blocks without stopping the program")
    func disablingCaptureDropsItsBlocks() async throws {
        try await Self.withTemporaryDirectory { directory in
            let first = directory.appendingPathComponent("first")
            let second = directory.appendingPathComponent("second")
            let marker = directory.appendingPathComponent("marker")
            // The program writes each block only once the test opens its
            // gate: the first one while capture is off, the second one after
            // it was enabled again.
            let script = """
            while [ ! -f "$1" ]; do sleep 0.02; done
            printf 'aaaaaaaa'
            printf 'one' >> "$3"
            while [ ! -f "$2" ]; do sleep 0.02; done
            printf 'bbbbbbbb'
            exec sleep 30
            """
            try await Self.withAudio(programs: Self.programs(
                capture: Self.program(script, [first.path, second.path, marker.path]),
                playback: Self.program("exec sleep 30")
            )) { audio in
                let captured = Self.Captured()
                _ = try await audio.start(onCapture: { captured.append($0) }, onEvent: { _ in })

                audio.setCaptureEnabled(false)
                try Data().write(to: first)
                #expect(await Self.waitUntil { Self.hasContent(marker) })
                let deliveredWhileDisabled = await Self.waitUntil(timeout: .milliseconds(500)) {
                    !captured.data.isEmpty
                }
                #expect(!deliveredWhileDisabled)

                audio.setCaptureEnabled(true)
                try Data().write(to: second)
                #expect(await Self.waitUntil { captured.data.count >= 8 })
                #expect(captured.data == Data("bbbbbbbb".utf8))
            }
        }
    }

    @Test("A capture program that exits by itself reports the failure")
    func captureStoppedReportsTheFailure() async throws {
        try await Self.withAudio(programs: Self.programs(
            capture: Self.program("printf 'abcdefgh'; echo 'no microphone' >&2; exit 3"),
            playback: Self.program("exec sleep 30")
        )) { audio in
            let events = Self.Events()
            _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

            #expect(await Self.waitUntil { !events.failures.isEmpty })
            #expect(events.failures == [
                "ZenCODE: microphone capture stopped (sh exited with status 3: no microphone). Run /voice on to retry.\n"
            ])
        }
    }

    @Test("A capture program killed by a signal reports the signal")
    func captureKilledBySignalReportsTheSignal() async throws {
        try await Self.withAudio(programs: Self.programs(
            // SIGKILL cannot be ignored or blocked: a TERM sent by the shell to
            // itself is not delivered on every platform's /bin/sh.
            capture: Self.program("kill -KILL $$"),
            playback: Self.program("exec sleep 30")
        )) { audio in
            let events = Self.Events()
            _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

            #expect(await Self.waitUntil { !events.failures.isEmpty })
            #expect(events.failures == [
                "ZenCODE: microphone capture stopped (sh was terminated by signal 9). Run /voice on to retry.\n"
            ])
        }
    }

    @Test("A playback turn writes its audio and drains when the program ends")
    func playbackTurnWritesItsAudio() async throws {
        try await Self.withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("played.raw")
            try await Self.withAudio(programs: Self.programs(
                capture: Self.program("exec sleep 30"),
                playback: Self.program(#"cat > "$1""#, [file.path])
            )) { audio in
                let events = Self.Events()
                _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

                audio.enqueuePlayback(Data("hello ".utf8))
                audio.enqueuePlayback(Data("world".utf8))
                audio.endPlaybackTurn()

                #expect(await Self.waitUntil { events.drainedCount == 1 })
                #expect(events.all == [.playbackDrained])
                let played = try Data(contentsOf: file)
                #expect(played == Data("hello world".utf8))
            }
        }
    }

    @Test("An enqueue after the end of a turn starts a new program")
    func anEnqueueAfterTheEndOfATurnStartsANewProgram() async throws {
        try await Self.withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("played.raw")
            try await Self.withAudio(programs: Self.programs(
                capture: Self.program("exec sleep 30"),
                // Append: both programs of both turns leave their audio.
                playback: Self.program(#"cat >> "$1""#, [file.path])
            )) { audio in
                let events = Self.Events()
                _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

                audio.enqueuePlayback(Data("first".utf8))
                audio.endPlaybackTurn()
                #expect(await Self.waitUntil { events.drainedCount == 1 })

                audio.enqueuePlayback(Data("second".utf8))
                audio.endPlaybackTurn()
                #expect(await Self.waitUntil { events.drainedCount == 2 })

                #expect(events.all == [.playbackDrained, .playbackDrained])
                let played = try Data(contentsOf: file)
                #expect(played == Data("firstsecond".utf8))
            }
        }
    }

    @Test("Ending a turn without audio drains at once")
    func endingATurnWithoutAudioDrainsAtOnce() async throws {
        try await Self.withAudio(programs: Self.programs(
            capture: Self.program("exec sleep 30"),
            playback: Self.program("exec sleep 30")
        )) { audio in
            let events = Self.Events()
            _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

            audio.endPlaybackTurn()

            #expect(await Self.waitUntil { events.drainedCount == 1 })
            #expect(events.all == [.playbackDrained])
        }
    }

    @Test("Interrupting a reading drains once and reports nothing else")
    func interruptingAReadingDrainsOnce() async throws {
        try await Self.withAudio(programs: Self.programs(
            capture: Self.program("exec sleep 30"),
            playback: Self.program("exec sleep 30")
        )) { audio in
            let events = Self.Events()
            _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

            audio.enqueuePlayback(Data(repeating: 0x11, count: 4_800))
            audio.interruptPlayback()

            #expect(await Self.waitUntil { events.drainedCount == 1 })
            // The terminated program exits: it reports nothing, not even that
            // it was killed by a signal.
            let reportedMore = await Self.waitUntil(timeout: .seconds(2)) { events.all.count > 1 }
            #expect(!reportedMore)
            #expect(events.all == [.playbackDrained])
        }
    }

    @Test("A playback program that fails reports the failure and then drains")
    func playbackFailureReportsTheFailureAndThenDrains() async throws {
        try await Self.withAudio(programs: Self.programs(
            capture: Self.program("exec sleep 30"),
            playback: Self.program("cat > /dev/null; echo 'speaker is busy' >&2; exit 1")
        )) { audio in
            let events = Self.Events()
            _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })

            audio.enqueuePlayback(Data("hello".utf8))
            audio.endPlaybackTurn()

            #expect(await Self.waitUntil { events.drainedCount == 1 })
            #expect(events.all == [
                .failed("ZenCODE: audio playback stopped (sh exited with status 1: speaker is busy). Run /voice on to retry.\n"),
                .playbackDrained
            ])
        }
    }

    @Test("Stopping ends both programs and reports nothing more")
    func stoppingEndsBothPrograms() async throws {
        try await Self.withTemporaryDirectory { directory in
            let capturePID = directory.appendingPathComponent("capture.pid")
            let playbackPID = directory.appendingPathComponent("playback.pid")
            try await Self.withAudio(programs: Self.programs(
                capture: Self.program(Self.announcingScript, [capturePID.path]),
                playback: Self.program(Self.announcingScript, [playbackPID.path])
            )) { audio in
                let events = Self.Events()
                _ = try await audio.start(onCapture: { _ in }, onEvent: { events.report($0) })
                audio.enqueuePlayback(Data(repeating: 0x22, count: 480))

                let capture = await Self.pid(in: capturePID)
                let playback = await Self.pid(in: playbackPID)
                let started = try #require(capture)
                let playing = try #require(playback)

                await audio.stop()

                // Both programs are gone, and their exits report nothing.
                #expect(await Self.waitUntil { Self.isGone(started) && Self.isGone(playing) })
                let reported = await Self.waitUntil(timeout: .seconds(2)) { !events.all.isEmpty }
                #expect(!reported)
                #expect(events.all.isEmpty)
            }
        }
    }

    @Test("The configured programs run with their arguments and mode")
    func configuredProgramsRunAsConfigured() async throws {
        let capture = Self.program("exec sleep 30", ["capture"])
        let playback = Self.program(#"cat > "$1""#, ["/dev/null"])
        let programs = RealtimeAudioPrograms(
            capture: capture, playback: playback, description: "ALSA"
        )
        let launches = Self.Launches()
        let audio = ProcessRealtimeVoiceAudio(programs: programs) { program, mode in
            launches.record(program, mode)
            return try VoiceAudioStreamProcess(
                executable: URL(fileURLWithPath: program.executable),
                arguments: program.arguments,
                mode: mode
            )
        }
        #expect(audio.description == "ALSA")

        _ = try await audio.start(onCapture: { _ in }, onEvent: { _ in })
        audio.enqueuePlayback(Data("hello".utf8))
        audio.endPlaybackTurn()
        await audio.stop()

        #expect(launches.all == [
            Self.Launches.Launch(program: capture, mode: .capture),
            Self.Launches.Launch(program: playback, mode: .playback)
        ])
    }

    @Test("A capture program that cannot start fails the start with a message")
    func missingCaptureProgramFailsTheStart() async throws {
        let audio = ProcessRealtimeVoiceAudio(programs: RealtimeAudioPrograms(
            capture: RealtimeAudioPrograms.Program(
                executable: "/nonexistent-\(UUID().uuidString)/capture", arguments: []
            ),
            playback: Self.program("exec sleep 30"),
            description: "ALSA"
        ))

        var thrown: (any Error)?
        do {
            _ = try await audio.start(onCapture: { _ in }, onEvent: { _ in })
        } catch {
            thrown = error
        }

        let error = try #require(thrown)
        let message = error.localizedDescription
        #expect(message.hasPrefix("ZenCODE: live voice could not start the microphone capture program (capture: "))
        #expect(message.hasSuffix("). Run /voice on to retry.\n"))

        // The failed start left nothing behind: a retry launches again.
        var retried: (any Error)?
        do {
            _ = try await audio.start(onCapture: { _ in }, onEvent: { _ in })
        } catch {
            retried = error
        }
        #expect(retried != nil)
        await audio.stop()
    }

    @Test("Audio starts again after it was stopped")
    func audioStartsAgainAfterStop() async throws {
        try await Self.withAudio(programs: Self.programs(
            capture: Self.program("printf 'abcdefgh'; exec sleep 30"),
            playback: Self.program("exec sleep 30")
        )) { audio in
            let first = Self.Captured()
            _ = try await audio.start(onCapture: { first.append($0) }, onEvent: { _ in })
            #expect(await Self.waitUntil { first.data.count >= 8 })

            await audio.stop()

            // `/voice pause` stops the audio and `/voice on` starts it again.
            let second = Self.Captured()
            _ = try await audio.start(onCapture: { second.append($0) }, onEvent: { _ in })
            #expect(await Self.waitUntil { second.data.count >= 8 })
        }
    }
}

// MARK: - Support

private extension ProcessRealtimeVoiceAudioTests {
    /// A program that prints its own identifier in the file of its first
    /// argument, then waits to be terminated: a test can tell that the program
    /// ran and that it is gone afterwards. `exec` keeps the identifier of the
    /// shell.
    static let announcingScript = #"printf '%s' "$$" > "$1"; exec sleep 30"#

    /// The captured blocks, joined in order.
    final class Captured: @unchecked Sendable {
        private let storage = Mutex(Data())

        var data: Data {
            storage.withLock { $0 }
        }

        func append(_ block: Data) {
            storage.withLock { $0.append(block) }
        }
    }

    /// The events reported to `onEvent`, in order.
    final class Events: @unchecked Sendable {
        private let storage = Mutex<[RealtimeVoiceAudioEvent]>([])

        var all: [RealtimeVoiceAudioEvent] {
            storage.withLock { $0 }
        }

        var failures: [String] {
            all.compactMap { event -> String? in
                guard case let .failed(text) = event else {
                    return nil
                }
                return text
            }
        }

        var drainedCount: Int {
            all.count { $0 == .playbackDrained }
        }

        func report(_ event: RealtimeVoiceAudioEvent) {
            storage.withLock { $0.append(event) }
        }
    }

    /// The programs the audio started.
    final class Launches: @unchecked Sendable {
        struct Launch: Equatable {
            var program: RealtimeAudioPrograms.Program
            var mode: VoiceAudioStreamProcess.Mode
        }

        private let storage = Mutex<[Launch]>([])

        var all: [Launch] {
            storage.withLock { $0 }
        }

        func record(_ program: RealtimeAudioPrograms.Program, _ mode: VoiceAudioStreamProcess.Mode) {
            storage.withLock { $0.append(Launch(program: program, mode: mode)) }
        }
    }

    /// The `/bin/sh` program of `script`, with `arguments` as its positional
    /// parameters.
    static func program(
        _ script: String,
        _ arguments: [String] = []
    ) -> RealtimeAudioPrograms.Program {
        RealtimeAudioPrograms.Program(
            executable: "/bin/sh", arguments: ["-c", script, "sh"] + arguments
        )
    }

    static func programs(
        capture: RealtimeAudioPrograms.Program,
        playback: RealtimeAudioPrograms.Program
    ) -> RealtimeAudioPrograms {
        RealtimeAudioPrograms(capture: capture, playback: playback, description: "test audio")
    }

    /// Runs `body` with an audio object, stopped in any case.
    static func withAudio<Result>(
        programs: RealtimeAudioPrograms,
        _ body: (ProcessRealtimeVoiceAudio) async throws -> Result
    ) async throws -> Result {
        let audio = ProcessRealtimeVoiceAudio(programs: programs)
        do {
            let result = try await body(audio)
            await audio.stop()
            return result
        } catch {
            await audio.stop()
            throw error
        }
    }

    /// Polls `condition` until it holds, up to `timeout`.
    static func waitUntil(
        timeout: Duration = .seconds(30),
        _ condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return false
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// The identifier the program of `file` printed, once it did.
    static func pid(in file: URL) async -> Int32? {
        var pid: Int32?
        _ = await waitUntil {
            guard let data = try? Data(contentsOf: file) else {
                return false
            }
            pid = Int32(String(decoding: data, as: UTF8.self))
            return pid != nil
        }
        return pid
    }

    /// Whether the process `pid` ended and was reaped.
    static func isGone(_ pid: Int32) -> Bool {
        kill(pid, 0) != 0 && errno == ESRCH
    }

    /// Whether the program of `file` wrote something into it.
    static func hasContent(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file) else {
            return false
        }
        return !data.isEmpty
    }

    static func withTemporaryDirectory<Result>(
        _ body: (URL) async throws -> Result
    ) async throws -> Result {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProcessRealtimeVoiceAudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await body(directory)
    }
}
