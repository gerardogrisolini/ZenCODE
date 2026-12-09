import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Last line of defence against orphans. The feature process can be killed
/// with SIGKILL by the host (request timeout, session teardown), which skips
/// every cleanup path. A watchdog child (`debug-tools --watchdog`, in its own
/// process group) holds the read end of a pipe; when the feature dies for any
/// reason the pipe reaches end of file and the watchdog terminates every
/// registered adapter tree.
enum WatchdogProtocol {
    static func line(add pid: Int32) -> String { "add \(pid)\n" }
    static func line(remove pid: Int32) -> String { "remove \(pid)\n" }

    /// Reads registrations from `descriptor` until end of file, then
    /// terminates the registered trees. Returns the pids it acted on.
    ///
    /// Descendants are snapshotted every `refreshSeconds` while the feature
    /// is alive: helpers such as macOS `debugserver --setsid` leave the
    /// adapter's process group and are re-parented to pid 1 the moment the
    /// adapter exits, so a snapshot taken only at end of file can miss them.
    @discardableResult
    static func serve(descriptor: Int32, graceSeconds: Double = 2, refreshSeconds: Double = 2) -> [Int32] {
        var registered: Set<Int32> = []
        var known: [Int32: Set<Int32>] = [:]
        var pendingText = ""
        var buffer = [UInt8](repeating: 0, count: 4096)

        func refresh() {
            guard !registered.isEmpty else { return }
            let table = ProcessTree.parentTable()
            for root in registered where ProcessTree.isAlive(root) {
                known[root] = Set(ProcessTree.descendants(of: root, in: table))
            }
        }

        reading: while true {
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pollDescriptor, 1, Int32(refreshSeconds * 1000))
            if ready == 0 {
                refresh()
                continue
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                pendingText += String(decoding: buffer[0 ..< count], as: UTF8.self)
                while let newline = pendingText.firstIndex(of: "\n") {
                    let line = pendingText[pendingText.startIndex ..< newline]
                    pendingText.removeSubrange(pendingText.startIndex ... newline)
                    let parts = line.split(separator: " ")
                    guard parts.count == 2, let pid = Int32(parts[1]), pid > 1 else { continue }
                    if parts[0] == "add" { registered.insert(pid) }
                    if parts[0] == "remove" {
                        registered.remove(pid)
                        known[pid] = nil
                    }
                }
                refresh()
            } else if count == -1, errno == EINTR || errno == EAGAIN {
                continue reading
            } else {
                break
            }
        }
        let roots = registered.sorted()
        guard !roots.isEmpty else { return [] }
        refresh()
        // The adapters lost their stdin with the feature: well-behaved ones
        // are exiting on their own right now. Give them a moment, then sweep.
        usleep(300_000)
        for root in roots {
            let descendants = (known[root] ?? []).filter(ProcessTree.isAlive).sorted()
            ProcessTree.terminate(group: root, pids: [root] + descendants, graceSeconds: graceSeconds)
        }
        return roots
    }

    /// Entry point of the `--watchdog` process.
    static func runProcess() -> Never {
        for name in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGQUIT] { signal(name, SIG_IGN) }
        serve(descriptor: 0)
        exit(0)
    }
}

/// Feature-side handle to the watchdog process.
final class Watchdog: Sendable {
    static let argument = "--watchdog"
    static let shared = Watchdog()

    /// The watchdog's stdin pipe is the liveness signal: the write end stays
    /// open for the lifetime of this process and is never closed on purpose.
    private let process = Mutex<SpawnedProcess?>(nil)
    private let started = Mutex(false)

    /// Starts the watchdog once. Only the persistent service calls this.
    func start(executablePath: String) {
        let alreadyStarted = started.withLock { value -> Bool in
            let previous = value
            value = true
            return previous
        }
        guard !alreadyStarted else { return }
        let spawned = try? ProcessSpawner.spawn(executable: executablePath, arguments: [Self.argument], environment: [:])
        process.withLock { $0 = spawned }
    }

    var isActive: Bool { process.withLock { $0?.isRunning ?? false } }

    func register(_ pid: Int32) {
        process.withLock { try? $0?.write(Data(WatchdogProtocol.line(add: pid).utf8)) }
    }

    func unregister(_ pid: Int32) {
        process.withLock { try? $0?.write(Data(WatchdogProtocol.line(remove: pid).utf8)) }
    }
}
