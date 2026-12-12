//
//  DirectExecJobRuntime.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Background job lifecycle for `local.exec` with background=true and the
//  `exec.job` management tool (poll/kill/list).
//

import FeatureKit
import Foundation
import Synchronization
import ToolCore

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

public enum DirectExecJobError: LocalizedError {
    case unsupportedPlatform
    case tooManyJobs(limit: Int)
    case jobNotFound(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "Background jobs are not supported on this platform."
        case let .tooManyJobs(limit):
            return "Too many running background jobs (limit \(limit)). Kill one with exec.job {\"action\":\"kill\",\"id\":\"...\"} or wait for a job to finish."
        case let .jobNotFound(identifier):
            return "No background job matched '\(identifier)'. Use exec.job {\"action\":\"list\"} to see known jobs."
        case let .launchFailed(message):
            return "Failed to start background job: \(message)"
        }
    }
}

#if os(macOS) || os(Linux)
/// Serializes readability callbacks with the final pipe drain. Once `finish()`
/// returns, every byte already written by the exited process is in the transcript.
///
/// Internal (not private) only so tests can observe `diagnostics`.
final class DirectExecJobOutputReader: Sendable {
    /// Observable reader state, for tests: a regression where an exhausted pipe
    /// keeps invoking the handler shows up as an ever-growing `callbackCount`.
    struct Diagnostics: Equatable, Sendable {
        /// Readability callbacks delivered, including ones ignored after `finish()`.
        var callbackCount = 0
        /// True once `read` returned 0: every write end is closed, so no byte can
        /// arrive anymore and the readability handler has been removed.
        var hasReachedEndOfFile = false
    }

    /// What a non-blocking drain found when it stopped reading.
    private enum DrainOutcome {
        /// `read` returned 0: all write ends are closed.
        case endOfFile
        /// `read` failed for a reason other than EINTR, EAGAIN or EWOULDBLOCK
        /// (EBADF, EIO, ...): such a failure persists, so no byte will ever be
        /// read from this descriptor again.
        case readFailed
        /// `read` would block: the pipe is empty for now, more may come.
        case noMoreDataForNow
    }

    private struct State {
        var isFinishing = false
        /// True once the readability handler has been removed because the pipe
        /// reached EOF or `read` failed for good: later callbacks, still queued
        /// on the monitor queue, are ignored.
        var isDetached = false
        var diagnostics = Diagnostics()
    }

    private static let readChunkSize = 65_536

    private let state = Mutex(State())
    private let handle: FileHandle
    private let transcript: DirectExecJobTranscript

    init(handle: FileHandle, transcript: DirectExecJobTranscript) {
        self.handle = handle
        self.transcript = transcript

        let descriptor = handle.fileDescriptor
        let currentFlags = fcntl(descriptor, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(descriptor, F_SETFL, currentFlags | O_NONBLOCK)
        }
    }

    /// Releases the descriptor of a reader that already finished. Called on the
    /// runtime actor when the job record is dropped, never from `deinit`: the
    /// last release can happen on the handle's own queue, where closing traps.
    /// On Linux Foundation keeps a launched `Process`, and the pipes it
    /// references, alive unless `waitUntilExit()` ran, so the descriptor would
    /// otherwise stay open for the life of the process.
    func close() {
        try? handle.close()
    }

    /// Snapshot of the callback counter and EOF flag, taken under the reader lock.
    var diagnostics: Diagnostics {
        state.withLock { $0.diagnostics }
    }

    func start() {
        handle.readabilityHandler = { [self] _ in
            state.withLock { state in
                state.diagnostics.callbackCount += 1
                guard !state.isFinishing, !state.isDetached else { return }
                let outcome = drainAvailableBytes()
                guard outcome != .noMoreDataForNow else { return }
                // A pipe at EOF stays readable forever, and so does a descriptor
                // whose `read` keeps failing (EBADF, EIO): Foundation would keep
                // re-invoking this handler in a busy loop until the process
                // exits. Both end the callbacks the same way; only EOF is also
                // reported in the diagnostics. Removing our own handler from
                // inside its callback is safe on Darwin and in
                // swift-corelibs-foundation: the setter only swaps the dispatch
                // source under a short internal lock and cancels it
                // asynchronously, and handlers run on the monitor queue without
                // that lock held. `finish()` takes the Foundation setter before
                // this lock and never both at once, so the lock order cannot
                // form a cycle.
                if outcome == .endOfFile {
                    state.diagnostics.hasReachedEndOfFile = true
                }
                state.isDetached = true
                handle.readabilityHandler = nil
            }
        }
    }

    /// Stops future callbacks, waits for an in-flight callback, then performs a
    /// non-blocking drain. A descendant may still hold the write end open, so
    /// waiting for EOF here would incorrectly keep an exited shell alive forever.
    /// Idempotent, also after an early EOF or a read failure already removed the
    /// handler: the extra drain just reads 0 (or fails) again.
    func finish() {
        handle.readabilityHandler = nil
        state.withLock { state in
            state.isFinishing = true
            _ = drainAvailableBytes()
        }
    }

    /// Reads until the pipe is empty, at EOF, or unreadable. The descriptor is
    /// non-blocking, so EAGAIN/EWOULDBLOCK ends the drain with the pipe merely
    /// empty for now; EINTR retries; any other error is reported as
    /// `.readFailed`, so the callback can stop being invoked. The read buffer is
    /// uninitialized temporary storage, so no 64 KiB zero-fill happens per
    /// callback.
    private func drainAvailableBytes() -> DrainOutcome {
        let descriptor = handle.fileDescriptor
        return withUnsafeTemporaryAllocation(
            of: UInt8.self,
            capacity: Self.readChunkSize
        ) { buffer in
            guard let baseAddress = buffer.baseAddress else { return .noMoreDataForNow }
            while true {
                let bytesRead = read(descriptor, baseAddress, buffer.count)
                if bytesRead > 0 {
                    transcript.append(Data(bytes: baseAddress, count: bytesRead))
                    continue
                }
                if bytesRead == 0 {
                    return .endOfFile
                }
                let error = errno
                if error == EINTR {
                    continue
                }
                if error == EAGAIN || error == EWOULDBLOCK {
                    return .noMoreDataForNow
                }
                return .readFailed
            }
        }
    }
}
#endif

/// Owns background shell jobs started by `local.exec` with background=true.
/// Job launch stays behind the `local.exec` authorization gate; `exec.job`
/// only manages processes that were already approved and started.
public actor DirectExecJobRuntime {
    public static let toolName = "exec.job"
    public static let defaultMaxRunningJobs = 8
    /// Grace between SIGTERM and SIGKILL for every job termination path.
    public static let defaultTerminationGracePeriod: Duration = .seconds(2)
    static let maxRetainedTranscriptBytes = 2_000_000
    static let maxRetainedFinishedJobs = 16

    public enum JobStatus: String, Sendable {
        case running
        case exited
        case killed
    }

    public static func isExecJobToolName(_ name: String) -> Bool {
        name == toolName
    }

#if os(macOS) || os(Linux)
    private final class Job {
        let id: String
        let command: String
        let process: Process
        let exitMonitor: FeatureProcessExitMonitor
        let outputReaders: [DirectExecJobOutputReader]
        let transcript: DirectExecJobTranscript
        var status: JobStatus = .running
        var exitCode: Int32?
        var killRequested = false
        var killReason: String?
        var timeoutTask: Task<Void, Never>?
        var terminationTask: Task<Void, Never>?
        /// True when Foundation launched the shell as its process-group leader.
        /// Signals are then delivered to the whole group (`kill(-pid)`) so
        /// descendants (pipes, subshells, dev servers) are reached; otherwise
        /// descendants could survive the shell and become orphaned processes.
        var processGroupLeader = false

        init(
            id: String,
            command: String,
            process: Process,
            exitMonitor: FeatureProcessExitMonitor,
            outputReaders: [DirectExecJobOutputReader],
            transcript: DirectExecJobTranscript
        ) {
            self.id = id
            self.command = command
            self.process = process
            self.exitMonitor = exitMonitor
            self.outputReaders = outputReaders
            self.transcript = transcript
        }
    }

    private var jobsByID: [String: Job] = [:]
    private var jobOrder: [String] = []
    private var nextJobNumber = 1
    private let maxRunningJobs: Int
    /// How long a job gets after SIGTERM before SIGKILL is sent.
    private let terminationGracePeriod: Duration

    public init(
        maxRunningJobs: Int = DirectExecJobRuntime.defaultMaxRunningJobs,
        terminationGracePeriod: Duration = DirectExecJobRuntime.defaultTerminationGracePeriod
    ) {
        self.maxRunningJobs = max(maxRunningJobs, 1)
        self.terminationGracePeriod = terminationGracePeriod
    }

    // MARK: - Launch

    /// Starts `command` as a background job and returns a rendered launch
    /// summary for the model. The caller is responsible for authorization.
    public func startBackgroundJob(
        command: String,
        shellPath: String,
        workingDirectory: URL,
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) throws -> String {
        let runningCount = jobsByID.values.filter { $0.status == .running }.count
        guard runningCount < maxRunningJobs else {
            throw DirectExecJobError.tooManyJobs(limit: maxRunningJobs)
        }

        let jobID = "job-\(nextJobNumber)"
        nextJobNumber += 1

        let process = Process()
        process.executableURL = URL(fileURLWithPath: shellPath)
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = workingDirectory
        if let environment {
            process.environment = environment
        }

        let transcript = DirectExecJobTranscript(
            maxRetainedBytes: Self.maxRetainedTranscriptBytes
        )
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        // Background jobs outlive the tool call, so an inherited terminal would
        // let them steal keystrokes (including authorization answers) for as
        // long as they run.
        process.standardInput = FileHandle.nullDevice
        let outputReaders = [stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading]
            .map { DirectExecJobOutputReader(handle: $0, transcript: transcript) }
        outputReaders.forEach { $0.start() }

        let exitMonitor = FeatureProcessExitMonitor { [weak self] exitCode in
            Task(name: "local.exec background job exit monitor") {
                await self?.markFinished(jobID: jobID, exitCode: exitCode)
            }
        }
        exitMonitor.install(on: process)

        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw DirectExecJobError.launchFailed(error.localizedDescription)
        }

        let job = Job(
            id: jobID,
            command: command,
            process: process,
            exitMonitor: exitMonitor,
            outputReaders: outputReaders,
            transcript: transcript
        )
        #if os(Linux)
        // swift-corelibs-foundation launches Process children with
        // POSIX_SPAWN_SETPGROUP. Verify the resulting group before relying on
        // a negative PID for group-wide termination. Do not wrap the command in
        // `setsid`: because the spawned process is already a group leader,
        // `setsid` forks and Foundation would track the short-lived parent PID
        // instead of the actual shell/session leader.
        job.processGroupLeader = FeatureProcessTreeSupervisor.isProcessGroupLeader(process)
        #elseif os(macOS)
        job.processGroupLeader = FeatureProcessTreeSupervisor.isProcessGroupLeader(process)
        #endif
        jobsByID[jobID] = job
        jobOrder.append(jobID)
        exitMonitor.startMonitoring(processID: process.processIdentifier)

        if let timeout, timeout.isFinite, timeout > 0 {
            // An unbounded duration is not useful for a background tool and
            // would risk conversion overflow in lower-level clock APIs.
            let boundedTimeout = min(timeout, 86_400)
            job.timeoutTask = Task(name: "local.exec background job timeout") { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(boundedTimeout))
                } catch {
                    return
                }
                await self?.killIfRunning(
                    jobID: jobID,
                    reason: "timeout after \(Int(boundedTimeout))s"
                )
            }
        }

        return """
        Started background job \(jobID) (pid \(process.processIdentifier)).
        command: \(command)
        working directory: \(workingDirectory.path)
        Use exec.job {"action":"poll","id":"\(jobID)"} to read incremental output and exec.job {"action":"kill","id":"\(jobID)"} to stop it.
        """
    }

    // MARK: - exec.job dispatch

    public func execute(toolCall: DirectAgentToolCall) async throws -> String {
        let arguments = toolCall.argumentsObject
        let action = arguments.string("action")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch action {
        case "poll", "status", "output":
            let jobID = try requiredJobID(in: arguments)
            let offset = arguments.int("offset") ?? 0
            return try poll(jobID: jobID, offset: offset)
        case "kill", "stop", "terminate":
            let jobID = try requiredJobID(in: arguments)
            return try await kill(jobID: jobID)
        case "list", nil, "":
            return list()
        default:
            throw DirectTodoTaskRuntimeError.invalidArgument(
                "action '\(action ?? "")' (expected poll, kill, or list)"
            )
        }
    }

    // MARK: - Poll / Kill / List

    public func poll(jobID: String, offset: Int) throws -> String {
        guard let job = jobsByID[jobID] else {
            throw DirectExecJobError.jobNotFound(jobID)
        }
        let snapshot = job.transcript.read(from: offset)

        var lines: [String] = [statusLine(for: job)]
        if snapshot.outputWasDropped {
            lines.append("[output before the retained tail was dropped; showing what is still buffered]")
        }
        if snapshot.text.isEmpty {
            lines.append("[no new output since offset \(min(max(offset, 0), snapshot.nextOffset))]")
        } else {
            lines.append("[new output; poll again with offset \(snapshot.nextOffset) for later output]")
            lines.append(snapshot.text)
        }
        if job.status == .running {
            lines.append("Job is still running. Poll again with exec.job {\"action\":\"poll\",\"id\":\"\(jobID)\",\"offset\":\(snapshot.nextOffset)} or stop it with {\"action\":\"kill\",\"id\":\"\(jobID)\"}.")
        }
        return lines.joined(separator: "\n")
    }

    public func kill(jobID: String) async throws -> String {
        guard let job = jobsByID[jobID] else {
            throw DirectExecJobError.jobNotFound(jobID)
        }
        guard job.status == .running else {
            return "Job \(jobID) already finished: \(statusLine(for: job))"
        }
        let pid = job.process.processIdentifier
        terminate(jobID: jobID, reason: "requested by user")
        return "Requested termination of job \(jobID) (pid \(pid)). Final output remains readable with exec.job {\"action\":\"poll\",\"id\":\"\(jobID)\"}."
    }

    public func list() -> String {
        guard !jobOrder.isEmpty else {
            return "No background jobs. Start one with local.exec {\"command\":\"...\",\"background\":true}."
        }
        let lines = jobOrder.compactMap { jobID -> String? in
            guard let job = jobsByID[jobID] else {
                return nil
            }
            return "- \(statusLine(for: job)) — \(commandPreview(job.command))"
        }
        return """
        \(lines.count) background job(s):
        \(lines.joined(separator: "\n"))
        """
    }

    /// Callback counters and EOF flags of a job's stdout and stderr readers, in
    /// that order. Internal, for tests that check a closed pipe stops waking the
    /// reader while the job keeps running.
    func outputReaderDiagnostics(jobID: String) -> [DirectExecJobOutputReader.Diagnostics]? {
        jobsByID[jobID]?.outputReaders.map(\.diagnostics)
    }

    public func shutdown() async {
        let runningIDs = jobsByID.values
            .filter { $0.status == .running }
            .map(\.id)
        guard !runningIDs.isEmpty else { return }

        // Shutdown owns escalation directly rather than returning after queuing a
        // weak fallback task. This guarantees a bounded TERM -> KILL -> exit/reap
        // sequence while the runtime actor is still alive.
        for jobID in runningIDs {
            guard let job = jobsByID[jobID], job.status == .running else { continue }
            job.killRequested = true
            job.killReason = "session shutdown"
            job.timeoutTask?.cancel()
            job.timeoutTask = nil
            job.terminationTask?.cancel()
            job.terminationTask = nil
            sendSignal(SIGTERM, to: job)
        }
        await waitForJobsToExit(runningIDs, timeout: terminationGracePeriod)

        for jobID in runningIDs {
            guard let job = jobsByID[jobID], job.status == .running else { continue }
            sendSignal(SIGKILL, to: job)
        }
        await waitForJobsToExit(runningIDs, timeout: .seconds(5))

        // Exit monitoring normally performs this drain in markFinished. If the
        // platform monitor itself failed, do not leave readability handlers
        // retaining descriptors after bounded shutdown.
        for jobID in runningIDs {
            guard let job = jobsByID[jobID], job.status == .running else { continue }
            job.outputReaders.forEach { $0.finish() }
        }
    }

    /// Queues process-group termination (SIGTERM with a bounded SIGKILL
    /// fallback) for every running job and returns how many were still running,
    /// without waiting for them to exit. User-initiated interrupts use this so
    /// a stopped turn cannot leave approved background jobs running; the exit
    /// monitor still reaps each process and records `.killed`.
    @discardableResult
    public func interruptRunningJobs(reason: String = "interrupted by user") -> Int {
        let runningIDs = jobsByID.values
            .filter { $0.status == .running }
            .map(\.id)
        for jobID in runningIDs {
            terminate(jobID: jobID, reason: reason)
        }
        return runningIDs.count
    }

    // MARK: - Internal state transitions

    /// Delivers `signal` to a running job, targeting the whole process group
    /// (`kill(-pgid)`) when the shell is its group leader so descendants are
    /// reached, otherwise the shell PID alone. A negative ID directs the
    /// signal to every process in the shell's process group.
    private func sendSignal(_ signal: Int32, to job: Job) {
        let pid = job.process.processIdentifier
        guard pid > 0 else { return }
        FeatureProcessTreeSupervisor.send(
            signal,
            to: job.process,
            processGroupLeader: job.processGroupLeader
        )
    }

    private func waitForJobsToExit(_ jobIDs: [String], timeout: Duration) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if jobIDs.allSatisfy({ jobsByID[$0]?.status != .running }) {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func markFinished(jobID: String, exitCode: Int32) {
        guard let job = jobsByID[jobID], job.status == .running else {
            return
        }
        // Process termination can beat Foundation's readability callbacks on
        // Linux. Synchronize and drain both pipes before exposing terminal state.
        job.outputReaders.forEach { $0.finish() }
        job.status = job.killRequested ? .killed : .exited
        job.exitCode = exitCode
        job.process.terminationHandler = nil
        job.timeoutTask?.cancel()
        job.timeoutTask = nil
        job.terminationTask?.cancel()
        job.terminationTask = nil
        pruneFinishedJobs()
    }

    private func killIfRunning(jobID: String, reason: String) {
        terminate(jobID: jobID, reason: reason)
    }

    /// Centralized, idempotent process-group termination. Every exit path
    /// follows SIGTERM -> bounded grace -> SIGKILL; the exit monitor performs
    /// the corresponding wait/reap and `markFinished` cancels both timers.
    private func terminate(jobID: String, reason: String) {
        guard let job = jobsByID[jobID], job.status == .running else {
            return
        }
        job.killRequested = true
        job.killReason = reason
        sendSignal(SIGTERM, to: job)
        job.terminationTask?.cancel()
        let pid = job.process.processIdentifier
        let gracePeriod = terminationGracePeriod
        job.terminationTask = Task(name: "local.exec background job SIGKILL fallback") { [self] in
            do {
                try await Task.sleep(for: gracePeriod)
            } catch {
                return
            }
            forceKillIfStillRunning(jobID: jobID, pid: pid)
        }
    }

    private func forceKillIfStillRunning(jobID: String, pid: Int32) {
        guard let job = jobsByID[jobID], job.status == .running, pid > 0 else {
            return
        }
        sendSignal(SIGKILL, to: job)
    }

    private func pruneFinishedJobs() {
        let finishedIDs = jobOrder.filter { jobsByID[$0]?.status != .running }
        guard finishedIDs.count > Self.maxRetainedFinishedJobs else {
            return
        }
        let removeCount = finishedIDs.count - Self.maxRetainedFinishedJobs
        for jobID in finishedIDs.prefix(removeCount) {
            jobsByID.removeValue(forKey: jobID)?.outputReaders.forEach { $0.close() }
            jobOrder.removeAll { $0 == jobID }
        }
    }

    // MARK: - Rendering helpers

    private func statusLine(for job: Job) -> String {
        switch job.status {
        case .running:
            return "job \(job.id): running (pid \(job.process.processIdentifier))"
        case .exited:
            return "job \(job.id): exited (code \(job.exitCode.map(String.init) ?? "unknown"))"
        case .killed:
            let reason = job.killReason.map { " — \($0)" } ?? ""
            return "job \(job.id): killed (code \(job.exitCode.map(String.init) ?? "unknown"))\(reason)"
        }
    }

    private func commandPreview(_ command: String) -> String {
        let singleLine = command
            .components(separatedBy: .newlines)
            .joined(separator: " ")
        guard singleLine.count > 80 else {
            return singleLine
        }
        return String(singleLine.prefix(80)) + "…"
    }

    private func requiredJobID(in arguments: [String: Any]) throws -> String {
        guard let jobID = arguments.string("id", "jobID", "job_id")?.nilIfBlank else {
            throw DirectToolError.missingArgument("id")
        }
        return jobID
    }
#else
    public init(
        maxRunningJobs: Int = DirectExecJobRuntime.defaultMaxRunningJobs,
        terminationGracePeriod: Duration = DirectExecJobRuntime.defaultTerminationGracePeriod
    ) {
        _ = maxRunningJobs
        _ = terminationGracePeriod
    }

    public func startBackgroundJob(
        command: String,
        shellPath: String,
        workingDirectory: URL,
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) throws -> String {
        throw DirectExecJobError.unsupportedPlatform
    }

    public func execute(toolCall: DirectAgentToolCall) async throws -> String {
        throw DirectExecJobError.unsupportedPlatform
    }

    public func shutdown() async {}

    @discardableResult
    public func interruptRunningJobs(reason: String = "interrupted by user") -> Int {
        _ = reason
        return 0
    }
#endif
}
