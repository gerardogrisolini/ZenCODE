//
//  VoiceAudioStreamProcessTests.swift
//  ZenCODECoreTests
//
//  The external audio program of live voice on Linux/WSL: capture blocks of
//  whole samples, playback through a serial input queue, exit after the
//  output was drained, stderr tail, and termination with a grace period.
//  Every program is a `/bin/sh -c` script: no executable is ever written.
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("VoiceAudioStreamProcess")
struct VoiceAudioStreamProcessTests {
    @Test("Capture delivers whole samples only and drops the trailing odd byte")
    func captureDeliversWholeSamplesOnly() async throws {
        // `exec`: SIGTERM must reach the program that holds the pipe open.
        let process = try Self.launch("printf 'abcde'; exec sleep 5", mode: .capture)
        defer { process.terminate() }

        let result = await Self.collect(process, terminating: .terminate, afterBytes: 4)

        #expect(!result.timedOut)
        #expect(result.chunks.allSatisfy { $0.count % 2 == 0 })
        #expect(result.data == Data("abcd".utf8))
        let exit = try #require(result.exit)
        #expect(exit.signaled)
    }

    @Test("Capture keeps an odd byte for the next read")
    func captureCarriesAnOddByteAcrossReads() async throws {
        // However the kernel splits the reads, the whole samples are the same.
        let process = try Self.launch("printf 'a'; printf 'bcd'; printf 'e'", mode: .capture)
        defer { process.terminate() }

        let result = await Self.collect(process)

        #expect(!result.timedOut)
        #expect(result.chunks.allSatisfy { $0.count % 2 == 0 && !$0.isEmpty })
        #expect(result.data == Data("abcd".utf8))
        let exit = try #require(result.exit)
        #expect(exit.status == 0)
        #expect(!exit.signaled)
    }

    @Test("The sample aligner carries an odd byte and never delivers one")
    func theSampleAlignerCarriesAnOddByte() {
        var aligner = VoiceAudioStreamProcess.EvenByteAligner()
        // `#expect` cannot call a mutating member on `aligner` itself.
        let delivered = [
            aligner.push(Data("a".utf8)),
            aligner.push(Data("bc".utf8)),
            aligner.push(Data("d".utf8)),
            aligner.push(Data()),
            aligner.push(Data("efg".utf8)),
            aligner.push(Data("h".utf8))
        ]

        #expect(delivered == [nil, Data("ab".utf8), Data("cd".utf8), nil, Data("ef".utf8), Data("gh".utf8)])
    }

    @Test("Playback writes every byte in order and exits after the input is finished")
    func playbackWritesEverythingInOrder() async throws {
        try await Self.withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("played.raw")
            let process = try Self.launch(#"cat > "$1""#, ["sh", file.path], mode: .playback)
            defer { process.terminate() }

            // Larger than a pipe buffer, so the queue really blocks on a write.
            var expected = Data()
            for index in 0..<64 {
                let block = Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ index) })
                expected.append(block)
                process.write(block)
            }
            #expect(process.isAcceptingInput)
            process.finishInput()
            // Discarded: the input is finished.
            process.write(Data("late".utf8))
            process.finishInput()
            #expect(!process.isAcceptingInput)

            let result = await Self.collect(process)

            #expect(!result.timedOut)
            let exit = try #require(result.exit)
            #expect(exit.status == 0)
            #expect(!exit.signaled)
            #expect(result.data.isEmpty)
            #expect(try Data(contentsOf: file) == expected)
        }
    }

    @Test("A write to a program that already exited fails quietly and closes the input")
    func aWriteAfterExitDoesNotCrash() async throws {
        let process = try Self.launch("exit 0", mode: .playback)
        defer { process.terminate() }

        let result = await Self.collect(process)
        let exit = try #require(result.exit)
        #expect(exit.status == 0)

        // EPIPE, not SIGPIPE: the test process survives.
        process.write(Data(repeating: 0x55, count: 64 * 1_024))
        let closed = await Self.waitUntil { !process.isAcceptingInput }
        #expect(closed)

        process.write(Data(repeating: 0x55, count: 1_024))
        process.finishInput()
        #expect(!process.isAcceptingInput)
    }

    @Test("Capture ignores writes and finishInput")
    func captureIgnoresInput() async throws {
        let process = try Self.launch("printf 'ab'", mode: .capture)
        defer { process.terminate() }

        process.write(Data("ignored".utf8))
        process.finishInput()
        #expect(!process.isAcceptingInput)

        let result = await Self.collect(process)

        #expect(result.data == Data("ab".utf8))
        #expect(result.exit?.status == 0)
    }

    @Test("terminateAndWait ends a long-running program in time")
    func terminateAndWaitEndsALongRunningProgram() async throws {
        let process = try Self.launch("exec sleep 60", mode: .capture)
        defer { process.terminate() }

        let started = ContinuousClock.now
        await process.terminateAndWait()
        let result = await Self.collect(process)
        let elapsed = ContinuousClock.now - started

        #expect(!result.timedOut)
        let exit = try #require(result.exit)
        #expect(exit.signaled)
        #expect(elapsed < .seconds(20))
    }

    @Test("terminateAndWait sends SIGKILL to a program that ignores SIGTERM")
    func terminateAndWaitEscalatesToKill() async throws {
        // The program says it is ready only after ignoring SIGTERM, which
        // `exec` keeps; so the termination always races with a program that
        // does not give in.
        let process = try Self.launch("trap '' TERM; printf 'ok'; exec sleep 60", mode: .capture)
        defer { process.terminate() }

        let started = ContinuousClock.now
        let result = await Self.collect(process, terminating: .terminateAndWait, afterBytes: 2)
        let elapsed = ContinuousClock.now - started

        #expect(!result.timedOut)
        let exit = try #require(result.exit)
        #expect(exit.signaled)
        #expect(exit.status == Int32(SIGKILL))
        #expect(elapsed < .seconds(20))
    }

    @Test("The stderr tail keeps the last lines of every program")
    func theStderrTailKeepsTheLastLines() async throws {
        let capture = try Self.launch("echo first >&2; echo second >&2", mode: .capture)
        defer { capture.terminate() }
        let playback = try Self.launch("echo first >&2; echo second >&2", mode: .playback)
        defer { playback.terminate() }

        let captured = await Self.collect(capture)
        let played = await Self.collect(playback)

        #expect(captured.exit?.status == 0)
        #expect(played.exit?.status == 0)
        // Complete once the exit event arrived.
        for process in [capture, playback] {
            #expect(process.stderrTail == ["first", "second"])
            #expect(process.lastStderrLine == "second")
        }
    }

    @Test("The stderr tail is bounded in lines and in line length")
    func theStderrTailIsBounded() async throws {
        let longLine = String(repeating: "x", count: 300)
        let script = #"i=1; while [ "$i" -le 25 ]; do echo "line$i" >&2; i=$((i + 1)); done; echo "$1" >&2"#
        let process = try Self.launch(script, ["sh", longLine], mode: .capture)
        defer { process.terminate() }

        let result = await Self.collect(process)

        #expect(result.exit?.status == 0)
        let tail = process.stderrTail
        #expect(tail.count == VoiceAudioStreamProcess.maximumStderrLines)
        #expect(tail.first == "line7")
        #expect(tail.dropLast().last == "line25")
        #expect(tail.last == String(repeating: "x", count: VoiceAudioStreamProcess.maximumStderrLineLength))
    }

    @Test("A program that cannot be launched throws")
    func aMissingProgramThrows() {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/audio")

        #expect(throws: (any Error).self) {
            _ = try VoiceAudioStreamProcess(executable: missing, arguments: [], mode: .capture)
        }
        #expect(throws: (any Error).self) {
            _ = try VoiceAudioStreamProcess(executable: missing, arguments: [], mode: .playback)
        }
    }
}

// MARK: - Support

private extension VoiceAudioStreamProcessTests {
    /// What a consumer of the event stream saw.
    struct Collected: Sendable {
        var chunks: [Data] = []
        var exit: (status: Int32, signaled: Bool)?
        var timedOut = false

        var data: Data {
            chunks.reduce(into: Data()) { $0.append($1) }
        }
    }

    enum Termination: Sendable {
        case none
        case terminate
        case terminateAndWait
    }

    static func launch(
        _ script: String,
        _ extraArguments: [String] = [],
        mode: VoiceAudioStreamProcess.Mode
    ) throws -> VoiceAudioStreamProcess {
        try VoiceAudioStreamProcess(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script] + extraArguments,
            mode: mode
        )
    }

    /// Reads the stream to its end, or up to `timeout`; once `afterBytes` bytes
    /// arrived, asks the program to end as `terminating` says.
    static func collect(
        _ process: VoiceAudioStreamProcess,
        terminating: Termination = .none,
        afterBytes: Int = 0,
        timeout: Duration = .seconds(30)
    ) async -> Collected {
        await withTaskGroup(of: Collected.self) { group in
            group.addTask {
                var result = Collected()
                var received = 0
                var terminationRequested = false
                for await event in process.events {
                    switch event {
                    case .data(let data):
                        result.chunks.append(data)
                        received += data.count
                        if received >= afterBytes, !terminationRequested {
                            terminationRequested = true
                            switch terminating {
                            case .none:
                                break
                            case .terminate:
                                process.terminate()
                            case .terminateAndWait:
                                await process.terminateAndWait()
                            }
                        }
                    case .exited(let status, let signaled):
                        result.exit = (status, signaled)
                    }
                }
                return result
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return Collected(timedOut: true)
            }
            let first = await group.next() ?? Collected(timedOut: true)
            group.cancelAll()
            return first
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

    static func withTemporaryDirectory<Result>(
        _ body: (URL) async throws -> Result
    ) async throws -> Result {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceAudioStreamProcessTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await body(directory)
    }
}
