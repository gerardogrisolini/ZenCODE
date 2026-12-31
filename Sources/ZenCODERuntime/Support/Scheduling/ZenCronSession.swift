//
//  ZenCronSession.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if os(macOS)
import Darwin
import Foundation

/// Moves a run that cron started into the login session of the user.
///
/// cron runs its jobs outside that session. There the login keychain, which
/// holds the API keys and sign-ins, is locked, and macOS cannot ask for a
/// privacy permission. So `zen` has launchd start it again in the session, and
/// waits. Nothing else changes for cron: the run has the same arguments,
/// environment, working directory and standard streams, and `zen` ends the way
/// the run ended.
///
/// **When.** A run that has `/usr/sbin/cron` among its ancestors and that
/// nobody types in: a prompt, `--telegram`, `--acp`, or the chat that reads a
/// pipe (see ``isNeeded(runMode:hasInteractiveTerminal:ancestors:)``). The
/// ancestry is what the kernel says of the process, so the lines written by
/// earlier versions need nothing, whether they run `zen` or ZenCRON. A `zen`
/// from a terminal, SSH, launchd, `/cron run` or a script has another ancestry
/// and runs where it is. So does the run in the session: it descends from
/// launchd, and can never be moved again.
///
/// **How.** Three processes of `zen`:
///
/// - the one cron started runs ``run(executable:arguments:environment:workingDirectory:streams:forwardedSignals:launchd:)``;
/// - launchd starts `zen --cron-session <socket>` in `gui/<uid>`
///   (``ZenCronSessionHost``). It is the process macOS holds responsible for the
///   privacy permissions, recorded for the path in the job: the one cron ran,
///   which an update does not change;
/// - that one starts the run itself, and reports the status `waitpid` gives.
///
/// The prompt and the environment travel through a socket (``ZenCronSessionLink``)
/// in a directory only the user can enter, so neither is in the job launchd
/// knows, nor in a file.
///
/// **What is left behind.** Nothing: the job is removed from launchd as soon as
/// the run ends. If `zen` is killed with no chance to do it, the connection
/// closes, and the host stops the run and removes everything itself. If both are
/// killed, launchd ends the processes of the job, and the next scheduled run
/// removes what remains. launchd forgets such a job at logout in any case.
package enum ZenCronSession {
    /// macOS keeps it on the sealed system volume: no other program has it.
    static let cronPath = "/usr/sbin/cron"

    /// How long launchd may take to start the host. A new `zen` is checked by
    /// macOS the first time it runs.
    static let startTimeoutSeconds = 60

    // MARK: - The rule

    /// Whether a run must move into the login session: cron is one of its
    /// `ancestors`, and nobody types in it. A headless, Telegram or ACP run
    /// never reads a terminal. The chat does, and moves only without one, when
    /// its prompts come from a pipe or a file: a terminal could not follow it.
    package static func isNeeded(
        runMode: AgentRunMode,
        hasInteractiveTerminal: Bool,
        ancestors: [String] = ancestorExecutables()
    ) -> Bool {
        (runMode != .tui || !hasInteractiveTerminal) && ancestors.contains(cronPath)
    }

    /// The executables of the parent of this process, of its parent, and so on
    /// up to launchd.
    package static func ancestorExecutables() -> [String] {
        var executables: [String] = []
        var process = getppid()
        // The bound only matters if processes end, and their numbers are used
        // again, during the walk.
        while process > 0, executables.count < 256 {
            var path = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
            let length = proc_pidpath(process, &path, UInt32(path.count))
            executables.append(String(decoding: path.prefix(Int(max(length, 0))), as: UTF8.self))
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(process, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { break }
            process = pid_t(info.pbsi_ppid)
        }
        return executables
    }

    // MARK: - Running

    /// How the run in the session ended.
    package enum Ending: Equatable, Sendable {
        case exited(Int32)
        case signaled(Int32)

        /// The `WIF*` macros are not importable.
        init(waitStatus status: Int32) {
            let signal = status & 0x7f
            self = signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
        }

        /// Ends this process in the same way.
        package func endProcess() -> Never {
            switch self {
            case let .exited(status):
                exit(status)
            case let .signaled(number):
                signal(number, SIG_DFL)
                var signals = sigset_t()
                sigemptyset(&signals)
                sigaddset(&signals, number)
                sigprocmask(SIG_UNBLOCK, &signals, nil)
                raise(number)
                _exit(128 + number)
            }
        }
    }

    /// Runs `zen` with `arguments` in the login session and waits for its end.
    ///
    /// The signals in `forwardedSignals` reach the run, whose reaction decides
    /// how this ends. Everything started is gone when this returns or throws.
    package static func run(
        executable: String = currentExecutablePath(),
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        workingDirectory: String = FileManager.default.currentDirectoryPath,
        streams: [Int32] = [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO],
        forwardedSignals: [Int32] = [SIGTERM, SIGINT, SIGHUP, SIGQUIT],
        launchd: ZenCronLaunchd = .system
    ) throws -> Ending {
        guard launchd.sessionExists() else { throw ZenCronSessionError.noSession }
        removeLeftovers(launchd: launchd)

        do {
            let events = try ZenCronSessionEvents()
            forwardedSignals.forEach(events.watch(signal:))
            let job = try ZenCronSessionJob(launchd: launchd)
            defer { job.remove() }
            let listener = try ZenCronSessionLink.listen(at: job.socketPath)
            defer { close(listener) }
            events.watch(readable: listener)
            try job.start(executable: executable)

            switch events.next(within: startTimeoutSeconds) {
            case let .signal(number):
                return .signaled(number)
            case .timeout, .processEnded:
                throw ZenCronSessionError.notStarted("launchd did not start \(executable) in time")
            case .readable:
                break
            }
            events.stopWatching(readable: listener)
            let connection = try ZenCronSessionLink.accept(from: listener)
            defer { close(connection) }
            try ZenCronSessionLink.send(
                .init(
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory.isEmpty ? "/" : workingDirectory
                ),
                streams: streams,
                to: connection
            )
            events.watch(readable: connection)
            while true {
                if case let .signal(number) = events.next() {
                    ZenCronSessionLink.forward(number, to: connection)
                    continue
                }
                switch ZenCronSessionLink.receiveReply(from: connection) {
                case let .ended(status):
                    return Ending(waitStatus: status)
                case let .notStarted(reason):
                    throw ZenCronSessionError.notStarted(reason)
                case nil:
                    throw ZenCronSessionError.interrupted
                }
            }
        } catch let error as ZenCronSessionError {
            throw error
        } catch {
            throw ZenCronSessionError.notStarted(error.localizedDescription)
        }
    }

    /// Removes the jobs of runs that were killed before they could do it. The
    /// lock of a job is held for as long as the `zen` that cron started lives.
    private static func removeLeftovers(launchd: ZenCronLaunchd) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: launchd.directory.path)) ?? []
        for name in names where name.hasPrefix(launchd.labelPrefix) {
            guard let job = ZenCronSessionJob(abandoned: name, launchd: launchd) else { continue }
            job.remove()
        }
    }

    /// The path this program was started by, absolute. A link in it is kept: it
    /// is what an update leaves in place.
    package static func currentExecutablePath() -> String {
        var size = UInt32(4 * MAXPATHLEN)
        var path = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&path, &size) == 0 else {
            return Bundle.main.executablePath ?? CommandLine.arguments[0]
        }
        let bytes = path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).standardizedFileURL.path
    }
}

package enum ZenCronSessionError: LocalizedError, Equatable {
    /// The user has no login session: nobody logged in after the start of the
    /// Mac, or the user logged out.
    case noSession
    case notStarted(String)
    /// The run ended without a status, for example because it was killed
    /// together with its host.
    case interrupted

    package var errorDescription: String? {
        switch self {
        case .noSession:
            return "Log in to the Mac: what cron starts needs your session. This run did not start."
        case let .notStarted(reason):
            return "The run that cron started could not start in your session: \(reason)."
        case .interrupted:
            return "The run that cron started was interrupted in your session, and nothing says how it ended."
        }
    }
}

// MARK: - The job

/// What `ZenCronSession` asks launchd, and where it keeps the files of a run.
package struct ZenCronLaunchd: Sendable {
    /// The label of a job is this and a random part, never used twice.
    var labelPrefix: String
    /// Holds one directory per run, named after its job.
    var directory: URL
    /// Whether the user has a login session.
    var sessionExists: @Sendable () -> Bool
    /// Starts in the session the job of the property list at `url`.
    var start: @Sendable (_ url: URL) throws -> Void
    /// Removes the job `label` with its processes, if it exists.
    var remove: @Sendable (_ label: String) -> Void

    /// The directory is the temporary one of the user, that macOS creates for
    /// this user alone, whatever `TMPDIR` says: the name of a socket has to be
    /// short.
    package static let system = ZenCronLaunchd(
        labelPrefix: "com.zencode.cron.",
        directory: userTemporaryDirectory().appendingPathComponent("zencode-cron", isDirectory: true),
        sessionExists: { launchctl(["print", domain]).status == 0 },
        start: { url in
            let result = launchctl(["bootstrap", domain, url.path])
            switch result.status {
            case 0:
                break
            case 125:
                // "Domain does not support specified action": the user is known
                // to launchd, for example over SSH, but has no login session.
                throw ZenCronSessionError.noSession
            default:
                throw ZenCronSessionError.notStarted(
                    result.output.isEmpty ? "launchctl exited with status \(result.status)" : result.output
                )
            }
        },
        remove: { label in _ = launchctl(["bootout", "\(domain)/\(label)"]) }
    )

    private static var domain: String { "gui/\(getuid())" }

    static func userTemporaryDirectory() -> URL {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count) > 0 else {
            return FileManager.default.temporaryDirectory
        }
        let bytes = path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
        return URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self), isDirectory: true)
    }

    /// Runs `launchctl`, for at most 30 seconds, and returns its status and the
    /// last line of what it says of an error.
    private static func launchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        let errors = Pipe()
        let ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        guard ended.wait(timeout: .now() + 30) == .success else {
            kill(process.processIdentifier, SIGKILL)
            return (-1, "launchctl did not answer")
        }
        let output = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)
        return (process.terminationStatus, output.split(separator: "\n").last.map(String.init) ?? "")
    }
}

/// The launchd job of one run, and its directory: a lock that says the run is
/// alive, the socket, and for a moment the property list.
struct ZenCronSessionJob {
    let label: String
    private let launchd: ZenCronLaunchd
    private let lock: Int32

    private static let lockName = "lock"
    private static let socketName = "s"

    private var directory: URL { launchd.directory.appendingPathComponent(label, isDirectory: true) }
    var socketPath: String { directory.appendingPathComponent(Self.socketName).path }

    /// A new job. Its directory gets its name only once it is locked, so that
    /// no other run takes it for an abandoned one.
    init(launchd: ZenCronLaunchd) throws {
        self.launchd = launchd
        label = launchd.labelPrefix + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12)
        let fileManager = FileManager.default
        let ownerOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fileManager.createDirectory(at: launchd.directory, withIntermediateDirectories: true, attributes: ownerOnly)
        let unnamed = launchd.directory.appendingPathComponent(".\(label)", isDirectory: true)
        try fileManager.createDirectory(at: unnamed, withIntermediateDirectories: false, attributes: ownerOnly)
        lock = open(
            unnamed.appendingPathComponent(Self.lockName).path,
            O_CREAT | O_EXCL | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600
        )
        guard lock >= 0, rename(unnamed.path, launchd.directory.appendingPathComponent(label).path) == 0 else {
            let failure = ZenCronSessionLink.Failure("the directory \(launchd.directory.path) cannot be used")
            if lock >= 0 { close(lock) }
            try? fileManager.removeItem(at: unnamed)
            throw failure
        }
    }

    /// The job `label`, when the `zen` that created it is gone.
    init?(abandoned label: String, launchd: ZenCronLaunchd) {
        self.launchd = launchd
        self.label = label
        let path = launchd.directory.appendingPathComponent(label).appendingPathComponent(Self.lockName).path
        lock = open(path, O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard lock >= 0 else { return nil }
    }

    /// The job this process is the host of, from the path of its socket. The
    /// lock stays with the `zen` that created it.
    init(hostedAt socketPath: String, launchd: ZenCronLaunchd) {
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        var launchd = launchd
        launchd.directory = directory.deletingLastPathComponent()
        self.launchd = launchd
        label = directory.lastPathComponent
        lock = -1
    }

    /// Has launchd start the host of this job once. launchd keeps what it read:
    /// the property list is deleted at once.
    func start(executable: String) throws {
        let url = directory.appendingPathComponent("job.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": label,
                "ProgramArguments": [executable, ZenCronSessionHost.argument, socketPath],
                "RunAtLoad": true,
                // Like under cron: without it launchd slows the job down.
                "ProcessType": "Interactive"
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        defer { try? FileManager.default.removeItem(at: url) }
        guard FileManager.default.createFile(
            atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]
        ) else {
            throw ZenCronSessionLink.Failure("\(url.path) cannot be written")
        }
        try launchd.start(url)
    }

    func removeFiles() {
        try? FileManager.default.removeItem(at: directory)
        if lock >= 0 { close(lock) }
    }

    /// Removes the job from launchd, with whatever still runs of it.
    func remove() {
        launchd.remove(label)
        removeFiles()
    }

    /// Like ``remove()``, called by the host of the job itself.
    func removeFromInside() {
        removeFiles()
        launchd.remove(label)
    }
}
#endif
