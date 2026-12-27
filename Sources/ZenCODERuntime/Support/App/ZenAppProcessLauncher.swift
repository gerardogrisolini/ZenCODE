//
//  ZenAppProcessLauncher.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

#if os(macOS)
import Darwin
import Foundation

/// Starts the installed executable of the ZenCODE app as a detached process,
/// so that `zen --ui` can exit and give the terminal back while the app keeps
/// running. `zen --ui` does so only when it cannot use `ZenCODE.app`, which
/// `ZenAppWorkspaceLauncher` opens: every start is another instance.
///
/// The app is spawned with `posix_spawn` in a session of its own
/// (`POSIX_SPAWN_SETSID`), so closing the terminal or pressing Ctrl+C in it
/// never reaches it; with an empty signal mask and every signal at its default
/// disposition, whatever `zen` blocked or ignored; and with no descriptor of
/// `zen` but the three standard ones (`POSIX_SPAWN_CLOEXEC_DEFAULT`): standard
/// input from `/dev/null`, standard output and error to the log file, which
/// only the user can read. When `zen` exits, launchd adopts it.
enum ZenAppProcessLauncher {
    /// The mode of the log file: the app's output can quote the user's work.
    static let logFilePermissions: mode_t = 0o600

    /// How long the app is watched after it started: an app that exits within
    /// this time is reported as a failure.
    static let defaultStartupObservation: Duration = .milliseconds(1_500)
    /// How often the app is checked while it is watched.
    static let defaultPollInterval: Duration = .milliseconds(100)
    /// Lines of the log shown when the app exits right after starting.
    static let logTailLineLimit = 20

    /// Why the app did not start.
    enum LaunchError: LocalizedError, Equatable {
        case startFailed(path: String, reason: String)
        case openFailed(workspace: String, reason: String)
        case exitedRightAfterStarting(termination: String, logPath: String, output: String)

        var errorDescription: String? {
            switch self {
            case let .startFailed(path, reason):
                return "The ZenCODE app at \(path) could not be started: \(reason)"
            case let .openFailed(workspace, reason):
                return "The ZenCODE app is already open, but \(workspace) could not be opened in it: \(reason)"
            case let .exitedRightAfterStarting(termination, logPath, output):
                let text = "The ZenCODE app exited right after starting (\(termination)). "
                    + "Its output is in \(logPath):"
                return "\(text)\n\(output.isEmpty ? "(no output)" : output)"
            }
        }
    }

    /// How a child ended, from its `waitpid` status. The `WIF*` macros are not
    /// importable, so the classic status layout is decoded here.
    static func terminationDescription(waitStatus status: Int32) -> String {
        let signalNumber = status & 0x7f
        if signalNumber == 0 {
            return "exit status \((status >> 8) & 0xff)"
        }
        return "terminated by signal \(signalNumber)"
    }

    /// Starts `executable` with `[executable path] + arguments` in the current
    /// working directory, then watches it (`watchStartup`).
    ///
    /// - Returns: The process identifier of the running app.
    /// - Throws: `LaunchError.startFailed` when it cannot be started, and
    ///   `LaunchError.exitedRightAfterStarting` (with the end of the log) when
    ///   it exits while it is watched.
    static func launch(
        executable: URL,
        arguments: [String],
        logFile: URL
    ) async throws -> pid_t {
        try prepareLogFile(logFile, application: executable)
        let pid = try spawn(
            executable: executable,
            arguments: arguments,
            logFile: logFile,
            environment: ProcessInfo.processInfo.environment
        )
        try await watchStartup(logFile: logFile) {
            var status: Int32 = 0
            return waitpid(pid, &status, WNOHANG) == pid ? terminationDescription(waitStatus: status) : nil
        }
        return pid
    }

    /// Empties the log for the start of `application`, creating it with
    /// `logFilePermissions`; an existing one gets them first (truncating it
    /// keeps its old mode).
    static func prepareLogFile(_ logFile: URL, application: URL) throws {
        func failure(_ reason: String) -> LaunchError {
            .startFailed(path: application.path, reason: reason)
        }
        do {
            try FileManager.default.createDirectory(
                at: logFile.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw failure("the log directory cannot be created: \(error.localizedDescription)")
        }
        if chmod(logFile.path, logFilePermissions) != 0 {
            let code = errno
            if code != ENOENT {
                throw failure("the log file \(logFile.path) cannot be made private: \(String(cString: strerror(code)))")
            }
        }
        let descriptor = open(logFile.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, logFilePermissions)
        guard descriptor >= 0 else {
            let code = errno
            throw failure("the log file \(logFile.path) cannot be written: \(String(cString: strerror(code)))")
        }
        _ = close(descriptor)
    }

    /// Watches an app that just started for `defaultStartupObservation`.
    /// `termination` tells how it ended, and is `nil` while it runs.
    ///
    /// - Throws: `LaunchError.exitedRightAfterStarting`, with the end of the
    ///   log, when the app exits while it is watched.
    static func watchStartup(logFile: URL, termination: () -> String?) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: defaultStartupObservation)
        while true {
            if let termination = termination() {
                throw LaunchError.exitedRightAfterStarting(
                    termination: termination,
                    logPath: logFile.path,
                    output: logTail(of: logFile)
                )
            }
            guard clock.now < deadline else { break }
            do {
                try await Task.sleep(for: defaultPollInterval)
            } catch {
                // Cancelled: the app is running; stop watching it.
                break
            }
        }
    }

    /// The last `logTailLineLimit` lines of the log.
    static func logTail(of logFile: URL) -> String {
        guard let data = try? Data(contentsOf: logFile) else { return "" }
        return ZenAppInstallation.lastLines(
            of: String(decoding: data, as: UTF8.self),
            limit: logTailLineLimit
        )
    }

    // MARK: - posix_spawn

    private static func spawn(
        executable: URL,
        arguments: [String],
        logFile: URL,
        environment: [String: String]
    ) throws -> pid_t {
        func failure(_ status: Int32, _ step: String) -> LaunchError {
            .startFailed(path: executable.path, reason: "\(step): \(String(cString: strerror(status)))")
        }

        var attributes: posix_spawnattr_t? = nil
        var status = posix_spawnattr_init(&attributes)
        guard status == 0 else { throw failure(status, "posix_spawnattr_init") }
        defer { posix_spawnattr_destroy(&attributes) }

        let flags = POSIX_SPAWN_SETSID
            | POSIX_SPAWN_SETSIGDEF
            | POSIX_SPAWN_SETSIGMASK
            | POSIX_SPAWN_CLOEXEC_DEFAULT
        status = posix_spawnattr_setflags(&attributes, Int16(flags))
        guard status == 0 else { throw failure(status, "posix_spawnattr_setflags") }

        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        status = posix_spawnattr_setsigmask(&attributes, &emptyMask)
        guard status == 0 else { throw failure(status, "posix_spawnattr_setsigmask") }

        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        status = posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        guard status == 0 else { throw failure(status, "posix_spawnattr_setsigdefault") }

        var fileActions: posix_spawn_file_actions_t? = nil
        status = posix_spawn_file_actions_init(&fileActions)
        guard status == 0 else { throw failure(status, "posix_spawn_file_actions_init") }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        status = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard status == 0 else { throw failure(status, "standard input") }
        status = posix_spawn_file_actions_addopen(
            &fileActions,
            STDOUT_FILENO,
            logFile.path,
            O_WRONLY | O_CREAT | O_TRUNC | O_APPEND,
            logFilePermissions
        )
        guard status == 0 else { throw failure(status, "standard output") }
        status = posix_spawn_file_actions_adddup2(&fileActions, STDOUT_FILENO, STDERR_FILENO)
        guard status == 0 else { throw failure(status, "standard error") }

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable.path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?] = environment
            .map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }

        var pid: pid_t = 0
        status = posix_spawn(&pid, executable.path, &fileActions, &attributes, argv, envp)
        guard status == 0 else { throw failure(status, "posix_spawn") }
        return pid
    }
}
#endif
