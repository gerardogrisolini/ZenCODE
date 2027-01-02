//
//  DirectExecJobRuntime.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  Background job lifecycle for `local.exec` with background=true. The
//  `exec.job` management tool is in `DirectExecJobRuntime+Management.swift`.
//

import FeatureKit
import Foundation
import ToolCore

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Owns background shell jobs started by `local.exec` with background=true.
/// Job launch stays behind the `local.exec` authorization gate; `exec.job`
/// only manages processes that gate let start, sandboxed or approved.
public actor DirectExecJobRuntime {
    public static let toolName = "exec.job"
    /// How the line of a poll that precedes the new output starts.
    static let newOutputLinePrefix = "[new output; "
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

    /// Who a job is started for.
    struct JobOwner: Sendable {
        /// The root session of the agent that starts it.
        let rootSessionID: String
        /// The call that starts it, when the session's own agent makes it.
        let rootToolCallID: String?
        /// The delegated agent that starts it; `nil` for the session's own.
        let agentID: String?
    }

    struct JobLaunch: Sendable {
        /// What the model reads.
        let summary: String
        /// ``DirectExecJobRecord/id``; `nil` for a job no registry knows.
        let recordID: String?
    }

#if os(macOS) || os(Linux)
    final class Job {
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
        /// What the registry knows of the job. Released when the job ends: it
        /// holds the runtime.
        var record: DirectExecJobRecord?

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

    private(set) var jobsByID: [String: Job] = [:]
    private(set) var jobOrder: [String] = []
    private var nextJobNumber = 1
    private let maxRunningJobs: Int
    /// How long a job gets after SIGTERM before SIGKILL is sent.
    private let terminationGracePeriod: Duration
    /// Where the jobs that have an owner are followed from.
    private let registry: DirectExecJobRegistry?
    /// Takes the secrets of ZenCODE out of each poll, which sees only a part of
    /// the output: the executor's own pass comes when the rest is missing.
    let secretFilter: ToolOutputSecretFilter

    public init(
        maxRunningJobs: Int = DirectExecJobRuntime.defaultMaxRunningJobs,
        terminationGracePeriod: Duration = DirectExecJobRuntime.defaultTerminationGracePeriod
    ) {
        self.init(registry: nil, maxRunningJobs: maxRunningJobs, terminationGracePeriod: terminationGracePeriod)
    }

    init(
        registry: DirectExecJobRegistry?,
        maxRunningJobs: Int = DirectExecJobRuntime.defaultMaxRunningJobs,
        terminationGracePeriod: Duration = DirectExecJobRuntime.defaultTerminationGracePeriod,
        secretFilter: ToolOutputSecretFilter = .live
    ) {
        self.registry = registry
        self.secretFilter = secretFilter
        self.maxRunningJobs = max(maxRunningJobs, 1)
        self.terminationGracePeriod = terminationGracePeriod
    }

    // MARK: - Launch

    /// Starts `command` as a background job and returns a rendered launch
    /// summary for the model. The caller is responsible for authorization, so the
    /// job is one the user approved: it does not run in a sandbox.
    public func startBackgroundJob(
        command: String,
        shellPath: String,
        workingDirectory: URL,
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) throws -> String {
        try launchBackgroundJob(
            command: command,
            shellPath: shellPath,
            workingDirectory: workingDirectory,
            sandbox: nil,
            environment: environment,
            timeout: timeout,
            owner: nil
        ).summary
    }

    /// ``startBackgroundJob(command:shellPath:workingDirectory:environment:timeout:)``
    /// for `owner`, in `sandbox` when there is one: the registry of this runtime
    /// knows the job from its start.
    func launchBackgroundJob(
        command: String,
        shellPath: String,
        workingDirectory: URL,
        sandbox: FeatureProcessSandbox?,
        environment: [String: String]?,
        timeout: TimeInterval?,
        owner: JobOwner?
    ) throws -> JobLaunch {
        let runningCount = jobsByID.values.filter { $0.status == .running }.count
        guard runningCount < maxRunningJobs else {
            throw DirectExecJobError.tooManyJobs(limit: maxRunningJobs)
        }
        let launch = try DirectExecLaunch(
            command: command,
            shellPath: shellPath,
            environment: environment,
            sandbox: sandbox
        )

        let jobID = "job-\(nextJobNumber)"
        nextJobNumber += 1

        let process = Process()
        process.executableURL = launch.executableURL
        process.arguments = launch.arguments
        process.currentDirectoryURL = workingDirectory
        if let environment = launch.environment {
            process.environment = environment
        }

        var onAppend: (@Sendable () -> Void)?
        if let registry, let owner {
            onAppend = { registry.outputDidGrow(ofRootSession: owner.rootSessionID) }
        }
        let transcript = DirectExecJobTranscript(
            maxRetainedBytes: Self.maxRetainedTranscriptBytes,
            onAppend: onAppend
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

        let exitMonitor = FeatureProcessExitMonitor(onExit: { [weak self] exit in
            Task(name: "local.exec background job exit monitor") {
                await self?.markFinished(jobID: jobID, exit: exit)
            }
        })
        exitMonitor.install(on: process)

        do {
            try FeatureProcessLauncher.run(process)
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
        if let registry, let owner {
            let record = DirectExecJobRecord(
                rootSessionID: owner.rootSessionID,
                rootToolCallID: owner.rootToolCallID,
                agentID: owner.agentID,
                command: command,
                workingDirectory: workingDirectory.path,
                runtime: self,
                jobID: jobID,
                transcript: transcript
            )
            job.record = record
            registry.add(record)
        }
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

        var summary = """
        Started background job \(jobID) (pid \(process.processIdentifier)).
        command: \(command)
        working directory: \(workingDirectory.path)
        Use exec.job {"action":"poll","id":"\(jobID)"} to read incremental output and exec.job {"action":"kill","id":"\(jobID)"} to stop it.
        """
        if sandbox != nil {
            summary += "\nIt runs in the sandbox. If it fails because of that, start it again with unsandboxed=true."
        }
        return JobLaunch(summary: summary, recordID: job.record?.id)
    }

    /// Callback counters and EOF flags of a job's stdout and stderr readers, in
    /// that order. Internal, for tests that check a closed pipe stops waking the
    /// reader while the job keeps running.
    func outputReaderDiagnostics(jobID: String) -> [DirectExecJobOutputReader.Diagnostics]? {
        jobsByID[jobID]?.outputReaders.map(\.diagnostics)
    }

    public func shutdown() async {
        await stop(Array(jobsByID.keys), reason: "session shutdown")
    }

    /// Stops the jobs of `jobIDs` that still run, and returns once they have
    /// ended or could not be stopped.
    func stop(_ jobIDs: [String], reason: String) async {
        let runningIDs = jobIDs.filter { jobsByID[$0]?.status == .running }
        guard !runningIDs.isEmpty else { return }

        // The caller owns escalation directly rather than returning after
        // queuing a weak fallback task. This guarantees a bounded
        // TERM -> KILL -> exit/reap sequence while the runtime actor is still
        // alive.
        for jobID in runningIDs {
            guard let job = jobsByID[jobID], job.status == .running else { continue }
            job.killRequested = true
            job.killReason = reason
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
            // Nobody will see its end any more, and nothing may signal it
            // later: its process id can be another process's by then.
            job.status = .killed
            endRecord(of: job, .unknown)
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

    private func markFinished(jobID: String, exit: FeatureProcessExitMonitor.Exit) {
        guard let job = jobsByID[jobID], job.status == .running else {
            return
        }
        // Process termination can beat Foundation's readability callbacks on
        // Linux. Synchronize and drain both pipes before exposing terminal state.
        job.outputReaders.forEach { $0.finish() }
        job.status = job.killRequested ? .killed : .exited
        job.exitCode = exit.status
        job.process.terminationHandler = nil
        job.timeoutTask?.cancel()
        job.timeoutTask = nil
        job.terminationTask?.cancel()
        job.terminationTask = nil
        endRecord(of: job, DirectExecJobExit(exit))
        pruneFinishedJobs()
    }

    private func endRecord(of job: Job, _ exit: DirectExecJobExit) {
        guard let record = job.record else { return }
        job.record = nil
        registry?.end(record, exit)
    }

    private func killIfRunning(jobID: String, reason: String) {
        terminate(jobID: jobID, reason: reason)
    }

    /// Centralized, idempotent process-group termination. Every exit path
    /// follows SIGTERM -> bounded grace -> SIGKILL; the exit monitor performs
    /// the corresponding wait/reap and `markFinished` cancels both timers.
    func terminate(jobID: String, reason: String) {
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
#else
    public init(
        maxRunningJobs: Int = DirectExecJobRuntime.defaultMaxRunningJobs,
        terminationGracePeriod: Duration = DirectExecJobRuntime.defaultTerminationGracePeriod
    ) {
        _ = maxRunningJobs
        _ = terminationGracePeriod
    }

    init(registry: DirectExecJobRegistry?) {
        _ = registry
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

    func launchBackgroundJob(
        command: String,
        shellPath: String,
        workingDirectory: URL,
        sandbox: FeatureProcessSandbox?,
        environment: [String: String]?,
        timeout: TimeInterval?,
        owner: JobOwner?
    ) throws -> JobLaunch {
        throw DirectExecJobError.unsupportedPlatform
    }

    public func execute(toolCall: DirectAgentToolCall) async throws -> String {
        throw DirectExecJobError.unsupportedPlatform
    }

    public func shutdown() async {}

    func stop(_ jobIDs: [String], reason: String) async {}

    @discardableResult
    public func interruptRunningJobs(reason: String = "interrupted by user") -> Int {
        _ = reason
        return 0
    }
#endif
}

#if os(macOS) || os(Linux)
extension DirectExecJobExit {
    fileprivate init(_ exit: FeatureProcessExitMonitor.Exit) {
        self = switch exit {
        case let .exited(code): .exited(code: code)
        case let .signaled(signal): .signaled(signal)
        case .unknown: .unknown
        }
    }
}
#endif
