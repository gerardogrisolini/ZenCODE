//
//  LocalEmbeddingServerLauncher.swift
//  ZenCODE
//
//  Starts, reuses and stops the one `llama-server` that every ZenCODE process
//  (zen, ZenApp) of a support directory shares for local memory embeddings.
//
//  Every start and stop happens under an exclusive `flock` on
//  `<runtime>/server.lock`, so two processes never start two servers. The
//  state file records the pid, port, llama.cpp commit and model of the running
//  server. A recorded server is reused only when its pid still runs the
//  recorded binary AND `GET /v1/models` with the key answers 200 listing the
//  expected model file, so a foreign process that took the pid or the port is
//  never used; it is never signalled either, because a signal goes only to a
//  pid whose executable is the recorded `llama-server`.
//
//  The server runs detached in a session of its own: closing the terminal or
//  Ctrl+C does not reach it, and it outlives the process that started it. It
//  does not outlive the processes that use it: each holds a lease
//  (`LocalEmbeddingClientLease`, a shared `flock` on `<runtime>/clients.lock`)
//  until it exits, and the last one out stops the server with `stopForExit()`.
//  While a process is open the server unloads the model after
//  `--sleep-idle-seconds` of inactivity (reloading it on the next request).
//
//  Lock order: `clients.lock` is always taken before `server.lock`, never the
//  other way round, and a process takes `server.lock` alone for the setup
//  stops. So no two processes can wait for each other.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What the shared server must serve: a catalog model with a llama.cpp release.
package struct LocalEmbeddingServerConfiguration: Equatable, Sendable {
    /// Loopback address the server binds.
    package static let host = "127.0.0.1"
    /// Context, logical batch and physical batch size, in tokens (`-c`, `-b`,
    /// `-ub`): the whole input of one embedding must fit one micro-batch.
    package static let contextTokens = 8_192
    /// Idle seconds after which the server unloads the model (`--sleep-idle-seconds`).
    package static let sleepIdleSeconds = 600

    package let model: LocalEmbeddingModel
    package let release: LlamaCppRelease

    package init(
        model: LocalEmbeddingModel,
        release: LlamaCppRelease = LocalEmbeddingCatalog.llamaCpp
    ) {
        self.model = model
        self.release = release
    }

    /// The `llama-server` arguments, checked against `common/arg.cpp` of the
    /// pinned commit. The key is passed as a file, never in argv: the process
    /// list is readable by every user.
    package static func serverArguments(modelPath: String, port: Int, apiKeyFile: String) -> [String] {
        [
            "-m", modelPath,
            "--embedding",
            "--pooling", "last",
            "--host", host,
            "--port", String(port),
            "--api-key-file", apiKeyFile,
            "--sleep-idle-seconds", String(sleepIdleSeconds),
            "-c", String(contextTokens),
            "-b", String(contextTokens),
            "-ub", String(contextTokens),
            "-np", "1",
            "--no-webui"
        ]
    }
}

/// What the stop that precedes the body of
/// ``LocalEmbeddingServerLauncher/withServerStopped(onLockWait:_:)`` did.
package enum LocalEmbeddingServerStopOutcome {
    /// The server lock is held while the body runs; `true` when a server
    /// process was signalled.
    case stopped(Bool)
    /// The runtime directory could not be prepared or the lock could not be
    /// taken: the body runs without the lock, and nothing was stopped.
    case failed(any Error)
}

/// Starts or reuses the shared local embedding server, and stops it.
package struct LocalEmbeddingServerLauncher: Sendable {
    package let layout: LocalEmbeddingLayout
    let system: LocalEmbeddingServerSystem
    /// How long a starting server may take to load its model.
    let startupTimeout: Duration
    /// How long a stopping server gets after SIGTERM before SIGKILL.
    let stopTimeout: Duration
    /// Interval between process and health checks.
    let pollInterval: Duration
    /// How long to wait for another process holding the server lock.
    let lockTimeout: Duration
    /// How long the exit of the last client waits for the server lock. Short:
    /// the lock is free unless a setup is replacing the support directory,
    /// which stops the server itself.
    let exitLockTimeout: Duration
    /// How long the exit of the last client gives the server after SIGTERM
    /// before SIGKILL. The server unloads in about 0.3 seconds.
    let exitStopTimeout: Duration
    /// Interval between process checks while the exit waits.
    let exitPollInterval: Duration

    package init(
        layout: LocalEmbeddingLayout = LocalEmbeddingLayout(),
        system: LocalEmbeddingServerSystem = .live,
        startupTimeout: Duration = .seconds(180),
        stopTimeout: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(250),
        lockTimeout: Duration = .seconds(240),
        exitLockTimeout: Duration = .seconds(1),
        exitStopTimeout: Duration = .seconds(2),
        exitPollInterval: Duration = .milliseconds(25)
    ) {
        self.layout = layout
        self.system = system
        self.startupTimeout = startupTimeout
        self.stopTimeout = stopTimeout
        self.pollInterval = pollInterval
        self.lockTimeout = lockTimeout
        self.exitLockTimeout = exitLockTimeout
        self.exitStopTimeout = exitStopTimeout
        self.exitPollInterval = exitPollInterval
    }

    // MARK: Public operations

    /// Returns the endpoint of a ready server for `configuration`, starting one
    /// when needed. Under the server lock it reads the state file and:
    /// - reuses the recorded server when it matches `configuration` (llama.cpp
    ///   commit, binary, model) and is healthy, waiting for it when it is still
    ///   loading;
    /// - otherwise stops the recorded server (when its pid is still the
    ///   recorded binary) and starts a new one on a fresh port with a fresh key,
    ///   then waits until it has loaded the model.
    ///
    /// Throws `notInstalled` without touching any file when the binary or the
    /// model is missing. The installation is checked again once the lock is
    /// held: the process that held it may have replaced the support directory
    /// (an imported backup), and a server started from the files it removed
    /// would be left with nothing that can stop it.
    package func ensureRunning(
        _ configuration: LocalEmbeddingServerConfiguration
    ) async throws -> LocalEmbeddingServerEndpoint {
        try await ensureRunning(configuration, admission: LocalEmbeddingServerExitFence().admission())
    }

    func ensureRunning(
        _ configuration: LocalEmbeddingServerConfiguration,
        admission: LocalEmbeddingServerExitFence.Admission
    ) async throws -> LocalEmbeddingServerEndpoint {
        guard layout.isInstalled(model: configuration.model, release: configuration.release) else {
            throw LocalEmbeddingServerError.notInstalled(modelID: configuration.model.id)
        }
        try layout.createRuntimeDirectories()
        var descriptor: Int32? = try await acquireLock()
        defer {
            // A nil descriptor was taken over by the exit during a health wait.
            if let descriptor { Self.releaseLock(descriptor) }
        }
        try admission.whileCurrent()
        guard layout.isInstalled(model: configuration.model, release: configuration.release) else {
            throw LocalEmbeddingServerError.notInstalled(modelID: configuration.model.id)
        }
        if let state = LocalEmbeddingServerFiles.readState(layout) {
            let endpoint = try await admission.waiting(with: &descriptor) {
                try await reusableEndpoint(state, for: configuration)
            }
            if let endpoint { return endpoint }
            await terminate(pid: state.pid, executablePath: state.serverBinaryPath)
            LocalEmbeddingServerFiles.removeState(layout)
        }
        try admission.whileCurrent()
        return try await start(configuration, admission: admission, descriptor: &descriptor)
    }

    /// Stops the recorded server: SIGTERM, then SIGKILL after `stopTimeout`,
    /// only once its pid is verified to run the recorded binary. The state file
    /// is removed in any case. Returns `true` when a server process was signalled.
    ///
    /// `onLockWait` is called once, before waiting, when another process holds
    /// the server lock (it may be starting the server, which can take up to
    /// `startupTimeout`).
    @discardableResult
    package func stop(onLockWait: (() -> Void)? = nil) async throws -> Bool {
        // Nothing was ever started: do not create the runtime directory.
        guard FileManager.default.fileExists(atPath: layout.runtimeDirectory.path) else {
            return false
        }
        try layout.createRuntimeDirectories()
        return try await withServerLock(onWait: onLockWait) {
            await stopRecordedServer()
        }
    }

    /// Stops the recorded server like ``stop(onLockWait:)``, then runs `body`
    /// while still holding the server lock, so no process can start a server
    /// in this layout until `body` returns: a start that was waiting for the
    /// lock checks the installation again once it gets it (see
    /// ``ensureRunning(_:)``). The support directory can therefore be replaced
    /// by `body` (an imported backup) without leaving a server behind.
    ///
    /// `body` always runs. It receives `.stopped(signalled)` when the lock was
    /// held, or `.failed(error)` when the runtime directory could not be
    /// prepared or the lock taken, in which case it runs without the lock.
    /// Without an embeddings directory nothing can start a server (nothing is
    /// installed), so `body` runs with `.stopped(false)`, no lock and no
    /// directory created. Only the errors of `body` propagate.
    package func withServerStopped<T>(
        onLockWait: (() -> Void)? = nil,
        _ body: (LocalEmbeddingServerStopOutcome) async throws -> T
    ) async rethrows -> T {
        guard FileManager.default.fileExists(atPath: layout.rootDirectory.path) else {
            return try await body(.stopped(false))
        }
        let descriptor: Int32
        do {
            try layout.createRuntimeDirectories()
            descriptor = try await acquireLock(onWait: onLockWait)
        } catch {
            return try await body(.failed(error))
        }
        defer { Self.releaseLock(descriptor) }
        let stopped = await stopRecordedServer()
        return try await body(.stopped(stopped))
    }

    /// Under the server lock: stops the recorded server and removes the state
    /// file. Returns `true` when a server process was signalled.
    private func stopRecordedServer() async -> Bool {
        guard let state = LocalEmbeddingServerFiles.readState(layout) else {
            return false
        }
        let stopped = await terminate(pid: state.pid, executablePath: state.serverBinaryPath)
        LocalEmbeddingServerFiles.removeState(layout)
        return stopped
    }

    /// Stops the recorded server for the exit of the last process that uses
    /// it (``LocalEmbeddingClientLease/releaseAtExit()``), with the same checks
    /// as ``stop(onLockWait:)``: under the server lock, only a pid that still
    /// runs the recorded binary is signalled, SIGTERM then SIGKILL, and the
    /// state file is removed.
    ///
    /// Synchronous and bounded, because it runs while a process exits, from an
    /// `atexit` handler too: it waits at most `exitLockTimeout` for the server
    /// lock and `exitStopTimeout` for the server to end, blocking the thread
    /// (`system.pause`). It creates nothing: without a runtime directory or a
    /// server lock file no server was ever started here. When the lock is not
    /// free in time (a setup is stopping the server, or a process without a
    /// lease is starting it) it gives up and the server is left to them.
    /// Returns `true` when a server process was signalled.
    @discardableResult
    package func stopForExit() -> Bool {
        stopForExit(fence: nil)
    }

    func stopForExit(fence: LocalEmbeddingServerExitFence?) -> Bool {
        // A second open conflicts even with this process's own flock. During a
        // health wait the start can hand its exclusive lock to the exit instead.
        if let descriptor = fence?.closeForExit() {
            defer { Self.releaseLock(descriptor) }
            if LocalEmbeddingServerPOSIX.isFile(descriptor, at: layout.lockFileURL.path) {
                return stopRecordedServerForExit()
            }
        }
        guard let descriptor = try? Self.openLockFile(layout.lockFileURL, create: false) else {
            return false
        }
        defer { Self.releaseLock(descriptor) }
        let lockDeadline = system.now().advanced(by: exitLockTimeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR, system.now() < lockDeadline else {
                return false
            }
            system.pause(exitPollInterval)
        }
        return stopRecordedServerForExit()
    }

    private func stopRecordedServerForExit() -> Bool {
        guard let state = LocalEmbeddingServerFiles.readState(layout) else {
            return false
        }
        let stopped = terminateSynchronously(pid: state.pid, executablePath: state.serverBinaryPath)
        LocalEmbeddingServerFiles.removeState(layout)
        return stopped
    }

    /// The recorded state, read without the lock (informational).
    package func recordedState() -> LocalEmbeddingServerState? {
        LocalEmbeddingServerFiles.readState(layout)
    }

    // MARK: Reuse

    /// Whether the recorded server is the one `configuration` asks for. The
    /// paths are compared once canonical (symbolic links resolved): two
    /// processes may reach the same support directory through different paths
    /// (`/tmp` and `/private/tmp`, a linked `~/.zencode`), and must share its
    /// server instead of replacing each other's.
    private func matches(_ state: LocalEmbeddingServerState, _ configuration: LocalEmbeddingServerConfiguration) -> Bool {
        state.llamaCppCommit == configuration.release.commit
            && state.modelID == configuration.model.id
            && state.vectorModelID == configuration.model.vectorModelID
            && LocalEmbeddingServerPOSIX.canonicalPath(state.serverBinaryPath)
                == LocalEmbeddingServerPOSIX.canonicalPath(layout.serverBinaryURL(for: configuration.release).path)
            && LocalEmbeddingServerPOSIX.canonicalPath(state.modelPath)
                == LocalEmbeddingServerPOSIX.canonicalPath(layout.modelFileURL(for: configuration.model).path)
    }

    private func reusableEndpoint(
        _ state: LocalEmbeddingServerState,
        for configuration: LocalEmbeddingServerConfiguration
    ) async throws -> LocalEmbeddingServerEndpoint? {
        guard matches(state, configuration),
              system.isServerProcess(state.pid, state.serverBinaryPath),
              let key = LocalEmbeddingServerFiles.readAPIKey(layout) else {
            return nil
        }
        let endpoint = LocalEmbeddingServerEndpoint(port: state.port, apiKey: key)
        switch await system.checkHealth(endpoint, state.modelPath) {
        case .ready:
            return endpoint
        case .loading:
            break
        case .unreachable:
            // A server started moments ago by a process that exited before it
            // was ready may not listen yet; an older silent one is replaced.
            let age = system.date().timeIntervalSince(state.startedAt)
            guard age >= 0, age < Self.seconds(startupTimeout) else {
                return nil
            }
        case .unexpected:
            return nil
        }
        let readiness = try await waitUntilReady(
            pid: state.pid,
            executablePath: state.serverBinaryPath,
            endpoint: endpoint,
            modelPath: state.modelPath
        )
        return readiness == .ready ? endpoint : nil
    }

    // MARK: Start

    private func start(
        _ configuration: LocalEmbeddingServerConfiguration,
        admission: LocalEmbeddingServerExitFence.Admission,
        descriptor: inout Int32?
    ) async throws -> LocalEmbeddingServerEndpoint {
        let binary = layout.serverBinaryURL(for: configuration.release)
        let modelPath = layout.modelFileURL(for: configuration.model).path

        let port: Int
        do {
            port = try system.reserveLoopbackPort()
        } catch let error as LocalEmbeddingServerError {
            throw error
        } catch {
            throw LocalEmbeddingServerError.portUnavailable(String(describing: error))
        }
        let key = system.makeAPIKey()
        try LocalEmbeddingServerFiles.writeAPIKey(key, layout)

        let request = LocalEmbeddingServerSpawnRequest(
            executable: binary,
            arguments: LocalEmbeddingServerConfiguration.serverArguments(
                modelPath: modelPath,
                port: port,
                apiKeyFile: layout.apiKeyFileURL.path
            ),
            environment: serverEnvironment(),
            logFile: layout.logFileURL,
            workingDirectory: layout.runtimeDirectory
        )
        let pid: Int32
        do {
            pid = try system.spawn(request)
        } catch let error as LocalEmbeddingServerError {
            throw error
        } catch {
            throw LocalEmbeddingServerError.spawnFailed(String(describing: error))
        }

        let state = LocalEmbeddingServerState(
            pid: pid,
            port: port,
            llamaCppTag: configuration.release.tag,
            llamaCppCommit: configuration.release.commit,
            serverBinaryPath: binary.path,
            modelID: configuration.model.id,
            vectorModelID: configuration.model.vectorModelID,
            modelPath: modelPath,
            startedAt: system.date()
        )
        do {
            try LocalEmbeddingServerFiles.writeState(state, layout)
        } catch {
            // Without a record no process could ever stop it.
            await terminate(pid: pid, executablePath: binary.path)
            throw error
        }

        let endpoint = LocalEmbeddingServerEndpoint(port: port, apiKey: key)
        let readiness = try await admission.waiting(with: &descriptor) {
            try await waitUntilReady(
                pid: pid,
                executablePath: binary.path,
                endpoint: endpoint,
                modelPath: modelPath
            )
        }
        switch readiness {
        case .ready:
            return endpoint
        case .exited:
            LocalEmbeddingServerFiles.removeState(layout)
            throw LocalEmbeddingServerError.exitedDuringStartup(logTail: LocalEmbeddingServerFiles.logTail(layout))
        case .timedOut:
            await terminate(pid: pid, executablePath: binary.path)
            LocalEmbeddingServerFiles.removeState(layout)
            throw LocalEmbeddingServerError.startupTimedOut(logTail: LocalEmbeddingServerFiles.logTail(layout))
        case .unexpected:
            await terminate(pid: pid, executablePath: binary.path)
            LocalEmbeddingServerFiles.removeState(layout)
            throw LocalEmbeddingServerError.unexpectedServer
        }
    }

    /// Variables of the inherited environment the server gets, besides the
    /// locale (`LC_*`): where to find programs, the home and temporary folders,
    /// the language, and who runs it. Nothing else is passed: llama.cpp reads
    /// `LLAMA_ARG_*`, `LLAMA_API_KEY` and `LLAMA_SERVER_*` as options (for
    /// example a second key or a peer-to-peer tunnel), and `GGML_*` tunes its
    /// backends; the secrets of the ZenCODE process have no use there either.
    static let inheritedEnvironmentNames: Set<String> = ["PATH", "HOME", "TMPDIR", "LANG", "USER", "LOGNAME"]

    /// The allowed part of the inherited environment
    /// (``inheritedEnvironmentNames`` and `LC_*`), with an empty private
    /// `XDG_CONFIG_HOME`, so a user-level `llama.cpp/config.ini` does not
    /// apply either. Command-line flags already win over both.
    func serverEnvironment() -> [String: String] {
        var environment = system.environment().filter { key, _ in
            Self.inheritedEnvironmentNames.contains(key) || key.hasPrefix("LC_")
        }
        environment["XDG_CONFIG_HOME"] = layout.serverConfigDirectory.path
        return environment
    }

    // MARK: Readiness and termination

    enum Readiness: Equatable {
        case ready
        case exited
        case timedOut
        case unexpected
    }

    private func waitUntilReady(
        pid: Int32,
        executablePath: String,
        endpoint: LocalEmbeddingServerEndpoint,
        modelPath: String
    ) async throws -> Readiness {
        let deadline = system.now().advanced(by: startupTimeout)
        while true {
            guard system.isServerProcess(pid, executablePath) else {
                return .exited
            }
            switch await system.checkHealth(endpoint, modelPath) {
            case .ready:
                return .ready
            case .unexpected:
                return .unexpected
            case .loading, .unreachable:
                break
            }
            guard system.now() < deadline else {
                return .timedOut
            }
            try await system.sleep(pollInterval)
        }
    }

    /// SIGTERM, then SIGKILL after `stopTimeout`, only while `pid` runs
    /// `executablePath`. Returns `true` when the process was signalled.
    @discardableResult
    private func terminate(pid: Int32, executablePath: String) async -> Bool {
        guard system.isServerProcess(pid, executablePath) else {
            return false
        }
        system.signal(pid, .terminate)
        let deadline = system.now().advanced(by: stopTimeout)
        while system.now() < deadline {
            guard system.isServerProcess(pid, executablePath) else {
                return true
            }
            do {
                try await system.sleep(pollInterval)
            } catch {
                break
            }
        }
        if system.isServerProcess(pid, executablePath) {
            system.signal(pid, .kill)
        }
        return true
    }

    /// ``terminate(pid:executablePath:)`` for the exit of a process: blocking,
    /// and bounded by `exitStopTimeout`.
    private func terminateSynchronously(pid: Int32, executablePath: String) -> Bool {
        guard system.isServerProcess(pid, executablePath) else {
            return false
        }
        system.signal(pid, .terminate)
        let deadline = system.now().advanced(by: exitStopTimeout)
        while system.now() < deadline {
            guard system.isServerProcess(pid, executablePath) else {
                return true
            }
            system.pause(exitPollInterval)
        }
        if system.isServerProcess(pid, executablePath) {
            system.signal(pid, .kill)
        }
        return true
    }

    // MARK: Lock

    /// Runs `body` holding the exclusive server lock. The lock is polled with
    /// `LOCK_NB` so no thread blocks while another process starts the server.
    private func withServerLock<T: Sendable>(
        onWait: (() -> Void)? = nil,
        _ body: () async throws -> T
    ) async throws -> T {
        let descriptor = try await acquireLock(onWait: onWait)
        defer { Self.releaseLock(descriptor) }
        return try await body()
    }

    private static func releaseLock(_ descriptor: Int32) {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }

    /// Opens and takes the server lock; `onWait` is called once, before the
    /// first wait, when another process holds it.
    private func acquireLock(onWait: (() -> Void)? = nil) async throws -> Int32 {
        let descriptor = try Self.openLockFile(layout.lockFileURL, create: true)
        let deadline = system.now().advanced(by: lockTimeout)
        var notifiedWait = false
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                _ = close(descriptor)
                throw LocalEmbeddingServerError.lockFailed(code: code)
            }
            if code == EWOULDBLOCK, !notifiedWait {
                notifiedWait = true
                onWait?()
            }
            guard system.now() < deadline else {
                _ = close(descriptor)
                throw LocalEmbeddingServerError.lockTimedOut
            }
            do {
                try await system.sleep(pollInterval)
            } catch {
                _ = close(descriptor)
                throw error
            }
        }
        return descriptor
    }

    /// Opens the server lock file, restricted to 0600, never through a symbolic
    /// link. O_CLOEXEC: a server spawned while the lock is held must not
    /// inherit it, or the lock would stay held for the server's whole lifetime.
    private static func openLockFile(_ url: URL, create: Bool) throws -> Int32 {
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | (create ? O_CREAT : 0)
        let descriptor = open(url.path, flags, 0o600)
        guard descriptor >= 0 else {
            throw LocalEmbeddingServerError.lockFailed(code: errno)
        }
        _ = fchmod(descriptor, 0o600)
        return descriptor
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
