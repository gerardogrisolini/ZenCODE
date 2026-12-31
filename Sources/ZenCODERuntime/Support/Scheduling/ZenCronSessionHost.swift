//
//  ZenCronSessionHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if os(macOS)
import Darwin
import Foundation

/// The `zen --cron-session <socket>` that launchd starts in the login session
/// for one run that cron started (`ZenCronSession`). It starts the run with what
/// cron gave, and lives as long as it.
///
/// It reads no settings, and starts nothing but its own executable.
package enum ZenCronSessionHost {
    /// Internal: only a job of `ZenCronSession` uses it, so no help lists it.
    static let argument = "--cron-session"

    /// How long a run may take to end once it is asked to, before it is killed.
    static let killGraceSeconds = 5

    /// The path of the socket, when `arguments` are those of a host.
    package static func socketPath(in arguments: [String]) -> String? {
        arguments.count == 3 && arguments[1] == argument ? arguments[2] : nil
    }

    /// Runs the request that arrives at `socketPath`, and returns the exit
    /// status of this process, which nobody reads: the reply says how the run
    /// ended.
    package static func run(
        socketPath: String,
        executable: String = ZenCronSession.currentExecutablePath(),
        handledSignals: [Int32] = [SIGTERM],
        launchd: ZenCronLaunchd = .system
    ) -> Int32 {
        guard let connection = try? ZenCronSessionLink.connect(to: socketPath) else {
            return 1
        }
        defer { close(connection) }
        do {
            let events = try ZenCronSessionEvents()
            // launchd asks with SIGTERM, at logout or when the job is removed.
            handledSignals.forEach(events.watch(signal:))
            let (request, streams) = try ZenCronSessionLink.receiveRequest(from: connection)
            let process: pid_t
            do {
                defer { streams.forEach { close($0) } }
                process = try spawn(executable, request: request, streams: streams)
            }
            let (status, isAbandoned) = wait(for: process, connection: connection, events: events)
            guard !isAbandoned else {
                handledSignals.forEach { _ = signal($0, SIG_DFL) }
                ZenCronSessionJob(hostedAt: socketPath, launchd: launchd).removeFromInside()
                return 1
            }
            try ZenCronSessionLink.send(.ended(status), to: connection)
            return 0
        } catch {
            try? ZenCronSessionLink.send(.notStarted(error.localizedDescription), to: connection)
            return 1
        }
    }

    /// Waits for the end of `process`, forwarding the signals that arrive. When
    /// the other side of `connection` is gone, nobody waits for the run any more:
    /// it is stopped.
    private static func wait(
        for process: pid_t,
        connection: Int32,
        events: ZenCronSessionEvents
    ) -> (status: Int32, isAbandoned: Bool) {
        var isEnding = !events.watch(endOf: process)
        events.watch(readable: connection)
        var isAbandoned = false
        while true {
            var status: Int32 = 0
            // The end is announced a moment before the status is there. It is
            // collected only here, so the number of the process cannot belong to
            // another one when a signal is sent below.
            if isEnding {
                while waitpid(process, &status, 0) < 0, errno == EINTR {}
                return (status, isAbandoned)
            }
            switch events.next(within: isAbandoned ? killGraceSeconds : nil) {
            case let .signal(number):
                kill(process, number)
            case .readable:
                if let signals = ZenCronSessionLink.receiveSignals(from: connection) {
                    signals.forEach { kill(process, $0) }
                } else {
                    isAbandoned = true
                    events.stopWatching(readable: connection)
                    kill(process, SIGTERM)
                }
            case .timeout:
                kill(process, SIGKILL)
            case .processEnded:
                isEnding = true
            }
        }
    }

    /// Starts the run in the process group of the job, so that launchd ends it
    /// together with this process, with `streams` as its only descriptors and no
    /// signal blocked or ignored.
    private static func spawn(
        _ executable: String,
        request: ZenCronSessionLink.Request,
        streams: [Int32]
    ) throws -> pid_t {
        func check(_ code: Int32) throws {
            guard code == 0 else {
                throw ZenCronSessionLink.Failure("\(executable) in \(request.workingDirectory)", code: code)
            }
        }
        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        var signals = sigset_t()
        sigemptyset(&signals)
        try check(posix_spawnattr_setsigmask(&attributes, &signals))
        sigfillset(&signals)
        try check(posix_spawnattr_setsigdefault(&attributes, &signals))

        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addchdir(&actions, request.workingDirectory))
        for (standard, stream) in zip(ZenCronSessionLink.standardStreams, streams) {
            try check(posix_spawn_file_actions_adddup2(&actions, stream, standard))
        }

        let arguments = ([executable] + request.arguments).map { strdup($0) }
        let environment = request.environment.map { strdup("\($0.key)=\($0.value)") }
        defer { (arguments + environment).forEach { free($0) } }
        var process: pid_t = 0
        try check(posix_spawn(&process, executable, &actions, &attributes, arguments + [nil], environment + [nil]))
        return process
    }
}
#endif
