import Foundation
import Testing
import ToolCore
@testable import DebugTools
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func collect(_ stream: AsyncStream<Data>) async -> String {
    var data = Data()
    for await chunk in stream { data.append(chunk) }
    return String(decoding: data, as: UTF8.self)
}

private let perlPath = "/usr/bin/perl"
private let hasPerl = FileManager.default.isExecutableFile(atPath: perlPath)

/// A parent whose child calls `setsid`, like macOS `debugserver --setsid`:
/// the child leaves the parent's process group and session.
private let setsidTree = [
    "-e", "use POSIX; my $pid = fork(); if ($pid == 0) { POSIX::setsid(); exec('/bin/sleep', '300'); } sleep 300;"
]

/// Real child processes: spawning, process groups, tree termination, watchdog.
@Suite
struct ProcessCleanupTests {
    @Test(.timeLimit(.minutes(1)))
    func spawnConnectsPipesAndReportsTheExitCode() async throws {
        let process = try ProcessSpawner.spawn(
            executable: "/bin/sh", arguments: ["-c", "read line; echo \"got:$line\"; echo oops >&2; exit 7"], environment: [:]
        )
        try process.write(Data("hello\n".utf8))
        async let output = collect(process.stdout)
        async let errors = collect(process.stderr)
        #expect(await output == "got:hello\n")
        #expect(await errors == "oops\n")
        #expect(await process.waitForExit(timeout: 10) == 7)
        #expect(!process.isRunning)
        #expect(!ProcessTree.isAlive(process.pid))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSignalledChildReportsItsSignalAndAMissingExecutableFails() async throws {
        let process = try ProcessSpawner.spawn(executable: "/bin/sleep", arguments: ["300"], environment: [:])
        _ = kill(process.pid, SIGKILL)
        #expect(await process.waitForExit(timeout: 10) == 128 + SIGKILL)
        #expect(throws: DebugToolsError.self) {
            _ = try ProcessSpawner.spawn(executable: "/nonexistent/\(UUID().uuidString)", arguments: [], environment: [:])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theChildLeadsItsOwnSessionAndGroupAndRunsInTheWorkingDirectory() async throws {
        let directory = try Fixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let process = try ProcessSpawner.spawn(
            executable: "/bin/sh", arguments: ["-c", "pwd; exec sleep 300"], environment: [:], workingDirectory: directory.path
        )
        #expect(getpgid(process.pid) == process.pid)
        #expect(getpgid(process.pid) != getpgrp())
        // A session of its own: no controlling terminal, so no job-control stops.
        #expect(getsid(process.pid) == process.pid)
        #expect(getsid(process.pid) != getsid(0))
        var iterator = process.stdout.makeAsyncIterator()
        let first = await iterator.next().map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(URL(fileURLWithPath: first.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path
            == directory.resolvingSymlinksInPath().path)
        ProcessTree.terminate(group: process.pid, pids: [process.pid], graceSeconds: 2)
        #expect(await process.waitForExit(timeout: 10) != nil)
        #expect(!ProcessTree.isAlive(process.pid))
    }

    /// The child starts with an empty signal mask and default dispositions,
    /// whatever the spawning thread had: on Linux that thread is a libdispatch
    /// worker with signals blocked, and a debugger that inherits a blocked
    /// SIGCHLD never sees its inferior stop (observed with gdb).
    @Test(.timeLimit(.minutes(1)), arguments: [("TERM", SIGTERM), ("PIPE", SIGPIPE), ("INT", SIGINT), ("USR1", SIGUSR1)])
    func theChildDoesNotInheritBlockedOrIgnoredSignals(name: String, signal: Int32) async throws {
        ProcessIO.ignoreSIGPIPE()
        let process = try ProcessSpawner.spawn(
            executable: "/bin/sh", arguments: ["-c", "kill -\(name) $$; sleep 0.2; echo survived"], environment: [:]
        )
        let output = await collect(process.stdout)
        #expect(output.isEmpty, "the signal was blocked or ignored: \(output)")
        #expect(await process.waitForExit(timeout: 10) == 128 + signal)
    }

    @Test(.timeLimit(.minutes(1)))
    func closingStdinIsSeenByTheChildBecauseNoOtherProcessHoldsThePipe() async throws {
        // A second child spawned in between must not inherit the first child's pipe.
        let cat = try ProcessSpawner.spawn(executable: "/bin/cat", arguments: [], environment: [:])
        let other = try ProcessSpawner.spawn(executable: "/bin/sleep", arguments: ["300"], environment: [:])
        defer { ProcessTree.terminate(group: other.pid, pids: [other.pid], graceSeconds: 1) }
        cat.closeStdin()
        #expect(await cat.waitForExit(timeout: 10) == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func terminatingATreeKillsDescendantsAndEscalatesToKill() async throws {
        let process = try ProcessSpawner.spawn(
            executable: "/bin/sh", arguments: ["-c", "trap '' TERM; sleep 300 & sleep 300 & wait"], environment: [:]
        )
        #expect(await eventually { ProcessTree.descendants(of: process.pid).count == 2 })
        let descendants = ProcessTree.descendants(of: process.pid)
        let started = Date()
        ProcessTree.terminate(group: process.pid, pids: [process.pid] + descendants, graceSeconds: 0.5)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(await process.waitForExit(timeout: 10) == 128 + SIGKILL)
        #expect(await eventually { !descendants.contains(where: ProcessTree.isAlive) })
    }

    @Test(.enabled(if: hasPerl, "needs /usr/bin/perl to create a child that calls setsid"), .timeLimit(.minutes(1)))
    func aDescendantThatLeftTheProcessGroupIsFoundAndKilled() async throws {
        let process = try ProcessSpawner.spawn(executable: perlPath, arguments: setsidTree, environment: [:])
        #expect(await eventually {
            ProcessTree.descendants(of: process.pid).contains { getpgid($0) != process.pid && getpgid($0) > 0 }
        })
        let descendants = ProcessTree.descendants(of: process.pid)
        // Signalling only the group would miss it: that is the orphan case.
        ProcessTree.terminate(group: process.pid, pids: [], graceSeconds: 0.5)
        #expect(await process.waitForExit(timeout: 10) != nil)
        #expect(descendants.contains(where: ProcessTree.isAlive))
        ProcessTree.terminate(group: nil, pids: descendants, graceSeconds: 1)
        #expect(await eventually { !descendants.contains(where: ProcessTree.isAlive) })
    }

    @Test
    func terminateNeverSignalsTheCallersOwnGroupOrProcess() {
        ProcessTree.terminate(group: getpgrp(), pids: [getpid(), 0, 1, -1], graceSeconds: 0)
        ProcessTree.terminate(group: 1, pids: [], graceSeconds: 0)
        #expect(ProcessTree.isAlive(getpid()))
        #expect(!ProcessTree.isAlive(0))
        #expect(!ProcessTree.isAlive(-5))
    }

    // MARK: - Watchdog

    private func runWatchdog(_ body: (_ write: (String) -> Void) async -> Void) async throws -> [Int32] {
        let pipe = try ProcessIO.makePipe()
        let result = WatchdogResult()
        let thread = Thread {
            result.set(WatchdogProtocol.serve(descriptor: pipe.read, graceSeconds: 1, refreshSeconds: 0.1))
        }
        thread.start()
        await body { line in try? ProcessIO.writeAll(pipe.write, Data(line.utf8)) }
        // The feature process dying is seen by the watchdog as end of file.
        ProcessIO.closeDescriptor(pipe.write)
        #expect(await eventually(timeout: 20) { result.value != nil })
        ProcessIO.closeDescriptor(pipe.read)
        return result.value ?? []
    }

    private final class WatchdogResult: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int32]?
        var value: [Int32]? { lock.withLock { stored } }
        func set(_ value: [Int32]) { lock.withLock { stored = value } }
    }

    @Test(.timeLimit(.minutes(1)))
    func theWatchdogKillsRegisteredTreesWhenTheFeatureDies() async throws {
        let process = try ProcessSpawner.spawn(
            executable: "/bin/sh", arguments: ["-c", "sleep 300 & sleep 300 & wait"], environment: [:]
        )
        #expect(await eventually { ProcessTree.descendants(of: process.pid).count == 2 })
        let descendants = ProcessTree.descendants(of: process.pid)
        let roots = try await runWatchdog { write in
            write(WatchdogProtocol.line(add: process.pid))
            try? await Task.sleep(for: .milliseconds(400))
        }
        #expect(roots == [process.pid])
        #expect(await process.waitForExit(timeout: 10) != nil)
        #expect(await eventually { !descendants.contains(where: ProcessTree.isAlive) })
    }

    @Test(.timeLimit(.minutes(1)))
    func theWatchdogLeavesUnregisteredProcessesAlone() async throws {
        let process = try ProcessSpawner.spawn(executable: "/bin/sleep", arguments: ["300"], environment: [:])
        defer { ProcessTree.terminate(group: process.pid, pids: [process.pid], graceSeconds: 1) }
        let roots = try await runWatchdog { write in
            write(WatchdogProtocol.line(add: process.pid))
            write("garbage\nadd notanumber\nadd 1\n")
            write(WatchdogProtocol.line(remove: process.pid))
        }
        #expect(roots.isEmpty)
        #expect(ProcessTree.isAlive(process.pid))
    }

    /// The macOS orphan case: the adapter exits at once when the feature dies,
    /// and its `setsid` helper is re-parented to pid 1 before the final sweep.
    @Test(.enabled(if: hasPerl, "needs /usr/bin/perl to create a child that calls setsid"), .timeLimit(.minutes(1)))
    func theWatchdogRemembersHelpersThatLeftTheGroupEvenAfterTheAdapterExited() async throws {
        let process = try ProcessSpawner.spawn(executable: perlPath, arguments: setsidTree, environment: [:])
        #expect(await eventually { !ProcessTree.descendants(of: process.pid).isEmpty })
        let descendants = ProcessTree.descendants(of: process.pid)
        let roots = try await runWatchdog { write in
            write(WatchdogProtocol.line(add: process.pid))
            try? await Task.sleep(for: .milliseconds(600))
            _ = kill(process.pid, SIGKILL)
            _ = await process.waitForExit(timeout: 10)
        }
        #expect(roots == [process.pid])
        #expect(await eventually { !descendants.contains(where: ProcessTree.isAlive) })
    }

    // MARK: - Transports and live launcher

    @Test(.timeLimit(.minutes(1)))
    func theStdioTransportCarriesFramesBothWays() async throws {
        let process = try ProcessSpawner.spawn(executable: "/bin/cat", arguments: [], environment: [:])
        let transport = StdioDAPTransport(process: process)
        let message = Fixture.json(#"{"seq":1,"type":"event","event":"echo","body":{"text":"ciao è"}}"#)
        try transport.send(try DAPFraming.encode(message))
        var parser = DAPFraming.Parser()
        var received: [JSONValue] = []
        for await chunk in transport.incoming {
            received += try parser.append(chunk)
            if !received.isEmpty { break }
        }
        #expect(received == [message])
        transport.close()
        #expect(await process.waitForExit(timeout: 10) == 0)
        #expect(throws: (any Error).self) { try transport.send(Data("x".utf8)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func theTCPTransportTalksToALoopbackListener() async throws {
        let listener = try LoopbackEchoServer()
        defer { listener.stop() }
        let transport = try await TCPDAPTransport.dial(host: "127.0.0.1", port: listener.port, timeout: 5)
        let message = Fixture.json(#"{"seq":1,"type":"event","event":"echo"}"#)
        try transport.send(try DAPFraming.encode(message))
        var parser = DAPFraming.Parser()
        var received: [JSONValue] = []
        for await chunk in transport.incoming {
            received += try parser.append(chunk)
            if !received.isEmpty { break }
        }
        #expect(received == [message])
        transport.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func dialingAClosedLoopbackPortFailsWithinTheTimeout() async throws {
        let port = try LoopbackPolicy.freePort()
        let started = Date()
        let message = await errorMessage { try await TCPDAPTransport.dial(host: "127.0.0.1", port: port, timeout: 0.3) }
        #expect(message?.contains("unable to connect to the adapter on 127.0.0.1 port \(port)") == true)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// A real child that never speaks DAP: the start fails within its budget
    /// and the child is gone afterwards.
    @Test(.timeLimit(.minutes(1)))
    func aFailedStartLeavesNoAdapterProcessBehind() async throws {
        let pids = PIDRecorder()
        let manager = DebugSessionManager(launcher: { adapter, environment, directory in
            let launch = try await LiveAdapterLauncher.launch(adapter, environment, directory)
            if let pid = launch.process?.pid { pids.append(pid) }
            return launch
        }, watchdog: nil)
        let message = await errorMessage {
            try await manager.start(StartRequest(
                adapter: ResolvedAdapter(kind: .custom, executable: "/bin/sh", arguments: ["-c", "sleep 300 & exec sleep 300"], transport: .stdio, version: nil),
                mode: .launch, program: nil, arguments: [:], breakpoints: BreakpointRequest(),
                environment: [:], workingDirectory: FileManager.default.temporaryDirectory.path
            ), budgetSeconds: 0.5)
        }
        #expect(message?.contains("did not answer initialize") == true)
        let pid = try #require(pids.values.first)
        #expect(await eventually { !ProcessTree.isAlive(pid) && ProcessTree.descendants(of: pid).isEmpty })
        #expect(await manager.all().isEmpty)
    }

    private final class PIDRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int32] = []
        var values: [Int32] { lock.withLock { stored } }
        func append(_ pid: Int32) { lock.withLock { stored.append(pid) } }
    }
}

/// Echo server on 127.0.0.1 for the TCP transport test; no external network.
final class LoopbackEchoServer: @unchecked Sendable {
    let port: Int
    private let descriptor: Int32

    init() throws {
        #if canImport(Darwin)
        let streamType = SOCK_STREAM
        #else
        let streamType = Int32(SOCK_STREAM.rawValue)
        #endif
        let socketDescriptor = socket(AF_INET, streamType, 0)
        guard socketDescriptor >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketDescriptor, $0, length) }
        }
        guard bound == 0, listen(socketDescriptor, 1) == 0 else { throw POSIXError(.EADDRINUSE) }
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketDescriptor, $0, &length) }
        }
        descriptor = socketDescriptor
        port = Int(UInt16(bigEndian: address.sin_port))
        let listening = descriptor
        Thread.detachNewThread {
            let client = accept(listening, nil, nil)
            guard client >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress, $0.count, 0) }
                guard count > 0 else { break }
                _ = buffer.withUnsafeBytes { send(client, $0.baseAddress, count, 0) }
            }
            _ = close(client)
        }
    }

    func stop() {
        _ = shutdown(descriptor, Int32(SHUT_RDWR))
        _ = close(descriptor)
    }
}
