//
//  LocalEmbeddingServerSystem.swift
//  ZenCODE
//
//  The process, network and clock seams of `LocalEmbeddingServerLauncher`, and
//  their live POSIX implementations. Tests substitute every seam, so they never
//  start a process, open a socket or wait in real time.
//

import Foundation
// `stat` and its `st_mode` come from CoreFoundation's module on Linux, so
// MemberImportVisibility needs it imported explicitly there.
import CoreFoundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One `llama-server` start.
package struct LocalEmbeddingServerSpawnRequest: Equatable, Sendable {
    package let executable: URL
    /// Arguments after the executable path (`argv[1...]`).
    package let arguments: [String]
    package let environment: [String: String]
    /// Receives standard output and error; created or truncated with mode 0600.
    package let logFile: URL
    package let workingDirectory: URL

    package init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        logFile: URL,
        workingDirectory: URL
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.logFile = logFile
        self.workingDirectory = workingDirectory
    }
}

/// The signals the launcher sends to a verified server process.
package enum LocalEmbeddingServerSignal: Equatable, Sendable {
    /// `SIGTERM`: graceful shutdown.
    case terminate
    /// `SIGKILL`, after the graceful timeout.
    case kill
}

/// The answer of `GET /v1/models` with the server key.
package enum LocalEmbeddingServerHealth: Equatable, Sendable {
    /// HTTP 200 listing the expected model path.
    case ready
    /// HTTP 503: the model is still loading.
    case loading
    /// Any other answer: another server or model, a refused key, a bad body.
    case unexpected
    /// No HTTP answer (nothing listening yet, or a transport failure).
    case unreachable

    /// Classifies a `/v1/models` response. llama-server reports as model id
    /// the `-m` path it was started with (no `--alias` is passed), so the id
    /// identifies the exact GGUF file.
    package static func classify(status: Int, body: Data, expectedModelPath: String) -> Self {
        if status == 503 {
            return .loading
        }
        guard status == 200 else {
            return .unexpected
        }
        struct Models: Decodable {
            struct Model: Decodable {
                let id: String
            }

            let data: [Model]
        }
        guard let models = try? JSONDecoder().decode(Models.self, from: body) else {
            return .unexpected
        }
        return models.data.contains { $0.id == expectedModelPath } ? .ready : .unexpected
    }
}

/// Everything the launcher asks of the operating system.
package struct LocalEmbeddingServerSystem: Sendable {
    /// Starts the server detached from the caller; returns its pid.
    package var spawn: @Sendable (LocalEmbeddingServerSpawnRequest) throws -> Int32
    /// `true` when `pid` is alive, not a zombie, and runs `executablePath`.
    package var isServerProcess: @Sendable (_ pid: Int32, _ executablePath: String) -> Bool
    /// Sends `signal` to `pid`.
    package var signal: @Sendable (_ pid: Int32, _ signal: LocalEmbeddingServerSignal) -> Void
    /// `GET /v1/models` with the endpoint key.
    package var checkHealth: @Sendable (
        _ endpoint: LocalEmbeddingServerEndpoint,
        _ expectedModelPath: String
    ) async -> LocalEmbeddingServerHealth
    /// A loopback TCP port that was free a moment ago.
    package var reserveLoopbackPort: @Sendable () throws -> Int
    /// A new random API key.
    package var makeAPIKey: @Sendable () -> String
    /// The environment the server inherits (before the launcher filters it).
    package var environment: @Sendable () -> [String: String]
    /// Monotonic time, for deadlines.
    package var now: @Sendable () -> ContinuousClock.Instant
    /// Wall-clock time, recorded in the state file.
    package var date: @Sendable () -> Date
    /// Waits `duration`; throws when the waiting task is cancelled.
    package var sleep: @Sendable (Duration) async throws -> Void
    /// Blocks the calling thread for `duration`: the wait of the exit of a
    /// process (``LocalEmbeddingServerLauncher/stopForExit()``), which cannot
    /// suspend because it also runs from an `atexit` handler.
    package var pause: @Sendable (Duration) -> Void

    package init(
        spawn: @escaping @Sendable (LocalEmbeddingServerSpawnRequest) throws -> Int32,
        isServerProcess: @escaping @Sendable (Int32, String) -> Bool,
        signal: @escaping @Sendable (Int32, LocalEmbeddingServerSignal) -> Void,
        checkHealth: @escaping @Sendable (LocalEmbeddingServerEndpoint, String) async -> LocalEmbeddingServerHealth,
        reserveLoopbackPort: @escaping @Sendable () throws -> Int,
        makeAPIKey: @escaping @Sendable () -> String,
        environment: @escaping @Sendable () -> [String: String],
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        date: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        pause: @escaping @Sendable (Duration) -> Void
    ) {
        self.spawn = spawn
        self.isServerProcess = isServerProcess
        self.signal = signal
        self.checkHealth = checkHealth
        self.reserveLoopbackPort = reserveLoopbackPort
        self.makeAPIKey = makeAPIKey
        self.environment = environment
        self.now = now
        self.date = date
        self.sleep = sleep
        self.pause = pause
    }

    /// The real operating system.
    package static let live = Self(
        spawn: { try LocalEmbeddingServerPOSIX.spawnDetached($0) },
        isServerProcess: { LocalEmbeddingServerPOSIX.isServerProcess(pid: $0, executablePath: $1) },
        signal: { LocalEmbeddingServerPOSIX.send($1, to: $0) },
        checkHealth: { await LocalEmbeddingServerPOSIX.checkHealth(endpoint: $0, expectedModelPath: $1) },
        reserveLoopbackPort: { try LocalEmbeddingServerPOSIX.reserveLoopbackPort() },
        makeAPIKey: { LocalEmbeddingServerPOSIX.randomAPIKey() },
        environment: { ProcessInfo.processInfo.environment },
        now: { ContinuousClock.now },
        date: { Date() },
        sleep: { try await Task.sleep(for: $0) },
        pause: { LocalEmbeddingServerPOSIX.pause($0) }
    )
}

/// Live POSIX implementations of the launcher seams.
enum LocalEmbeddingServerPOSIX {
    /// Bound of one `/v1/models` request.
    static let healthCheckTimeout: Duration = .seconds(2)
    /// `/v1/models` answers are small; a larger body is not the expected server.
    private static let healthTransport = RemoteTransportCore(maximumCollectedResponseBodyBytes: 256 * 1_024)

    // MARK: Spawn

    /// Starts `request.executable` as a detached daemon:
    /// - in a session of its own (`POSIX_SPAWN_SETSID`, available on macOS and
    ///   on glibc 2.26+/musl, where it is `0x80`), so it has no controlling
    ///   terminal: closing the terminal (SIGHUP) or Ctrl+C never reaches it,
    ///   and it outlives the ZenCODE process that started it;
    /// - with an empty signal mask and default dispositions, whatever the
    ///   spawning thread blocked or ignored;
    /// - with standard input from `/dev/null` and standard output and error
    ///   on the 0600 log file, which this process opens
    ///   (``openLogFile(_:)``) and hands over with `dup2`, and no other
    ///   descriptor of this process: on macOS through
    ///   `POSIX_SPAWN_CLOEXEC_DEFAULT`, on Linux by closing every descriptor
    ///   above 2 in the child (``addCloseInheritedDescriptors(_:)``).
    ///
    /// A thread of this process reaps the child if it exits while this process
    /// lives; otherwise it is reparented to init/launchd.
    static func spawnDetached(_ request: LocalEmbeddingServerSpawnRequest) throws -> Int32 {
        func failure(_ status: Int32, _ step: String) -> LocalEmbeddingServerError {
            .spawnFailed("\(step): \(String(cString: strerror(status)))")
        }

        let logDescriptor = try openLogFile(request.logFile)
        defer { _ = close(logDescriptor) }

        #if canImport(Darwin)
        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var fileActions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        var status = posix_spawn_file_actions_init(&fileActions)
        guard status == 0 else { throw failure(status, "posix_spawn_file_actions_init") }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        status = posix_spawnattr_init(&attributes)
        guard status == 0 else { throw failure(status, "posix_spawnattr_init") }
        defer { posix_spawnattr_destroy(&attributes) }

        #if canImport(Darwin)
        let sessionFlags = Int32(POSIX_SPAWN_SETSID) | Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #else
        let sessionFlags: Int32 = 0x80 // POSIX_SPAWN_SETSID (glibc 2.26+, musl)
        #endif
        let flags = sessionFlags | Int32(POSIX_SPAWN_SETSIGMASK) | Int32(POSIX_SPAWN_SETSIGDEF)
        status = posix_spawnattr_setflags(&attributes, Int16(flags))
        guard status == 0 else { throw failure(status, "posix_spawnattr_setflags") }

        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        status = posix_spawnattr_setsigmask(&attributes, &noSignals)
        guard status == 0 else { throw failure(status, "posix_spawnattr_setsigmask") }
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        status = posix_spawnattr_setsigdefault(&attributes, &allSignals)
        guard status == 0 else { throw failure(status, "posix_spawnattr_setsigdefault") }

        status = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard status == 0 else { throw failure(status, "standard input") }
        // `dup2` clears close-on-exec on the copy: the child gets the log as
        // standard output and error only, never under its own descriptor.
        status = posix_spawn_file_actions_adddup2(&fileActions, logDescriptor, STDOUT_FILENO)
        guard status == 0 else { throw failure(status, "standard output") }
        status = posix_spawn_file_actions_adddup2(&fileActions, STDOUT_FILENO, STDERR_FILENO)
        guard status == 0 else { throw failure(status, "standard error") }
        #if canImport(Darwin)
        status = posix_spawn_file_actions_addchdir(&fileActions, request.workingDirectory.path)
        #else
        status = posix_spawn_file_actions_addchdir_np(&fileActions, request.workingDirectory.path)
        #endif
        guard status == 0 else { throw failure(status, "working directory") }
        #if canImport(Glibc)
        status = addCloseInheritedDescriptors(&fileActions)
        guard status == 0 else { throw failure(status, "inherited descriptors") }
        #endif

        let argv: [UnsafeMutablePointer<CChar>?] = ([request.executable.path] + request.arguments)
            .map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?] = request.environment
            .map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }

        var pid: pid_t = 0
        status = posix_spawn(&pid, request.executable.path, &fileActions, &attributes, argv, envp)
        guard status == 0 else { throw failure(status, "posix_spawn") }

        let child = pid
        Thread.detachNewThread {
            var waitStatus: Int32 = 0
            while waitpid(child, &waitStatus, 0) == -1, errno == EINTR {}
        }
        return pid
    }

    /// Opens the server log in this process, for the child's standard output
    /// and error: never through a symbolic link (`O_NOFOLLOW`), close-on-exec
    /// (`O_CLOEXEC`: a process this one spawns meanwhile does not inherit it),
    /// created with mode 0600 or restricted to it, only when it is a regular
    /// file, then emptied, in append mode. `O_NONBLOCK` keeps a FIFO left in
    /// its place from blocking the open; it is cleared before the descriptor
    /// is returned.
    static func openLogFile(_ url: URL) throws -> Int32 {
        let path = url.path
        func failure(_ code: Int32) -> LocalEmbeddingServerError {
            .spawnFailed("log file \(path): \(String(cString: strerror(code)))")
        }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else {
            throw failure(errno)
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let code = errno
            _ = close(descriptor)
            throw failure(code)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            _ = close(descriptor)
            throw LocalEmbeddingServerError.spawnFailed("log file \(path): not a regular file")
        }
        let flags = fcntl(descriptor, F_GETFL)
        guard fchmod(descriptor, 0o600) == 0,
              ftruncate(descriptor, 0) == 0,
              flags >= 0,
              fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
            let code = errno
            _ = close(descriptor)
            throw failure(code)
        }
        return descriptor
    }

    /// `true` when `descriptor` is the file now at `path` (same device and
    /// inode; the path is not followed through a symbolic link). Kept here,
    /// next to the other `stat` use, because on Linux the module that owns
    /// `stat` for MemberImportVisibility depends on a file's imports.
    static func isFile(_ descriptor: Int32, at path: String) -> Bool {
        var descriptorInfo = stat()
        var pathInfo = stat()
        guard fstat(descriptor, &descriptorInfo) == 0, lstat(path, &pathInfo) == 0 else {
            return false
        }
        return descriptorInfo.st_dev == pathInfo.st_dev && descriptorInfo.st_ino == pathInfo.st_ino
    }

    #if canImport(Glibc)
    /// `int posix_spawn_file_actions_addclosefrom_np(posix_spawn_file_actions_t *, int)`.
    private typealias AddCloseFrom = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t>?, Int32) -> Int32

    /// Linux has no `POSIX_SPAWN_CLOEXEC_DEFAULT`, and a descriptor of this
    /// process opened without `O_CLOEXEC` would stay open in the server for
    /// its whole life. This adds file actions that close, in the child, every
    /// descriptor above standard error:
    /// - `posix_spawn_file_actions_addclosefrom_np(3)` when the C library has
    ///   it (glibc 2.34+). It is looked up with `dlsym` at run time, so zen
    ///   still builds against older glibc headers and runs on older systems;
    /// - otherwise one close action per descriptor listed in `/proc/self/fd`,
    ///   as Foundation's `Process` does on Linux. A descriptor another thread
    ///   opens between that listing and the spawn is not covered. A listed
    ///   descriptor that is closed by then is harmless: glibc ignores a failed
    ///   close action for a descriptor in range.
    static func addCloseInheritedDescriptors(_ fileActions: inout posix_spawn_file_actions_t) -> Int32 {
        let firstInherited = STDERR_FILENO + 1
        // A null handle is RTLD_DEFAULT: the global symbol scope.
        if let symbol = dlsym(nil, "posix_spawn_file_actions_addclosefrom_np") {
            let addCloseFrom = unsafeBitCast(symbol, to: AddCloseFrom.self)
            return withUnsafeMutablePointer(to: &fileActions) { addCloseFrom($0, firstInherited) }
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd")) ?? []
        for descriptor in names.compactMap({ Int32($0) }).filter({ $0 >= firstInherited }).sorted() {
            let status = posix_spawn_file_actions_addclose(&fileActions, descriptor)
            // EBADF: outside the descriptor table, so it cannot be inherited.
            guard status == 0 || status == EBADF else {
                return status
            }
        }
        return 0
    }
    #endif

    // MARK: Process identity

    /// `true` when `pid` is alive, visible to this user, and its executable is
    /// `executablePath`. A zombie has no executable and is reported as gone.
    static func isServerProcess(pid: Int32, executablePath: String) -> Bool {
        guard pid > 1, pid != getpid() else {
            return false
        }
        // ESRCH: gone. EPERM: another user's process, never a server we started.
        guard kill(pid, 0) == 0, let actual = processExecutablePath(pid) else {
            return false
        }
        return canonicalPath(actual) == canonicalPath(executablePath)
    }

    static func processExecutablePath(_ pid: Int32) -> String? {
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else {
            return nil
        }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        #else
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe") else {
            return nil
        }
        // A binary replaced on disk while it runs is reported with this suffix.
        let deletedSuffix = " (deleted)"
        return destination.hasSuffix(deletedSuffix) ? String(destination.dropLast(deletedSuffix.count)) : destination
        #endif
    }

    static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else {
            return URL(fileURLWithPath: path).standardizedFileURL.path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Blocks the calling thread for `duration`, resuming after a signal until
    /// the time has passed. Plain `nanosleep`: it also runs from an `atexit`
    /// handler, where nothing may suspend.
    static func pause(_ duration: Duration) {
        let components = duration.components
        var request = timespec(
            tv_sec: time_t(max(0, components.seconds)),
            tv_nsec: Int(max(0, components.attoseconds) / 1_000_000_000)
        )
        var remaining = timespec()
        while nanosleep(&request, &remaining) != 0, errno == EINTR {
            request = remaining
        }
    }

    static func send(_ signal: LocalEmbeddingServerSignal, to pid: Int32) {
        guard pid > 1, pid != getpid() else {
            return
        }
        switch signal {
        case .terminate:
            _ = kill(pid, SIGTERM)
        case .kill:
            _ = kill(pid, SIGKILL)
        }
    }

    // MARK: Network

    /// Binds port 0 on 127.0.0.1, reads the port the kernel chose and closes
    /// the socket. The server binds it right after, so a rare collision makes
    /// the server exit and the start fail; the next attempt picks another port.
    static func reserveLoopbackPort() throws -> Int {
        let descriptor = socket(AF_INET, Int32(SOCK_STREAM.localEmbeddingRawValue), 0)
        guard descriptor >= 0 else {
            throw LocalEmbeddingServerError.portUnavailable(String(cString: strerror(errno)))
        }
        defer { _ = close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        guard bound == 0 else {
            throw LocalEmbeddingServerError.portUnavailable(String(cString: strerror(errno)))
        }
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard named == 0 else {
            throw LocalEmbeddingServerError.portUnavailable(String(cString: strerror(errno)))
        }
        let port = Int(UInt16(bigEndian: address.sin_port))
        guard port > 0 else {
            throw LocalEmbeddingServerError.portUnavailable("the kernel returned port 0")
        }
        return port
    }

    static func checkHealth(
        endpoint: LocalEmbeddingServerEndpoint,
        expectedModelPath: String
    ) async -> LocalEmbeddingServerHealth {
        let request = RemoteHTTPStreamingRequest(
            url: endpoint.modelsURL,
            method: "GET",
            headers: [RemoteHTTPHeader(name: "Authorization", value: "Bearer \(endpoint.apiKey)")],
            timeout: healthCheckTimeout
        )
        guard let response = try? await healthTransport.sendRequest(request) else {
            return .unreachable
        }
        return LocalEmbeddingServerHealth.classify(
            status: response.status,
            body: response.body,
            expectedModelPath: expectedModelPath
        )
    }

    // MARK: Key

    /// 32 bytes from the system CSPRNG, as 64 lowercase hex characters.
    static func randomAPIKey() -> String {
        var generator = SystemRandomNumberGenerator()
        let digits = Array("0123456789abcdef")
        var key = ""
        key.reserveCapacity(64)
        for _ in 0..<32 {
            let byte = UInt8.random(in: .min ... .max, using: &generator)
            key.append(digits[Int(byte >> 4)])
            key.append(digits[Int(byte & 0x0f)])
        }
        return key
    }
}

#if canImport(Darwin)
private extension Int32 {
    var localEmbeddingRawValue: Int32 { self }
}
#else
private extension __socket_type {
    var localEmbeddingRawValue: Int32 { Int32(rawValue) }
}
#endif
