import Foundation
import ToolCore

extension DebugSession {
    // MARK: - Teardown

    /// Disconnects and makes sure no process started for this session
    /// survives. `terminateDebuggee` defaults to true for launch and false for
    /// attach. Idempotent.
    func close(terminateDebuggee: Bool?) async {
        guard !isClosed else { return }
        isClosed = true
        let launched = descriptor.mode == .launch
        let terminate = terminateDebuggee ?? launched

        // Snapshot before `disconnect`: helpers that left the adapter's process
        // group (macOS `debugserver --setsid`) are re-parented to pid 1 once
        // the adapter exits and could no longer be found.
        var victims: [Int32] = []
        if let process, process.isRunning {
            victims = ProcessTree.descendants(of: process.pid)
        }
        if launched, terminate, let debuggeePID, !victims.contains(debuggeePID), ProcessTree.isAlive(debuggeePID) {
            victims.append(debuggeePID)
        }

        if await !connection.isClosed {
            var arguments: [String: JSONValue] = [:]
            if capability("supportTerminateDebuggee") { arguments["terminateDebuggee"] = .bool(terminate) }
            _ = try? await connection.request("disconnect", .object(arguments), timeout: 3)
        }
        await connection.close()

        if let process {
            _ = await process.waitForExit(timeout: 2)
            if launched, !terminate {
                // The caller asked to leave a launched program alive: only the adapter itself goes.
                if process.isRunning { ProcessTree.terminate(group: nil, pids: [process.pid], graceSeconds: 1) }
            } else {
                let pids = (process.isRunning ? [process.pid] : []) + victims.filter(ProcessTree.isAlive)
                ProcessTree.terminate(group: process.pid, pids: pids, graceSeconds: 1.5)
            }
            watchdog?.unregister(process.pid)
        } else if launched, terminate, !victims.isEmpty {
            ProcessTree.terminate(group: nil, pids: victims, graceSeconds: 1.5)
        }

        if !isEnded {
            endNote = endNote ?? "the session was closed"
            status = .ended(exitCode: exitCode)
        }
        bump()
    }
}
