//
//  LocalEmbeddingClientLeaseTests.swift
//  ZenCODE
//
//  The lease that stops the shared local server with its last client: real
//  `flock`s on real files, taken through separate open file descriptions (the
//  lock belongs to the open file description, so two of them conflict even in
//  one process, as two processes would), over the fake operating system for
//  the server itself. No process is started and no socket is opened.
//

import Foundation
import Synchronization
@testable import ZenCODERuntime
import Testing

@Suite
struct LocalEmbeddingClientLeaseTests {
    private struct Fixture {
        let support: URL
        let layout: LocalEmbeddingLayout
        let fake = FakeLocalEmbeddingSystem()
        let configuration = LocalEmbeddingServerConfiguration(model: localEmbeddingTestModel)

        init(install: Bool = true, createSupport: Bool = true) throws {
            if createSupport {
                support = try makeLocalEmbeddingSupportDirectory()
            } else {
                support = FileManager.default.temporaryDirectory
                    .appendingPathComponent("zencode-local-embedding-\(UUID().uuidString)", isDirectory: true)
                    .standardizedFileURL
            }
            layout = LocalEmbeddingLayout(supportDirectory: support)
            if install {
                try installLocalEmbedding(localEmbeddingTestModel, in: layout)
            }
        }

        func launcher() -> LocalEmbeddingServerLauncher {
            LocalEmbeddingServerLauncher(
                layout: layout,
                system: fake.system,
                startupTimeout: .seconds(30),
                stopTimeout: .seconds(5),
                pollInterval: .milliseconds(250),
                lockTimeout: .seconds(60),
                exitLockTimeout: .seconds(1),
                exitStopTimeout: .seconds(2),
                exitPollInterval: .milliseconds(25)
            )
        }

        /// A new lease: its own open file description, as another process has.
        func lease(files: LocalEmbeddingClientLeaseFiles? = nil) -> LocalEmbeddingClientLease {
            LocalEmbeddingClientLease(
                launcher: launcher(),
                files: files,
                acquireTimeout: .seconds(10),
                pollInterval: .milliseconds(50)
            )
        }

        func coordinator(lease: LocalEmbeddingClientLease?, isConfigured: Bool = true) -> LocalEmbeddingServerCoordinator {
            LocalEmbeddingServerCoordinator(
                launcher: launcher(),
                configuration: configuration,
                isConfigured: { isConfigured },
                failureBackoff: .seconds(30),
                lease: lease
            )
        }

        /// Starts the server as a client does, and returns its pid.
        func startServer() async throws -> Int32 {
            _ = try await launcher().ensureRunning(configuration)
            return try #require(launcher().recordedState()).pid
        }

        var signalKinds: [LocalEmbeddingServerSignal] {
            fake.signals.map { $0.signal }
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: support)
        }
    }

    /// A value a closure running on another thread fills in.
    private final class Box<Value: Sendable>: Sendable {
        private let storage: Mutex<Value>

        init(_ value: Value) {
            storage = Mutex(value)
        }

        var value: Value {
            get { storage.withLock { $0 } }
            set { storage.withLock { $0 = newValue } }
        }
    }

    /// Counts what the lease does to files and to the server, then does it.
    private final class FileAccessCounter: Sendable {
        private let names = Mutex<[String]>([])

        var accesses: [String] {
            names.withLock { $0 }
        }

        func record(_ name: String) {
            names.withLock { $0.append(name) }
        }

        func counting(_ live: LocalEmbeddingClientLeaseFiles) -> LocalEmbeddingClientLeaseFiles {
            LocalEmbeddingClientLeaseFiles(
                prepareDirectories: { [self] in
                    record("prepareDirectories")
                    try live.prepareDirectories()
                },
                open: { [self] in
                    record("open")
                    return live.open()
                },
                tryLock: { [self] descriptor, kind in
                    record("tryLock")
                    return live.tryLock(descriptor, kind)
                },
                unlock: { [self] in
                    record("unlock")
                    live.unlock($0)
                },
                close: { [self] in
                    record("close")
                    live.close($0)
                },
                isCurrent: { [self] in
                    record("isCurrent")
                    return live.isCurrent($0)
                },
                stopServer: { [self] in
                    record("stopServer")
                    return live.stopServer()
                }
            )
        }
    }

    // MARK: - Exit

    @Test
    func theOnlyClientThatLeavesStopsTheServer() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let lease = fixture.lease()
        let acquired = await lease.acquire()
        #expect(acquired)
        let pid = try await fixture.startServer()
        #expect(fixture.fake.isAlive(pid))

        #expect(lease.releaseAtExit() == .lastClient(stopped: true))

        #expect(fixture.signalKinds == [.terminate])
        #expect(fixture.fake.signals.first?.pid == pid)
        #expect(!fixture.fake.isAlive(pid))
        #expect(fixture.launcher().recordedState() == nil)
        #expect(!lease.isHeld)
        // Both locks are free again.
        #expect(!localEmbeddingClientsLockIsHeld(fixture.layout))
        #expect(!localEmbeddingServerLockIsHeld(fixture.layout))
    }

    @Test
    func theServerStaysUntilTheLastOfTwoClientsLeaves() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = fixture.lease()
        let second = fixture.lease()
        let firstAcquired = await first.acquire()
        let secondAcquired = await second.acquire()
        #expect(firstAcquired && secondAcquired)
        let pid = try await fixture.startServer()

        // The first client leaves: the second is still alive.
        #expect(first.releaseAtExit() == .othersRemain)
        #expect(fixture.fake.signals.isEmpty)
        #expect(fixture.fake.isAlive(pid))
        #expect(fixture.launcher().recordedState()?.pid == pid)
        #expect(!first.isHeld)
        #expect(second.isHeld)
        #expect(localEmbeddingClientsLockIsHeld(fixture.layout))

        // The second one was the last.
        #expect(second.releaseAtExit() == .lastClient(stopped: true))
        #expect(fixture.signalKinds == [.terminate])
        #expect(!fixture.fake.isAlive(pid))
        #expect(fixture.launcher().recordedState() == nil)
        #expect(!localEmbeddingClientsLockIsHeld(fixture.layout))
    }

    @Test
    func aClientThatArrivesWhileTheLastOneIsLeavingWaitsForTheStopAndThenStartsAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let leaving = fixture.lease()
        let acquired = await leaving.acquire()
        #expect(acquired)
        let oldPID = try await fixture.startServer()

        // The stop stays half way, with both locks held, until the test
        // lets it go.
        let gate = LocalEmbeddingBlockingGate()
        fixture.fake.state.withLock { state in
            state.onSignal = { _, signal in
                if signal == .terminate {
                    gate.arriveAndWait()
                }
            }
        }
        let outcome = Box<LocalEmbeddingClientLeaseRelease?>(nil)
        DispatchQueue.global().async {
            outcome.value = leaving.releaseAtExit()
        }
        let stopping = try await waitForLocalEmbeddingCondition { gate.hasArrived }
        #expect(stopping)
        #expect(localEmbeddingClientsLockIsExclusive(fixture.layout))
        #expect(localEmbeddingServerLockIsHeld(fixture.layout))

        // A new process embeds now: it must not start a server, nor join
        // the one that is being stopped.
        fixture.fake.state.withLock { $0.sleepAdvancesClock = false }
        let sleepsBefore = fixture.fake.state.withLock { $0.sleeps }
        let arriving = fixture.lease()
        let coordinator = fixture.coordinator(lease: arriving)
        let start = Task { try await coordinator.endpoint() }
        let polling = try await waitForLocalEmbeddingCondition {
            fixture.fake.state.withLock { $0.sleeps } >= sleepsBefore + 3
        }
        #expect(polling)
        #expect(!arriving.isHeld)
        #expect(fixture.fake.spawnCount == 1)

        // The stop ends; the new client gets the lease and starts a new server.
        gate.open()
        let endpoint = try await start.value
        let finished = try await waitForLocalEmbeddingCondition { outcome.value != nil }
        #expect(finished)
        // The hold was for that stop only.
        fixture.fake.state.withLock { $0.onSignal = nil }
        #expect(outcome.value == .lastClient(stopped: true))
        #expect(arriving.isHeld)
        #expect(fixture.fake.spawnCount == 2)
        #expect(endpoint.port == 51_001)
        #expect(!fixture.fake.isAlive(oldPID))
        let newPID = try #require(fixture.launcher().recordedState()).pid
        #expect(newPID != oldPID)
        #expect(fixture.fake.isAlive(newPID))
        // Only the old server was ever signalled.
        #expect(fixture.fake.signals.map { $0.pid } == [oldPID])

        // And when this client leaves in its turn, the new server stops.
        #expect(arriving.releaseAtExit() == .lastClient(stopped: true))
        #expect(!fixture.fake.isAlive(newPID))
    }

    @Test
    func withoutALeaseTheExitDoesNothingAndTouchesNoFile() async throws {
        let fixture = try Fixture(install: false, createSupport: false)
        defer { fixture.cleanUp() }
        let counter = FileAccessCounter()
        let lease = fixture.lease(files: counter.counting(.live(for: fixture.launcher())))

        #expect(lease.releaseAtExit() == .notHeld)
        #expect(lease.releaseAtExit() == .notHeld)
        // No open, no lock, no stat, no server lookup: the exit only looked
        // at the memory of the process.
        #expect(counter.accesses.isEmpty)
        #expect(fixture.fake.signals.isEmpty)
        let calls = fixture.fake.state.withLock { ($0.sleeps, $0.pauses, $0.healthChecks) }
        #expect(calls.0 == 0 && calls.1 == 0 && calls.2 == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.support.path))

        // The registry of the process, with leases that nobody took.
        let registry = LocalEmbeddingClientLeases(registerExitHook: {
            Issue.record("The exit hook must not be registered before a lease is held.")
        })
        let registered = registry.lease(for: fixture.launcher())
        #expect(registry.heldLeases.isEmpty)
        registry.releaseAllAtExit()
        await registry.releaseAllOnShutdown()
        #expect(!registered.isHeld)
        #expect(!FileManager.default.fileExists(atPath: fixture.support.path))
        // Only a lease the process took makes it touch files.
        let taken = await lease.acquire()
        #expect(taken)
        #expect(counter.accesses.contains("open"))
    }

    // MARK: - Short, bounded stop

    @Test
    func theStopAtExitCreatesNothingAndNeverSignalsAnotherProgram() async throws {
        let fixture = try Fixture(install: false, createSupport: false)
        defer { fixture.cleanUp() }
        #expect(!fixture.launcher().stopForExit())
        #expect(!FileManager.default.fileExists(atPath: fixture.support.path))

        // A runtime directory with no server lock: no server was ever started.
        try fixture.layout.createRuntimeDirectories()
        #expect(!fixture.launcher().stopForExit())
        #expect(!FileManager.default.fileExists(atPath: fixture.layout.lockFileURL.path))

        // A recorded pid that now runs something else is not signalled.
        let lease = fixture.lease()
        let acquired = await lease.acquire()
        #expect(acquired)
        _ = fixture.fake.addProcess(pid: 777, executablePath: "/usr/bin/other")
        try LocalEmbeddingServerFiles.writeState(
            LocalEmbeddingServerState(
                pid: 777,
                port: 51_000,
                llamaCppTag: fixture.configuration.release.tag,
                llamaCppCommit: fixture.configuration.release.commit,
                serverBinaryPath: fixture.layout.serverBinaryURL().path,
                modelID: localEmbeddingTestModel.id,
                vectorModelID: localEmbeddingTestModel.vectorModelID,
                modelPath: fixture.layout.modelFileURL(for: localEmbeddingTestModel).path,
                startedAt: Date()
            ),
            fixture.layout
        )
        let lock = try LocalEmbeddingHeldServerLock(fixture.layout)
        lock.release()
        #expect(FileManager.default.fileExists(atPath: fixture.layout.lockFileURL.path))
        #expect(lease.releaseAtExit() == .lastClient(stopped: false))
        #expect(fixture.fake.signals.isEmpty)
        #expect(fixture.fake.isAlive(777))
    }

    // MARK: - Exit during a start of this process

    @Test
    func theLastClientThatLeavesWhileItsOwnStartLoadsTheModelStopsThatServer() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // The model never finishes loading, and no deadline passes while the
        // start polls for it. The clock moves again however the test ends,
        // so a start that nothing stopped still ends at its timeout.
        fixture.fake.state.withLock { state in
            state.spawnHealth = [.unreachable, .loading]
            state.sleepAdvancesClock = false
        }
        defer { fixture.fake.state.withLock { $0.sleepAdvancesClock = true } }
        let lease = fixture.lease()
        let coordinator = fixture.coordinator(lease: lease)
        let start = Task { try await coordinator.endpoint() }

        // The start has spawned and recorded its server, and waits for the
        // model while it holds the server lock.
        let loading = try await waitForLocalEmbeddingCondition {
            fixture.fake.state.withLock { $0.healthChecks } >= 2 && fixture.launcher().recordedState() != nil
        }
        #expect(loading)
        let pid = try #require(fixture.launcher().recordedState()).pid
        #expect(lease.isHeld)
        #expect(localEmbeddingServerLockIsHeld(fixture.layout))

        // The process exits now, with the synchronous release of the
        // shutdown and of the `atexit` handler.
        #expect(lease.releaseAtExit() == .lastClient(stopped: true))
        #expect(fixture.fake.signals.map { $0.pid } == [pid])
        #expect(fixture.signalKinds == [.terminate])
        #expect(!fixture.fake.isAlive(pid))
        #expect(fixture.launcher().recordedState() == nil)

        // Only a start that the exit did not stop needs the clock to end.
        fixture.fake.state.withLock { $0.sleepAdvancesClock = true }
        let result = await start.result
        #expect(throws: LocalEmbeddingServerError.stoppedForExit) { try result.get() }
        // After the stop the start touched nothing: no second server, no
        // state written again, no other signal, and both locks are free.
        #expect(fixture.fake.spawnCount == 1)
        #expect(fixture.launcher().recordedState() == nil)
        #expect(fixture.fake.signals.count == 1)
        #expect(!localEmbeddingServerLockIsHeld(fixture.layout))
        #expect(!localEmbeddingClientsLockIsHeld(fixture.layout))

        // Nothing stale was published either: an embedding after the release
        // takes the lease again and starts a new server, without a cached
        // endpoint and without a pause for a failed start.
        fixture.fake.state.withLock { $0.spawnHealth = [.ready] }
        let endpoint = try await coordinator.endpoint()
        #expect(endpoint.port == 51_001)
        #expect(fixture.fake.spawnCount == 2)
        #expect(lease.isHeld)
        #expect(lease.releaseAtExit() == .lastClient(stopped: true))
    }

    @Test
    func aStartThatGetsTheServerLockAfterTheExitLeavesTheServerOfASuccessorAlone() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let lease = fixture.lease()
        let coordinator = fixture.coordinator(lease: lease)
        // Another process holds the server lock, and no deadline passes while
        // this start polls for it. However the test ends, the lock is let go
        // and the clock moves again, so the start always ends.
        let other = try LocalEmbeddingHeldServerLock(fixture.layout)
        defer { other.release() }
        fixture.fake.state.withLock { $0.sleepAdvancesClock = false }
        defer { fixture.fake.state.withLock { $0.sleepAdvancesClock = true } }
        let sleepsBefore = fixture.fake.state.withLock { $0.sleeps }
        let start = Task { try await coordinator.endpoint() }
        let waiting = try await waitForLocalEmbeddingCondition {
            fixture.fake.state.withLock { $0.sleeps } >= sleepsBefore + 3
        }
        #expect(waiting)
        #expect(lease.isHeld)

        // This process exits: the server lock belongs to another process, so
        // the exit waits its short bound and leaves the server to it.
        #expect(lease.releaseAtExit() == .lastClient(stopped: false))
        #expect(fixture.fake.signals.isEmpty)

        // That other process is a successor: it has recorded its own server,
        // for a model this start does not serve, before it lets go.
        let successorPID = fixture.fake.addProcess(pid: 900, executablePath: fixture.layout.serverBinaryURL().path)
        try LocalEmbeddingServerFiles.writeState(
            LocalEmbeddingServerState(
                pid: successorPID,
                port: 52_000,
                llamaCppTag: fixture.configuration.release.tag,
                llamaCppCommit: fixture.configuration.release.commit,
                serverBinaryPath: fixture.layout.serverBinaryURL().path,
                modelID: "other-model",
                vectorModelID: "other-model-vectors",
                modelPath: "/elsewhere/other-model.gguf",
                startedAt: Date()
            ),
            fixture.layout
        )
        let successorState = try #require(fixture.launcher().recordedState())
        other.release()
        fixture.fake.state.withLock { $0.sleepAdvancesClock = true }

        // The start gets the lock only after the stop of its process: it
        // neither stops nor removes the successor's server, nor starts one.
        let result = await start.result
        #expect(throws: LocalEmbeddingServerError.stoppedForExit) { try result.get() }
        #expect(fixture.fake.signals.isEmpty)
        #expect(fixture.fake.isAlive(successorPID))
        #expect(fixture.launcher().recordedState() == successorState)
        #expect(fixture.fake.spawnCount == 0)
        #expect(!localEmbeddingServerLockIsHeld(fixture.layout))
    }

    @Test
    func aClientThatLeavesWhileItsStartLoadsTheModelStopsNothingWhileAnotherClientRemains() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let leaving = fixture.lease()
        let staying = fixture.lease()
        let stayingAcquired = await staying.acquire()
        #expect(stayingAcquired)
        fixture.fake.state.withLock { state in
            state.spawnHealth = [.unreachable, .loading]
            state.sleepAdvancesClock = false
        }
        defer { fixture.fake.state.withLock { $0.sleepAdvancesClock = true } }
        let coordinator = fixture.coordinator(lease: leaving)
        let start = Task { try await coordinator.endpoint() }
        let loading = try await waitForLocalEmbeddingCondition {
            fixture.fake.state.withLock { $0.healthChecks } >= 2 && fixture.launcher().recordedState() != nil
        }
        #expect(loading)
        let pid = try #require(fixture.launcher().recordedState()).pid

        // Another client remains: nothing is stopped, and the start goes on.
        #expect(leaving.releaseAtExit() == .othersRemain)
        #expect(fixture.fake.signals.isEmpty)
        #expect(fixture.fake.isAlive(pid))
        fixture.fake.state.withLock { state in
            state.processes[pid]?.health = [.ready]
            state.sleepAdvancesClock = true
        }
        let endpoint = try await start.value
        #expect(endpoint.port == 51_000)
        #expect(fixture.launcher().recordedState()?.pid == pid)
        #expect(fixture.fake.signals.isEmpty)

        // The server stops with the last client.
        #expect(staying.releaseAtExit() == .lastClient(stopped: true))
        #expect(!fixture.fake.isAlive(pid))
    }

    // MARK: - The coordinator

    @Test
    func theCoordinatorTakesTheLeaseBeforeItStartsTheServerAndOnlyForAnInstalledModel() async throws {
        let notInstalled = try Fixture(install: false)
        defer { notInstalled.cleanUp() }
        let idle = notInstalled.lease()
        await #expect(throws: LocalEmbeddingServerError.notInstalled(modelID: localEmbeddingTestModel.id)) {
            _ = try await notInstalled.coordinator(lease: idle).endpoint()
        }
        #expect(!idle.isHeld)
        #expect(!FileManager.default.fileExists(atPath: notInstalled.layout.rootDirectory.path))

        let notConfigured = try Fixture()
        defer { notConfigured.cleanUp() }
        let unused = notConfigured.lease()
        await #expect(throws: LocalEmbeddingServerError.notConfigured(modelID: localEmbeddingTestModel.id)) {
            _ = try await notConfigured.coordinator(lease: unused, isConfigured: false).endpoint()
        }
        #expect(!unused.isHeld)
        #expect(!FileManager.default.fileExists(atPath: notConfigured.layout.runtimeDirectory.path))

        let installed = try Fixture()
        defer { installed.cleanUp() }
        let lease = installed.lease()
        let coordinator = installed.coordinator(lease: lease)
        #expect(!lease.isHeld)
        let endpoint = try await coordinator.endpoint()
        #expect(endpoint.port == 51_000)
        #expect(lease.isHeld)
        #expect(localEmbeddingClientsLockIsHeld(installed.layout))
        // The coordinator's own later calls do not take it again.
        let cached = try await coordinator.endpoint()
        #expect(cached == endpoint)
        #expect(installed.fake.spawnCount == 1)
        lease.releaseAtExit()
    }
}
