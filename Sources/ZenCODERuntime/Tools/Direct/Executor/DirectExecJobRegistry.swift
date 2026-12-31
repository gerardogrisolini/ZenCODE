//
//  DirectExecJobRegistry.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The background jobs of every session of one runner, for the surfaces that
//  show them while they run.
//

import Foundation
import Synchronization

#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// How a background job ended, as far as the platform tells.
package enum DirectExecJobExit: Equatable, Sendable {
    case exited(code: Int32)
    /// Terminated by the signal with this number.
    case signaled(Int32)
    case unknown

    /// The conventional name of the signal that ended the job (`SIGTERM`);
    /// `nil` when none did, or for a signal without a portable name.
    package var signalName: String? {
        guard case let .signaled(signal) = self else { return nil }
        return Self.signalNames[signal]
    }

    #if os(macOS) || os(Linux)
    /// Their numbers are not the same on every platform.
    private static let signalNames: [Int32: String] = [
        SIGHUP: "SIGHUP", SIGINT: "SIGINT", SIGQUIT: "SIGQUIT", SIGILL: "SIGILL",
        SIGTRAP: "SIGTRAP", SIGABRT: "SIGABRT", SIGBUS: "SIGBUS", SIGFPE: "SIGFPE",
        SIGKILL: "SIGKILL", SIGUSR1: "SIGUSR1", SIGSEGV: "SIGSEGV", SIGUSR2: "SIGUSR2",
        SIGPIPE: "SIGPIPE", SIGALRM: "SIGALRM", SIGTERM: "SIGTERM", SIGXCPU: "SIGXCPU",
        SIGXFSZ: "SIGXFSZ", SIGVTALRM: "SIGVTALRM", SIGPROF: "SIGPROF", SIGSYS: "SIGSYS",
    ]
    #else
    private static let signalNames: [Int32: String] = [:]
    #endif
}

/// One background job, as the surfaces see it: who it belongs to, what it runs,
/// its output, and its end. It stays readable after the job ended, also when
/// the backend that ran it is gone.
package final class DirectExecJobRecord: Sendable {
    /// Unique across the runtimes of a session. The `job-<n>` ids the model
    /// uses are not: each agent, and each backend built again, counts its own.
    package let id = UUID().uuidString.lowercased()
    /// The root session the job belongs to, whichever of its agents started it.
    package let rootSessionID: String
    /// The call of the session's own agent that started the job; `nil` for a
    /// delegated agent's.
    package let rootToolCallID: String?
    /// The delegated agent that started the job; `nil` for the session's own.
    package let agentID: String?
    package let command: String
    /// The absolute path of the directory the job started in.
    package let workingDirectory: String

    /// Held while the job runs, so that somebody sees its end.
    let runtime: DirectExecJobRuntime
    let jobID: String
    private let transcript: DirectExecJobTranscript
    private let endState = Mutex<DirectExecJobExit?>(nil)

    init(
        rootSessionID: String,
        rootToolCallID: String?,
        agentID: String?,
        command: String,
        workingDirectory: String,
        runtime: DirectExecJobRuntime,
        jobID: String,
        transcript: DirectExecJobTranscript
    ) {
        self.rootSessionID = rootSessionID
        self.rootToolCallID = rootToolCallID
        self.agentID = agentID
        self.command = command
        self.workingDirectory = workingDirectory
        self.runtime = runtime
        self.jobID = jobID
        self.transcript = transcript
    }

    /// How the job ended; `nil` while it runs. Once it is known the output is
    /// complete, so a reader that reads this first and the output after it
    /// misses nothing.
    package var exit: DirectExecJobExit? {
        endState.withLock { $0 }
    }

    /// The output at or after `offset`, at most `maximumBytes` of it, with the
    /// secrets of ZenCODE hidden as in a poll of the model: what may be the
    /// beginning of one waits for the rest, or for the end of the job. It starts
    /// later than `offset` when the bytes there were dropped: the job never waits
    /// for its readers, and keeps the end of its output only. The offsets count
    /// the bytes the job wrote, so `nextOffset` is where to go on.
    package func output(from offset: Int, maximumBytes: Int) -> (offset: Int, data: Data, nextOffset: Int) {
        // The end is read first: once it is known, the output is whole.
        let isComplete = exit != nil
        let slice = transcript.bytes(
            from: offset, maximumBytes: maximumBytes,
            hiding: runtime.secretFilter.refreshed(), isComplete: isComplete
        )
        return (slice.offset, slice.data, slice.nextOffset)
    }

    /// The end of the output, from its last `maximumBytes`, like
    /// ``output(from:maximumBytes:)``.
    package func outputTail(maximumBytes: Int) -> (offset: Int, data: Data, nextOffset: Int) {
        let isComplete = exit != nil
        let slice = transcript.tail(
            maximumBytes: maximumBytes, hiding: runtime.secretFilter.refreshed(), isComplete: isComplete
        )
        return (slice.offset, slice.data, slice.nextOffset)
    }

    /// Records the end of the job; `false` when it was known already.
    fileprivate func end(_ exit: DirectExecJobExit) -> Bool {
        endState.withLock { state in
            guard state == nil else { return false }
            state = exit
            return true
        }
    }
}

/// The background jobs of the sessions of one runner. The runner hands it to
/// every backend it builds, and through the configuration it reaches the
/// executors of the delegated agents too, so it knows the jobs of a session
/// whoever started them, and outlives the backends that ran them.
///
/// It holds the jobs that run. One that ended belongs to the observers that
/// have not looked at it yet: without observers nothing of it is kept here.
package final class DirectExecJobRegistry: Sendable {
    private struct Observer {
        /// The jobs the observer has not taken yet.
        var newJobs: [DirectExecJobRecord]
        let changes: AsyncStream<Void>.Continuation
    }

    private struct Session {
        var running: [DirectExecJobRecord] = []
        var observers: [UUID: Observer] = [:]

        var isEmpty: Bool { running.isEmpty && observers.isEmpty }
    }

    /// Only a job that starts while the others are stopped needs another round.
    private static let maximumStopRounds = 3

    private let sessions = Mutex<[String: Session]>([:])

    package init() {}

    /// The jobs of the root session `sessionID` that run now, in the order they
    /// started.
    func runningJobs(ofRootSession sessionID: String) -> [DirectExecJobRecord] {
        sessions.withLock { $0[sessionID]?.running ?? [] }
    }

    /// Follows the jobs of the root session `sessionID`, the ones that run now
    /// included, until the observation is released.
    package func observeJobs(ofRootSession sessionID: String) -> DirectExecJobObservation {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        sessions.withLock { sessions in
            let running = sessions[sessionID]?.running ?? []
            sessions[sessionID, default: Session()].observers[id] = Observer(newJobs: running, changes: continuation)
        }
        continuation.yield()
        return DirectExecJobObservation(registry: self, sessionID: sessionID, id: id, changes: changes)
    }

    /// Stops every job of the root session `sessionID`, whichever agent started
    /// it, and leaves the other sessions' alone. Returns once all of them have
    /// ended, or could not be stopped: SIGKILL follows SIGTERM after the grace
    /// period of their runtime, so it never waits for a job that resists. A job
    /// that starts meanwhile is stopped too.
    package func stopJobs(ofRootSession sessionID: String, reason: String) async {
        for _ in 0..<Self.maximumStopRounds {
            let running = runningJobs(ofRootSession: sessionID)
            guard !running.isEmpty else { return }
            // Not in the caller's task: a cancelled caller still leaves no
            // process behind.
            let stops = Dictionary(grouping: running) { ObjectIdentifier($0.runtime) }.values.map { jobs in
                Task(name: "local.exec background jobs stop") {
                    await jobs[0].runtime.stop(jobs.map(\.jobID), reason: reason)
                }
            }
            for stop in stops { await stop.value }
        }
    }

    /// Asks `job` alone to stop, as ``stopJobs(ofRootSession:reason:)`` does, and
    /// returns without waiting for its end. Nothing for a job that ended.
    package func stop(_ job: DirectExecJobRecord, reason: String) async {
        await job.runtime.terminate(jobID: job.jobID, reason: reason)
    }

    // MARK: - Runtimes

    func add(_ job: DirectExecJobRecord) {
        change(job.rootSessionID) { session in
            session.running.append(job)
            for id in session.observers.keys {
                session.observers[id]?.newJobs.append(job)
            }
        }
    }

    /// Records the end of `job`. Its output must be complete.
    func end(_ job: DirectExecJobRecord, _ exit: DirectExecJobExit) {
        guard job.end(exit) else { return }
        change(job.rootSessionID) { session in
            session.running.removeAll { $0 === job }
        }
    }

    /// Tells the observers of the root session `sessionID` that a job of it has
    /// new output. Called on the queues of the pipes.
    func outputDidGrow(ofRootSession sessionID: String) {
        change(sessionID) { _ in }
    }

    private func change(_ sessionID: String, _ body: (inout Session) -> Void) {
        let observers = sessions.withLock { sessions in
            var session = sessions[sessionID] ?? Session()
            body(&session)
            sessions[sessionID] = session.isEmpty ? nil : session
            return session.observers.values.map(\.changes)
        }
        observers.forEach { $0.yield() }
    }

    // MARK: - Observations

    fileprivate func takeNewJobs(sessionID: String, observer id: UUID) -> [DirectExecJobRecord] {
        sessions.withLock { sessions in
            let jobs = sessions[sessionID]?.observers[id]?.newJobs ?? []
            sessions[sessionID]?.observers[id]?.newJobs = []
            return jobs
        }
    }

    fileprivate func removeObserver(sessionID: String, id: UUID) {
        let observer = sessions.withLock { sessions in
            let observer = sessions[sessionID]?.observers.removeValue(forKey: id)
            if sessions[sessionID]?.isEmpty == true {
                sessions[sessionID] = nil
            }
            return observer
        }
        observer?.changes.finish()
    }
}

/// A look at the background jobs of one root session. It never queues output:
/// ``changes`` only says that something changed, and the observer reads from
/// the jobs what it does not have yet, so a slow observer costs no memory and
/// holds no job back.
package final class DirectExecJobObservation: Sendable {
    /// One element, at least, after every change: a job started, wrote, or
    /// ended. It finishes with the observation.
    package let changes: AsyncStream<Void>
    private let registry: DirectExecJobRegistry
    private let sessionID: String
    private let id: UUID

    fileprivate init(registry: DirectExecJobRegistry, sessionID: String, id: UUID, changes: AsyncStream<Void>) {
        self.registry = registry
        self.sessionID = sessionID
        self.id = id
        self.changes = changes
    }

    deinit {
        registry.removeObserver(sessionID: sessionID, id: id)
    }

    /// The jobs that started since the last call, in order, each once: also the
    /// ones that have ended meanwhile.
    package func takeNewJobs() -> [DirectExecJobRecord] {
        registry.takeNewJobs(sessionID: sessionID, observer: id)
    }
}
