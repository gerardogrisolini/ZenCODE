//
//  CronTestDoubles.swift
//  ZenCODECoreTests
//
//  Stand-ins for the crontab, the cron runner, and the `zen` and ZenCRON
//  lookups of `/cron`, shared by the terminal's and the channels' tests: no
//  test reads or writes the real crontab, launches a job, or depends on what
//  is installed on the machine.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime

/// In-memory crontab that records every access. No test uses the system
/// `crontab`: the real one is never read or written.
final class FakeCrontabClient: CrontabClient {
    private struct State {
        var text: String
        var writes: [String] = []
        var readCount = 0
    }

    private let state: Mutex<State>
    private let readError: (any Error & Sendable)?
    private let writeError: (any Error & Sendable)?

    init(
        text: String,
        readError: (any Error & Sendable)? = nil,
        writeError: (any Error & Sendable)? = nil
    ) {
        state = Mutex(State(text: text))
        self.readError = readError
        self.writeError = writeError
    }

    var writes: [String] { state.withLock { $0.writes } }
    var readCount: Int { state.withLock { $0.readCount } }

    func readCrontab() throws -> String {
        let text = state.withLock { state -> String in
            state.readCount += 1
            return state.text
        }
        if let readError { throw readError }
        return text
    }

    func writeCrontab(_ text: String) throws {
        if let writeError { throw writeError }
        state.withLock { state in
            state.writes.append(text)
            state.text = text
        }
    }
}

/// Stand-in for the cron runner: records each call and, unless created
/// released, holds it until `release()` before returning `outcome`. No test
/// uses the system runner: no job is ever launched.
final class FakeCronJobRunner: CronJobRunning {
    struct Call: Equatable {
        let cronCommand: String
        let environment: [String: String]
        let homeDirectory: URL
    }

    private struct State {
        var calls: [Call] = []
        var isReleased: Bool
        var pendingRuns: [CheckedContinuation<Void, Never>] = []
        var invocationWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>
    private let outcome: ZenCronRunOutcome

    init(outcome: ZenCronRunOutcome = FakeCronJobRunner.defaultOutcome, isReleased: Bool = false) {
        state = Mutex(State(isReleased: isReleased))
        self.outcome = outcome
    }

    static let defaultOutcome = ZenCronRunOutcome(
        exitStatus: 0,
        stdout: #"{"type":"message.completed","text":"All good"}"# + "\n",
        stderr: "",
        duration: .milliseconds(1_250),
        wasTerminated: false
    )

    var calls: [Call] { state.withLock { $0.calls } }

    func run(
        cronCommand: String,
        environment: [String: String],
        homeDirectory: URL
    ) async throws -> ZenCronRunOutcome {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.calls.append(
                Call(cronCommand: cronCommand, environment: environment, homeDirectory: homeDirectory)
            )
            defer { state.invocationWaiters = [] }
            return state.invocationWaiters
        }
        waiters.forEach { $0.resume() }

        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                guard !state.isReleased else { return true }
                state.pendingRuns.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return outcome
    }

    /// Lets every held run, and every later one, return.
    func release() {
        let pending = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isReleased = true
            defer { state.pendingRuns = [] }
            return state.pendingRuns
        }
        pending.forEach { $0.resume() }
    }

    /// Returns once `run` has been called at least once.
    func waitUntilInvoked() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                guard state.calls.isEmpty else { return true }
                state.invocationWaiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

/// Stand-in for the `zen` search of `/cron add`: records every `PATH` it is
/// asked about and answers with a fixed result. No test depends on what is
/// installed on the machine.
final class FakeZenLocator: Sendable {
    private let result: String?
    private let requests = Mutex<[String]>([])

    init(result: String? = "/fake/bin/zen") {
        self.result = result
    }

    var requestedPaths: [String] { requests.withLock { $0 } }

    func locate(onPath path: String) -> String? {
        requests.withLock { $0.append(path) }
        return result
    }
}

/// Stand-in for the ZenCRON check of `/cron add`: counts the calls and answers
/// with a fixed result. No test depends on a ZenCRON built on the machine, and
/// no test starts a real process.
final class FakeZenCRONLocator: Sendable {
    static let path = "/fake/support/bin/ZenCRON"
    static let version = "ZenCRON 1"

    private let outcome: Result<ZenCRONInstallation.InstalledExecutable, ZenCrontabError>
    private let calls = Mutex(0)

    init(
        outcome: Result<ZenCRONInstallation.InstalledExecutable, ZenCrontabError> = .success(
            ZenCRONInstallation.InstalledExecutable(path: FakeZenCRONLocator.path, version: FakeZenCRONLocator.version)
        )
    ) {
        self.outcome = outcome
    }

    var callCount: Int { calls.withLock { $0 } }

    func locate() throws -> ZenCRONInstallation.InstalledExecutable {
        calls.withLock { $0 += 1 }
        return try outcome.get()
    }
}
