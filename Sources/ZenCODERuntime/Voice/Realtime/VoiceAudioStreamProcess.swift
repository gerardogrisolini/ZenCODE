//
//  VoiceAudioStreamProcess.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  One external audio program of live voice on Linux/WSL: a capture program
//  whose standard output delivers raw samples, or a playback program whose
//  standard input receives them. Output is read on dedicated threads, input is
//  written through a serial queue, and exactly one exit event closes the stream.
//

import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// One running external audio program, started by the initializer.
///
/// - `.capture`: standard input is the null device; standard output is read
///   with `read(2)` on a dedicated thread and delivered as ``Event/data(_:)``
///   blocks whose length is always a multiple of two bytes (16-bit samples): a
///   trailing odd byte waits for the next block and is dropped at the end of the
///   stream.
/// - `.playback`: standard input is a pipe fed by ``write(_:)`` and closed by
///   ``finishInput()``; standard output is the null device.
///
/// In both modes standard error is read on its own thread and its last lines
/// are kept for error messages. The exit event follows every data block and
/// every stderr line (the program ended and both pipes were drained), then the
/// ``events`` stream finishes.
package final class VoiceAudioStreamProcess: @unchecked Sendable {
    package enum Mode: Sendable, Equatable {
        case capture
        case playback
    }

    package enum Event: Sendable, Equatable {
        case data(Data)
        case exited(status: Int32, signaled: Bool)
    }

    /// Lines of standard error kept for ``stderrTail``.
    package static let maximumStderrLines = 20
    /// Characters kept for each line of ``stderrTail``.
    package static let maximumStderrLineLength = 200

    /// Data blocks and, last, the exit event. A consumer that stalls loses the
    /// oldest blocks, never the exit event.
    package let events: AsyncStream<Event>
    package let mode: Mode

    private let process: Process
    private let input: InputPipe?
    private let stderrStore: StderrTail

    /// Keeps the even-length contract of capture blocks: a block never ends
    /// in the middle of a 16-bit sample. Playback on macOS uses it too, since
    /// it decodes every chunk on its own.
    package struct EvenByteAligner: Sendable, Equatable {
        private var carry: UInt8?

        package init() {}

        /// The bytes to deliver now (carried byte first), or `nil` when there is
        /// nothing to deliver yet. An odd last byte is kept for the next call.
        package mutating func push(_ bytes: UnsafeRawBufferPointer) -> Data? {
            var chunk = Data(capacity: bytes.count + 1)
            if let carry {
                chunk.append(carry)
                self.carry = nil
            }
            if let base = bytes.baseAddress, !bytes.isEmpty {
                chunk.append(base.assumingMemoryBound(to: UInt8.self), count: bytes.count)
            }
            if chunk.count % 2 != 0 {
                carry = chunk.removeLast()
            }
            return chunk.isEmpty ? nil : chunk
        }

        package mutating func push(_ data: Data) -> Data? {
            data.withUnsafeBytes { push($0) }
        }
    }

    /// Joins the ends of the readers with the process exit, so the exit event
    /// always follows every block.
    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private let continuation: AsyncStream<Event>.Continuation
        private var pendingReaders: Int
        private var exit: Event?

        init(continuation: AsyncStream<Event>.Continuation, readers: Int) {
            self.continuation = continuation
            self.pendingReaders = readers
        }

        func data(_ data: Data) {
            continuation.yield(.data(data))
        }

        func readerFinished() {
            let exit = lock.withLock { () -> Event? in
                pendingReaders -= 1
                return pendingReaders == 0 ? self.exit : nil
            }
            finishIfComplete(exit)
        }

        func processExited(_ event: Event) {
            let readersFinished = lock.withLock { () -> Bool in
                exit = event
                return pendingReaders == 0
            }
            if readersFinished {
                finishIfComplete(event)
            }
        }

        private func finishIfComplete(_ exit: Event?) {
            guard let exit else {
                return
            }
            continuation.yield(exit)
            continuation.finish()
        }
    }

    /// Hands a read end to its reader thread, which closes it at the end of
    /// the stream so the descriptor number cannot be reused while still read.
    private final class ReadEnd: @unchecked Sendable {
        let handle: FileHandle

        init(handle: FileHandle) {
            self.handle = handle
        }
    }

    /// The last lines of standard error.
    private final class StderrTail: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []

        var snapshot: [String] {
            lock.withLock { lines }
        }

        func record(_ line: String) {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return
            }
            lock.withLock {
                lines.append(String(text.prefix(VoiceAudioStreamProcess.maximumStderrLineLength)))
                if lines.count > VoiceAudioStreamProcess.maximumStderrLines {
                    lines.removeFirst(lines.count - VoiceAudioStreamProcess.maximumStderrLines)
                }
            }
        }
    }

    /// Splits standard error into lines at `\n` or `\r`.
    private struct LineSplitter {
        static let maximumPendingBytes = 8 * 1_024

        private var pending = Data()

        mutating func push(_ bytes: UnsafeRawBufferPointer, emit: (String) -> Void) {
            pending.append(contentsOf: bytes)
            while let index = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let lineData = pending[pending.startIndex..<index]
                emit(String(decoding: lineData, as: UTF8.self))
                pending = Data(pending[pending.index(after: index)...])
            }
            // A line without a terminator that keeps growing is flushed.
            if pending.count > Self.maximumPendingBytes {
                emit(String(decoding: pending.prefix(Self.maximumPendingBytes), as: UTF8.self))
                pending.removeAll()
            }
        }

        mutating func finish(emit: (String) -> Void) {
            if !pending.isEmpty {
                emit(String(decoding: pending, as: UTF8.self))
                pending.removeAll()
            }
        }
    }

    /// The standard input of a playback program. Writes run in order on a
    /// serial queue and block while the pipe is full; the first failure
    /// (typically `EPIPE`, the program exited) closes the input for good and
    /// later writes are discarded.
    private final class InputPipe: @unchecked Sendable {
        private enum State {
            case open
            /// ``finish()`` was called: queued writes still run, new ones are discarded.
            case finishing
            /// A write failed and the descriptor was closed.
            case failed
        }

        private let handle: FileHandle
        private let queue = DispatchQueue(label: "ZenCODE.audio-stream-input")
        private let lock = NSLock()
        private var state = State.open
        /// Only touched on `queue`.
        private var handleClosed = false

        init(handle: FileHandle) {
            self.handle = handle
        }

        var isOpen: Bool {
            lock.withLock { state == .open }
        }

        func write(_ data: Data) {
            guard !data.isEmpty, isOpen else {
                return
            }
            queue.async { [self] in
                guard lock.withLock({ state != .failed }), !handleClosed else {
                    return
                }
                guard writeFully(to: handle.fileDescriptor, data) != 0 else {
                    return
                }
                lock.withLock { state = .failed }
                closeHandle()
            }
        }

        func finish() {
            let wasOpen = lock.withLock { () -> Bool in
                guard state == .open else {
                    return false
                }
                state = .finishing
                return true
            }
            guard wasOpen else {
                return
            }
            queue.async { [self] in
                closeHandle()
            }
        }

        /// On `queue` only.
        private func closeHandle() {
            guard !handleClosed else {
                return
            }
            handleClosed = true
            try? handle.close()
        }
    }

    /// Starts `executable` with `arguments`; the process is running when the
    /// initializer returns, and its output is read from then on. Throws when
    /// the program cannot be launched.
    package init(executable: URL, arguments: [String], mode: Mode) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        let errorPipe = Pipe()
        process.standardError = errorPipe
        Self.markCloseOnExec(errorPipe.fileHandleForReading)

        var outputPipe: Pipe?
        var input: InputPipe?
        switch mode {
        case .capture:
            let pipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            Self.markCloseOnExec(pipe.fileHandleForReading)
            outputPipe = pipe
        case .playback:
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            let writer = pipe.fileHandleForWriting
            Self.markCloseOnExec(writer)
            // A program that exits without reading must fail the write with
            // EPIPE, never kill ZenCODE with SIGPIPE.
            SystemCrontabClient.suppressSIGPIPE(on: writer)
            input = InputPipe(handle: writer)
        }

        let (events, continuation) = AsyncStream.makeStream(
            of: Event.self,
            bufferingPolicy: .bufferingNewest(1_024)
        )
        let completion = Completion(continuation: continuation, readers: outputPipe == nil ? 1 : 2)
        process.terminationHandler = { finished in
            completion.processExited(.exited(
                status: finished.terminationStatus,
                signaled: finished.terminationReason == .uncaughtSignal
            ))
        }
        try process.run()

        let stderrStore = StderrTail()
        Self.startReader(
            named: "ZenCODE.audio-stream-stderr",
            from: errorPipe.fileHandleForReading,
            bufferSize: 4_096,
            completion: completion
        ) { reader in
            var splitter = LineSplitter()
            reader.run { bytes in
                splitter.push(bytes, emit: stderrStore.record)
            }
            splitter.finish(emit: stderrStore.record)
        }
        if let outputPipe {
            Self.startReader(
                named: "ZenCODE.audio-stream-stdout",
                from: outputPipe.fileHandleForReading,
                bufferSize: 8 * 1_024,
                completion: completion
            ) { reader in
                var aligner = EvenByteAligner()
                reader.run { bytes in
                    if let chunk = aligner.push(bytes) {
                        completion.data(chunk)
                    }
                }
                // An odd byte left in the aligner is half a sample: dropped.
            }
        }

        self.process = process
        self.mode = mode
        self.input = input
        self.stderrStore = stderrStore
        self.events = events
    }

    /// The last lines of standard error read so far (at most
    /// ``maximumStderrLines``, each cut to ``maximumStderrLineLength``
    /// characters). Complete once the exit event arrived.
    package var stderrTail: [String] {
        stderrStore.snapshot
    }

    /// The last line of standard error read so far.
    package var lastStderrLine: String? {
        stderrStore.snapshot.last
    }

    /// Whether ``write(_:)`` still accepts data: playback mode, input not
    /// finished and no write failed yet.
    package var isAcceptingInput: Bool {
        input?.isOpen ?? false
    }

    /// Queues `data` for the program's standard input; the call never blocks.
    /// Writes run in order. Does nothing in capture mode, after
    /// ``finishInput()``, or once a write failed (the program exited).
    package func write(_ data: Data) {
        input?.write(data)
    }

    /// Closes the program's standard input once every queued write ran, so a
    /// playback program can drain and exit by itself.
    package func finishInput() {
        input?.finish()
    }

    /// Grace after SIGTERM before SIGKILL.
    package static let terminationGrace = Duration.milliseconds(300)
    /// How long ``terminateAndWait()`` still waits for the exit after SIGKILL.
    package static let killedExitWait = Duration.milliseconds(700)
    private static let exitPollInterval = Duration.milliseconds(10)

    /// SIGTERM, then SIGKILL when the program is still running after a short
    /// grace: a child can inherit an ignored SIGTERM. The exit event still
    /// follows.
    package func terminate() {
        guard process.isRunning else {
            return
        }
        process.terminate()
        Task(name: "ZenCODE.audio-stream-kill") { [self] in
            try? await Task.sleep(for: Self.terminationGrace)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    /// Like ``terminate()``, but returns once the program ended, or after about
    /// a second: ZenCODE may exit right after, and a program still waiting for
    /// its SIGKILL would outlive it with the microphone or the speaker open.
    /// The exit event still follows.
    package func terminateAndWait() async {
        guard process.isRunning else {
            return
        }
        process.terminate()
        if await waitForExit(within: Self.terminationGrace) {
            return
        }
        kill(process.processIdentifier, SIGKILL)
        _ = await waitForExit(within: Self.killedExitWait)
    }

    /// Whether the program ended within `limit`. A cancelled wait ends at once,
    /// so a cancelled stop sends SIGKILL without the grace.
    private func waitForExit(within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while process.isRunning {
            guard ContinuousClock.now < deadline else {
                return false
            }
            do {
                try await Task.sleep(for: Self.exitPollInterval)
            } catch {
                return !process.isRunning
            }
        }
        return true
    }

    /// Runs `body` on a dedicated thread that owns `handle` until the end of
    /// the stream, then closes it and reports the reader as finished.
    private static func startReader(
        named name: String,
        from handle: FileHandle,
        bufferSize: Int,
        completion: Completion,
        body: @escaping @Sendable (PipeReader) -> Void
    ) {
        let descriptor = handle.fileDescriptor
        let readEnd = ReadEnd(handle: handle)
        let reader = Thread {
            body(PipeReader(descriptor: descriptor, bufferSize: bufferSize))
            try? readEnd.handle.close()
            completion.readerFinished()
        }
        reader.name = name
        reader.stackSize = 256 * 1_024
        reader.start()
    }

    /// Keeps a parent-side pipe end out of programs spawned concurrently (by
    /// this or any other component): a stray copy of the write end of a
    /// playback input would keep the program from ever seeing end of input.
    private static func markCloseOnExec(_ handle: FileHandle) {
        let descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFD)
        if flags >= 0 {
            _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC)
        }
    }
}

// MARK: - Reading

/// What a reader thread works with: the read loop of one pipe.
private struct PipeReader {
    let descriptor: Int32
    let bufferSize: Int

    /// Calls `consume` with each piece read until the end of the stream. `read(2)`
    /// returns whatever is available; `FileHandle.read(upToCount:)` would wait
    /// for a full buffer or EOF and hold back live audio.
    func run(_ consume: (UnsafeRawBufferPointer) -> Void) {
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                read(descriptor, raw.baseAddress, raw.count)
            }
            if count < 0, errno == EINTR {
                continue
            }
            guard count > 0 else {
                return
            }
            buffer.withUnsafeBytes { raw in
                consume(UnsafeRawBufferPointer(rebasing: raw[0..<count]))
            }
        }
    }
}

// MARK: - Writing

/// Writes all of `data` to `descriptor`, blocking while the pipe is full.
/// Returns 0, or the `errno` of the failure (`EPIPE` when the reader is gone).
private func writeFully(to descriptor: Int32, _ data: Data) -> Int32 {
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else {
            return 0
        }
        var offset = 0
        while offset < raw.count {
            let written = write(descriptor, base + offset, raw.count - offset)
            if written < 0 {
                if errno == EINTR {
                    continue
                }
                return errno
            }
            offset += written
        }
        return 0
    }
}
