//
//  LocalEmbeddingTestSupport.swift
//  ZenCODE
//
//  A fake operating system for `LocalEmbeddingServerLauncher`: a process table,
//  scripted `/v1/models` answers and a clock that advances without waiting.
//  No test of the local embedding suites starts a process or opens a socket.
//

import Foundation
import Synchronization
@testable import ZenCODERuntime
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Polls `condition` every 5 ms until it holds, for at most 30 seconds (the
/// bound only limits a failure); returns whether it held.
func waitForLocalEmbeddingCondition(_ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while !condition() {
        guard ContinuousClock.now < deadline else {
            return false
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// `true` when an open file description other than a new one holds the
/// server lock of `layout`, as another process would.
func localEmbeddingServerLockIsHeld(_ layout: LocalEmbeddingLayout) -> Bool {
    let descriptor = open(layout.lockFileURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else {
        return false
    }
    defer { _ = close(descriptor) }
    if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        _ = flock(descriptor, LOCK_UN)
        return false
    }
    return errno == EWOULDBLOCK
}

/// Holds the server lock of `layout` from a separate open file description
/// until `release()`, as another process starting or stopping the server.
/// `release()` may be called more than once (a test also calls it in a
/// `defer`).
final class LocalEmbeddingHeldServerLock: Sendable {
    private let descriptor: Int32
    private let released = Mutex(false)

    init(_ layout: LocalEmbeddingLayout) throws {
        try layout.createRuntimeDirectories()
        let descriptor = open(layout.lockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw CocoaError(.fileLocking)
        }
        self.descriptor = descriptor
    }

    func release() {
        let first = released.withLock { released in
            defer { released = true }
            return !released
        }
        guard first else {
            return
        }
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }
}

/// `true` when some process holds a lease: a separate open file description
/// cannot take the clients lock exclusively.
func localEmbeddingClientsLockIsHeld(_ layout: LocalEmbeddingLayout) -> Bool {
    clientsLockIsRefused(layout, LOCK_EX)
}

/// `true` when a process holds the clients lock exclusively, as one that is
/// leaving does: a separate open file description cannot even take it shared.
func localEmbeddingClientsLockIsExclusive(_ layout: LocalEmbeddingLayout) -> Bool {
    clientsLockIsRefused(layout, LOCK_SH)
}

private func clientsLockIsRefused(_ layout: LocalEmbeddingLayout, _ kind: Int32) -> Bool {
    let descriptor = open(layout.clientsLockFileURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else {
        return false
    }
    defer { _ = close(descriptor) }
    if flock(descriptor, kind | LOCK_NB) == 0 {
        _ = flock(descriptor, LOCK_UN)
        return false
    }
    return errno == EWOULDBLOCK
}

/// A gate on which a fake seam blocks the calling thread (a synchronous wait,
/// as the exit of a process waits), until the test opens it. The wait is
/// bounded, so a failing test never hangs.
final class LocalEmbeddingBlockingGate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let arrived = Mutex(false)

    /// Marks that a thread got here, then blocks until ``open()``.
    func arriveAndWait() {
        arrived.withLock { $0 = true }
        _ = semaphore.wait(timeout: .now() + 30)
    }

    var hasArrived: Bool {
        arrived.withLock { $0 }
    }

    func open() {
        semaphore.signal()
    }
}

/// A model small enough to install as a real file in a temporary directory.
let localEmbeddingTestModel = LocalEmbeddingModel(
    id: "test-embedding",
    displayName: "Test embedding",
    repository: "Example/Test-Embedding-GGUF",
    revision: "0123456789abcdef0123456789abcdef01234567",
    fileName: "test-embedding.gguf",
    sizeBytes: 16,
    sha256: String(repeating: "0", count: 64),
    dimensions: 4
)

/// A UUID-named support directory, removed by the caller.
func makeLocalEmbeddingSupportDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("zencode-local-embedding-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.standardizedFileURL
}

/// Writes a non-executed placeholder binary and a model file of the catalog
/// size (sparse, so the 2.5 GB model costs no disk).
func installLocalEmbedding(
    _ model: LocalEmbeddingModel,
    in layout: LocalEmbeddingLayout,
    binary: Bool = true,
    modelFile: Bool = true
) throws {
    let fileManager = FileManager.default
    if binary {
        let binaryURL = layout.serverBinaryURL()
        try fileManager.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("placeholder, never executed\n".utf8).write(to: binaryURL)
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: binaryURL.path)
    }
    if modelFile {
        let modelURL = layout.modelFileURL(for: model)
        try fileManager.createDirectory(at: modelURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try requireFileCreated(fileManager.createFile(atPath: modelURL.path, contents: nil))
        let handle = try FileHandle(forWritingTo: modelURL)
        try handle.truncate(atOffset: UInt64(model.sizeBytes))
        try handle.close()
    }
}

private func requireFileCreated(_ created: Bool) throws {
    if !created {
        throw CocoaError(.fileWriteUnknown)
    }
}

/// POSIX mode bits of `url`.
func localEmbeddingPOSIXMode(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

/// The fake operating system.
final class FakeLocalEmbeddingSystem: Sendable {
    struct FakeProcess: Equatable {
        var executablePath: String
        var alive = true
        var port: Int?
        var apiKey: String?
        var modelPath: String?
        /// Answers of `/v1/models`, consumed in order; the last one repeats.
        var health: [LocalEmbeddingServerHealth]
    }

    struct State {
        var processes: [Int32: FakeProcess] = [:]
        var nextPID: Int32 = 40_000
        var nextPort = 51_000
        var keyCounter = 0
        var elapsed: Duration = .zero
        var spawnRequests: [LocalEmbeddingServerSpawnRequest] = []
        var signals: [(pid: Int32, signal: LocalEmbeddingServerSignal)] = []
        var healthChecks = 0
        /// `sleep` advances the clock (otherwise it only yields, so no
        /// deadline can expire while tasks contend).
        var sleepAdvancesClock = true
        /// Calls of `sleep` (lock polls, health polls, stop polls).
        var sleeps = 0
        /// Answers of `/v1/models` that a server spawned from now on gives.
        var spawnHealth: [LocalEmbeddingServerHealth] = [.unreachable, .loading, .ready]
        /// Calls of `pause`, the blocking wait of the exit of a process; each
        /// one advances the clock.
        var pauses = 0
        /// Runs, outside the lock of this state, before a signal takes effect: a
        /// test blocks here to hold a stop half way.
        var onSignal: (@Sendable (Int32, LocalEmbeddingServerSignal) -> Void)?
    }

    let base = ContinuousClock.now
    let startDate = Date(timeIntervalSince1970: 1_800_000_000)
    let state = Mutex(State())
    let environment: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": "/home/test",
        "TMPDIR": "/tmp/test",
        "LANG": "it_IT.UTF-8",
        "LC_ALL": "it_IT.UTF-8",
        "LC_NUMERIC": "C",
        "USER": "tester",
        "LOGNAME": "tester",
        "XDG_CONFIG_HOME": "/home/test/.config",
        "LLAMA_ARG_HOST": "0.0.0.0",
        "LLAMA_API_KEY": "leaked",
        "LLAMA_SERVER_ROUTER_PORT": "1",
        "GGML_METAL_NDEBUG": "1",
        "OPENROUTER_API_KEY": "secret",
        "DYLD_INSERT_LIBRARIES": "/tmp/inject.dylib",
        "LD_PRELOAD": "/tmp/inject.so"
    ]

    var system: LocalEmbeddingServerSystem {
        LocalEmbeddingServerSystem(
            spawn: { [self] request in spawn(request) },
            isServerProcess: { [self] pid, path in
                state.withLock { state in
                    guard let process = state.processes[pid] else { return false }
                    return process.alive && process.executablePath == path
                }
            },
            signal: { [self] pid, signal in
                let hook = state.withLock { $0.onSignal }
                hook?(pid, signal)
                state.withLock { state in
                    state.signals.append((pid, signal))
                    guard var process = state.processes[pid] else { return }
                    process.alive = false
                    state.processes[pid] = process
                }
            },
            checkHealth: { [self] endpoint, modelPath in
                health(endpoint: endpoint, modelPath: modelPath)
            },
            reserveLoopbackPort: { [self] in
                state.withLock { state in
                    defer { state.nextPort += 1 }
                    return state.nextPort
                }
            },
            makeAPIKey: { [self] in
                state.withLock { state in
                    state.keyCounter += 1
                    return "test-key-\(state.keyCounter)"
                }
            },
            environment: { [self] in environment },
            now: { [self] in base.advanced(by: state.withLock { $0.elapsed }) },
            date: { [self] in startDate.addingTimeInterval(Self.seconds(state.withLock { $0.elapsed })) },
            sleep: { [self] duration in
                try Task.checkCancellation()
                state.withLock { state in
                    state.sleeps += 1
                    if state.sleepAdvancesClock {
                        state.elapsed += duration
                    }
                }
                await Task.yield()
            },
            pause: { [self] duration in
                state.withLock { state in
                    state.pauses += 1
                    state.elapsed += duration
                }
            }
        )
    }

    /// Adds a running process that was not spawned by the launcher.
    @discardableResult
    func addProcess(pid: Int32, executablePath: String) -> Int32 {
        state.withLock { state in
            state.processes[pid] = FakeProcess(executablePath: executablePath, health: [.ready])
        }
        return pid
    }

    var spawnCount: Int {
        state.withLock { $0.spawnRequests.count }
    }

    var signals: [(pid: Int32, signal: LocalEmbeddingServerSignal)] {
        state.withLock { $0.signals }
    }

    func isAlive(_ pid: Int32) -> Bool {
        state.withLock { $0.processes[pid]?.alive == true }
    }

    private func spawn(_ request: LocalEmbeddingServerSpawnRequest) -> Int32 {
        // The key file must exist before the server reads it.
        let keyFile = Self.argument(after: "--api-key-file", in: request.arguments)
        let key = keyFile.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return state.withLock { state in
            state.spawnRequests.append(request)
            let pid = state.nextPID
            state.nextPID += 1
            state.processes[pid] = FakeProcess(
                executablePath: request.executable.path,
                port: Self.argument(after: "--port", in: request.arguments).flatMap(Int.init),
                apiKey: key,
                modelPath: Self.argument(after: "-m", in: request.arguments),
                health: state.spawnHealth
            )
            return pid
        }
    }

    private func health(endpoint: LocalEmbeddingServerEndpoint, modelPath: String) -> LocalEmbeddingServerHealth {
        state.withLock { state in
            state.healthChecks += 1
            guard let (pid, process) = state.processes.first(where: { $0.value.alive && $0.value.port == endpoint.port }) else {
                return .unreachable
            }
            guard process.apiKey == endpoint.apiKey, process.modelPath == modelPath else {
                return .unexpected
            }
            var updated = process
            let answer = updated.health.first ?? .unreachable
            if updated.health.count > 1 {
                updated.health.removeFirst()
            }
            state.processes[pid] = updated
            return answer
        }
    }

    static func argument(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
