import Foundation
import Synchronization

#if os(Linux)
import Glibc
#endif

/// Reports a `Process` exit exactly once without relying solely on Foundation's
/// termination callback.
///
/// `swift-corelibs-foundation` services process exits on a shared run-loop
/// thread. On Linux, one long-running child can keep that thread inside
/// `waitpid(pid, 0)` and delay every later `terminationHandler`. The Linux
/// fallback below polls this monitor's own child with `waitpid(pid, WNOHANG)`,
/// preserving asynchronous progress even while Foundation's manager is parked.
public final class FeatureProcessExitMonitor: Sendable {
    public typealias Completion = @Sendable (_ exitCode: Int32) -> Void

    /// How a process ended, as far as the platform tells.
    package enum Exit: Equatable, Sendable {
        case exited(code: Int32)
        /// Terminated by the signal with this number.
        case signaled(Int32)
        case unknown

        /// The one number ``Completion`` receives: the exit code, or the number
        /// of the signal, or -1.
        package var status: Int32 {
            switch self {
            case let .exited(code): code
            case let .signaled(signal): signal
            case .unknown: -1
            }
        }
    }

    private struct State: Sendable {
        var exit: Exit?
        var didStart = false
        var didDeliver = false
    }

    private let state = Mutex(State())
    private let completion: @Sendable (Exit) -> Void

    public init(completion: @escaping Completion) {
        self.completion = { completion($0.status) }
    }

    /// A monitor whose completion tells an exit code from a signal.
    package init(onExit completion: @escaping @Sendable (Exit) -> Void) {
        self.completion = completion
    }

    /// Installs the ordinary Foundation completion path. Call before
    /// `Process.run()` so a very short-lived child cannot finish unobserved.
    public func install(on process: Process) {
        process.terminationHandler = { [self] process in
            let status = process.terminationStatus
            complete(process.terminationReason == .uncaughtSignal ? .signaled(status) : .exited(code: status))
        }
    }

    /// Activates delivery after the owner has published all state associated
    /// with the launched process. A result received between `run()` and this
    /// call is retained and delivered here rather than being lost.
    public func startMonitoring(processID: Int32) {
        let action = state.withLock { state -> (exit: Exit?, shouldMonitor: Bool) in
            guard !state.didStart else {
                return (nil, false)
            }
            state.didStart = true
            if let exit = state.exit {
                state.didDeliver = true
                return (exit, false)
            }
            return (nil, true)
        }

        if let exit = action.exit {
            completion(exit)
            return
        }

        #if os(Linux)
        if action.shouldMonitor, processID > 0 {
            Task.detached(name: "Feature process Linux exit monitor", priority: .utility) { [self] in
                await monitorLinuxProcess(processID)
            }
        }
        #else
        _ = action.shouldMonitor
        _ = processID
        #endif
    }

    private func complete(_ exit: Exit) {
        let shouldDeliver = state.withLock { state -> Bool in
            guard state.exit == nil else {
                return false
            }
            state.exit = exit
            guard state.didStart, !state.didDeliver else {
                return false
            }
            state.didDeliver = true
            return true
        }
        if shouldDeliver {
            completion(exit)
        }
    }

    #if os(Linux)
    private func monitorLinuxProcess(_ processID: Int32) async {
        while state.withLock({ $0.exit == nil }) {
            var status: Int32 = 0
            let result = waitpid(processID, &status, WNOHANG)

            if result == processID {
                complete(Self.exit(fromWaitStatus: status))
                return
            }

            if result == -1 {
                let waitError = errno
                if waitError == EINTR {
                    continue
                }
                if waitError == ECHILD {
                    // Foundation won the waitpid race. Its handler runs directly
                    // after recording the status; allow that normal path a short
                    // bounded window to publish the exact exit code.
                    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                    while ContinuousClock.now < deadline,
                          state.withLock({ $0.exit == nil }) {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    if state.withLock({ $0.exit == nil }) {
                        complete(.unknown)
                    }
                } else {
                    complete(.unknown)
                }
                return
            }

            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func exit(fromWaitStatus status: Int32) -> Exit {
        let lowBits = status & 0x7f
        if lowBits == 0 {
            return .exited(code: (status >> 8) & 0xff)
        }
        if lowBits != 0x7f {
            return .signaled(lowBits)
        }
        return .unknown
    }
    #endif
}
