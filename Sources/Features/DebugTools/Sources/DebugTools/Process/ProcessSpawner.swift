import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A child started with `posix_spawn` in its own session and process group, so
/// the whole adapter tree can be signalled without touching the feature's own
/// group and without sharing its terminal.
final class SpawnedProcess: Sendable {
    let pid: Int32
    let stdout: AsyncStream<Data>
    let stderr: AsyncStream<Data>
    private let stdinDescriptor: Mutex<Int32?>
    private let exitStatus = Mutex<Int32?>(nil)

    fileprivate init(pid: Int32, stdinFD: Int32, stdoutFD: Int32, stderrFD: Int32) {
        self.pid = pid
        self.stdinDescriptor = Mutex(stdinFD)
        self.stdout = Self.stream(reading: stdoutFD)
        self.stderr = Self.stream(reading: stderrFD)
        let processID = pid
        Thread.detachNewThread { [weak self] in
            var status: Int32 = 0
            while waitpid(processID, &status, 0) == -1 && errno == EINTR {}
            let code = SpawnedProcess.exitCode(fromWaitStatus: status)
            self?.exitStatus.withLock { $0 = code }
        }
    }

    var exitCode: Int32? { exitStatus.withLock { $0 } }

    /// False once the child was reaped; a reaped pid is never signalled again.
    var isRunning: Bool { exitCode == nil }

    func write(_ data: Data) throws {
        try stdinDescriptor.withLock { descriptor in
            guard let descriptor else { throw POSIXError(.EPIPE) }
            try ProcessIO.writeAll(descriptor, data)
        }
    }

    func closeStdin() {
        stdinDescriptor.withLock { descriptor in
            if let open = descriptor {
                _ = close(open)
                descriptor = nil
            }
        }
    }

    func waitForExit(timeout: Double) async -> Int32? {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        while ContinuousClock.now < deadline {
            if let code = exitCode { return code }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return exitCode
    }

    static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        let signal = status & 0x7F
        if signal == 0 { return (status >> 8) & 0xFF }
        return 128 + signal
    }

    private static func stream(reading descriptor: Int32) -> AsyncStream<Data> {
        AsyncStream<Data>(bufferingPolicy: .unbounded) { continuation in
            Thread.detachNewThread {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                    if count > 0 {
                        continuation.yield(Data(buffer[0 ..< count]))
                    } else if count == -1, errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                _ = close(descriptor)
                continuation.finish()
            }
        }
    }
}

enum ProcessIO {
    static func writeAll(_ descriptor: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written == -1, errno == EINTR || errno == EAGAIN {
                    if errno == EAGAIN { usleep(2_000) }
                    continue
                } else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }

    static func setCloseOnExec(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFD)
        if flags >= 0 { _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) }
    }

    /// A pipe whose ends are not inherited by unrelated children.
    static func makePipe() throws -> (read: Int32, write: Int32) {
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        setCloseOnExec(descriptors[0])
        setCloseOnExec(descriptors[1])
        return (descriptors[0], descriptors[1])
    }

    static func closeDescriptor(_ descriptor: Int32) {
        _ = close(descriptor)
    }

    static func ignoreSIGPIPE() {
        signal(SIGPIPE, SIG_IGN)
    }
}

enum ProcessSpawner {
    /// Spawns `executable` with pipes on stdin, stdout, and stderr. The child
    /// leads a new session and process group and inherits no other descriptor.
    static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String? = nil
    ) throws -> SpawnedProcess {
        ProcessIO.ignoreSIGPIPE()
        let input = try ProcessIO.makePipe()
        let output = try ProcessIO.makePipe()
        let error = try ProcessIO.makePipe()
        let childEnds: [Int32] = [input.read, output.write, error.write]
        let parentEnds: [Int32] = [input.write, output.read, error.read]
        defer { for descriptor in childEnds { _ = close(descriptor) } }

        #if canImport(Darwin)
        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var fileActions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&fileActions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&fileActions, input.read, 0)
        posix_spawn_file_actions_adddup2(&fileActions, output.write, 1)
        posix_spawn_file_actions_adddup2(&fileActions, error.write, 2)
        if let workingDirectory {
            #if canImport(Darwin)
            posix_spawn_file_actions_addchdir(&fileActions, workingDirectory)
            #else
            posix_spawn_file_actions_addchdir_np(&fileActions, workingDirectory)
            #endif
        }
        // A new session, not just a new process group: the child has no
        // controlling terminal, so a debugger that hands the terminal to its
        // inferior (gdb) is not suspended by job control (SIGTTOU) for being
        // in a background group, and terminal signals never reach it. The
        // session leader also leads a process group of its own.
        #if canImport(Darwin)
        var flags = Int32(POSIX_SPAWN_SETSID) | Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #else
        var flags: Int32 = 0x80 // POSIX_SPAWN_SETSID (glibc 2.26+, musl)
        #endif
        // The child must not inherit this thread's signal state. On Linux the
        // spawning thread is a libdispatch worker with nearly every signal
        // blocked; a debugger started with SIGCHLD blocked never notices its
        // inferior's events. SIGPIPE, ignored here, goes back to the default.
        var noSignals = sigset_t()
        var allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        flags |= Int32(POSIX_SPAWN_SETSIGMASK) | Int32(POSIX_SPAWN_SETSIGDEF)
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &fileActions, &attributes, argv, envp)
        guard result == 0 else {
            for descriptor in parentEnds { _ = close(descriptor) }
            throw DebugToolsError.transport(
                "unable to start \(executable): \(String(cString: strerror(result)))"
            )
        }
        return SpawnedProcess(pid: pid, stdinFD: input.write, stdoutFD: output.read, stderrFD: error.read)
    }
}

/// Process-table queries and tree termination, independent of Foundation's `Process`.
enum ProcessTree {
    static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return !isZombie(pid) }
        return errno == EPERM
    }

    /// pid → parent pid for every visible process.
    static func parentTable() -> [Int32: Int32] {
        var table: [Int32: Int32] = [:]
        #if os(Linux)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return table }
        for entry in entries {
            guard let pid = Int32(entry), let fields = statFields(pid), fields.count > 1, let parent = Int32(fields[1])
            else { continue }
            table[pid] = parent
        }
        #else
        for line in psOutput(["-axo", "pid=,ppid="]).split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let pid = Int32(parts[0]), let parent = Int32(parts[1]) else { continue }
            table[pid] = parent
        }
        #endif
        return table
    }

    static func descendants(of root: Int32, in table: [Int32: Int32]? = nil) -> [Int32] {
        let table = table ?? parentTable()
        var children: [Int32: [Int32]] = [:]
        for (pid, parent) in table { children[parent, default: []].append(pid) }
        var result: [Int32] = []
        var pending = [root]
        var seen: Set<Int32> = [root]
        while let current = pending.popLast() {
            for child in children[current] ?? [] where seen.insert(child).inserted {
                result.append(child)
                pending.append(child)
            }
        }
        return result
    }

    /// TERM to the process group and every listed pid, a grace period, then KILL
    /// for whatever is still alive. Never signals the caller's own group.
    static func terminate(group: Int32?, pids: [Int32], graceSeconds: Double) {
        let ownGroup = getpgrp()
        let safeGroup = group.flatMap { $0 > 1 && $0 != ownGroup ? $0 : nil }
        let targets = pids.filter { $0 > 1 && $0 != getpid() }
        if let safeGroup { _ = kill(-safeGroup, SIGTERM) }
        for pid in targets { _ = kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(graceSeconds)
        while Date() < deadline {
            let groupAlive = safeGroup.map { kill(-$0, 0) == 0 } ?? false
            if !groupAlive, !targets.contains(where: isAlive) { return }
            usleep(20_000)
        }
        if let safeGroup { _ = kill(-safeGroup, SIGKILL) }
        for pid in targets where isAlive(pid) { _ = kill(pid, SIGKILL) }
    }

    private static func isZombie(_ pid: Int32) -> Bool {
        #if os(Linux)
        return statFields(pid)?.first == "Z"
        #else
        return psOutput(["-o", "stat=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Z")
        #endif
    }

    #if os(Linux)
    /// Fields of `/proc/<pid>/stat` after the parenthesised command name: state, ppid, …
    private static func statFields(_ pid: Int32) -> [Substring]? {
        guard let text = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let close = text.lastIndex(of: ")")
        else { return nil }
        return text[text.index(after: close)...].split(whereSeparator: \.isWhitespace)
    }
    #else
    private static func psOutput(_ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
    #endif
}
