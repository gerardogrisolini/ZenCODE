//
//  SecretToolProcess.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if canImport(Glibc)
import Foundation
import Glibc

/// Runs a system tool that receives or returns secrets, and waits for it on the
/// calling thread.
///
/// The bytes travel only through the standard streams. Those are socket pairs,
/// created close-on-exec in one step: a process another thread starts meanwhile
/// can neither read them nor keep them open. One loop feeds the input and
/// drains both outputs, so a full buffer cannot stop the tool, and `deadline`
/// ends whatever happens.
enum SecretToolProcess {
    enum Outcome {
        case exited(status: Int32, output: Data, diagnostics: String)
        /// The tool was ended by a signal before it finished.
        case interrupted
        case timedOut
        case notStarted(errorCode: Int32)
        /// The input could not be sent whole, and not because the tool stopped
        /// reading: what it did with a part of it says nothing.
        case inputNotSent
    }

    /// The end of standard error, where the reason of a failure is, is kept;
    /// what comes before is read and dropped.
    private static let diagnosticsLimit = 4 * 1024

    static func run(
        _ executableURL: URL,
        arguments: [String],
        environment: [String: String],
        input: Data,
        until deadline: ContinuousClock.Instant
    ) -> Outcome {
        guard let inputPair = StreamPair() else { return .notStarted(errorCode: errno) }
        defer { inputPair.close() }
        guard let outputPair = StreamPair() else { return .notStarted(errorCode: errno) }
        defer { outputPair.close() }
        guard let errorPair = StreamPair() else { return .notStarted(errorCode: errno) }
        defer { errorPair.close() }

        var processID = pid_t()
        let errorCode = spawn(
            executableURL,
            arguments: arguments,
            environment: environment,
            streams: [inputPair.child, outputPair.child, errorPair.child],
            processID: &processID
        )
        guard errorCode == 0 else { return .notStarted(errorCode: errorCode) }
        for pair in [inputPair, outputPair, errorPair] {
            pair.closeChildEnd()
        }

        var output = Data()
        var diagnostics = Data()
        let failure = exchange(until: deadline, input: input, through: inputPair, outputs: [
            (outputPair, { output.append($0) }),
            (errorPair, { diagnostics = Data((diagnostics + $0).suffix(diagnosticsLimit)) })
        ])
        var status: Int32?
        if failure == nil { status = waitForExit(of: processID, until: deadline) }
        guard let status else {
            _ = kill(processID, SIGKILL)
            _ = waitForExit(of: processID, until: nil)
            return failure ?? .timedOut
        }
        // The `WIF*` macros are not importable: the low bits hold the signal.
        guard status & 0x7f == 0 else { return .interrupted }
        return .exited(
            status: (status >> 8) & 0xff,
            output: output,
            diagnostics: String(decoding: diagnostics, as: UTF8.self)
        )
    }

    // MARK: - Process

    /// Returns 0 or the error code of the step that failed. The tool gets the
    /// three streams and no other descriptor of ZenCODE, whose manifest lock
    /// would otherwise outlive it.
    private static func spawn(
        _ executableURL: URL,
        arguments: [String],
        environment: [String: String],
        streams: [Int32],
        processID: inout pid_t
    ) -> Int32 {
        var actions = posix_spawn_file_actions_t()
        var errorCode = posix_spawn_file_actions_init(&actions)
        guard errorCode == 0 else { return errorCode }
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (target, stream) in streams.enumerated() {
            errorCode = posix_spawn_file_actions_adddup2(&actions, stream, Int32(target))
            guard errorCode == 0 else { return errorCode }
        }
        errorCode = posix_spawn_file_actions_addclosefrom_np(&actions, 3)
        guard errorCode == 0 else { return errorCode }

        let argv = ([executableURL.path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }
        return posix_spawn(&processID, executableURL.path, &actions, nil, argv, envp)
    }

    /// The `waitpid` status of the process, or `nil` when it is still running
    /// at `deadline`; without a deadline it waits as long as it takes.
    private static func waitForExit(of processID: pid_t, until deadline: ContinuousClock.Instant?) -> Int32? {
        var status: Int32 = 0
        while true {
            let result = waitpid(processID, &status, deadline == nil ? 0 : WNOHANG)
            if result == processID { return status }
            if result < 0, errno != EINTR { return nil }
            if let deadline, ContinuousClock.now >= deadline { return nil }
            if result == 0 { usleep(1_000) }
        }
    }

    // MARK: - Streams

    /// Sends all of `input`, unless the tool stops reading it, and delivers
    /// every output until its end. Returns what went wrong: `deadline` came
    /// first, the streams cannot be watched, or the input cannot be sent.
    private static func exchange(
        until deadline: ContinuousClock.Instant,
        input: Data,
        through inputPair: StreamPair,
        outputs: [(pair: StreamPair, receive: (Data) -> Void)]
    ) -> Outcome? {
        var pending = input[...]
        if pending.isEmpty { inputPair.closeParentEnd() }
        while inputPair.parent >= 0 || outputs.contains(where: { $0.pair.parent >= 0 }) {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return .timedOut }
            // `poll` skips a negative descriptor, which is what a closed end is.
            var watched = [pollfd(fd: inputPair.parent, events: Int16(POLLOUT), revents: 0)]
                + outputs.map { pollfd(fd: $0.pair.parent, events: Int16(POLLIN), revents: 0) }
            let timeout = Int32(min(remaining / .milliseconds(1), 1_000).rounded(.up))
            if poll(&watched, nfds_t(watched.count), timeout) < 0, errno != EINTR { return .timedOut }

            if watched[0].revents != 0 {
                guard let sent = inputPair.send(pending) else { return .inputNotSent }
                pending = pending.dropFirst(sent)
                if pending.isEmpty { inputPair.closeParentEnd() }
            }
            for (index, output) in outputs.enumerated() where watched[index + 1].revents != 0 {
                output.pair.receive().map(output.receive)
            }
        }
        return nil
    }

    /// One standard stream of the tool: the end it gets and the end kept here.
    private final class StreamPair {
        private(set) var parent: Int32
        private(set) var child: Int32

        /// `nil`, with `errno` set, when the system has no descriptors left.
        init?() {
            var ends: [Int32] = [-1, -1]
            let type = Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue)
            guard socketpair(AF_UNIX, type, 0, &ends) == 0 else { return nil }
            parent = ends[0]
            child = ends[1]
        }

        func closeChildEnd() {
            if child >= 0 { _ = Glibc.close(child) }
            child = -1
        }

        func closeParentEnd() {
            if parent >= 0 { _ = Glibc.close(parent) }
            parent = -1
        }

        func close() {
            closeChildEnd()
            closeParentEnd()
        }

        /// Sends what fits now and returns how much that was. A tool that no
        /// longer reads closes the stream, without a SIGPIPE for ZenCODE; its
        /// exit status explains why. `nil` when the input cannot be sent for
        /// another reason, such as a lack of memory.
        func send(_ data: Data.SubSequence) -> Int? {
            let sent = data.withUnsafeBytes {
                Glibc.send(parent, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL) | Int32(MSG_DONTWAIT))
            }
            if sent < 0, errno != EAGAIN, errno != EINTR {
                // A tool that closed with input left to read gives the second.
                guard errno == EPIPE || errno == ECONNRESET else { return nil }
                closeParentEnd()
            }
            return max(sent, 0)
        }

        /// What arrived, or `nil` at the end of the stream, which it closes.
        func receive() -> Data? {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            let count = recv(parent, &buffer, buffer.count, Int32(MSG_DONTWAIT))
            if count > 0 { return Data(buffer.prefix(count)) }
            if count == 0 || (errno != EAGAIN && errno != EINTR) { closeParentEnd() }
            return nil
        }
    }
}
#endif
